package id.cndr.pilem

import android.provider.Settings
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        private const val BRIGHTNESS_CHANNEL = "pilem/brightness"
    }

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
    }
}
