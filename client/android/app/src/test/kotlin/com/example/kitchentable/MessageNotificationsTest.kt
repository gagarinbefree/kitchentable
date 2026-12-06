package com.example.kitchentable

import android.app.Notification
import android.app.NotificationManager
import android.service.notification.StatusBarNotification
import org.junit.Test
import org.mockito.Mockito.*

class MessageNotificationsTest {
    private fun notification(tag: String?, id: Int, eventTime: Long = 0): StatusBarNotification {
        val entry = mock(StatusBarNotification::class.java)
        `when`(entry.tag).thenReturn(tag)
        `when`(entry.id).thenReturn(id)
        val item = mock(Notification::class.java)
        item.`when` = eventTime
        `when`(entry.notification).thenReturn(item)
        return entry
    }

    @Test
    fun directPushHandsOffOnlyAfterInboxSyncCoversItsMessage() {
        val manager = mock(NotificationManager::class.java)
        val entries = arrayOf(notification("direct_message", 9, 100))
        `when`(manager.activeNotifications).thenReturn(entries)
        manager.dismissBackgroundMessageAlerts(syncedDirectTime = 99)
        manager.dismissBackgroundMessageAlerts(syncedDirectTime = 100, foreground = false)
        verify(manager, never()).cancel("direct_message", 9)
        manager.dismissBackgroundMessageAlerts(syncedDirectTime = 100)
        verify(manager).cancel("direct_message", 9)
    }

    @Test
    fun confirmedGroupReadsClearOnlyReadAndRemovedGroups() {
        val manager = mock(NotificationManager::class.java)
        val entries = arrayOf(
            notification("group_message:read", 3, 100),
            notification("group_message:newer", 4, 101),
            notification("group_message:neverRead", 5, 100),
            notification("group_message:removed", 6, 100),
            notification("text_messages", 7)
        )
        `when`(manager.activeNotifications).thenReturn(entries)
        manager.dismissBackgroundMessageAlerts(
            mapOf("read" to 100L, "newer" to 100L, "neverRead" to -1L),
            membershipsConfirmed = true, foreground = false
        )
        verify(manager).activeNotifications
        verify(manager).cancel("group_message:read", 3)
        verify(manager).cancel("group_message:removed", 6)
        verifyNoMoreInteractions(manager)
    }

    @Test
    fun openingInboxDismissesSystemTextAlertAndKeepsUnreadSummaryAndCall() {
        val manager = mock(NotificationManager::class.java)
        val entries = arrayOf(
            notification("text_messages", 37), notification(null, 1), notification(null, 2)
        )
        `when`(manager.activeNotifications).thenReturn(entries)
        manager.dismissBackgroundMessageAlerts()
        verify(manager).activeNotifications
        verify(manager).cancel("text_messages", 37)
        verifyNoMoreInteractions(manager)
    }
}
