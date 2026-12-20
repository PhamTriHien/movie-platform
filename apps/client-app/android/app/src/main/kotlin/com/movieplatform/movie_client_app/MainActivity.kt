package com.movieplatform.movie_client_app

import android.app.PictureInPictureParams
import android.app.UiModeManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.os.Build
import android.util.Rational
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var deepLinkChannel: MethodChannel? = null
    private var initialDeepLink: String? = null

    private fun extractDeepLink(intent: Intent?): String? {
        val data = intent?.dataString?.trim() ?: return null
        return if (data.lowercase().startsWith("movieplatform://")) data else null
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        initialDeepLink = extractDeepLink(intent)

        deepLinkChannel = MethodChannel(messenger, "com.movieplatform/deep_links").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "getInitialLink" -> {
                        val pending = initialDeepLink
                        initialDeepLink = null
                        result.success(pending)
                    }
                    else -> result.notImplemented()
                }
            }
        }
        AndroidKeystoreStorage(
            context = applicationContext,
            messenger = messenger,
        )
        val offlineManager = Media3OfflineManager(
            context = applicationContext,
            messenger = messenger,
        )
        flutterEngine.platformViewsController.registry.registerViewFactory(
            "com.movieplatform/media3_player_view",
            Media3PlayerFactory(
                messenger = messenger,
                offlineManager = offlineManager,
            ),
        )

        MethodChannel(messenger, "com.movieplatform/window_controls")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "enterPictureInPicture" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                            packageManager.hasSystemFeature(
                                PackageManager.FEATURE_PICTURE_IN_PICTURE,
                            )
                        ) {
                            val params = PictureInPictureParams.Builder()
                                .setAspectRatio(Rational(16, 9))
                                .build()
                            val entered = enterPictureInPictureMode(params)
                            result.success(entered)
                        } else {
                            result.success(false)
                        }
                    }
                    "setScreenBrightness" -> {
                        val brightness =
                            (call.argument<Number>("brightness"))?.toFloat() ?: -1f
                        runOnUiThread {
                            val attrs = window.attributes
                            attrs.screenBrightness = if (brightness < 0f) {
                                WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
                            } else {
                                brightness.coerceIn(0.01f, 1.0f)
                            }
                            window.attributes = attrs
                        }
                        result.success(null)
                    }
                    "isAndroidTv" -> {
                        val uiModeManager =
                            getSystemService(Context.UI_MODE_SERVICE) as? UiModeManager
                        val isTv =
                            uiModeManager?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION ||
                                packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK) ||
                                !packageManager.hasSystemFeature(PackageManager.FEATURE_TOUCHSCREEN)
                        result.success(isTv)
                    }
                    "setAlwaysOnTop", "setFullscreen" -> result.success(null)
                    else -> result.notImplemented()
                }
            }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val link = extractDeepLink(intent) ?: return
        val channel = deepLinkChannel
        if (channel != null) {
            channel.invokeMethod("onDeepLink", link)
        } else {
            initialDeepLink = link
        }
    }
}
