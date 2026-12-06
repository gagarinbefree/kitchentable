package com.example.kitchentable

import android.app.NotificationManager

// A direct push hands off to the app's unread summary in the foreground.
// A group push stays visible until Firestore confirms the group read position.
internal fun NotificationManager.dismissBackgroundMessageAlerts(
    groupReads: Map<String, Long> = emptyMap(),
    syncedDirectTime: Long = -1L,
    membershipsConfirmed: Boolean = false,
    foreground: Boolean = true
) {
    for (entry in activeNotifications) {
        val tag = entry.tag ?: continue
        val dismiss = when {
            tag == "text_messages" -> foreground // Previous versions used one tag for all chats.
            tag == "direct_message" -> foreground && entry.notification.`when` <= syncedDirectTime
            tag.startsWith("group_message:") -> {
                val group = tag.removePrefix("group_message:")
                val readAt = groupReads[group]
                if (readAt == null) membershipsConfirmed else entry.notification.`when` <= readAt
            }
            else -> false
        }
        if (dismiss) cancel(tag, entry.id)
    }
}
