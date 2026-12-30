package com.example.kitchentable

import android.app.Activity
import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.Typeface
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.Gravity
import android.widget.Button
import android.widget.LinearLayout
import android.widget.TextView

/** Lock-screen surface contains only the current call; conversations require unlock. */
class IncomingCallActivity : Activity() {
    private val handler = Handler(Looper.getMainLooper())
    private var registered = false
    private val closed = object : BroadcastReceiver() {
        override fun onReceive(context: Context, event: Intent) {
            if (event.getStringExtra("id") == intent.getStringExtra("ktCallId")) finish()
        }
    }

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        if (!CallNotifications.authorized(this, intent)) {
            Log.d("KitchenTableCalls", "Ignored expired incoming-screen intent")
            finish(); return
        }
        Log.d("KitchenTableCalls", "Incoming-call screen opened")
        setShowWhenLocked(true)
        setTurnScreenOn(true)
        val fontDir = "flutter_assets/assets/fonts"
        val regular = Typeface.createFromAsset(assets, "$fontDir/zx_spectrum-7.ttf")
        val bold = Typeface.createFromAsset(assets, "$fontDir/zx_spectrum-7_bold.ttf")
        val layout = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            setPadding(32, 32, 32, 32)
        }
        layout.addView(TextView(this).apply {
            text = CallNotifications.title(this@IncomingCallActivity)
            typeface = bold
            textSize = 24f
            gravity = Gravity.CENTER
        })
        layout.addView(TextView(this).apply {
            text = CallNotifications.callerName(this@IncomingCallActivity)
            typeface = regular
            textSize = 20f
            gravity = Gravity.CENTER
        })
        layout.addView(Button(this).apply {
            typeface = regular
            text = this@IncomingCallActivity.localized("Принять", "Answer")
            setOnClickListener { accept() }
        })
        layout.addView(Button(this).apply {
            typeface = regular
            text = this@IncomingCallActivity.localized("Отклонить", "Decline")
            setOnClickListener {
                sendBroadcast(Intent(this@IncomingCallActivity, CallActionReceiver::class.java).putExtras(intent))
            }
        })
        setContentView(layout)
        if (Build.VERSION.SDK_INT >= 33) registerReceiver(closed, IntentFilter(CallNotifications.CLOSED), RECEIVER_NOT_EXPORTED)
        else registerReceiver(closed, IntentFilter(CallNotifications.CLOSED))
        registered = true
        handler.postDelayed({
            CallNotifications.dismiss(this, intent.getStringExtra("ktCallId"))
            finish()
        }, (CallNotifications.expiry(this) - System.currentTimeMillis()).coerceAtLeast(1))
        if (intent.getBooleanExtra("ktAnswer", false)) accept()
    }

    private fun accept() {
        if (!CallNotifications.authorized(this, intent)) { finish(); return }
        val keyguard = getSystemService(KeyguardManager::class.java)
        if (keyguard.isKeyguardLocked) {
            keyguard.requestDismissKeyguard(this, object : KeyguardManager.KeyguardDismissCallback() {
                override fun onDismissSucceeded() { launchCall() }
            })
        } else launchCall()
    }

    private fun launchCall() {
        if (!CallNotifications.authorized(this, intent)) { finish(); return }
        startActivity(Intent(this, MainActivity::class.java).apply {
            action = Intent.ACTION_MAIN
            addCategory(Intent.CATEGORY_LAUNCHER)
            flags = Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtras(this@IncomingCallActivity.intent)
            putExtra("ktAnswer", true)
        })
        finish()
    }

    override fun onDestroy() {
        handler.removeCallbacksAndMessages(null)
        if (registered) unregisterReceiver(closed)
        super.onDestroy()
    }
}
