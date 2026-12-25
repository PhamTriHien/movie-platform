package com.movieplatform.movie_client_app

import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.app.RemoteAction
import android.app.UiModeManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.drawable.Icon
import android.os.Build
import android.util.Rational
import android.view.WindowManager
import androidx.annotation.RequiresApi
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        private const val ACTION_PIP_SEEK_BACKWARD =
            "com.movieplatform.movie_client_app.ACTION_PIP_SEEK_BACKWARD"
        private const val ACTION_PIP_TOGGLE_PLAY_PAUSE =
            "com.movieplatform.movie_client_app.ACTION_PIP_TOGGLE_PLAY_PAUSE"
        private const val ACTION_PIP_SEEK_FORWARD =
            "com.movieplatform.movie_client_app.ACTION_PIP_SEEK_FORWARD"
        private const val PIP_REQ_SEEK_BACKWARD = 2001
        private const val PIP_REQ_TOGGLE_PLAY_PAUSE = 2002
        private const val PIP_REQ_SEEK_FORWARD = 2003
    }

    private var deepLinkChannel: MethodChannel? = null
    private var windowControlsChannel: MethodChannel? = null
    private var dubAudioManager: Media3DubAudioManager? = null
    private var isPlaybackActive: Boolean = false
    private var isPipPlaying: Boolean = false
    private var isPipAutoEnterEnabled: Boolean = false
    private var hasExplicitPipAutoEnter: Boolean = false
    private var isFullscreenState: Boolean = false
    private var initialDeepLink: String? = null
    private var isPipReceiverRegistered: Boolean = false

    private val pipActionReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            val command = when (intent?.action) {
                ACTION_PIP_SEEK_BACKWARD -> "seekBackward"
                ACTION_PIP_TOGGLE_PLAY_PAUSE -> "togglePlayPause"
                ACTION_PIP_SEEK_FORWARD -> "seekForward"
                else -> return
            }
            windowControlsChannel?.invokeMethod("onMediaCommand", command)
        }
    }

    private fun extractDeepLink(intent: Intent?): String? {
        val data = intent?.dataString?.trim() ?: return null
        return if (data.lowercase().startsWith("movieplatform://")) data else null
    }

    private fun extractEnabledArg(call: MethodCall): Boolean {
        val direct = call.arguments as? Boolean
        if (direct != null) return direct
        return call.argument<Boolean>("enabled") ?: false
    }

    private fun supportsPip(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)

    @RequiresApi(Build.VERSION_CODES.O)
    private fun createPipRemoteAction(
        action: String,
        requestCode: Int,
        iconResId: Int,
        title: String,
    ): RemoteAction {
        val intent = Intent(action).setPackage(packageName)
        val pendingIntent = PendingIntent.getBroadcast(
            this,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        return RemoteAction(
            Icon.createWithResource(this, iconResId),
            title,
            title,
            pendingIntent,
        )
    }

    @RequiresApi(Build.VERSION_CODES.O)
    private fun buildPictureInPictureParams(): PictureInPictureParams {
        val actions = listOf(
            createPipRemoteAction(
                ACTION_PIP_SEEK_BACKWARD,
                PIP_REQ_SEEK_BACKWARD,
                android.R.drawable.ic_media_rew,
                "Tua lại 10s",
            ),
            createPipRemoteAction(
                ACTION_PIP_TOGGLE_PLAY_PAUSE,
                PIP_REQ_TOGGLE_PLAY_PAUSE,
                if (isPipPlaying) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play,
                if (isPipPlaying) "Tạm dừng" else "Phát",
            ),
            createPipRemoteAction(
                ACTION_PIP_SEEK_FORWARD,
                PIP_REQ_SEEK_FORWARD,
                android.R.drawable.ic_media_ff,
                "Tua tới 10s",
            ),
        )
        val builder = PictureInPictureParams.Builder()
            .setAspectRatio(Rational(16, 9))
            .setActions(actions)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setAutoEnterEnabled(isPipAutoEnterEnabled)
            builder.setSeamlessResizeEnabled(true)
        }
        return builder.build()
    }

    private fun updatePictureInPictureParams() {
        if (!supportsPip()) return
        runOnUiThread {
            if (isFinishing || isDestroyed) return@runOnUiThread
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    setPictureInPictureParams(buildPictureInPictureParams())
                }
            } catch (_: Exception) {
            }
        }
    }

    private fun registerPipReceiverIfNeeded() {
        if (isPipReceiverRegistered) return
        val filter = IntentFilter().apply {
            addAction(ACTION_PIP_SEEK_BACKWARD)
            addAction(ACTION_PIP_TOGGLE_PLAY_PAUSE)
            addAction(ACTION_PIP_SEEK_FORWARD)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(pipActionReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            @Suppress("DEPRECATION", "UnspecifiedRegisterReceiverFlag")
            registerReceiver(pipActionReceiver, filter)
        }
        isPipReceiverRegistered = true
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        initialDeepLink = extractDeepLink(intent)
        registerPipReceiverIfNeeded()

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

        val secureStorage = AndroidKeystoreStorage(
            context = applicationContext,
            messenger = messenger,
        )
        val offlineManager = Media3OfflineManager(
            context = applicationContext,
            messenger = messenger,
            secureStorage = secureStorage,
        )
        dubAudioManager?.release()
        dubAudioManager = Media3DubAudioManager(
            context = applicationContext,
            messenger = messenger,
        )

        val playerFactory = Media3PlayerFactory(
            messenger = messenger,
            offlineManager = offlineManager,
        )
        flutterEngine.platformViewsController.registry.registerViewFactory(
            "com.movieplatform/media3_player_view",
            playerFactory,
        )
        MethodChannel(messenger, "com.movieplatform/media3_player")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "setAudioEnhancement" -> {
                        val mode = call.argument<String>("mode") ?: "normal"
                        val defaultBoost = if (mode.equals("boost", ignoreCase = true)) 60 else 0
                        val boostPercent =
                            (call.argument<Number>("boostPercent"))?.toInt() ?: defaultBoost
                        Media3PlayerPlatformView.applyOrQueueAudioEnhancement(mode, boostPercent)
                        result.success(null)
                    }
                    "dispose" -> {
                        Media3PlayerPlatformView.clearPendingAudioEnhancement()
                        playerFactory.onMethodCall(call, result)
                    }
                    else -> playerFactory.onMethodCall(call, result)
                }
            }

        windowControlsChannel = MethodChannel(messenger, "com.movieplatform/window_controls").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "enterPictureInPicture" -> {
                        if (supportsPip() && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            try {
                                val entered = enterPictureInPictureMode(buildPictureInPictureParams())
                                result.success(entered)
                            } catch (_: Exception) {
                                result.success(false)
                            }
                        } else {
                            result.success(false)
                        }
                    }
                    "exitPictureInPicture" -> {
                        val inPip = Build.VERSION.SDK_INT >= Build.VERSION_CODES.N &&
                            isInPictureInPictureMode
                        if (inPip) {
                            val expandIntent = Intent(this@MainActivity, MainActivity::class.java).apply {
                                addFlags(
                                    Intent.FLAG_ACTIVITY_REORDER_TO_FRONT or
                                        Intent.FLAG_ACTIVITY_SINGLE_TOP,
                                )
                            }
                            startActivity(expandIntent)
                            result.success(true)
                        } else {
                            result.success(false)
                        }
                    }
                    "isPictureInPicture" -> {
                        val inPip = Build.VERSION.SDK_INT >= Build.VERSION_CODES.N &&
                            isInPictureInPictureMode
                        result.success(inPip)
                    }
                    "isFullscreen" -> {
                        result.success(isFullscreenState)
                    }
                    "startWindowDrag" -> {
                        result.success(false)
                    }
                    "setPipPlaybackState" -> {
                        val playing = call.argument<Boolean>("isPlaying")
                        val autoEnter = call.argument<Boolean>("autoEnterEnabled")
                        if (playing != null) {
                            isPipPlaying = playing
                        }
                        if (autoEnter != null) {
                            isPipAutoEnterEnabled = autoEnter
                            hasExplicitPipAutoEnter = true
                        }
                        updatePictureInPictureParams()
                        result.success(true)
                    }
                    "updateMediaMetadata" -> {
                        result.success(true)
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
                    "setKeepScreenOn" -> {
                        val enabled = extractEnabledArg(call)
                        isPlaybackActive = enabled
                        runOnUiThread {
                            if (enabled) {
                                window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            } else {
                                window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            }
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
                    "setFullscreen" -> {
                        isFullscreenState = extractEnabledArg(call)
                        result.success(null)
                    }
                    "setAlwaysOnTop" -> result.success(null)
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: Configuration,
    ) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        windowControlsChannel?.invokeMethod(
            "onPictureInPictureModeChanged",
            isInPictureInPictureMode,
        )
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        val shouldAutoEnter = if (hasExplicitPipAutoEnter) {
            isPipAutoEnterEnabled
        } else {
            isPlaybackActive
        }
        if (Build.VERSION.SDK_INT in Build.VERSION_CODES.O until Build.VERSION_CODES.S &&
            shouldAutoEnter &&
            packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE) &&
            !isInPictureInPictureMode
        ) {
            try {
                enterPictureInPictureMode(buildPictureInPictureParams())
            } catch (_: IllegalStateException) {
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

    override fun onDestroy() {
        if (isPipReceiverRegistered) {
            try {
                unregisterReceiver(pipActionReceiver)
            } catch (_: IllegalArgumentException) {
            }
            isPipReceiverRegistered = false
        }
        dubAudioManager?.release()
        dubAudioManager = null
        deepLinkChannel?.setMethodCallHandler(null)
        windowControlsChannel?.setMethodCallHandler(null)
        super.onDestroy()
    }
}
