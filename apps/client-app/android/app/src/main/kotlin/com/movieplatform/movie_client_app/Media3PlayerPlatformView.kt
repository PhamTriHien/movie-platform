package com.movieplatform.movie_client_app

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Typeface
import android.media.audiofx.Equalizer
import android.media.audiofx.LoudnessEnhancer
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Base64
import android.util.TypedValue
import android.view.PixelCopy
import android.view.SurfaceView
import android.view.TextureView
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import androidx.annotation.OptIn
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.text.Cue
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.datasource.cache.CacheDataSource
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.CaptionStyleCompat
import androidx.media3.ui.PlayerView
import androidx.media3.ui.SubtitleView
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.platform.PlatformView
import java.io.ByteArrayOutputStream
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.util.Locale
import java.util.concurrent.CopyOnWriteArraySet
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.abs
import kotlin.math.ln
import kotlin.math.roundToInt

@OptIn(UnstableApi::class)
class Media3PlayerPlatformView(
    private val context: Context,
    private val offlineManager: Media3OfflineManager,
    private val eventSinkProvider: () -> EventChannel.EventSink?,
    initialBufferProfile: String = BUFFER_PROFILE_DEFAULT,
    initialPrimary: Boolean = true,
    private val onDisposeCallback: ((Media3PlayerPlatformView) -> Unit)? = null,
) : PlatformView {

    private val rootContainer: FrameLayout = FrameLayout(context).apply {
        isFocusable = false
        isFocusableInTouchMode = false
        isClickable = false
        descendantFocusability = ViewGroup.FOCUS_BLOCK_DESCENDANTS
    }
    private class AspectPresetPlayerView(context: Context) : PlayerView(context) {
        private var contentFrameView: AspectRatioFrameLayout? = null
        private var naturalAspectRatio: Float = 0f
        private var aspectRatioOverride: Float? = null

        override fun onContentAspectRatioChanged(
            contentFrame: AspectRatioFrameLayout?,
            aspectRatio: Float,
        ) {
            contentFrameView = contentFrame
            if (aspectRatio > 0f) {
                naturalAspectRatio = aspectRatio
            }
            super.onContentAspectRatioChanged(contentFrame, aspectRatioOverride ?: aspectRatio)
        }

        fun applyAspectRatioPreset(preset: String) {
            val normalized = preset.trim().lowercase(Locale.ROOT)
            val frame = contentFrameView ?: findAspectRatioFrameLayout(this)?.also {
                contentFrameView = it
            }
            when (normalized) {
                "16:9" -> {
                    aspectRatioOverride = 16f / 9f
                    resizeMode = AspectRatioFrameLayout.RESIZE_MODE_FIT
                    frame?.setAspectRatio(16f / 9f)
                }
                "4:3" -> {
                    aspectRatioOverride = 4f / 3f
                    resizeMode = AspectRatioFrameLayout.RESIZE_MODE_FIT
                    frame?.setAspectRatio(4f / 3f)
                }
                "21:9" -> {
                    aspectRatioOverride = 21f / 9f
                    resizeMode = AspectRatioFrameLayout.RESIZE_MODE_FIT
                    frame?.setAspectRatio(21f / 9f)
                }
                "zoom" -> {
                    aspectRatioOverride = null
                    resizeMode = AspectRatioFrameLayout.RESIZE_MODE_ZOOM
                    if (naturalAspectRatio > 0f) {
                        frame?.setAspectRatio(naturalAspectRatio)
                    }
                }
                else -> {
                    aspectRatioOverride = null
                    resizeMode = AspectRatioFrameLayout.RESIZE_MODE_FIT
                    if (naturalAspectRatio > 0f) {
                        frame?.setAspectRatio(naturalAspectRatio)
                    }
                }
            }
        }

        fun applyResizeMode(mode: String) {
            aspectRatioOverride = null
            val frame = contentFrameView ?: findAspectRatioFrameLayout(this)?.also {
                contentFrameView = it
            }
            if (naturalAspectRatio > 0f) {
                frame?.setAspectRatio(naturalAspectRatio)
            }
            resizeMode = when (mode) {
                "cover" -> AspectRatioFrameLayout.RESIZE_MODE_ZOOM
                "fill" -> AspectRatioFrameLayout.RESIZE_MODE_FILL
                else -> AspectRatioFrameLayout.RESIZE_MODE_FIT
            }
        }

        private fun findAspectRatioFrameLayout(view: View): AspectRatioFrameLayout? {
            if (view is AspectRatioFrameLayout) return view
            if (view is ViewGroup) {
                for (i in 0 until view.childCount) {
                    val found = findAspectRatioFrameLayout(view.getChildAt(i))
                    if (found != null) return found
                }
            }
            return null
        }
    }

    private val playerView: AspectPresetPlayerView = AspectPresetPlayerView(context).apply {
        useController = false
        isFocusable = false
        isFocusableInTouchMode = false
        isClickable = false
        descendantFocusability = ViewGroup.FOCUS_BLOCK_DESCENDANTS
    }
    private val customSubtitleView: SubtitleView = SubtitleView(context).apply {
        setApplyEmbeddedStyles(false)
        setApplyEmbeddedFontSizes(false)
        isClickable = false
        isFocusable = false
        isFocusableInTouchMode = false
    }

    companion object {
        const val BUFFER_PROFILE_DEFAULT = "default"
        const val BUFFER_PROFILE_SHORTS = "shorts"
        private val UI_EQ_FREQUENCIES_HZ = doubleArrayOf(60.0, 230.0, 910.0, 3600.0, 14000.0)
        private const val MAX_CAPTURE_DIMENSION = 1920

        private var activeInstance: Media3PlayerPlatformView? = null
        private var pendingAudioEnhancement: Pair<String, Int>? = null
        private var pendingAspectRatioPreset: String? = null
        private var pendingVideoTrackDisabled: Boolean? = null
        private var pendingEqualizerGainsDb: List<Double>? = null

        fun normalizeBufferProfile(raw: String?): String {
            return if (raw?.trim().equals(BUFFER_PROFILE_SHORTS, ignoreCase = true)) {
                BUFFER_PROFILE_SHORTS
            } else {
                BUFFER_PROFILE_DEFAULT
            }
        }

        fun applyOrQueueAudioEnhancement(mode: String, boostPercent: Int) {
            val instance = activeInstance
            if (instance != null && !instance.isDisposed) {
                instance.setAudioEnhancement(mode, boostPercent)
            } else {
                pendingAudioEnhancement = mode to boostPercent
            }
        }

        fun clearPendingAudioEnhancement() {
            pendingAudioEnhancement = null
        }

        fun applyOrQueueAspectRatioPreset(preset: String) {
            val instance = activeInstance
            if (instance != null && !instance.isDisposed) {
                instance.setAspectRatioPreset(preset)
            } else {
                pendingAspectRatioPreset = preset
            }
        }

        fun clearPendingAspectRatioPreset() {
            pendingAspectRatioPreset = null
        }

        fun applyOrQueueVideoTrackDisabled(disabled: Boolean): Boolean {
            val instance = activeInstance
            return if (instance != null && !instance.isDisposed) {
                instance.setVideoTrackDisabled(disabled)
            } else {
                pendingVideoTrackDisabled = disabled
                true
            }
        }

        fun clearPendingVideoTrackDisabled() {
            pendingVideoTrackDisabled = null
        }

        fun applyOrQueueEqualizerBands(gainsDb: List<Double>): Boolean {
            val instance = activeInstance
            return if (instance != null && !instance.isDisposed) {
                instance.setEqualizerBands(gainsDb)
            } else {
                pendingEqualizerGainsDb = gainsDb
                true
            }
        }

        fun clearPendingEqualizerBands() {
            pendingEqualizerGainsDb = null
        }

        fun getActivePlaybackStats(): Map<String, Any?> {
            val instance = activeInstance
            if (instance != null && !instance.isDisposed) {
                return instance.getPlaybackStats()
            }
            return emptyPlaybackStats()
        }

        private fun emptyPlaybackStats(): Map<String, Any?> = mapOf(
            "width" to 0,
            "height" to 0,
            "videoCodec" to null,
            "audioCodec" to null,
            "bitrateBps" to 0,
            "bufferedAheadMs" to 0L,
            "droppedFrames" to 0,
            "fps" to 0.0,
        )
    }

    private var exoPlayer: ExoPlayer? = null
    private var activeBufferProfile: String = normalizeBufferProfile(initialBufferProfile)
    private var isPrimaryInstance: Boolean = initialPrimary
    private var currentVolume: Float = 1.0f
    private var currentSpeed: Float = 1.0f
    private var loudnessEnhancer: LoudnessEnhancer? = null
    private var loudnessEnhancerSessionId: Int = C.AUDIO_SESSION_ID_UNSET
    private var audioEnhancementMode: String = "normal"
    private var audioEnhancementBoostPercent: Int = 0
    private var isVideoTrackDisabled: Boolean = false
    private var equalizer: Equalizer? = null
    private var equalizerSessionId: Int = C.AUDIO_SESSION_ID_UNSET
    private var equalizerGainsDb: List<Double> = emptyList()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val subtitleExecutor: ExecutorService = Executors.newCachedThreadPool()
    private val pendingCaptures = CopyOnWriteArraySet<PendingFrameCapture>()
    private var isDisposed = false

    private class PendingFrameCapture(
        private val onResult: (ByteArray?) -> Unit,
    ) {
        private val completed = AtomicBoolean(false)
        val bitmapClaimed = AtomicBoolean(false)

        @Volatile
        var bitmap: Bitmap? = null

        @Volatile
        var pixelCopyInFlight: Boolean = false

        val isCompleted: Boolean
            get() = completed.get()

        fun complete(bytes: ByteArray?) {
            if (completed.compareAndSet(false, true)) {
                onResult(bytes)
            }
        }

        fun recycleBitmapIfUnclaimed() {
            if (pixelCopyInFlight) return
            if (bitmapClaimed.compareAndSet(false, true)) {
                val unencoded = bitmap
                bitmap = null
                if (unencoded != null && !unencoded.isRecycled) {
                    try {
                        unencoded.recycle()
                    } catch (_: Exception) {
                    }
                }
            }
        }
    }

    internal val disposed: Boolean
        get() = isDisposed
    private var selectedQualityId: String = "auto"
    private var availableQualities: List<Map<String, Any?>> = listOf(
        mapOf("id" to "auto", "label" to "Tự động"),
    )
    private var selectedAudioTrackId: String? = null
    private var availableAudioTracks: List<Map<String, Any?>> = emptyList()
    private var audioTrackEntries: List<AudioTrackEntry> = emptyList()
    private var loadedSubtitleTracks: List<SubtitleTrackRecord> = emptyList()
    private var activeSubtitleUrl: String? = null
    private var activeSubtitleLang: String? = null
    private var activeSubtitleLabel: String? = null
    private var activeSubtitleFormat: String? = null
    private var cachedSubtitleUrl: String? = null
    private var cachedSubtitleRawText: String? = null
    private var activeOverlayCues: List<OverlayCue> = emptyList()
    private var maxOverlayCueDurationMs: Long = 0L
    private var lastRenderedCueKey: String? = null
    private var subtitleDelayMs: Long = 0L
    private val subtitleLoadGeneration = AtomicInteger(0)

    private data class SubtitleTrackRecord(
        val id: String,
        val url: String,
        val lang: String,
        val label: String,
        val format: String,
        val isDefault: Boolean = false,
    )

    private data class OverlayCue(
        val startMs: Long,
        val endMs: Long,
        val text: String,
    )

    private data class AudioTrackEntry(
        val id: String,
        val group: Tracks.Group,
        val trackIndex: Int,
        val label: String,
        val language: String?,
    )

    private val progressRunnable = object : Runnable {
        override fun run() {
            if (isDisposed) return
            emitCurrentState()
            if (exoPlayer?.isPlaying == true) {
                mainHandler.postDelayed(this, 80L)
            }
        }
    }

    private val subtitleTickerRunnable = object : Runnable {
        override fun run() {
            if (isDisposed) return
            updateOverlaySubtitleCues()
            if (exoPlayer?.isPlaying == true && activeOverlayCues.isNotEmpty()) {
                mainHandler.postDelayed(this, 80L)
            }
        }
    }

    init {
        val fillParams = FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.MATCH_PARENT,
        )
        rootContainer.addView(playerView, fillParams)
        applySubtitleViewStyle(
            subtitleView = customSubtitleView,
            fontSize = 22f,
            colorHex = Color.WHITE,
            backgroundColor = Color.argb((0.65f * 255f).toInt(), 0, 0, 0),
            edgeType = CaptionStyleCompat.EDGE_TYPE_OUTLINE,
            typeface = null,
        )
        rootContainer.addView(customSubtitleView, fillParams)
        createPlayer(activeBufferProfile)
        if (isPrimaryInstance) {
            activeInstance = this
            val pendingEnhancement = pendingAudioEnhancement
            if (pendingEnhancement != null) {
                pendingAudioEnhancement = null
                setAudioEnhancement(pendingEnhancement.first, pendingEnhancement.second)
            }
            val pendingPreset = pendingAspectRatioPreset
            if (pendingPreset != null) {
                pendingAspectRatioPreset = null
                setAspectRatioPreset(pendingPreset)
            }
            val pendingVideoDisabled = pendingVideoTrackDisabled
            if (pendingVideoDisabled != null) {
                pendingVideoTrackDisabled = null
                setVideoTrackDisabled(pendingVideoDisabled)
            }
            val pendingEq = pendingEqualizerGainsDb
            if (pendingEq != null) {
                pendingEqualizerGainsDb = null
                setEqualizerBands(pendingEq)
            }
        }
    }

    private fun movieAudioAttributes(): AudioAttributes =
        AudioAttributes.Builder()
            .setUsage(C.USAGE_MEDIA)
            .setContentType(C.AUDIO_CONTENT_TYPE_MOVIE)
            .build()

    private fun buildLoadControl(bufferProfile: String): DefaultLoadControl {
        return if (bufferProfile == BUFFER_PROFILE_SHORTS) {
            DefaultLoadControl.Builder()
                .setBufferDurationsMs(3_000, 8_000, 500, 1_000)
                .setBackBuffer(2_000, false)
                .setTargetBufferBytes(6 * 1024 * 1024)
                .build()
        } else {
            DefaultLoadControl.Builder()
                .setBufferDurationsMs(15_000, 30_000, 1_500, 3_000)
                .setBackBuffer(10_000, false)
                .setTargetBufferBytes(24 * 1024 * 1024)
                .build()
        }
    }

    fun setPrimary(primary: Boolean) {
        if (isDisposed) return
        if (isPrimaryInstance == primary) {
            if (primary) {
                activeInstance = this
                exoPlayer?.let { Media3PlaybackService.attachPlayer(context, it) }
            }
            return
        }
        isPrimaryInstance = primary
        val player = exoPlayer
        if (primary) {
            activeInstance = this
            if (player != null) {
                player.setAudioAttributes(movieAudioAttributes(), true)
                Media3PlaybackService.attachPlayer(context, player)
            }
        } else {
            if (activeInstance === this) {
                activeInstance = null
            }
            if (player != null) {
                player.setAudioAttributes(movieAudioAttributes(), false)
                Media3PlaybackService.detachPlayer(player)
            }
        }
    }

    private fun createPlayer(bufferProfile: String) {
        val normalizedProfile = normalizeBufferProfile(bufferProfile)
        val previousPlayer = exoPlayer
        if (previousPlayer != null) {
            Media3PlaybackService.detachPlayer(previousPlayer)
            releaseLoudnessEnhancer()
            releaseEqualizer()
            playerView.player = null
            previousPlayer.release()
            exoPlayer = null
        }

        val loadControl = buildLoadControl(normalizedProfile)
        val player = ExoPlayer.Builder(context)
            .setLoadControl(loadControl)
            .build()
            .apply {
                setAudioAttributes(movieAudioAttributes(), isPrimaryInstance)
                setHandleAudioBecomingNoisy(true)
                volume = currentVolume
                setPlaybackSpeed(currentSpeed)
            }
        player.addListener(object : Player.Listener {
            override fun onPlaybackStateChanged(playbackState: Int) {
                updateOverlaySubtitleCues()
                emitCurrentState()
            }

            override fun onIsPlayingChanged(isPlaying: Boolean) {
                emitCurrentState()
                mainHandler.removeCallbacks(progressRunnable)
                mainHandler.removeCallbacks(subtitleTickerRunnable)
                updateOverlaySubtitleCues()
                if (isPlaying && !isDisposed) {
                    mainHandler.post(progressRunnable)
                    if (activeOverlayCues.isNotEmpty()) {
                        mainHandler.post(subtitleTickerRunnable)
                    }
                }
            }

            override fun onPositionDiscontinuity(
                oldPosition: Player.PositionInfo,
                newPosition: Player.PositionInfo,
                reason: Int,
            ) {
                updateOverlaySubtitleCues(overridePositionMs = newPosition.positionMs)
            }

            override fun onTracksChanged(tracks: Tracks) {
                updateAvailableQualities(tracks)
                updateAvailableAudioTracks(tracks)
                emitCurrentState()
            }

            override fun onAudioSessionIdChanged(audioSessionId: Int) {
                applyAudioEnhancementToSession(audioSessionId)
                applyEqualizerToSession(audioSessionId)
            }

            override fun onPlayerError(error: PlaybackException) {
                eventSinkProvider()?.success(
                    mapOf(
                        "status" to "error",
                        "errorMessage" to (error.message ?: "Lỗi phát video trên thiết bị."),
                    ),
                )
            }
        })
        if (isVideoTrackDisabled) {
            player.trackSelectionParameters = player.trackSelectionParameters.buildUpon()
                .setTrackTypeDisabled(C.TRACK_TYPE_VIDEO, true)
                .build()
        }
        activeBufferProfile = normalizedProfile
        exoPlayer = player
        playerView.player = player
        applyAudioEnhancementToSession(player.audioSessionId)
        applyEqualizerToSession(player.audioSessionId)
        if (isPrimaryInstance) {
            Media3PlaybackService.attachPlayer(context, player)
        }
    }

    fun load(args: Map<String, Any?>) {
        val uriString = args["uri"] as? String ?: return
        val streamType = args["streamType"] as? String ?: "hls"
        val rawHeaders = args["headers"] as? Map<*, *>
        val drmLicenseUrl = args["drmLicenseUrl"] as? String
        val drmToken = args["drmToken"] as? String
        val isOffline = args["isOffline"] as? Boolean ?: false
        val offlineKeySetId = args["offlineKeySetId"] as? String
        val initialPositionMs = (args["initialPositionMs"] as? Number)?.toLong() ?: 0L
        val rawSubtitles = args["subtitles"] as? List<*> ?: emptyList<Any>()
        val title = (args["title"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
        val subtitle = (args["subtitle"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
        val artworkUrl = (args["artworkUrl"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
        val autoPlay = (args["autoPlay"] as? Boolean) ?: true
        val requestedProfile = normalizeBufferProfile(args["bufferProfile"] as? String)

        val headers = mutableMapOf<String, String>()
        rawHeaders?.forEach { (k, v) ->
            if (k is String && v is String) {
                headers[k] = v
            }
        }

        val httpFactory = DefaultHttpDataSource.Factory()
            .setAllowCrossProtocolRedirects(true)
        if (headers.isNotEmpty()) {
            httpFactory.setDefaultRequestProperties(headers)
        }

        val dataSourceFactory = if (isOffline) {
            CacheDataSource.Factory()
                .setCache(offlineManager.downloadCache)
                .setUpstreamDataSourceFactory(httpFactory)
                .setCacheWriteDataSinkFactory(null)
        } else {
            httpFactory
        }

        val mediaItemBuilder = MediaItem.Builder()
            .setUri(Uri.parse(uriString))
        if (isOffline) {
            val offlineStreamKeys = offlineManager.getOfflineStreamKeys(uriString)
            if (offlineStreamKeys.isNotEmpty()) {
                mediaItemBuilder.setStreamKeys(offlineStreamKeys)
            }
        }

        if (title != null || subtitle != null || artworkUrl != null) {
            val metadataBuilder = MediaMetadata.Builder()
            if (title != null) {
                metadataBuilder.setTitle(title)
            }
            if (subtitle != null) {
                metadataBuilder.setSubtitle(subtitle)
            }
            if (artworkUrl != null) {
                metadataBuilder.setArtworkUri(Uri.parse(artworkUrl))
            }
            mediaItemBuilder.setMediaMetadata(metadataBuilder.build())
        }

        val normalizedStreamType = streamType.lowercase()
        if (normalizedStreamType == "dash") {
            mediaItemBuilder.setMimeType(MimeTypes.APPLICATION_MPD)
        } else if (normalizedStreamType == "hls") {
            mediaItemBuilder.setMimeType(MimeTypes.APPLICATION_M3U8)
        }

        if (!drmLicenseUrl.isNullOrEmpty() || !offlineKeySetId.isNullOrEmpty()) {
            val drmBuilder = MediaItem.DrmConfiguration.Builder(C.WIDEVINE_UUID)
            if (!drmLicenseUrl.isNullOrEmpty()) {
                drmBuilder.setLicenseUri(drmLicenseUrl)
            }
            if (!drmToken.isNullOrEmpty()) {
                drmBuilder.setLicenseRequestHeaders(mapOf("x-drm-token" to drmToken))
            }
            if (!offlineKeySetId.isNullOrEmpty()) {
                val keySetBytes = Base64.decode(offlineKeySetId, Base64.DEFAULT)
                drmBuilder.setKeySetId(keySetBytes)
            }
            mediaItemBuilder.setDrmConfiguration(drmBuilder.build())
        }

        val trackedSubtitles = mutableListOf<SubtitleTrackRecord>()
        var defaultSubtitle: SubtitleTrackRecord? = null
        for (item in rawSubtitles) {
            val map = item as? Map<*, *> ?: continue
            val subUrl = (map["url"] as? String)?.trim().orEmpty()
            val id = (map["id"] as? String)?.trim().orEmpty()
            val lang = (map["languageCode"] as? String)?.trim().takeUnless { it.isNullOrEmpty() } ?: "und"
            val label = (map["label"] as? String)?.trim().takeUnless { it.isNullOrEmpty() } ?: lang
            val format = inferSubtitleFormat(map["format"] as? String, subUrl)
            val isDefault = map["isDefault"] == true
            val record = SubtitleTrackRecord(
                id = id,
                url = subUrl,
                lang = lang,
                label = label,
                format = format,
                isDefault = isDefault,
            )
            trackedSubtitles.add(record)
            if (isDefault && defaultSubtitle == null) {
                defaultSubtitle = record
            }
        }
        loadedSubtitleTracks = trackedSubtitles
        cachedSubtitleUrl = null
        cachedSubtitleRawText = null
        subtitleDelayMs = 0L

        if (exoPlayer == null || requestedProfile != activeBufferProfile) {
            createPlayer(requestedProfile)
        }
        val player = exoPlayer ?: return
        selectedAudioTrackId = null
        availableAudioTracks = emptyList()
        audioTrackEntries = emptyList()
        player.trackSelectionParameters = player.trackSelectionParameters.buildUpon()
            .clearOverridesOfType(C.TRACK_TYPE_AUDIO)
            .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true)
            .setTrackTypeDisabled(C.TRACK_TYPE_VIDEO, isVideoTrackDisabled)
            .build()
        val mediaSourceFactory = DefaultMediaSourceFactory(dataSourceFactory)
        val mediaSource = mediaSourceFactory.createMediaSource(mediaItemBuilder.build())
        player.setMediaSource(mediaSource)
        if (initialPositionMs > 0L) {
            player.seekTo(initialPositionMs)
        }
        player.prepare()
        player.playWhenReady = autoPlay

        if (isPrimaryInstance) {
            Media3PlaybackService.onPrimaryMediaLoaded(
                context = context,
                player = player,
                title = title,
                subtitle = subtitle,
                artworkUrl = artworkUrl,
            )
        }

        if (defaultSubtitle != null && defaultSubtitle.url.isNotEmpty()) {
            activateOverlaySubtitle(defaultSubtitle)
        } else {
            clearOverlaySubtitles(resetDelay = true)
        }
    }

    fun play() {
        val player = exoPlayer ?: return
        if (isPrimaryInstance) {
            player.setAudioAttributes(movieAudioAttributes(), true)
            Media3PlaybackService.attachPlayer(context, player)
        }
        player.play()
    }

    fun pause() {
        exoPlayer?.pause()
    }

    fun seekTo(positionMs: Long) {
        exoPlayer?.seekTo(positionMs)
        updateOverlaySubtitleCues(overridePositionMs = positionMs)
        emitCurrentState()
    }

    fun setSpeed(speed: Float) {
        currentSpeed = speed
        exoPlayer?.setPlaybackSpeed(speed)
        emitCurrentState()
    }

    fun setVolume(volume: Float) {
        currentVolume = volume.coerceIn(0f, 1f)
        exoPlayer?.volume = currentVolume
        emitCurrentState()
    }

    fun selectSubtitle(args: Map<String, Any?>) {
        val id = (args["id"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
        val url = (args["url"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
        val languageCode = (args["languageCode"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
        val label = (args["label"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
        val rawFormat = (args["format"] as? String)?.trim()?.takeIf { it.isNotEmpty() }
        val resetDelay = args["resetDelay"] == true

        if (resetDelay) {
            subtitleDelayMs = 0L
        }

        if (id == null && url == null && languageCode == null && label == null) {
            clearOverlaySubtitles(resetDelay = resetDelay)
            disableInternalTextTrack()
            return
        }

        if (url != null) {
            val record = SubtitleTrackRecord(
                id = id ?: "",
                url = url,
                lang = languageCode ?: "und",
                label = label ?: languageCode ?: "Phụ đề",
                format = inferSubtitleFormat(rawFormat, url),
            )
            loadedSubtitleTracks = upsertSubtitleRecord(loadedSubtitleTracks, record)
            activateOverlaySubtitle(record)
            return
        }

        val matched = loadedSubtitleTracks.firstOrNull { id != null && it.id == id }
            ?: loadedSubtitleTracks.firstOrNull { languageCode != null && it.lang == languageCode }
            ?: loadedSubtitleTracks.firstOrNull { label != null && it.label == label }

        if (matched != null && matched.url.isNotEmpty()) {
            activateOverlaySubtitle(matched)
            return
        }

        clearOverlaySubtitles(resetDelay = resetDelay)
        if (languageCode != null) {
            enableInternalTextTrack(languageCode)
        } else {
            disableInternalTextTrack()
        }
    }

    fun addExternalSubtitle(args: Map<String, Any?>) {
        val rawUrl = (args["url"] as? String)?.trim() ?: return
        if (rawUrl.isEmpty()) return

        val id = (args["id"] as? String)?.trim().orEmpty()
        val lang = (args["languageCode"] as? String)?.trim().takeUnless { it.isNullOrEmpty() } ?: "ext"
        val label = (args["label"] as? String)?.trim().takeUnless { it.isNullOrEmpty() } ?: "Phụ đề ngoài"
        val format = inferSubtitleFormat(args["format"] as? String, rawUrl)
        val resetDelay = args["resetDelay"] == true

        val extRecord = SubtitleTrackRecord(
            id = id,
            url = rawUrl,
            lang = lang,
            label = label,
            format = format,
            isDefault = true,
        )
        loadedSubtitleTracks = upsertSubtitleRecord(loadedSubtitleTracks, extRecord)
        if (activeSubtitleUrl != rawUrl) {
            cachedSubtitleUrl = null
            cachedSubtitleRawText = null
        }
        if (resetDelay) {
            subtitleDelayMs = 0L
        }
        activateOverlaySubtitle(extRecord)
    }

    fun setSubtitleDelay(delayMs: Long) {
        subtitleDelayMs = delayMs.coerceIn(-10_000L, 10_000L)
        lastRenderedCueKey = null
        updateOverlaySubtitleCues()
    }

    private fun upsertSubtitleRecord(
        existing: List<SubtitleTrackRecord>,
        incoming: SubtitleTrackRecord,
    ): List<SubtitleTrackRecord> {
        val filtered = existing.filterNot { item ->
            (incoming.id.isNotEmpty() && item.id == incoming.id) ||
                item.url == incoming.url ||
                (item.label == incoming.label && item.lang == incoming.lang)
        }
        return filtered + incoming
    }

    private fun inferSubtitleFormat(formatArg: String?, sourceUrl: String): String {
        val fmt = formatArg?.trim()?.lowercase(Locale.ROOT)
        if (!fmt.isNullOrEmpty()) return fmt
        val cleanPath = sourceUrl.substringBefore('?').lowercase(Locale.ROOT)
        return when {
            cleanPath.endsWith(".srt") -> "srt"
            cleanPath.endsWith(".ass") || cleanPath.endsWith(".ssa") -> "ass"
            else -> "vtt"
        }
    }

    private fun disableInternalTextTrack() {
        val player = exoPlayer ?: return
        player.trackSelectionParameters = player.trackSelectionParameters.buildUpon()
            .clearOverridesOfType(C.TRACK_TYPE_TEXT)
            .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true)
            .build()
        playerView.subtitleView?.setCues(emptyList())
    }

    private fun enableInternalTextTrack(languageCode: String) {
        val player = exoPlayer ?: return
        val builder = player.trackSelectionParameters.buildUpon()
            .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
            .setPreferredTextLanguage(languageCode)
        for (group in player.currentTracks.groups) {
            if (group.type == C.TRACK_TYPE_TEXT && group.length > 0) {
                val format = group.getTrackFormat(0)
                if (format.language == languageCode) {
                    builder.setOverrideForType(
                        TrackSelectionOverride(group.mediaTrackGroup, 0),
                    )
                    break
                }
            }
        }
        player.trackSelectionParameters = builder.build()
    }

    private fun clearOverlaySubtitles(resetDelay: Boolean = false) {
        subtitleLoadGeneration.incrementAndGet()
        mainHandler.removeCallbacks(subtitleTickerRunnable)
        activeSubtitleUrl = null
        activeSubtitleLang = null
        activeSubtitleLabel = null
        activeSubtitleFormat = null
        activeOverlayCues = emptyList()
        maxOverlayCueDurationMs = 0L
        lastRenderedCueKey = null
        if (resetDelay) {
            subtitleDelayMs = 0L
        }
        customSubtitleView.setCues(emptyList())
    }

    private fun activateOverlaySubtitle(record: SubtitleTrackRecord) {
        disableInternalTextTrack()
        val isUpdatingSameTrack = activeSubtitleLabel == record.label && activeSubtitleUrl != null
        activeSubtitleUrl = record.url
        activeSubtitleLang = record.lang
        activeSubtitleLabel = record.label
        activeSubtitleFormat = record.format
        if (!isUpdatingSameTrack) {
            mainHandler.removeCallbacks(subtitleTickerRunnable)
            activeOverlayCues = emptyList()
            maxOverlayCueDurationMs = 0L
            lastRenderedCueKey = null
            customSubtitleView.setCues(emptyList())
        }

        val generation = subtitleLoadGeneration.incrementAndGet()
        val sourceUrl = record.url
        val formatHint = record.format

        subtitleExecutor.execute {
            if (isDisposed || generation != subtitleLoadGeneration.get()) return@execute
            val rawText = loadSubtitleText(sourceUrl) ?: return@execute
            if (isDisposed || generation != subtitleLoadGeneration.get()) return@execute
            val parsedCues = parseSubtitleCues(rawText, formatHint)
            if (isDisposed || generation != subtitleLoadGeneration.get()) return@execute
            val computedMaxDur = parsedCues.maxOfOrNull { (it.endMs - it.startMs).coerceAtLeast(0L) } ?: 0L

            mainHandler.post {
                if (isDisposed || generation != subtitleLoadGeneration.get()) return@post
                activeOverlayCues = parsedCues
                maxOverlayCueDurationMs = computedMaxDur
                lastRenderedCueKey = null
                updateOverlaySubtitleCues()
                mainHandler.removeCallbacks(subtitleTickerRunnable)
                if (exoPlayer?.isPlaying == true && parsedCues.isNotEmpty()) {
                    mainHandler.post(subtitleTickerRunnable)
                }
            }
        }
    }

    private fun updateOverlaySubtitleCues(overridePositionMs: Long? = null) {
        val cues = activeOverlayCues
        if (cues.isEmpty()) {
            if (lastRenderedCueKey != "") {
                lastRenderedCueKey = ""
                customSubtitleView.setCues(emptyList())
            }
            return
        }
        val currentPos = (overridePositionMs ?: exoPlayer?.currentPosition ?: 0L).coerceAtLeast(0L)
        val effectivePos = currentPos - subtitleDelayMs
        val searchThreshold = effectivePos - maxOverlayCueDurationMs - 1L
        var low = 0
        var high = cues.size
        while (low < high) {
            val mid = (low + high) ushr 1
            if (cues[mid].startMs < searchThreshold) {
                low = mid + 1
            } else {
                high = mid
            }
        }
        val matched = mutableListOf<OverlayCue>()
        for (i in low until cues.size) {
            val cue = cues[i]
            if (cue.startMs > effectivePos) {
                break
            }
            if (effectivePos <= cue.endMs) {
                matched.add(cue)
            }
        }
        val key = if (matched.isEmpty()) {
            ""
        } else {
            matched.joinToString("\u0000") { "${it.startMs}:${it.endMs}:${it.text}" }
        }
        if (key == lastRenderedCueKey) return
        lastRenderedCueKey = key
        val media3Cues = matched.map { cue ->
            Cue.Builder()
                .setText(cue.text)
                .build()
        }
        customSubtitleView.setCues(media3Cues)
    }

    private fun loadSubtitleText(sourceUrl: String): String? {
        if (cachedSubtitleUrl == sourceUrl && cachedSubtitleRawText != null) {
            return cachedSubtitleRawText
        }
        val bytes: ByteArray? = try {
            when {
                sourceUrl.startsWith("http://") || sourceUrl.startsWith("https://") -> {
                    fetchHttpBytes(sourceUrl)
                }
                sourceUrl.startsWith("file://") -> {
                    val filePath = Uri.parse(sourceUrl).path
                    if (filePath != null) File(filePath).readBytes() else null
                }
                sourceUrl.startsWith("content://") -> {
                    context.contentResolver.openInputStream(Uri.parse(sourceUrl))
                        ?.use { it.readBytes() }
                }
                else -> {
                    val file = File(sourceUrl)
                    if (file.exists()) file.readBytes() else null
                }
            }
        } catch (_: Exception) {
            null
        }
        if (bytes == null || bytes.isEmpty()) return null
        val text = decodeSubtitleBytes(bytes)
        cachedSubtitleUrl = sourceUrl
        cachedSubtitleRawText = text
        return text
    }

    private fun fetchHttpBytes(initialUrl: String): ByteArray? {
        var currentUrl = initialUrl
        for (hop in 0 until 4) {
            val conn = (URL(currentUrl).openConnection() as HttpURLConnection).apply {
                connectTimeout = 8000
                readTimeout = 8000
                instanceFollowRedirects = true
                requestMethod = "GET"
            }
            try {
                val code = conn.responseCode
                if (code in 300..399) {
                    val location = conn.getHeaderField("Location")?.trim()
                    if (location.isNullOrEmpty()) return null
                    currentUrl = URL(URL(currentUrl), location).toString()
                    continue
                }
                if (code !in 200..299) return null
                return conn.inputStream.use { it.readBytes() }
            } finally {
                conn.disconnect()
            }
        }
        return null
    }

    private fun decodeSubtitleBytes(bytes: ByteArray): String {
        val raw = if (bytes.size >= 2 &&
            ((bytes[0] == 0xFF.toByte() && bytes[1] == 0xFE.toByte()) ||
                (bytes[0] == 0xFE.toByte() && bytes[1] == 0xFF.toByte()))
        ) {
            String(bytes, Charsets.UTF_16)
        } else {
            try {
                val decoder = Charsets.UTF_8.newDecoder()
                    .onMalformedInput(java.nio.charset.CodingErrorAction.REPORT)
                    .onUnmappableCharacter(java.nio.charset.CodingErrorAction.REPORT)
                decoder.decode(java.nio.ByteBuffer.wrap(bytes)).toString()
            } catch (_: Exception) {
                String(bytes, Charsets.ISO_8859_1)
            }
        }
        return raw.removePrefix("\uFEFF")
    }

    private fun parseSubtitleCues(rawText: String, formatHint: String): List<OverlayCue> {
        val normalized = rawText
            .removePrefix("\uFEFF")
            .replace("\r\n", "\n")
            .replace('\r', '\n')

        val isAss = formatHint == "ass" ||
            formatHint == "ssa" ||
            normalized.contains("[Events]", ignoreCase = true) ||
            normalized.lineSequence().any { it.trimStart().startsWith("Dialogue:", ignoreCase = true) }

        val parsed = if (isAss) {
            parseAssCues(normalized)
        } else {
            parseVttOrSrtCues(normalized)
        }
        return parsed.sortedBy { it.startMs }
    }

    private fun parseVttOrSrtCues(normalized: String): List<OverlayCue> {
        val cues = mutableListOf<OverlayCue>()
        val timeRegex = Regex(
            """((?:\d{1,3}:)?\d{2}:\d{2}[,\.]\d{1,3})\s*-->\s*((?:\d{1,3}:)?\d{2}:\d{2}[,\.]\d{1,3})""",
        )
        val blocks = normalized.split(Regex("""\n\s*\n+"""))
        for (block in blocks) {
            val lines = block.lines().map { it.trimEnd() }.dropWhile { it.isBlank() }
            if (lines.isEmpty()) continue

            var timeLineIdx = -1
            for (i in 0 until minOf(lines.size, 3)) {
                if (timeRegex.containsMatchIn(lines[i])) {
                    timeLineIdx = i
                    break
                }
            }
            if (timeLineIdx < 0) continue
            if (timeLineIdx == 0) {
                val head = lines[0].trim().uppercase(Locale.ROOT)
                if (head.startsWith("WEBVTT") ||
                    head.startsWith("NOTE") ||
                    head.startsWith("STYLE") ||
                    head.startsWith("REGION")
                ) {
                    continue
                }
            }

            val match = timeRegex.find(lines[timeLineIdx]) ?: continue
            val startMs = parseCueTimestampMs(match.groupValues[1]) ?: continue
            val endMs = parseCueTimestampMs(match.groupValues[2]) ?: continue
            val rawBody = lines.drop(timeLineIdx + 1).joinToString("\n")
            val cleanBody = cleanSubtitleText(rawBody)
            if (cleanBody.isNotEmpty() && endMs >= startMs) {
                cues.add(OverlayCue(startMs = startMs, endMs = endMs, text = cleanBody))
            }
        }
        return cues
    }

    private fun parseAssCues(normalized: String): List<OverlayCue> {
        val cues = mutableListOf<OverlayCue>()
        var inEvents = false
        var startCol = 1
        var endCol = 2
        var textCol = 9
        var columnCount = 10

        for (rawLine in normalized.lineSequence()) {
            val line = rawLine.trim()
            if (line.isEmpty()) continue
            if (line.startsWith("[") && line.endsWith("]")) {
                inEvents = line.equals("[Events]", ignoreCase = true)
                continue
            }
            if (!inEvents) continue
            if (line.startsWith("Format:", ignoreCase = true)) {
                val cols = line.substringAfter(':').split(',').map { it.trim().lowercase(Locale.ROOT) }
                if (cols.isNotEmpty()) {
                    columnCount = cols.size
                    val sIdx = cols.indexOf("start")
                    val eIdx = cols.indexOf("end")
                    val tIdx = cols.indexOf("text")
                    if (sIdx >= 0) startCol = sIdx
                    if (eIdx >= 0) endCol = eIdx
                    if (tIdx >= 0) textCol = tIdx
                }
                continue
            }
            if (line.startsWith("Dialogue:", ignoreCase = true)) {
                val payload = line.substringAfter(':').trimStart()
                val parts = payload.split(',', limit = maxOf(columnCount, textCol + 1))
                if (parts.size <= maxOf(startCol, maxOf(endCol, textCol))) continue
                val startMs = parseAssTimestampMs(parts[startCol]) ?: continue
                val endMs = parseAssTimestampMs(parts[endCol]) ?: continue
                val body = parts[textCol]
                    .replace("\\N", "\n")
                    .replace("\\n", "\n")
                    .replace("\\h", " ")
                val cleanBody = cleanSubtitleText(body)
                if (cleanBody.isNotEmpty() && endMs >= startMs) {
                    cues.add(OverlayCue(startMs = startMs, endMs = endMs, text = cleanBody))
                }
            }
        }
        return cues
    }

    private fun cleanSubtitleText(raw: String): String {
        return raw
            .replace(Regex("""\{[^}]*\}"""), "")
            .replace(Regex("""<[^>]+>"""), "")
            .replace("&amp;", "&")
            .replace("&lt;", "<")
            .replace("&gt;", ">")
            .replace("&nbsp;", " ")
            .replace("&quot;", "\"")
            .replace("&#39;", "'")
            .lines()
            .map { it.trim() }
            .filter { it.isNotEmpty() }
            .joinToString("\n")
            .trim()
    }

    private fun parseAssTimestampMs(raw: String): Long? {
        val parts = raw.trim().split(':')
        if (parts.size != 3) return null
        return try {
            val hours = parts[0].toLong()
            val minutes = parts[1].toLong()
            val secParts = parts[2].split('.')
            val seconds = secParts[0].toLong()
            val centisStr = if (secParts.size > 1) secParts[1].padEnd(2, '0').take(2) else "00"
            val millis = centisStr.toLong() * 10L
            ((hours * 3600L) + (minutes * 60L) + seconds) * 1000L + millis
        } catch (_: NumberFormatException) {
            null
        }
    }

    private fun parseCueTimestampMs(raw: String): Long? {
        val normalized = raw.trim().replace(',', '.')
        val parts = normalized.split(':')
        if (parts.size != 2 && parts.size != 3) return null
        return try {
            val hours = if (parts.size == 3) parts[0].toLong() else 0L
            val minutes = parts[parts.size - 2].toLong()
            val secParts = parts.last().split('.')
            if (secParts.size != 2) return null
            val seconds = secParts[0].toLong()
            val millisStr = secParts[1].padEnd(3, '0').take(3)
            val millis = millisStr.toLong()
            ((hours * 3600L) + (minutes * 60L) + seconds) * 1000L + millis
        } catch (_: NumberFormatException) {
            null
        }
    }

    fun setSubtitleStyle(args: Map<String, Any?>) {
        val fontSize = (args["fontSize"] as? Number)?.toFloat()?.coerceIn(12f, 48f) ?: 22f
        val colorHex = (args["colorHex"] as? Number)?.toLong()?.toInt() ?: Color.WHITE
        val opacity = (args["backgroundOpacity"] as? Number)?.toFloat()?.coerceIn(0f, 1f) ?: 0.65f
        val bgAlpha = (opacity * 255f).toInt().coerceIn(0, 255)
        val rawBgColor = (args["backgroundColor"] as? Number)?.toLong()?.toInt()
        val resolvedBgColor = when {
            rawBgColor == null -> Color.argb(bgAlpha, 0, 0, 0)
            rawBgColor == 0 -> Color.TRANSPARENT
            (rawBgColor ushr 24) == 0 -> Color.argb(
                bgAlpha,
                Color.red(rawBgColor),
                Color.green(rawBgColor),
                Color.blue(rawBgColor),
            )
            else -> rawBgColor
        }
        val outlineEnabled = (args["outlineEnabled"] as? Boolean) ?: true
        val resolvedEdgeType = when ((args["edgeType"] as? String)?.trim()?.lowercase(Locale.ROOT)) {
            "none" -> CaptionStyleCompat.EDGE_TYPE_NONE
            "shadow", "drop_shadow" -> CaptionStyleCompat.EDGE_TYPE_DROP_SHADOW
            "outline" -> CaptionStyleCompat.EDGE_TYPE_OUTLINE
            "raised" -> CaptionStyleCompat.EDGE_TYPE_RAISED
            "depressed" -> CaptionStyleCompat.EDGE_TYPE_DEPRESSED
            else -> if (outlineEnabled) {
                CaptionStyleCompat.EDGE_TYPE_OUTLINE
            } else {
                CaptionStyleCompat.EDGE_TYPE_NONE
            }
        }
        val resolvedTypeface = when ((args["fontFamily"] as? String)?.trim()?.lowercase(Locale.ROOT)) {
            "sans", "sans-serif" -> Typeface.SANS_SERIF
            "serif" -> Typeface.SERIF
            "rounded" -> Typeface.create("sans-serif-rounded", Typeface.NORMAL)
            "mono", "monospace" -> Typeface.MONOSPACE
            else -> null
        }
        playerView.subtitleView?.let {
            applySubtitleViewStyle(
                subtitleView = it,
                fontSize = fontSize,
                colorHex = colorHex,
                backgroundColor = resolvedBgColor,
                edgeType = resolvedEdgeType,
                typeface = resolvedTypeface,
            )
        }
        applySubtitleViewStyle(
            subtitleView = customSubtitleView,
            fontSize = fontSize,
            colorHex = colorHex,
            backgroundColor = resolvedBgColor,
            edgeType = resolvedEdgeType,
            typeface = resolvedTypeface,
        )
    }

    private fun applySubtitleViewStyle(
        subtitleView: SubtitleView,
        fontSize: Float,
        colorHex: Int,
        backgroundColor: Int,
        edgeType: Int,
        typeface: Typeface?,
    ) {
        val captionStyle = CaptionStyleCompat(
            colorHex,
            backgroundColor,
            Color.TRANSPARENT,
            edgeType,
            Color.BLACK,
            typeface,
        )
        subtitleView.setStyle(captionStyle)
        subtitleView.setFixedTextSize(TypedValue.COMPLEX_UNIT_SP, fontSize)
    }

    fun setVideoTrackDisabled(disabled: Boolean): Boolean {
        if (isDisposed) return false
        isVideoTrackDisabled = disabled
        val player = exoPlayer ?: return false
        player.trackSelectionParameters = player.trackSelectionParameters.buildUpon()
            .setTrackTypeDisabled(C.TRACK_TYPE_VIDEO, disabled)
            .build()
        emitCurrentState()
        return true
    }

    fun setEqualizerBands(gainsDb: List<Double>): Boolean {
        if (isDisposed) return false
        equalizerGainsDb = gainsDb.map { value ->
            if (value.isFinite()) value.coerceIn(-12.0, 12.0) else 0.0
        }
        val sessionId = exoPlayer?.audioSessionId ?: C.AUDIO_SESSION_ID_UNSET
        return applyEqualizerToSession(sessionId)
    }

    private fun releaseEqualizer() {
        try {
            equalizer?.enabled = false
        } catch (_: Throwable) {
        }
        try {
            equalizer?.release()
        } catch (_: Throwable) {
        }
        equalizer = null
        equalizerSessionId = C.AUDIO_SESSION_ID_UNSET
    }

    private fun applyEqualizerToSession(sessionId: Int): Boolean {
        if (isDisposed) return false
        val gains = equalizerGainsDb
        if (gains.isEmpty() || gains.all { abs(it) < 0.05 }) {
            releaseEqualizer()
            return true
        }
        if (sessionId == C.AUDIO_SESSION_ID_UNSET || sessionId == 0) {
            return true
        }
        return try {
            if (equalizer == null || equalizerSessionId != sessionId) {
                releaseEqualizer()
                equalizer = Equalizer(0, sessionId)
                equalizerSessionId = sessionId
            }
            val eq = equalizer ?: return false
            val bandCount = eq.numberOfBands.toInt()
            if (bandCount <= 0) {
                releaseEqualizer()
                return false
            }
            val range = eq.bandLevelRange
            val minLevel = range.getOrNull(0)?.toInt() ?: -1200
            val maxLevel = range.getOrNull(1)?.toInt() ?: 1200
            for (bandIndex in 0 until bandCount) {
                val targetDb = if (bandCount == gains.size) {
                    gains[bandIndex]
                } else {
                    val centerHz = eq.getCenterFreq(bandIndex.toShort()) / 1000.0
                    if (centerHz > 0.0) {
                        interpolateEqGainDb(centerHz, gains)
                    } else {
                        val mappedIndex = ((bandIndex.toDouble() / maxOf(bandCount - 1, 1)) *
                            (gains.size - 1)).roundToInt().coerceIn(0, gains.lastIndex)
                        gains[mappedIndex]
                    }
                }
                val levelMb = (targetDb * 100.0).roundToInt().coerceIn(minLevel, maxLevel).toShort()
                eq.setBandLevel(bandIndex.toShort(), levelMb)
            }
            eq.enabled = true
            true
        } catch (_: Throwable) {
            releaseEqualizer()
            false
        }
    }

    private fun interpolateEqGainDb(centerHz: Double, uiGains: List<Double>): Double {
        if (uiGains.isEmpty()) return 0.0
        if (uiGains.size == 1) return uiGains[0]
        val count = minOf(uiGains.size, UI_EQ_FREQUENCIES_HZ.size)
        if (centerHz <= UI_EQ_FREQUENCIES_HZ[0]) return uiGains[0]
        if (centerHz >= UI_EQ_FREQUENCIES_HZ[count - 1]) return uiGains[count - 1]
        val logCenter = ln(centerHz)
        for (i in 0 until count - 1) {
            val f0 = UI_EQ_FREQUENCIES_HZ[i]
            val f1 = UI_EQ_FREQUENCIES_HZ[i + 1]
            if (centerHz in f0..f1) {
                val t = (logCenter - ln(f0)) / (ln(f1) - ln(f0))
                return uiGains[i] + (uiGains[i + 1] - uiGains[i]) * t
            }
        }
        return uiGains[count - 1]
    }

    fun captureFrame(onResult: (ByteArray?) -> Unit) {
        if (isDisposed) {
            onResult(null)
            return
        }
        val videoSurface = playerView.videoSurfaceView
        if (videoSurface is SurfaceView) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
                onResult(null)
                return
            }
            val surface = videoSurface.holder?.surface
            if (surface == null || !surface.isValid || videoSurface.width <= 0 || videoSurface.height <= 0) {
                onResult(null)
                return
            }
            val (targetWidth, targetHeight) = resolveCaptureDimensions(videoSurface)
            if (targetWidth <= 0 || targetHeight <= 0) {
                onResult(null)
                return
            }
            val bitmap = try {
                Bitmap.createBitmap(targetWidth, targetHeight, Bitmap.Config.ARGB_8888)
            } catch (_: OutOfMemoryError) {
                onResult(null)
                return
            } catch (_: IllegalArgumentException) {
                onResult(null)
                return
            }
            val capture = PendingFrameCapture(onResult).apply {
                this.bitmap = bitmap
                this.pixelCopyInFlight = true
            }
            pendingCaptures.add(capture)
            try {
                PixelCopy.request(
                    videoSurface,
                    bitmap,
                    { copyResult ->
                        capture.pixelCopyInFlight = false
                        if (copyResult == PixelCopy.SUCCESS && !isDisposed && !capture.isCompleted) {
                            encodeBitmapPngAsync(bitmap, capture)
                        } else {
                            pendingCaptures.remove(capture)
                            capture.recycleBitmapIfUnclaimed()
                            capture.complete(null)
                        }
                    },
                    mainHandler,
                )
            } catch (_: IllegalArgumentException) {
                capture.pixelCopyInFlight = false
                pendingCaptures.remove(capture)
                capture.recycleBitmapIfUnclaimed()
                capture.complete(null)
            } catch (_: Exception) {
                capture.pixelCopyInFlight = false
                pendingCaptures.remove(capture)
                capture.recycleBitmapIfUnclaimed()
                capture.complete(null)
            }
            return
        }
        if (videoSurface is TextureView) {
            if (!videoSurface.isAvailable || videoSurface.width <= 0 || videoSurface.height <= 0) {
                onResult(null)
                return
            }
            val (targetWidth, targetHeight) = resolveCaptureDimensions(videoSurface)
            if (targetWidth <= 0 || targetHeight <= 0) {
                onResult(null)
                return
            }
            val bitmap = try {
                videoSurface.getBitmap(targetWidth, targetHeight)
            } catch (_: OutOfMemoryError) {
                null
            } catch (_: IllegalArgumentException) {
                null
            }
            if (bitmap == null) {
                onResult(null)
                return
            }
            val capture = PendingFrameCapture(onResult).apply {
                this.bitmap = bitmap
            }
            pendingCaptures.add(capture)
            encodeBitmapPngAsync(bitmap, capture)
            return
        }
        onResult(null)
    }

    private fun resolveCaptureDimensions(surfaceView: View): Pair<Int, Int> {
        val videoSize = exoPlayer?.videoSize
        val rawW = if (videoSize != null && videoSize.width > 0 && videoSize.height > 0) {
            videoSize.width
        } else {
            surfaceView.width
        }
        val rawH = if (videoSize != null && videoSize.width > 0 && videoSize.height > 0) {
            videoSize.height
        } else {
            surfaceView.height
        }
        if (rawW <= 0 || rawH <= 0) return 0 to 0
        val maxDim = maxOf(rawW, rawH)
        if (maxDim <= MAX_CAPTURE_DIMENSION) return rawW to rawH
        val scale = MAX_CAPTURE_DIMENSION.toDouble() / maxDim.toDouble()
        return (rawW * scale).roundToInt().coerceAtLeast(1) to
            (rawH * scale).roundToInt().coerceAtLeast(1)
    }

    private fun encodeBitmapPngAsync(bitmap: Bitmap, capture: PendingFrameCapture) {
        try {
            subtitleExecutor.execute {
                if (!capture.bitmapClaimed.compareAndSet(false, true)) {
                    return@execute
                }
                val bytes = try {
                    if (isDisposed || capture.isCompleted) {
                        null
                    } else {
                        ByteArrayOutputStream().use { out ->
                            if (bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)) {
                                out.toByteArray()
                            } else {
                                null
                            }
                        }
                    }
                } catch (_: Throwable) {
                    null
                } finally {
                    capture.bitmap = null
                    if (!bitmap.isRecycled) {
                        try {
                            bitmap.recycle()
                        } catch (_: Exception) {
                        }
                    }
                }
                mainHandler.post {
                    pendingCaptures.remove(capture)
                    capture.complete(if (isDisposed) null else bytes)
                }
            }
        } catch (_: RejectedExecutionException) {
            pendingCaptures.remove(capture)
            capture.recycleBitmapIfUnclaimed()
            capture.complete(null)
        }
    }

    fun selectVideoQuality(maxHeight: Int?) {
        val player = exoPlayer ?: return
        val builder = player.trackSelectionParameters.buildUpon()
        if (maxHeight == null || maxHeight <= 0) {
            builder.clearVideoSizeConstraints()
            selectedQualityId = "auto"
        } else {
            builder.setMaxVideoSize(Int.MAX_VALUE, maxHeight)
            selectedQualityId = "$maxHeight"
        }
        player.trackSelectionParameters = builder.build()
        emitCurrentState()
    }

    fun selectAudioTrack(trackId: String) {
        val player = exoPlayer ?: return
        val entry = audioTrackEntries.firstOrNull { it.id == trackId } ?: return
        val builder = player.trackSelectionParameters.buildUpon()
            .setOverrideForType(
                TrackSelectionOverride(entry.group.mediaTrackGroup, entry.trackIndex),
            )
        player.trackSelectionParameters = builder.build()
        selectedAudioTrackId = entry.id
        emitCurrentState()
    }

    fun setResizeMode(mode: String) {
        playerView.applyResizeMode(mode)
    }

    fun setAspectRatioPreset(preset: String) {
        playerView.applyAspectRatioPreset(preset)
    }

    fun getPlaybackStats(): Map<String, Any?> {
        val player = exoPlayer ?: return emptyPlaybackStats()
        val videoFormat = player.videoFormat
        val audioFormat = player.audioFormat
        val videoSize = player.videoSize

        val width = when {
            videoFormat != null && videoFormat.width > 0 -> videoFormat.width
            videoSize.width > 0 -> videoSize.width
            else -> 0
        }
        val height = when {
            videoFormat != null && videoFormat.height > 0 -> videoFormat.height
            videoSize.height > 0 -> videoSize.height
            else -> 0
        }
        val videoCodec = videoFormat?.codecs?.trim()?.takeIf { it.isNotEmpty() }
            ?: videoFormat?.sampleMimeType?.trim()?.takeIf { it.isNotEmpty() }
        val audioCodec = audioFormat?.codecs?.trim()?.takeIf { it.isNotEmpty() }
            ?: audioFormat?.sampleMimeType?.trim()?.takeIf { it.isNotEmpty() }

        var videoBitrate = videoFormat?.bitrate?.takeIf { it > 0 }
            ?: videoFormat?.averageBitrate?.takeIf { it > 0 }
            ?: videoFormat?.peakBitrate?.takeIf { it > 0 }
            ?: 0
        if (videoBitrate == 0) {
            for (group in player.currentTracks.groups) {
                if (group.type != C.TRACK_TYPE_VIDEO) continue
                for (i in 0 until group.length) {
                    if (!group.isTrackSelected(i)) continue
                    val trackFormat = group.getTrackFormat(i)
                    val candidate = trackFormat.bitrate.takeIf { it > 0 }
                        ?: trackFormat.averageBitrate.takeIf { it > 0 }
                        ?: trackFormat.peakBitrate.takeIf { it > 0 }
                        ?: 0
                    if (candidate > 0) {
                        videoBitrate = candidate
                        break
                    }
                }
                if (videoBitrate > 0) break
            }
        }
        val audioBitrate = audioFormat?.bitrate?.takeIf { it > 0 }
            ?: audioFormat?.averageBitrate?.takeIf { it > 0 }
            ?: 0
        val bitrateBps = videoBitrate + audioBitrate

        val bufferedAheadMs = player.totalBufferedDuration
            .takeIf { it > 0L }
            ?: (player.bufferedPosition - player.currentPosition).coerceAtLeast(0L)

        val counters = player.videoDecoderCounters
        counters?.ensureUpdated()
        val droppedFrames = (counters?.droppedBufferCount ?: 0).coerceAtLeast(0)

        val fps = videoFormat?.frameRate
            ?.takeIf { !it.isNaN() && !it.isInfinite() && it > 0f }
            ?.toDouble()
            ?: 0.0

        return mapOf(
            "width" to width,
            "height" to height,
            "videoCodec" to videoCodec,
            "audioCodec" to audioCodec,
            "bitrateBps" to bitrateBps,
            "bufferedAheadMs" to bufferedAheadMs,
            "droppedFrames" to droppedFrames,
            "fps" to fps,
        )
    }

    fun setAudioEnhancement(mode: String, boostPercent: Int) {
        audioEnhancementMode = mode.trim().lowercase(Locale.ROOT).ifEmpty { "normal" }
        audioEnhancementBoostPercent = boostPercent.coerceIn(0, 200)
        val sessionId = exoPlayer?.audioSessionId ?: C.AUDIO_SESSION_ID_UNSET
        applyAudioEnhancementToSession(sessionId)
    }

    private fun computeTargetGainMb(mode: String, boostPercent: Int): Int = when (mode) {
        "loudness" -> 600
        "night" -> 450
        "boost" -> ((boostPercent.coerceIn(0, 200) * 1500) / 100).coerceIn(0, 1500)
        else -> 0
    }

    private fun releaseLoudnessEnhancer() {
        try {
            loudnessEnhancer?.enabled = false
        } catch (_: Throwable) {
        }
        try {
            loudnessEnhancer?.release()
        } catch (_: Throwable) {
        }
        loudnessEnhancer = null
        loudnessEnhancerSessionId = C.AUDIO_SESSION_ID_UNSET
    }

    private fun applyAudioEnhancementToSession(sessionId: Int) {
        if (isDisposed) return
        val targetGainMb = computeTargetGainMb(audioEnhancementMode, audioEnhancementBoostPercent)
        if (targetGainMb <= 0) {
            releaseLoudnessEnhancer()
            return
        }
        if (sessionId == C.AUDIO_SESSION_ID_UNSET || sessionId == 0) {
            return
        }
        try {
            if (loudnessEnhancer == null || loudnessEnhancerSessionId != sessionId) {
                releaseLoudnessEnhancer()
                loudnessEnhancer = LoudnessEnhancer(sessionId)
                loudnessEnhancerSessionId = sessionId
            }
            loudnessEnhancer?.setTargetGain(targetGainMb)
            loudnessEnhancer?.enabled = true
        } catch (_: Throwable) {
            releaseLoudnessEnhancer()
        }
    }

    private fun updateAvailableQualities(tracks: Tracks) {
        val bestByHeight = mutableMapOf<Int, Int>()
        for (group in tracks.groups) {
            if (group.type != C.TRACK_TYPE_VIDEO) continue
            for (i in 0 until group.length) {
                if (!group.isTrackSupported(i)) continue
                val format = group.getTrackFormat(i)
                val h = format.height
                if (h <= 0) continue
                val bitrate = format.bitrate
                val prev = bestByHeight[h]
                if (prev == null || bitrate > prev) {
                    bestByHeight[h] = bitrate
                }
            }
        }
        val sortedHeights = bestByHeight.keys.sortedDescending()
        val list = mutableListOf<Map<String, Any?>>(
            mapOf("id" to "auto", "label" to "Tự động"),
        )
        for (h in sortedHeights) {
            val br = bestByHeight[h]
            list.add(
                mapOf(
                    "id" to "$h",
                    "label" to "${h}p",
                    "height" to h,
                    "bitrate" to if (br != null && br > 0) br else null,
                ),
            )
        }
        availableQualities = list
    }

    private fun updateAvailableAudioTracks(tracks: Tracks) {
        val entries = mutableListOf<AudioTrackEntry>()
        var activeId: String? = null
        tracks.groups.forEachIndexed { groupIndex, group ->
            if (group.type != C.TRACK_TYPE_AUDIO) return@forEachIndexed
            for (i in 0 until group.length) {
                if (!group.isTrackSupported(i)) continue
                val format = group.getTrackFormat(i)
                val rawId = format.id?.trim()?.takeIf { it.isNotEmpty() }
                val baseId = rawId ?: "${groupIndex}_$i"
                val uniqueId = if (entries.any { it.id == baseId }) {
                    "${baseId}_${groupIndex}_$i"
                } else {
                    baseId
                }
                val lang = format.language?.trim()?.takeIf { it.isNotEmpty() && it != "und" }
                val rawLabel = format.label?.trim()?.takeIf { it.isNotEmpty() }
                val displayLabel = when {
                    rawLabel != null && lang != null -> "$rawLabel (${lang.uppercase(Locale.ROOT)})"
                    rawLabel != null -> rawLabel
                    lang != null -> Locale.forLanguageTag(lang)
                        .getDisplayLanguage(Locale.forLanguageTag("vi"))
                        .replaceFirstChar { it.uppercase() }
                        .ifBlank { lang.uppercase(Locale.ROOT) }
                    else -> "Âm thanh ${entries.size + 1}"
                }
                entries.add(
                    AudioTrackEntry(
                        id = uniqueId,
                        group = group,
                        trackIndex = i,
                        label = displayLabel,
                        language = lang,
                    ),
                )
                if (group.isTrackSelected(i)) {
                    activeId = uniqueId
                }
            }
        }
        audioTrackEntries = entries
        availableAudioTracks = entries.map { entry ->
            mapOf(
                "id" to entry.id,
                "label" to entry.label,
                "language" to entry.language,
            )
        }
        selectedAudioTrackId = activeId ?: entries.firstOrNull()?.id
    }

    private fun emitCurrentState() {
        val player = exoPlayer ?: return
        val sink = eventSinkProvider() ?: return

        val status = when {
            player.playbackState == Player.STATE_ENDED -> "completed"
            player.playbackState == Player.STATE_BUFFERING -> "buffering"
            player.isPlaying -> "playing"
            player.playbackState == Player.STATE_READY -> "paused"
            else -> "loading"
        }

        val duration = if (player.duration == C.TIME_UNSET) 0L else player.duration
        sink.success(
            mapOf(
                "status" to status,
                "positionMs" to player.currentPosition.coerceAtLeast(0L),
                "durationMs" to duration.coerceAtLeast(0L),
                "bufferedMs" to player.bufferedPosition.coerceAtLeast(0L),
                "speed" to player.playbackParameters.speed.toDouble(),
                "volume" to player.volume.toDouble(),
                "videoQualities" to availableQualities,
                "selectedQualityId" to selectedQualityId,
                "audioTracks" to availableAudioTracks,
                "selectedAudioTrackId" to selectedAudioTrackId,
            ),
        )
    }

    override fun getView(): View = rootContainer

    override fun dispose() {
        if (isDisposed) return
        isDisposed = true
        isPrimaryInstance = false
        if (activeInstance === this) {
            activeInstance = null
        }
        subtitleLoadGeneration.incrementAndGet()
        mainHandler.removeCallbacks(progressRunnable)
        mainHandler.removeCallbacks(subtitleTickerRunnable)
        subtitleExecutor.shutdownNow()
        val activeCaptures = pendingCaptures.toList()
        pendingCaptures.clear()
        for (capture in activeCaptures) {
            capture.recycleBitmapIfUnclaimed()
            capture.complete(null)
        }
        releaseLoudnessEnhancer()
        releaseEqualizer()
        customSubtitleView.setCues(emptyList())
        playerView.player = null
        exoPlayer?.let { player ->
            Media3PlaybackService.detachPlayer(player)
            player.release()
        }
        exoPlayer = null
        onDisposeCallback?.invoke(this)
    }
}
