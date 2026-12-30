package com.example.kitchentable

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioManager
import android.media.Ringtone
import android.media.RingtoneManager
import android.os.Build
import android.os.Bundle
import android.net.Uri
import android.provider.Settings
import android.view.WindowManager
import androidx.core.app.NotificationCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var incomingRing: Ringtone? = null
    private val documentPicker = DocumentPicker(this)
    private val exporter = AttachmentExporter(this)
    private var callsChannel: MethodChannel? = null
    private var groupReadTimes = emptyMap<String, Long>()
    private var callsReady = false

    override fun onCreate(savedInstanceState: Bundle?) {
        CallNotifications.capture(this, intent)
        super.onCreate(savedInstanceState)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        if (CallNotifications.capture(this, intent)) {
            if (callsReady) callsChannel?.invokeMethod("callAction", CallNotifications.takeAction(this))
        }
    }

    override fun onResume() {
        super.onResume()
        CallNotifications.visible = true
        notifications.dismissBackgroundMessageAlerts(groupReadTimes, prefs.getLong("lastSyncedMessageTime", -1L))
    }

    override fun onPause() {
        CallNotifications.visible = false
        super.onPause()
    }
    private val prefs by lazy { getSharedPreferences("unread_messages", MODE_PRIVATE) }
    private val notifications by lazy { getSystemService(NotificationManager::class.java) }

    private fun openSite(address: String): Boolean {
        val uri = Uri.parse(address)
        if (uri.scheme !in setOf("https", "http") || uri.host.isNullOrBlank() || uri.userInfo != null) return false
        val intent = Intent(Intent.ACTION_VIEW, uri).addCategory(Intent.CATEGORY_BROWSABLE)
        fun launch(browser: String): Boolean = try {
            startActivity(intent.setPackage(browser))
            true
        } catch (_: android.content.ActivityNotFoundException) {
            false
        } catch (_: SecurityException) {
            false
        }
        if (launch("com.android.chrome")) return true
        // Resolve an unassociated host so a deep link cannot replace the browser.
        val probe = Intent(Intent.ACTION_VIEW, Uri.parse("https://example.invalid/"))
            .addCategory(Intent.CATEGORY_BROWSABLE)
        val flags = PackageManager.MATCH_DEFAULT_ONLY
        val preferred = packageManager.resolveActivity(probe, flags)?.activityInfo?.packageName
        val browsers = packageManager.queryIntentActivities(probe, flags)
            .map { it.activityInfo.packageName }.distinct().filterNot { it == "com.android.chrome" }
        return browsers.sortedByDescending { it == preferred }.any { launch(it) }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "kitchentable/links")
            .setMethodCallHandler { call, result ->
                if (call.method == "open") result.success(openSite(call.arguments as? String ?: ""))
                else result.notImplemented()
            }
        registerDocuments(this, documentPicker, exporter, flutterEngine.dartExecutor.binaryMessenger)
        registerUpdates(this, flutterEngine.dartExecutor.binaryMessenger)
        registerMessagingKeys(flutterEngine.dartExecutor.binaryMessenger, noBackupFilesDir)
        registerRoundPosters(flutterEngine.dartExecutor.binaryMessenger, cacheDir)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "kitchentable/app-check")
            .setMethodCallHandler { call, result ->
                if (call.method != "token") result.notImplemented()
                else com.google.firebase.appcheck.FirebaseAppCheck.getInstance().getAppCheckToken(false)
                    .addOnSuccessListener { result.success(it.token) }
                    .addOnFailureListener { result.error("attestation", "App Check unavailable", null) }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "kitchentable/support")
            .setMethodCallHandler { call, result ->
                if (call.method != "email") result.notImplemented()
                else try {
                    startActivity(Intent(Intent.ACTION_SENDTO, Uri.parse("mailto:gagarinbefree@gmail.com")))
                    result.success(null)
                } catch (_: android.content.ActivityNotFoundException) {
                    result.error("mail", "No email app installed", null)
                }
            }
        callsChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "kitchentable/calls").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "voiceService" -> {
                        val service = Intent(this@MainActivity, VoiceCallService::class.java)
                        if (call.arguments == true) {
                            val permitted = checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
                            result.success(permitted && CallNotifications.visible && runCatching {
                                androidx.core.content.ContextCompat.startForegroundService(this@MainActivity, service) != null
                            }.getOrDefault(false))
                        } else {
                            stopService(service)
                            result.success(true)
                        }
                    }
                    "register" -> CallNotifications.register(this@MainActivity) {
                        if (it) result.success(null) else result.error("push-registration", "Try again on reconnect", null)
                    }
                    "takeAction" -> {
                        callsReady = true
                        result.success(CallNotifications.takeAction(this@MainActivity))
                    }
                    "settings" -> {
                        val fullScreen = Build.VERSION.SDK_INT >= 34 && !notifications.canUseFullScreenIntent()
                        val target = if (notifications.areNotificationsEnabled() && fullScreen) {
                            Intent(Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT, Uri.parse("package:$packageName"))
                        } else Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                            .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                        startActivity(target)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "kitchentable/video")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "keepScreenOn" -> {
                        if (call.arguments == true) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                        result.success(null)
                    }
                    "start" -> {
                        CallNotifications.dismiss(this)
                        incomingRing?.stop()
                        if (getSystemService(AudioManager::class.java).ringerMode == AudioManager.RINGER_MODE_NORMAL) {
                            val uri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
                            incomingRing = RingtoneManager.getRingtone(this, uri)?.apply {
                                if (Build.VERSION.SDK_INT >= 28) isLooping = true
                                play()
                            }
                        }
                        result.success(null)
                    }
                    "stop" -> {
                        CallNotifications.dismiss(this)
                        incomingRing?.stop()
                        incomingRing = null
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        fun updateChannels() {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                notifications.createNotificationChannel(
                    NotificationChannel("incoming_messages", this@MainActivity.localized("Новые сообщения", "New messages"), NotificationManager.IMPORTANCE_DEFAULT)
                )
                notifications.createNotificationChannel(
                    NotificationChannel(CHANNEL, this@MainActivity.localized("Личные сообщения", "Direct messages"), NotificationManager.IMPORTANCE_LOW)
                        .apply { setShowBadge(true) }
                )
            }
        }
        updateChannels()
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "kitchentable/language")
            .setMethodCallHandler { call, result ->
                val code = call.arguments as? String
                if (call.method != "select" || (code != "en" && code != "ru")) {
                    result.notImplemented()
                } else {
                    if (selectLanguage(code)) {
                        updateChannels()
                        if (com.google.firebase.FirebaseApp.getApps(this).isNotEmpty()) {
                            CallNotifications.register(this)
                        }
                    }
                    result.success(null)
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "kitchentable/unread")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "groupReads" -> {
                        val reads = call.arguments as Map<*, *>
                        groupReadTimes = reads.entries.associate { (group, readAt) ->
                            group as String to (readAt as Number).toLong()
                        }
                        notifications.dismissBackgroundMessageAlerts(groupReadTimes,
                            prefs.getLong("lastSyncedMessageTime", -1L), membershipsConfirmed = true,
                            foreground = CallNotifications.visible)
                        result.success(null)
                    }
                    "load" -> {
                        updateBadge(prefs.getInt("count", 0))
                        result.success(prefs.getString("snapshot", null))
                    }
                    "save" -> {
                        val count = call.argument<Int>("count")!!
                        val previous = prefs.getInt("count", 0)
                        val syncedTime = call.argument<Number>("lastSyncedMessageTime")?.toLong() ?: -1L
                        prefs.edit().putString("snapshot", call.argument<String>("snapshot"))
                            .putLong("lastSyncedMessageTime", syncedTime)
                            .putInt("count", count).apply()
                        if (previous != count) updateBadge(count)
                        if (CallNotifications.visible) notifications.dismissBackgroundMessageAlerts(groupReadTimes, syncedTime)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray) {
        if (!exporter.permission(code, results)) super.onRequestPermissionsResult(code, permissions, results)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (!documentPicker.handle(requestCode, resultCode, data)) super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onDestroy() {
        exporter.cancel()
        documentPicker.cancel()
        if (!isChangingConfigurations) stopService(Intent(this, VoiceCallService::class.java))
        super.onDestroy()
    }

    override fun onStop() {
        incomingRing?.stop()
        incomingRing = null
        super.onStop()
    }

    override fun onPostResume() {
        super.onPostResume()
        if (Build.VERSION.SDK_INT >= 33 && !prefs.getBoolean("asked", false) &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            prefs.edit().putBoolean("asked", true).apply()
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQUEST_NOTIFICATIONS)
        }
        val enabled = notifications.areNotificationsEnabled()
        if (enabled && !prefs.getBoolean("wasEnabled", false)) updateBadge(prefs.getInt("count", 0))
        prefs.edit().putBoolean("wasEnabled", enabled).apply()
    }

    private fun updateBadge(count: Int) {
        if (count == 0) {
            notifications.cancel(NOTIFICATION_ID)
            return
        }
        if (!notifications.areNotificationsEnabled()) return
        val openApp = Intent(this, MainActivity::class.java).apply {
            action = Intent.ACTION_MAIN
            addCategory(Intent.CATEGORY_LAUNCHER)
            flags = Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
        }
        val intent = PendingIntent.getActivity(this, 0, openApp,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val item = NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_message_notification)
            .setContentTitle("KitchenTable")
            .setContentText(this@MainActivity.localized("Непрочитанных сообщений: $count", "Unread messages: $count"))
            .setContentIntent(intent)
            .setOnlyAlertOnce(true)
            .setNumber(count)
            .setCategory(NotificationCompat.CATEGORY_MESSAGE)
            .build()
        notifications.notify(NOTIFICATION_ID, item)
    }

    companion object {
        private const val CHANNEL = "direct_messages"
        private const val NOTIFICATION_ID = 1
        private const val REQUEST_NOTIFICATIONS = 1001
    }
}
