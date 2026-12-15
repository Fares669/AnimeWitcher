package com.animewitcher.app

import android.content.Context
import android.content.pm.PackageManager
import android.hardware.SensorManager
import android.provider.Settings
import android.view.OrientationEventListener
import io.flutter.plugin.common.EventChannel

/** Physical handset orientation, independent of the player's screen lock. */
internal class EpisodeOrientationStream(private val context: Context) : EventChannel.StreamHandler {
    private var listener: OrientationEventListener? = null

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
        stop()
        if (context.resources.configuration.smallestScreenWidthDp >= 600 ||
            context.packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
        ) return

        val sensor = object : OrientationEventListener(context, SensorManager.SENSOR_DELAY_UI) {
            private var last: Boolean? = null

            override fun onOrientationChanged(orientation: Int) {
                if (listener !== this) return
                val landscape = landscapeAt(orientation) ?: return
                if (last == landscape) return
                last = landscape
                // Check the system toggle on transitions, not every sample.
                // Both directions now rotate fullscreen. With rotation locked,
                // neither may override an explicit tap on the rotate button.
                if (!automaticRotationEnabled()) return
                events.success(landscape)
            }
        }
        if (sensor.canDetectOrientation()) {
            listener = sensor
            sensor.enable()
        }
    }

    private fun automaticRotationEnabled(): Boolean = try {
        Settings.System.getInt(
            context.contentResolver,
            Settings.System.ACCELEROMETER_ROTATION,
            0,
        ) != 0
    } catch (_: SecurityException) {
        false
    }

    override fun onCancel(arguments: Any?) = stop()

    fun stop() {
        listener?.disable()
        listener = null
    }

    companion object {
        // Ignore flat/unknown readings and keep a dead zone at the diagonals.
        internal fun landscapeAt(degrees: Int): Boolean? = when (degrees) {
            in 60..120, in 240..300 -> true
            in 0..30, in 150..210, in 330..359 -> false
            else -> null
        }
    }
}
