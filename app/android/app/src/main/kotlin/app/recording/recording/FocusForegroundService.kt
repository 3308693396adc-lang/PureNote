package app.recording.recording

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper

/** Native chronometer survives Flutter Activity removal. The vault remains the
 * authority; this private mirror contains only timing data, never note content. */
class FocusForegroundService : Service() {
    private val handler = Handler(Looper.getMainLooper())
    private val checkTarget = object : Runnable {
        override fun run() {
            val state = getSharedPreferences(PREFS, MODE_PRIVATE)
            val target = state.getLong("targetMs", 0)
            val elapsed = state.getLong("elapsedMs", 0) +
                (System.currentTimeMillis() - state.getLong("startedAt", System.currentTimeMillis())).coerceAtLeast(0)
            if (target > 0 && elapsed >= target) {
                // The Dart controller commits the capped session on next wake
                // or launch. Do not write the SAF vault from two owners.
                state.edit().putBoolean("running", false).apply()
                val manager = getSystemService(NotificationManager::class.java)
                runCatching { stopForeground(STOP_FOREGROUND_REMOVE) }
                runCatching { manager?.notify(ID, notification(completed = true)) }
                stopSelf()
            } else {
                handler.postDelayed(this, 1000)
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val state = getSharedPreferences(PREFS, MODE_PRIVATE)
        val running = state.getBoolean("running", false)
        // Always satisfy Android's startForegroundService() contract before calling
        // stopSelf(), otherwise Android 8-15 throws ForegroundServiceDidNotStartInTimeException.
        val promoted = try {
            val notification = notification()
            if (Build.VERSION.SDK_INT >= 34) {
                startForeground(ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
            } else {
                startForeground(ID, notification)
            }
            true
        } catch (error: Exception) {
            android.util.Log.w("PureNoteFocus", "startForeground rejected: ${error.javaClass.simpleName}")
            false
        }
        if (!running || !promoted) {
            runCatching { stopForeground(STOP_FOREGROUND_REMOVE) }
            stopSelf()
            return START_NOT_STICKY
        }
        handler.removeCallbacks(checkTarget)
        checkTarget.run()
        // Use START_NOT_STICKY so Android 14/15 does not restart this service in the
        // background and crash with ForegroundServiceStartNotAllowedException.
        return START_NOT_STICKY
    }

    private fun notification(completed: Boolean = false): Notification {
        val manager = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannel(NotificationChannel(CHANNEL, "专注计时", NotificationManager.IMPORTANCE_LOW))
        }
        val state = getSharedPreferences(PREFS, MODE_PRIVATE)
        val target = state.getLong("targetMs", 0)
        val anchor = state.getLong("startedAt", System.currentTimeMillis()) - state.getLong("elapsedMs", 0)
        val launch = PendingIntent.getActivity(this, ID, Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, CHANNEL)
            else @Suppress("DEPRECATION") Notification.Builder(this)
        return builder.setSmallIcon(R.drawable.ic_work_notification)
            .setContentTitle(if (completed) "专注已完成" else "专注中")
            .setContentText(if (completed) "已达到设定时长，点击返回查看" else if (target > 0) "剩余时间 · 点击返回" else "已专注 · 点击返回")
            .setWhen(if (target > 0) anchor + target else anchor)
            .setUsesChronometer(!completed)
            .setChronometerCountDown(target > 0)
            .setShowWhen(!completed)
            .setOngoing(!completed)
            .setAutoCancel(completed)
            .setOnlyAlertOnce(true)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setContentIntent(launch)
            .apply { if (Build.VERSION.SDK_INT >= 31) setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE) }
            .build()
    }

    override fun onDestroy() {
        handler.removeCallbacksAndMessages(null)
        super.onDestroy()
    }

    companion object {
        private const val PREFS = "recording.focus.notification"
        private const val CHANNEL = "recording.focus"
        private const val ID = 1602

        fun sync(context: Context, data: Map<*, *>) {
            val running = data["status"] == "running"
            val state = context.getSharedPreferences(PREFS, MODE_PRIVATE)
            // Commit before starting: a sticky restart must see durable anchors.
            state.edit().putBoolean("running", running)
                .putLong("startedAt", (data["startedAt"] as? Number)?.toLong() ?: 0)
                .putLong("elapsedMs", (data["elapsedMs"] as? Number)?.toLong() ?: 0)
                .putLong("targetMs", (data["targetMs"] as? Number)?.toLong() ?: 0).commit()
            val intent = Intent(context, FocusForegroundService::class.java)
            if (running) {
                try {
                    if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(intent)
                    else context.startService(intent)
                } catch (error: Exception) {
                    // Android 12+ throws ForegroundServiceStartNotAllowedException if invoked
                    // while transitioning to background; fall back cleanly without crashing.
                    android.util.Log.w("PureNoteFocus", "Unable to start focus service: ${error.javaClass.simpleName}")
                }
            } else {
                runCatching { context.stopService(intent) }
                runCatching { context.getSystemService(NotificationManager::class.java)?.cancel(ID) }
            }
        }
    }
}
