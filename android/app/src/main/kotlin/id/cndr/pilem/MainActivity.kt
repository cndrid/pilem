package id.cndr.pilem

import android.app.PictureInPictureParams
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Build
import android.provider.Settings
import android.util.Rational
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        private const val BRIGHTNESS_CHANNEL = "pilem/brightness"
        private const val PIP_CHANNEL = "pilem/pip"
    }

    // --- Picture-in-Picture ---
    // Dart memberi tahu lewat channel "pilem/pip" apakah video sedang
    // diputar (auto-PiP saat pengguna meninggalkan aplikasi) beserta
    // rasio aspek video; native yang masuk mode PiP dan mengabari Dart
    // lewat onPipModeChanged supaya kontrol disembunyikan.
    private var pipChannel: MethodChannel? = null
    private var autoPipEnabled = false
    private var pipAspectWidth = 16
    private var pipAspectHeight = 9

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            BRIGHTNESS_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getBrightness" -> {
                    val current = window.attributes.screenBrightness
                    if (current >= 0f) {
                        result.success(current.toDouble())
                    } else {
                        val value = try {
                            val system = Settings.System.getInt(
                                contentResolver,
                                Settings.System.SCREEN_BRIGHTNESS,
                                128,
                            )
                            (system / 255.0).coerceIn(0.05, 1.0)
                        } catch (_: Exception) {
                            0.5
                        }
                        result.success(value)
                    }
                }

                "setBrightness" -> {
                    val level = (call.arguments as? Number)?.toFloat()
                    if (level == null) {
                        result.error("INVALID_ARGS", "Expected numeric brightness level", null)
                        return@setMethodCallHandler
                    }
                    val clamped = level.coerceIn(0.01f, 1.0f)
                    val lp = window.attributes
                    lp.screenBrightness = clamped
                    window.attributes = lp
                    result.success(null)
                }

                "resetBrightness" -> {
                    val lp = window.attributes
                    lp.screenBrightness = WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
                    window.attributes = lp
                    result.success(null)
                }

                else -> result.notImplemented()
            }
        }

        pipChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            PIP_CHANNEL,
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "enterPip" -> {
                        updatePipAspect(call.arguments)
                        result.success(enterPip())
                    }

                    "setAutoPip" -> {
                        val args = call.arguments as? Map<*, *>
                        autoPipEnabled = args?.get("enabled") == true
                        updatePipAspect(call.arguments)
                        applyPipParams()
                        result.success(null)
                    }

                    "isPipSupported" -> result.success(isPipSupported())

                    else -> result.notImplemented()
                }
            }
        }
    }

    private fun updatePipAspect(arguments: Any?) {
        val args = arguments as? Map<*, *> ?: return
        val width = (args["width"] as? Number)?.toInt()
        val height = (args["height"] as? Number)?.toInt()
        if (width != null && height != null && width > 0 && height > 0) {
            pipAspectWidth = width
            pipAspectHeight = height
        }
    }

    private fun isPipSupported(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)

    private fun buildPipParams(): PictureInPictureParams {
        // Android menolak rasio aspek di luar 0,41841..2,39.
        val ratio = (pipAspectWidth.toDouble() / pipAspectHeight.toDouble())
            .coerceIn(0.41841, 2.39)
        val rational = Rational((ratio * 1000).toInt().coerceAtLeast(1), 1000)
        val builder = PictureInPictureParams.Builder()
            .setAspectRatio(rational)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            // Android 12+: sistem yang mengecilkan ke PiP saat pengguna
            // geser/tekan Home selama auto-PiP aktif (video diputar).
            builder.setAutoEnterEnabled(autoPipEnabled)
            builder.setSeamlessResizeEnabled(true)
        }
        return builder.build()
    }

    private fun applyPipParams() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        try {
            setPictureInPictureParams(buildPipParams())
        } catch (_: Exception) {
            // Perangkat tanpa PiP: abaikan, pemutaran fullscreen tetap jalan.
        }
    }

    private fun enterPip(): Boolean {
        if (!isPipSupported() || isFinishing || isDestroyed) return false
        if (isInPictureInPictureMode) return true
        return try {
            enterPictureInPictureMode(buildPipParams())
        } catch (_: Exception) {
            false
        }
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        // Android 8-11 belum punya setAutoEnterEnabled: masuk PiP manual
        // saat pengguna meninggalkan aplikasi dan video sedang diputar.
        // Android 12+ ditangani sistem lewat setAutoEnterEnabled di atas,
        // jadi jangan dobel di sini.
        if (autoPipEnabled && Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
            enterPip()
        }
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: Configuration,
    ) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        pipChannel?.invokeMethod("onPipModeChanged", isInPictureInPictureMode)
    }
}
