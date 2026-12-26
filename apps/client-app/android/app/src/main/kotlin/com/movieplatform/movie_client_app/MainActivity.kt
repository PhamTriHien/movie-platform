package com.movieplatform.movie_client_app

import android.app.Activity
import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.app.RemoteAction
import android.app.UiModeManager
import android.content.ActivityNotFoundException
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Rect
import android.graphics.drawable.Icon
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.speech.RecognizerIntent
import android.util.Rational
import android.view.WindowManager
import androidx.annotation.RequiresApi
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import kotlin.math.roundToInt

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
        private const val VOICE_SEARCH_REQUEST_CODE = 2101
        private const val SAVE_JSON_DOCUMENT_REQUEST_CODE = 2102
        private const val MIN_PIP_ASPECT_RATIO = 0.418410
        private const val MAX_PIP_ASPECT_RATIO = 2.39
    }

    private var deepLinkChannel: MethodChannel? = null
    private var windowControlsChannel: MethodChannel? = null
    private var voiceSearchChannel: MethodChannel? = null
    private var pendingVoiceSearchResult: MethodChannel.Result? = null
    private var pendingSaveJsonResult: MethodChannel.Result? = null
    private var pendingSaveJsonContent: String? = null
    private val ioExecutor: ExecutorService = Executors.newSingleThreadExecutor()
    private var offlineManager: Media3OfflineManager? = null
    private var dubAudioManager: Media3DubAudioManager? = null
    private var media3PlayerFactory: Media3PlayerFactory? = null
    private var isPlaybackActive: Boolean = false
    private var isPipPlaying: Boolean = false
    private var isPipAutoEnterEnabled: Boolean = false
    private var hasExplicitPipAutoEnter: Boolean = false
    private var pipAspectRatio: Rational = Rational(16, 9)
    private var pipSourceRect: Rect? = null
    private var pipTitle: String? = null
    private var pipSubtitle: String? = null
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

    private fun runIoTask(onRejected: () -> Unit, task: () -> Unit) {
        if (ioExecutor.isShutdown) {
            onRejected()
            return
        }
        try {
            ioExecutor.execute(task)
        } catch (_: RejectedExecutionException) {
            onRejected()
        }
    }

    private fun extractEnabledArg(call: MethodCall): Boolean {
        val direct = call.arguments as? Boolean
        if (direct != null) return direct
        return call.argument<Boolean>("enabled") ?: false
    }

    private fun isUnmeteredNetwork(): Boolean {
        return try {
            val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                ?: return true
            val activeNetwork = cm.activeNetwork ?: return false
            val capabilities = cm.getNetworkCapabilities(activeNetwork) ?: return true
            capabilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)
        } catch (_: Exception) {
            true
        }
    }

    private fun isVoiceSearchAvailable(): Boolean {
        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH)
        val matches = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            packageManager.queryIntentActivities(
                intent,
                PackageManager.ResolveInfoFlags.of(0L),
            )
        } else {
            @Suppress("DEPRECATION")
            packageManager.queryIntentActivities(intent, 0)
        }
        return matches.isNotEmpty()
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

    private fun buildSafePipAspectRatio(width: Double?, height: Double?): Rational {
        if (width == null || height == null || !width.isFinite() || !height.isFinite() ||
            width <= 0.0 || height <= 0.0
        ) {
            return Rational(16, 9)
        }
        val ratio = width / height
        if (ratio in MIN_PIP_ASPECT_RATIO..MAX_PIP_ASPECT_RATIO) {
            val roundedW = width.roundToInt()
            val roundedH = height.roundToInt()
            if (roundedW > 0 && roundedH > 0) {
                val roundedRatio = roundedW.toDouble() / roundedH.toDouble()
                if (roundedRatio in MIN_PIP_ASPECT_RATIO..MAX_PIP_ASPECT_RATIO) {
                    return Rational(roundedW, roundedH)
                }
            }
        }
        val clamped = ratio.coerceIn(MIN_PIP_ASPECT_RATIO, MAX_PIP_ASPECT_RATIO)
        val numerator = (clamped * 1000.0).roundToInt().coerceIn(419, 2390)
        return Rational(numerator, 1000)
    }

    private fun parseSourceRect(raw: Any?): Rect? {
        val map = raw as? Map<*, *> ?: return null
        val left = (map["left"] as? Number)?.toInt() ?: return null
        val top = (map["top"] as? Number)?.toInt() ?: return null
        val right = (map["right"] as? Number)?.toInt() ?: return null
        val bottom = (map["bottom"] as? Number)?.toInt() ?: return null
        if (right <= left || bottom <= top) return null
        return Rect(left, top, right, bottom)
    }

    private fun applyOptionalPipArgs(call: MethodCall) {
        val args = call.arguments as? Map<*, *> ?: return
        if (args.containsKey("aspectWidth") || args.containsKey("aspectHeight")) {
            val w = (args["aspectWidth"] as? Number)?.toDouble()
            val h = (args["aspectHeight"] as? Number)?.toDouble()
            pipAspectRatio = buildSafePipAspectRatio(w, h)
        }
        if (args.containsKey("sourceRect")) {
            pipSourceRect = parseSourceRect(args["sourceRect"])
        }
        if (args.containsKey("title")) {
            pipTitle = (args["title"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
        }
        if (args.containsKey("subtitle")) {
            pipSubtitle = (args["subtitle"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
        }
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
            .setAspectRatio(pipAspectRatio)
            .setActions(actions)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setAutoEnterEnabled(isPipAutoEnterEnabled)
            builder.setSeamlessResizeEnabled(true)
            pipSourceRect?.takeIf { it.width() > 0 && it.height() > 0 }?.let {
                builder.setSourceRectHint(it)
            }
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            pipTitle?.takeIf { it.isNotBlank() }?.let { builder.setTitle(it) }
            pipSubtitle?.takeIf { it.isNotBlank() }?.let { builder.setSubtitle(it) }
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
        media3PlayerFactory?.release()
        offlineManager?.dispose()
        val createdOfflineManager = Media3OfflineManager(
            context = applicationContext,
            messenger = messenger,
            secureStorage = secureStorage,
        )
        offlineManager = createdOfflineManager
        dubAudioManager?.release()
        dubAudioManager = Media3DubAudioManager(
            context = applicationContext,
            messenger = messenger,
        )

        val playerFactory = Media3PlayerFactory(
            messenger = messenger,
            offlineManager = createdOfflineManager,
        )
        media3PlayerFactory = playerFactory
        flutterEngine.platformViewsController.registry.registerViewFactory(
            "com.movieplatform/media3_player_view",
            playerFactory,
        )

        voiceSearchChannel = MethodChannel(messenger, "com.movieplatform/voice_search").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "isAvailable" -> {
                        result.success(isVoiceSearchAvailable())
                    }
                    "startVoiceSearch" -> {
                        if (!isVoiceSearchAvailable()) {
                            result.success(null)
                            return@setMethodCallHandler
                        }
                        val language = call.argument<String>("language")
                            ?.trim()
                            ?.takeIf { it.isNotEmpty() }
                            ?: "vi-VN"
                        val prompt = call.argument<String>("prompt")
                            ?.trim()
                            ?.takeIf { it.isNotEmpty() }
                            ?: "Nói tên phim bạn muốn tìm"
                        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                            putExtra(
                                RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                                RecognizerIntent.LANGUAGE_MODEL_FREE_FORM,
                            )
                            putExtra(RecognizerIntent.EXTRA_LANGUAGE, language)
                            putExtra(RecognizerIntent.EXTRA_PROMPT, prompt)
                            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
                        }
                        pendingVoiceSearchResult?.success(null)
                        pendingVoiceSearchResult = result
                        try {
                            @Suppress("DEPRECATION")
                            startActivityForResult(intent, VOICE_SEARCH_REQUEST_CODE)
                        } catch (_: ActivityNotFoundException) {
                            pendingVoiceSearchResult = null
                            result.success(null)
                        } catch (e: Exception) {
                            pendingVoiceSearchResult = null
                            result.error(
                                "voice_search_error",
                                e.message ?: "Không thể mở tìm kiếm bằng giọng nói.",
                                null,
                            )
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }

        windowControlsChannel = MethodChannel(messenger, "com.movieplatform/window_controls").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "enterPictureInPicture" -> {
                        if (supportsPip() && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            try {
                                applyOptionalPipArgs(call)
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
                        applyOptionalPipArgs(call)
                        updatePictureInPictureParams()
                        result.success(true)
                    }
                    "updateMediaMetadata" -> {
                        val title = call.argument<String>("title")
                        val subtitle = call.argument<String>("subtitle")
                            ?: call.argument<String>("artist")
                            ?: call.argument<String>("album")
                        val artworkUrl = call.argument<String>("artworkUrl")
                        val isPlaying = call.argument<Boolean>("isPlaying")
                        val canGoNext = call.argument<Boolean>("canGoNext")
                        val canGoPrevious = call.argument<Boolean>("canGoPrevious")

                        if (title != null) {
                            pipTitle = title.trim().takeIf { it.isNotEmpty() }
                        }
                        if (subtitle != null) {
                            pipSubtitle = subtitle.trim().takeIf { it.isNotEmpty() }
                        }
                        if (isPlaying != null) {
                            isPipPlaying = isPlaying
                        }
                        updatePictureInPictureParams()
                        Media3PlaybackService.updateMetadata(
                            context = applicationContext,
                            title = title,
                            subtitle = subtitle,
                            artworkUrl = artworkUrl,
                            canGoNext = canGoNext,
                            canGoPrevious = canGoPrevious,
                        )
                        result.success(true)
                    }
                    "setScreenBrightness" -> {
                        val brightness =
                            (call.argument<Number>("brightness"))?.toFloat() ?: -1f
                        runOnUiThread {
                            if (isFinishing || isDestroyed) return@runOnUiThread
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
                            if (isFinishing || isDestroyed) return@runOnUiThread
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
                    "isUnmeteredNetwork" -> result.success(isUnmeteredNetwork())
                    "setAlwaysOnTop" -> result.success(null)
                    "syncWatchNextProgram" -> {
                        val internalProviderId =
                            call.argument<String>("internalProviderId")?.trim().orEmpty()
                        val title = call.argument<String>("title")?.trim().orEmpty()
                        val description = call.argument<String>("description")
                        val posterArtUri = call.argument<String>("posterArtUri")
                            ?: call.argument<String>("artworkUrl")
                        val lastPositionMs =
                            (call.argument<Number>("lastPlaybackPositionMillis")
                                ?: call.argument<Number>("positionMs"))?.toLong() ?: 0L
                        val durationMs =
                            (call.argument<Number>("durationMillis")
                                ?: call.argument<Number>("durationMs"))?.toLong() ?: 0L
                        val rawIntentUri = call.argument<String>("intentUri")?.trim().orEmpty()
                        val fallbackSlug = call.argument<String>("slug")?.trim().orEmpty()
                        val intentUri = when {
                            rawIntentUri.isNotEmpty() -> rawIntentUri
                            fallbackSlug.isNotEmpty() -> "movieplatform://watch/${Uri.encode(fallbackSlug)}"
                            else -> ""
                        }
                        val watchNextType = call.argument<String>("watchNextType")
                        val contentType = call.argument<String>("contentType")
                        val episodeTitle = call.argument<String>("episodeTitle")
                        val seasonNumber = (call.argument<Number>("seasonNumber"))?.toInt()
                        val episodeNumber = (call.argument<Number>("episodeNumber"))?.toInt()
                        val posterAspectRatio = call.argument<String>("posterAspectRatio")

                        runIoTask(onRejected = { result.success(false) }) {
                            val synced = AndroidTvWatchNextManager.syncProgram(
                                context = applicationContext,
                                internalProviderId = internalProviderId,
                                title = title,
                                description = description,
                                posterArtUri = posterArtUri,
                                lastPlaybackPositionMillis = lastPositionMs,
                                durationMillis = durationMs,
                                intentUri = intentUri,
                                watchNextType = watchNextType,
                                contentType = contentType,
                                episodeTitle = episodeTitle,
                                seasonNumber = seasonNumber,
                                episodeNumber = episodeNumber,
                                posterAspectRatio = posterAspectRatio,
                            )
                            runOnUiThread {
                                if (!isFinishing && !isDestroyed) {
                                    result.success(synced)
                                }
                            }
                        }
                    }
                    "removeWatchNextProgram" -> {
                        val internalProviderId = (call.arguments as? String)?.trim()
                            ?: call.argument<String>("internalProviderId")?.trim().orEmpty()
                        runIoTask(onRejected = { result.success(false) }) {
                            val removed = AndroidTvWatchNextManager.removeProgram(
                                context = applicationContext,
                                internalProviderId = internalProviderId,
                            )
                            runOnUiThread {
                                if (!isFinishing && !isDestroyed) {
                                    result.success(removed)
                                }
                            }
                        }
                    }
                    "shareText" -> {
                        val text = call.argument<String>("text")?.trim()
                        val subject = call.argument<String>("subject")?.trim()?.takeIf { it.isNotEmpty() }
                        if (text.isNullOrEmpty()) {
                            result.success(false)
                        } else {
                            try {
                                val sendIntent = Intent(Intent.ACTION_SEND).apply {
                                    type = "text/plain"
                                    putExtra(Intent.EXTRA_TEXT, text)
                                    if (subject != null) {
                                        putExtra(Intent.EXTRA_SUBJECT, subject)
                                    }
                                }
                                val chooser = Intent.createChooser(sendIntent, subject ?: "Chia sẻ")
                                startActivity(chooser)
                                result.success(true)
                            } catch (_: ActivityNotFoundException) {
                                result.success(false)
                            } catch (_: Exception) {
                                result.success(false)
                            }
                        }
                    }
                    "saveJsonDocument" -> {
                        val rawFileName = call.argument<String>("fileName")?.trim().orEmpty()
                        val content = call.argument<String>("content")
                        if (content == null) {
                            result.success(false)
                        } else {
                            val safeFileName = when {
                                rawFileName.isEmpty() -> "movie-platform-backup.json"
                                rawFileName.lowercase().endsWith(".json") -> rawFileName
                                else -> "$rawFileName.json"
                            }
                            pendingSaveJsonResult?.success(false)
                            pendingSaveJsonResult = result
                            pendingSaveJsonContent = content
                            val createIntent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                                addCategory(Intent.CATEGORY_OPENABLE)
                                type = "application/json"
                                putExtra(Intent.EXTRA_TITLE, safeFileName)
                            }
                            try {
                                @Suppress("DEPRECATION")
                                startActivityForResult(createIntent, SAVE_JSON_DOCUMENT_REQUEST_CODE)
                            } catch (_: ActivityNotFoundException) {
                                pendingSaveJsonResult = null
                                pendingSaveJsonContent = null
                                result.success(false)
                            } catch (_: Exception) {
                                pendingSaveJsonResult = null
                                pendingSaveJsonContent = null
                                result.success(false)
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }
        Media3PlaybackService.setMediaCommandListener { command ->
            runOnUiThread {
                if (!isFinishing && !isDestroyed) {
                    windowControlsChannel?.invokeMethod("onMediaCommand", command)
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

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == VOICE_SEARCH_REQUEST_CODE) {
            val pending = pendingVoiceSearchResult
            pendingVoiceSearchResult = null
            if (pending != null) {
                if (resultCode == Activity.RESULT_OK && data != null) {
                    val matches = data.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)
                    val topMatch = matches?.firstOrNull()?.trim()?.takeIf { it.isNotEmpty() }
                    pending.success(topMatch)
                } else {
                    pending.success(null)
                }
            }
            return
        }
        if (requestCode == SAVE_JSON_DOCUMENT_REQUEST_CODE) {
            val pending = pendingSaveJsonResult
            val content = pendingSaveJsonContent
            pendingSaveJsonResult = null
            pendingSaveJsonContent = null
            if (pending != null) {
                val targetUri = if (resultCode == Activity.RESULT_OK) data?.data else null
                if (targetUri != null && content != null) {
                    runIoTask(onRejected = { pending.success(false) }) {
                        val written = writeUtf8Document(targetUri, content)
                        runOnUiThread {
                            if (!isFinishing && !isDestroyed) {
                                pending.success(written)
                            }
                        }
                    }
                } else {
                    pending.success(false)
                }
            }
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    private fun writeUtf8Document(uri: Uri, content: String): Boolean {
        val bytes = content.toByteArray(Charsets.UTF_8)
        return try {
            contentResolver.openOutputStream(uri, "wt")?.use { output ->
                output.write(bytes)
                output.flush()
                true
            } ?: false
        } catch (_: Exception) {
            try {
                contentResolver.openOutputStream(uri)?.use { output ->
                    output.write(bytes)
                    output.flush()
                    true
                } ?: false
            } catch (_: Exception) {
                false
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
        Media3PlaybackService.setMediaCommandListener(null)
        media3PlayerFactory?.release()
        media3PlayerFactory = null
        offlineManager?.dispose()
        offlineManager = null
        dubAudioManager?.release()
        dubAudioManager = null
        pendingVoiceSearchResult?.success(null)
        pendingVoiceSearchResult = null
        pendingSaveJsonResult?.success(false)
        pendingSaveJsonResult = null
        pendingSaveJsonContent = null
        ioExecutor.shutdownNow()
        voiceSearchChannel?.setMethodCallHandler(null)
        deepLinkChannel?.setMethodCallHandler(null)
        windowControlsChannel?.setMethodCallHandler(null)
        super.onDestroy()
    }
}
