package io.github.wkj2333666.android_ssh_codex

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

object ThreadNotifications {
    const val EXTRA_OPEN_THREAD_ID = "openThreadId"
    private const val CHANNEL_NAME = "android_ssh_codex/thread_notifications"
    private const val ALERT_CHANNEL_ID = "t3_thread_alerts"
    private const val NOTIFICATION_ID = 4200

    private var channel: MethodChannel? = null
    private var dartReady = false
    private var pendingOpenThreadId: String? = null

    fun install(context: Context, messenger: BinaryMessenger) {
        val app = context.applicationContext
        val notifications = MethodChannel(messenger, CHANNEL_NAME)
        synchronized(this) {
            channel = notifications
        }
        notifications.setMethodCallHandler { call, result ->
            val arguments = call.arguments as? Map<*, *>
            when (call.method) {
                "show" -> {
                    val threadId = arguments?.get("threadId") as? String
                    val title = arguments?.get("title") as? String
                    val body = arguments?.get("body") as? String
                    val category = arguments?.get("category") as? String
                    if (threadId.isNullOrBlank() || title.isNullOrBlank() || body.isNullOrBlank()) {
                        result.error("INVALID_ARGS", "Missing notification fields", null)
                        return@setMethodCallHandler
                    }

                    try {
                        val manager = app.getSystemService(NotificationManager::class.java)
                        val hasPermission = Build.VERSION.SDK_INT < 33 ||
                            app.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
                            PackageManager.PERMISSION_GRANTED
                        if (!hasPermission || !manager.areNotificationsEnabled()) {
                            result.success(false)
                            return@setMethodCallHandler
                        }

                        manager.createNotificationChannel(
                            NotificationChannel(
                                ALERT_CHANNEL_ID,
                                "Thread alerts",
                                NotificationManager.IMPORTANCE_HIGH,
                            ),
                        )
                        val openIntent = Intent(app, MainActivity::class.java)
                            .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                            .putExtra(EXTRA_OPEN_THREAD_ID, threadId)
                        val pendingIntent = PendingIntent.getActivity(
                            app,
                            threadId.hashCode(),
                            openIntent,
                            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                        )
                        val notification = Notification.Builder(app, ALERT_CHANNEL_ID)
                            .setSmallIcon(R.drawable.ic_connection)
                            .setContentTitle(title)
                            .setContentText(body)
                            .setStyle(Notification.BigTextStyle().bigText(body))
                            .setContentIntent(pendingIntent)
                            .setAutoCancel(true)
                            .setCategory(
                                if (category == "completed") Notification.CATEGORY_STATUS
                                else Notification.CATEGORY_MESSAGE,
                            )
                            .build()
                        manager.notify(threadId, NOTIFICATION_ID, notification)
                        result.success(true)
                    } catch (error: Exception) {
                        result.error("NOTIFICATION_FAILED", error.message, null)
                    }
                }
                "cancel" -> {
                    val threadId = arguments?.get("threadId") as? String
                    if (!threadId.isNullOrBlank()) {
                        app.getSystemService(NotificationManager::class.java).cancel(threadId, NOTIFICATION_ID)
                    }
                    result.success(null)
                }
                "consumePendingThread" -> {
                    val pending = synchronized(this) {
                        dartReady = true
                        val threadId = pendingOpenThreadId
                        pendingOpenThreadId = null
                        threadId
                    }
                    result.success(pending)
                }
                else -> result.notImplemented()
            }
        }
    }

    fun dispatchOpenThread(threadId: String?) {
        if (threadId.isNullOrBlank()) return
        val target = synchronized(this) {
            if (!dartReady || channel == null) {
                pendingOpenThreadId = threadId
                return
            }
            channel
        }
        Handler(Looper.getMainLooper()).post {
            target?.invokeMethod("openThread", mapOf("threadId" to threadId))
        }
    }
}
