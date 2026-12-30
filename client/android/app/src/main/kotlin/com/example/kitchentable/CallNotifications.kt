package com.example.kitchentable

import android.app.Notification
import android.app.ActivityOptions
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.core.app.NotificationCompat
import androidx.core.app.Person
import com.google.firebase.auth.FirebaseAuth
import com.google.firebase.firestore.FieldValue
import com.google.firebase.firestore.FirebaseFirestore
import com.google.firebase.messaging.FirebaseMessaging
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage
import org.json.JSONArray
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.atomic.AtomicBoolean

object CallNotifications {
    const val CHANNEL = "incoming_calls"
    const val CLOSED = "com.example.kitchentable.CALL_CLOSED"
    private const val ID = 42
    @Volatile var visible = false
    private fun prefs(context: Context) = context.getSharedPreferences("incoming_calls", Context.MODE_PRIVATE)
    private fun manager(context: Context) = context.getSystemService(NotificationManager::class.java)
    private val callId = Regex("^[0-9a-f-]{36}$")

    fun register(context: Context, done: (Boolean) -> Unit = {}) {
        FirebaseMessaging.getInstance().token.addOnCompleteListener {
            if (it.isSuccessful) saveToken(context, it.result, done) else done(false)
        }
    }

    fun saveToken(context: Context, token: String, done: (Boolean) -> Unit = {}) {
        val uid = FirebaseAuth.getInstance().currentUser?.uid
        if (uid == null || !uid.matches(Regex("^[0-9]+$"))) { done(false); return }
        val user = FirebaseAuth.getInstance().currentUser ?: return done(false)
        user.getIdToken(false).addOnCompleteListener { result ->
            val device = if (result.isSuccessful) result.result.claims["device"] as? String else null
            if (device == null || !device.matches(Regex("[a-f0-9]{64}"))) {
                done(false)
            } else {
                FirebaseFirestore.getInstance().document("subscribers/$uid/push/android_$device")
                    .set(mapOf("token" to token, "language" to context.appLanguage(), "updatedAt" to FieldValue.serverTimestamp()))
                    .addOnCompleteListener { done(it.isSuccessful) }
            }
        }
    }

    private fun ended(context: Context): List<String> {
        return try {
            val values = JSONArray(prefs(context).getString("ended", "[]"))
            (0 until values.length()).map { values.getString(it) }
        } catch (_: Exception) { emptyList() }
    }

    fun end(context: Context, id: String) {
        val values = (ended(context).filter { it != id } + id).takeLast(64)
        prefs(context).edit().putString("ended", JSONArray(values).toString()).apply()
        dismiss(context, id)
        if (prefs(context).getString("pendingId", null) == id) {
            prefs(context).edit().remove("pendingId").remove("pendingAnswer").apply()
        }
    }

    fun dismiss(context: Context, id: String? = null) {
        val state = prefs(context)
        if (id == null || state.getString("id", null) == id) {
            val closing = state.getString("id", null)
            manager(context).cancel(ID)
            if (closing != null) context.sendBroadcast(Intent(CLOSED).setPackage(context.packageName).putExtra("id", closing))
            state.edit().remove("id").remove("nonce").remove("expiresAt").apply()
        }
    }

    fun show(context: Context, data: Map<String, String>) {
        val id = data["id"] ?: return
        if (!callId.matches(id)) return
        val user = FirebaseAuth.getInstance().currentUser ?: return
        if (data["callee"] != user.uid) return
        if (data["type"] == "call_ended") { end(context, id); return }
        if (data["type"] != "incoming_call" || visible || ended(context).contains(id)) return
        val expiry = data["expiresAt"]?.toLongOrNull() ?: return
        val remaining = expiry - System.currentTimeMillis()
        if (remaining <= 0 || remaining > 60000) return
        val caller = data["caller"]?.toLongOrNull()?.takeIf { it > 0 } ?: return
        val state = prefs(context)
        if (state.getString("id", null) == id) return
        val notifications = manager(context)
        if (!notifications.areNotificationsEnabled()) return
        val nonce = UUID.randomUUID().toString()
        val voice = data["voice"] == "true"
        state.edit().putString("id", id).putString("nonce", nonce).putString("caller", caller.toString())
            .putBoolean("groupVideo", data["groupVideo"] == "true")
            .putLong("expiresAt", expiry).putBoolean("voice", voice).apply()
        val sound = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
        val channel = NotificationChannel(CHANNEL, context.localized("Входящие звонки", "Incoming calls"), NotificationManager.IMPORTANCE_HIGH).apply {
            setSound(sound, AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE).build())
            enableVibration(true)
            lockscreenVisibility = Notification.VISIBILITY_PUBLIC
        }
        notifications.createNotificationChannel(channel)
        fun activity(answer: Boolean, request: Int): PendingIntent {
            val intent = Intent(context, IncomingCallActivity::class.java).apply {
                action = Intent.ACTION_MAIN
                addCategory(Intent.CATEGORY_LAUNCHER)
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
                putExtra("ktCallId", id); putExtra("ktCallNonce", nonce); putExtra("ktAnswer", answer)
            }
            // This immutable, nonce-protected intent may open only the incoming-call screen.
            val options = if (Build.VERSION.SDK_INT >= 35) ActivityOptions.makeBasic().apply {
                setPendingIntentCreatorBackgroundActivityStartMode(ActivityOptions.MODE_BACKGROUND_ACTIVITY_START_ALLOWED)
            }.toBundle() else null
            return PendingIntent.getActivity(context, request, intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE, options)
        }
        val reject = Intent(context, CallActionReceiver::class.java).apply {
            putExtra("ktCallId", id); putExtra("ktCallNonce", nonce)
        }
        val decline = PendingIntent.getBroadcast(context, id.hashCode(), reject,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val open = activity(false, id.hashCode())
        val accept = activity(true, id.hashCode() + 1)
        val name = if (data["groupVideo"] == "true") context.localized("Группа · ${callerName(context)}", "Group · ${callerName(context)}") else callerName(context)
        val person = Person.Builder().setName(name).setImportant(true).build()
        val notification = NotificationCompat.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.ic_message_notification)
            .setContentTitle(title(context))
            .setContentText(name)
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setOngoing(true).setAutoCancel(false).setOnlyAlertOnce(true)
            .setTimeoutAfter(remaining)
            .setContentIntent(open).setFullScreenIntent(open, true)
            .setStyle(NotificationCompat.CallStyle.forIncomingCall(person, decline, accept).setIsVideo(!voice))
            .build()
        notification.flags = notification.flags or Notification.FLAG_INSISTENT
        notifications.notify(ID, notification)
    }

    fun title(context: Context): String = when {
        prefs(context).getBoolean("groupVideo", false) -> context.localized("Входящий групповой видеозвонок", "Incoming group video call")
        prefs(context).getBoolean("voice", false) -> context.localized("Входящий голосовой звонок", "Incoming voice call")
        else -> context.localized("Входящий видеозвонок", "Incoming video call")
    }

    fun callerName(context: Context): String {
        val caller = prefs(context).getString("caller", "") ?: ""
        val names = context.getSharedPreferences("local_profile_names", Context.MODE_PRIVATE)
        val local = names.getString(caller, null)
        if (caller != "100001" && !local.isNullOrBlank()) return local
        val shared = runCatching {
            org.json.JSONObject(names.getString("contactNames", "{}") ?: "{}").optString(caller)
        }.getOrNull()
        if (!shared.isNullOrBlank()) return shared
        if (caller == "100001") return "Юра Админ"
        return names.getString("qrName.$caller", null)?.takeIf { it.isNotBlank() } ?: context.localized("Абонент $caller", "Contact $caller")
    }
    fun expiry(context: Context): Long = prefs(context).getLong("expiresAt", 0)

    fun authorized(context: Context, intent: Intent): Boolean {
        val state = prefs(context)
        val id = intent.getStringExtra("ktCallId") ?: return false
        val nonce = intent.getStringExtra("ktCallNonce") ?: return false
        return callId.matches(id) && state.getString("id", null) == id
            && state.getLong("expiresAt", 0) > System.currentTimeMillis()
            && MessageDigest.isEqual(nonce.toByteArray(), (state.getString("nonce", null) ?: "").toByteArray())
    }

    fun capture(context: Context, intent: Intent): Boolean {
        if (!authorized(context, intent)) return false
        prefs(context).edit()
            .putString("pendingId", intent.getStringExtra("ktCallId"))
            .putBoolean("pendingAnswer", intent.getBooleanExtra("ktAnswer", false))
            .putLong("pendingExpiresAt", prefs(context).getLong("expiresAt", 0)).apply()
        return true
    }

    fun takeAction(context: Context): Map<String, Any>? {
        val state = prefs(context)
        val id = state.getString("pendingId", null) ?: return null
        val answer = state.getBoolean("pendingAnswer", false)
        val expiry = state.getLong("pendingExpiresAt", 0)
        state.edit().remove("pendingId").remove("pendingAnswer").remove("pendingExpiresAt").apply()
        return if (expiry > System.currentTimeMillis()) mapOf("id" to id, "answer" to answer) else null
    }
}

class CallMessagingService : FirebaseMessagingService() {
    override fun onNewToken(token: String) { CallNotifications.saveToken(this, token) }
    override fun onMessageReceived(message: RemoteMessage) { CallNotifications.show(this, message.data) }
}

class CallActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (!CallNotifications.authorized(context, intent)) return
        val id = intent.getStringExtra("ktCallId") ?: return
        val uid = FirebaseAuth.getInstance().currentUser?.uid ?: return
        CallNotifications.end(context, id)
        val pending = goAsync()
        val finished = AtomicBoolean(false)
        fun finish() { if (finished.compareAndSet(false, true)) pending.finish() }
        Handler(Looper.getMainLooper()).postDelayed({ finish() }, 8000)
        val db = FirebaseFirestore.getInstance()
        val call = db.document("calls/$id")
        val slot = db.document("callSlots/$uid")
        db.runTransaction { transaction ->
            val current = transaction.get(call)
            val ownSlot = transaction.get(slot)
            if (current.getLong("callee")?.toString() == uid && current.getString("state") == "ringing") {
                transaction.update(call, mapOf("state" to "ended", "endedAt" to FieldValue.serverTimestamp(), "declined" to true))
                if (ownSlot.getString("id") == id) transaction.delete(slot)
            }
        }.addOnCompleteListener { finish() }
    }
}
