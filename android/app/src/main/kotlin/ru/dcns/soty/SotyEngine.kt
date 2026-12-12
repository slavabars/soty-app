package ru.dcns.soty

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.GeneratedPluginRegistrant

/**
 * The one Flutter engine of the process.
 *
 * It can be created by [MainActivity] (normal launch) or by
 * [SotyBackgroundService] (boot, sticky restart, background delivery) with no
 * Activity at all. The Dart side always starts the same entrypoint: it boots
 * the delivery stack first and calls `runApp` only after `MainActivity`
 * reports that a view is attached, because widgets cannot run headless.
 *
 * Only channels that must work without an Activity are registered here.
 * Activity-bound channels (system settings, backup picker, update installer,
 * share sheet, URL opener) stay in [MainActivity.configureFlutterEngine].
 */
object SotyEngine {
    private const val UI_CHANNEL = "ru.dcns.soty/ui"

    @Volatile
    private var uiAttached = false

    private var engine: FlutterEngine? = null
    private var uiChannel: MethodChannel? = null

    /**
     * Returns the shared engine, creating and starting it on first use.
     *
     * Plugins are registered before the Dart entrypoint so `main()` can open
     * the database, read the keystore and create the notification channel.
     */
    @Synchronized
    fun ensureStarted(context: Context): FlutterEngine {
        val existing = engine
        if (existing != null) return existing
        val appContext = context.applicationContext
        val created = FlutterEngine(appContext)
        GeneratedPluginRegistrant.registerWith(created)
        val messenger = created.dartExecutor.binaryMessenger
        registerUiChannel(messenger)
        SecureIdentityChannel(appContext).register(messenger)
        registerBackgroundServiceChannel(appContext, messenger)
        registerMeshPermissionsChannel(appContext, messenger)
        engine = created
        created.dartExecutor.executeDartEntrypoint(
            DartExecutor.DartEntrypoint.createDefault(),
        )
        return created
    }

    /** Called by [MainActivity] once its Flutter view is attached. */
    fun notifyUiAttached() {
        uiAttached = true
        uiChannel?.invokeMethod("uiAttached", null)
    }

    private fun registerUiChannel(messenger: BinaryMessenger) {
        uiChannel = MethodChannel(messenger, UI_CHANNEL).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    // The push can arrive before Dart registered its handler;
                    // the probe makes the answer authoritative either way.
                    "attached" -> result.success(uiAttached)
                    else -> result.notImplemented()
                }
            }
        }
    }

    private fun registerBackgroundServiceChannel(
        context: Context,
        messenger: BinaryMessenger,
    ) {
        MethodChannel(messenger, "ru.dcns.soty/background_service")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> try {
                        SotyBackgroundService.start(context)
                        result.success(null)
                    } catch (error: Exception) {
                        result.error("unavailable", error.message, null)
                    }
                    "stop" -> {
                        SotyBackgroundService.stop(context)
                        result.success(null)
                    }
                    "isIgnoringBatteryOptimizations" ->
                        result.success(isIgnoringBatteryOptimizations(context))
                    "requestIgnoreBatteryOptimizations" -> {
                        requestIgnoreBatteryOptimizations(context)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    /**
     * Headless fallback for the mesh permission channel: a status query needs
     * no Activity, and a request cannot prompt without one. [MainActivity]
     * re-registers this channel with a prompting handler when a view attaches.
     */
    private fun registerMeshPermissionsChannel(
        context: Context,
        messenger: BinaryMessenger,
    ) {
        MethodChannel(messenger, "ru.dcns.soty/mesh_permissions")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "status", "request" -> result.success(meshStatus(context))
                    else -> result.notImplemented()
                }
            }
    }

    /** Granted and denied runtime permissions, so Dart can tell "denied" from
     * "not applicable on this Android version". */
    fun meshStatus(context: Context): Map<String, Any> {
        val required = meshPermissions()
        val granted = mutableListOf<String>()
        val denied = mutableListOf<String>()
        for (permission in required) {
            val state = ContextCompat.checkSelfPermission(context, permission)
            if (state == PackageManager.PERMISSION_GRANTED) {
                granted.add(permission)
            } else {
                denied.add(permission)
            }
        }
        return mapOf(
            "sdk" to Build.VERSION.SDK_INT,
            "required" to required,
            "granted" to granted,
            "denied" to denied,
        )
    }

    /** Only the permissions that are runtime permissions on this release.
     * BLE came in at API 31, NEARBY_WIFI_DEVICES at API 33; below API 31 the
     * legacy Bluetooth permissions are install-time grants but scanning still
     * needs a runtime location grant, so that is the one to ask for there. */
    fun meshPermissions(): List<String> {
        val permissions = mutableListOf<String>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            permissions.add(Manifest.permission.BLUETOOTH_SCAN)
            permissions.add(Manifest.permission.BLUETOOTH_CONNECT)
            permissions.add(Manifest.permission.BLUETOOTH_ADVERTISE)
        } else {
            permissions.add(Manifest.permission.ACCESS_FINE_LOCATION)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            permissions.add(Manifest.permission.NEARBY_WIFI_DEVICES)
        }
        return permissions
    }

    private fun isIgnoringBatteryOptimizations(context: Context): Boolean {
        val power = context.getSystemService(PowerManager::class.java)
        return power.isIgnoringBatteryOptimizations(context.packageName)
    }

    private fun requestIgnoreBatteryOptimizations(context: Context) {
        val intent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS)
            .setData(Uri.parse("package:${context.packageName}"))
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        try {
            context.startActivity(intent)
        } catch (error: Exception) {
            // Play-restricted on some builds; the Settings row falls back to a
            // manual "No restrictions" how-to in the README.
        }
    }
}
