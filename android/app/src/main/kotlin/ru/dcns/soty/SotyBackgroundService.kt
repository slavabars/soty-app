// A foreground service that keeps the Soty process cached-alive and free of
// Doze freezes so the mesh radios and the relay connections keep working while
// the app is not on screen. START_STICKY lets the system restart it after a
// kill. The persistent notification is the user-visible, user-stoppable part
// (Android requires a foreground service to announce itself in the tray).
package ru.dcns.soty

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat

class SotyBackgroundService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        createChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // START_NOT_STICKY when even the fallback type was refused: a sticky
        // restart would only loop through the same refusal.
        if (!startAsForeground()) return START_NOT_STICKY
        // Promote first, then bring up the shared engine. A boot- or
        // kill-restarted service has no Activity, so this is the only place
        // the Dart delivery stack can start.
        try {
            SotyEngine.ensureStarted(this)
        } catch (error: Exception) {
            Log.e(TAG, "could not start the delivery engine", error)
            stopSelf(startId)
            return START_NOT_STICKY
        }
        return START_STICKY
    }

    /**
     * Promotes the service, choosing a type the process is actually allowed to
     * claim. Returns false only when no type could be started at all.
     */
    private fun startAsForeground(): Boolean {
        val notification = buildNotification()
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            startForeground(notifId, notification)
            return true
        }
        val preferred = preferredForegroundType()
        if (tryStartForeground(notification, preferred)) return true
        // The preferred type was refused (the permission was revoked between
        // the check and the call). remoteMessaging has no runtime permission
        // and no time cap, so it keeps message delivery alive; dataSync needs
        // nothing either and is the last resort.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE &&
            preferred != ServiceInfo.FOREGROUND_SERVICE_TYPE_REMOTE_MESSAGING &&
            tryStartForeground(
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_REMOTE_MESSAGING,
            )
        ) {
            return true
        }
        if (preferred != ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC &&
            tryStartForeground(
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
            )
        ) {
            return true
        }
        return false
    }

    private fun tryStartForeground(notification: Notification, type: Int): Boolean =
        try {
            startForeground(notifId, notification, type)
            true
        } catch (_: SecurityException) {
            false
        } catch (_: IllegalArgumentException) {
            false
        }

    /**
     * Android 14+ enforces the connected-device permission per foreground
     * service type: promoting with [ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE]
     * while the user has denied nearby devices throws [SecurityException] and
     * takes the whole process down. The mesh is the always-on part and that
     * type has no time cap, so it stays the preferred one; without a
     * permission, [ServiceInfo.FOREGROUND_SERVICE_TYPE_REMOTE_MESSAGING] keeps
     * message delivery alive with no runtime permission and no time cap, while
     * [ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC] would stop after six
     * hours on Android 15+.
     */
    private fun preferredForegroundType(): Int {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            return ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
        }
        if (canUseConnectedDevice()) {
            return ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
        }
        return ServiceInfo.FOREGROUND_SERVICE_TYPE_REMOTE_MESSAGING
    }

    /**
     * Whether at least one permission the platform accepts for the
     * connectedDevice type is granted. Only the permissions this app declares
     * are relevant; [Manifest.permission.NEARBY_WIFI_DEVICES] is not one of
     * them for foreground-service purposes.
     */
    private fun canUseConnectedDevice(): Boolean =
        connectedDevicePermissions.any {
            ContextCompat.checkSelfPermission(this, it) ==
                PackageManager.PERMISSION_GRANTED
        }

    // Android 15+ calls this when the dataSync part of the service outlives
    // its 6-hour budget. The mesh (connectedDevice) keeps running-owned; a
    // fresh sync starts the next time the app is foregrounded or (with a push
    // channel, see the README Play section) woken remotely.
    override fun onTimeout(startId: Int, fgsType: Int) {
        super.onTimeout(startId, fgsType)
        stopSelf(startId)
    }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(
            NotificationChannel(
                channelId,
                getString(R.string.soty_bg_channel),
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = getString(R.string.soty_bg_channel_desc)
            },
        )
    }

    private fun buildNotification(): Notification {
        val contentIntent = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        return NotificationCompat.Builder(this, channelId)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(getString(R.string.soty_bg_notification))
            .setContentIntent(contentIntent)
            .setOngoing(true)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .build()
    }

    companion object {
        private const val TAG = "SotyBackgroundService"
        private const val channelId = "soty_bg"
        private const val notifId = 0x2a17

        private val connectedDevicePermissions = arrayOf(
            Manifest.permission.BLUETOOTH_ADVERTISE,
            Manifest.permission.BLUETOOTH_CONNECT,
            Manifest.permission.BLUETOOTH_SCAN,
        )

        fun start(context: Context) {
            context.startForegroundService(
                Intent(context, SotyBackgroundService::class.java),
            )
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, SotyBackgroundService::class.java))
        }
    }
}
