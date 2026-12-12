package ru.dcns.soty

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * Restarts message delivery after a reboot or an app update.
 *
 * Soty has no push channel, so the foreground service and its Flutter engine
 * are the delivery path; without this receiver the phone would stay silent
 * until the user opened the app. `BOOT_COMPLETED` (not
 * `LOCKED_BOOT_COMPLETED`) is the right trigger: the identity seeds are
 * encrypted with an Android Keystore key that is only readable after the
 * user unlocks the device.
 */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            Intent.ACTION_BOOT_COMPLETED,
            Intent.ACTION_MY_PACKAGE_REPLACED,
            -> try {
                SotyBackgroundService.start(context)
            } catch (error: Exception) {
                // Android can refuse a background foreground-service start;
                // the next app launch starts it again.
            }
        }
    }
}
