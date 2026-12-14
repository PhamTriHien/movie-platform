package com.movieplatform.movie_client_app

import android.content.Context
import android.graphics.Color
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.Base64
import android.util.TypedValue
import android.view.View
import androidx.annotation.OptIn
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.datasource.cache.CacheDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.session.MediaSession
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.CaptionStyleCompat
import androidx.media3.ui.PlayerView
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.platform.PlatformView
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.util.Locale
import java.util.concurrent.atomic.AtomicInteger

@OptIn(UnstableApi::class)
class Media3PlayerPlatformView(
    private val context: Context,
    private val offlineManager: Media3OfflineManager,
    private val eventSinkProvider: () -> EventChannel.EventSink?,
) : PlatformView {

    private val playerView: PlayerView = PlayerView(context).apply {
        useController = false
    }

    private var exoPlayer: ExoPlayer? = null
    private var mediaSession: MediaSession? = null
    private val mainHandler = Handler(Looper.getMainLooper())
    private var isDisposed = false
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
    private var subtitleDelayMs: Long = 0L
    private val subtitleShiftGeneration = AtomicInteger(0)

    private data class SubtitleTrackRecord(
        val url: String,
        val lang: String,
        val label: String,
        val format: String,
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
                mainHandler.postDelayed(this, 500L)
            }
        }
    }

    init {
        createPlayer()
    }

    private fun createPlayer() {
        val player = ExoPlayer.Builder(context).build().apply {
            val attrs = AudioAttributes.Builder()
                .setUsage(C.USAGE_MEDIA)
                .setContentType(C.AUDIO_CONTENT_TYPE_MOVIE)
                .build()
            setAudioAttributes(attrs, true)
            setHandleAudioBecomingNoisy(true)
        }
        player.addListener(object : Player.Listener {
            override fun onPlaybackStateChanged(playbackState: Int) {
                emitCurrentState()
            }

            override fun onIsPlayingChanged(isPlaying: Boolean) {
                emitCurrentState()
                mainHandler.removeCallbacks(progressRunnable)
                if (isPlaying && !isDisposed) {
                    mainHandler.post(progressRunnable)
                }
            }

            override fun onTracksChanged(tracks: Tracks) {
                updateAvailableQualities(tracks)
                updateAvailableAudioTracks(tracks)
                emitCurrentState()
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
        exoPlayer = player
        playerView.player = player
        mediaSession?.release()
        mediaSession = MediaSession.Builder(context, player)
            .setId("movie_player_${System.identityHashCode(this)}")
            .build()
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

        val subtitleConfigs = mutableListOf<MediaItem.SubtitleConfiguration>()
        val trackedSubtitles = mutableListOf<SubtitleTrackRecord>()
        var defaultSubtitle: SubtitleTrackRecord? = null
        for (item in rawSubtitles) {
            val map = item as? Map<*, *> ?: continue
            val subUrl = map["url"] as? String ?: continue
            val lang = map["languageCode"] as? String ?: "und"
            val label = map["label"] as? String ?: lang
            val format = map["format"] as? String ?: "vtt"
            val mimeType = when (format.lowercase()) {
                "srt" -> MimeTypes.APPLICATION_SUBRIP
                "ass" -> MimeTypes.TEXT_SSA
                else -> MimeTypes.TEXT_VTT
            }
            val isDefault = map["isDefault"] == true
            val record = SubtitleTrackRecord(
                url = subUrl,
                lang = lang,
                label = label,
                format = format.lowercase(),
            )
            trackedSubtitles.add(record)
            if (isDefault && defaultSubtitle == null) {
                defaultSubtitle = record
            }
            val subConfig = MediaItem.SubtitleConfiguration.Builder(Uri.parse(subUrl))
                .setMimeType(mimeType)
                .setLanguage(lang)
                .setLabel(label)
                .setSelectionFlags(if (isDefault) C.SELECTION_FLAG_DEFAULT else 0)
                .build()
            subtitleConfigs.add(subConfig)
        }
        loadedSubtitleTracks = trackedSubtitles
        val initialSub = defaultSubtitle ?: trackedSubtitles.firstOrNull()
        activeSubtitleUrl = initialSub?.url
        activeSubtitleLang = initialSub?.lang
        activeSubtitleLabel = initialSub?.label
        activeSubtitleFormat = initialSub?.format
        cachedSubtitleUrl = null
        cachedSubtitleRawText = null
        subtitleDelayMs = 0L
        subtitleShiftGeneration.incrementAndGet()
        if (subtitleConfigs.isNotEmpty()) {
            mediaItemBuilder.setSubtitleConfigurations(subtitleConfigs)
        }

        val player = exoPlayer ?: return
        selectedAudioTrackId = null
        availableAudioTracks = emptyList()
        audioTrackEntries = emptyList()
        player.trackSelectionParameters = player.trackSelectionParameters.buildUpon()
            .clearOverridesOfType(C.TRACK_TYPE_AUDIO)
            .build()
        val mediaSourceFactory = DefaultMediaSourceFactory(dataSourceFactory)
        val mediaSource = mediaSourceFactory.createMediaSource(mediaItemBuilder.build())
        player.setMediaSource(mediaSource)
        if (initialPositionMs > 0L) {
            player.seekTo(initialPositionMs)
        }
        player.prepare()
        player.playWhenReady = true
    }

    fun play() {
        exoPlayer?.play()
    }

    fun pause() {
        exoPlayer?.pause()
    }

    fun seekTo(positionMs: Long) {
        exoPlayer?.seekTo(positionMs)
        emitCurrentState()
    }

    fun setSpeed(speed: Float) {
        exoPlayer?.setPlaybackSpeed(speed)
        emitCurrentState()
    }

    fun setVolume(volume: Float) {
        exoPlayer?.volume = volume.coerceIn(0f, 1f)
        emitCurrentState()
    }

    fun selectSubtitle(languageCode: String?) {
        val player = exoPlayer ?: return
        val builder = player.trackSelectionParameters.buildUpon()
        if (languageCode.isNullOrEmpty()) {
            activeSubtitleUrl = null
            activeSubtitleLang = null
            activeSubtitleLabel = null
            activeSubtitleFormat = null
            subtitleDelayMs = 0L
            builder.setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true)
        } else {
            val matchedTrack = loadedSubtitleTracks.firstOrNull { it.lang == languageCode }
            if (matchedTrack != null) {
                if (activeSubtitleUrl != matchedTrack.url) {
                    cachedSubtitleUrl = null
                    cachedSubtitleRawText = null
                    subtitleDelayMs = 0L
                }
                activeSubtitleUrl = matchedTrack.url
                activeSubtitleLang = matchedTrack.lang
                activeSubtitleLabel = matchedTrack.label
                activeSubtitleFormat = matchedTrack.format
            }
            builder.setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
            builder.setPreferredTextLanguage(languageCode)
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
        }
        player.trackSelectionParameters = builder.build()
    }

    fun addExternalSubtitle(args: Map<String, Any?>) {
        val player = exoPlayer ?: return
        val currentItem = player.currentMediaItem ?: return
        val rawUrl = (args["url"] as? String)?.trim() ?: return
        if (rawUrl.isEmpty()) return

        val lang = (args["languageCode"] as? String)?.trim().takeUnless { it.isNullOrEmpty() } ?: "ext"
        val label = (args["label"] as? String)?.trim().takeUnless { it.isNullOrEmpty() } ?: "Phụ đề ngoài"
        val format = (args["format"] as? String)?.trim()?.lowercase()
            ?: if (rawUrl.lowercase().endsWith(".srt")) "srt"
            else if (rawUrl.lowercase().endsWith(".ass") || rawUrl.lowercase().endsWith(".ssa")) "ass"
            else "vtt"

        val mimeType = when (format) {
            "srt" -> MimeTypes.APPLICATION_SUBRIP
            "ass", "ssa" -> MimeTypes.TEXT_SSA
            else -> MimeTypes.TEXT_VTT
        }

        val subUri = if (rawUrl.startsWith("http://") || rawUrl.startsWith("https://") || rawUrl.startsWith("file://") || rawUrl.startsWith("content://")) {
            Uri.parse(rawUrl)
        } else {
            Uri.fromFile(File(rawUrl))
        }

        val extRecord = SubtitleTrackRecord(
            url = rawUrl,
            lang = lang,
            label = label,
            format = format,
        )
        loadedSubtitleTracks = loadedSubtitleTracks.filterNot { it.url == rawUrl } + extRecord
        activeSubtitleUrl = rawUrl
        activeSubtitleLang = lang
        activeSubtitleLabel = label
        activeSubtitleFormat = format
        cachedSubtitleUrl = null
        cachedSubtitleRawText = null
        subtitleDelayMs = 0L
        subtitleShiftGeneration.incrementAndGet()

        val subConfig = MediaItem.SubtitleConfiguration.Builder(subUri)
            .setMimeType(mimeType)
            .setLanguage(lang)
            .setLabel(label)
            .setSelectionFlags(C.SELECTION_FLAG_DEFAULT)
            .build()

        val existingConfigs = currentItem.localConfiguration?.subtitleConfigurations ?: emptyList()
        val updatedConfigs = existingConfigs.filterNot { it.uri == subUri } + subConfig

        val savedPosition = player.currentPosition.coerceAtLeast(0L)
        val wasPlaying = player.playWhenReady

        val updatedItem = currentItem.buildUpon()
            .setSubtitleConfigurations(updatedConfigs)
            .build()

        player.setMediaItem(updatedItem, savedPosition)
        player.prepare()
        player.playWhenReady = wasPlaying

        val paramsBuilder = player.trackSelectionParameters.buildUpon()
            .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
            .setPreferredTextLanguage(lang)
        player.trackSelectionParameters = paramsBuilder.build()
    }

    fun setSubtitleDelay(delayMs: Long) {
        val clampedDelayMs = delayMs.coerceIn(-10_000L, 10_000L)
        subtitleDelayMs = clampedDelayMs

        val sourceUrl = activeSubtitleUrl?.trim()
        if (sourceUrl.isNullOrEmpty()) return

        val lowerUrl = sourceUrl.lowercase(Locale.ROOT)
        val format = activeSubtitleFormat?.lowercase(Locale.ROOT)
            ?: if (lowerUrl.endsWith(".srt")) "srt" else if (lowerUrl.endsWith(".ass") || lowerUrl.endsWith(".ssa")) "ass" else "vtt"
        if (format != "srt" && format != "vtt") return

        val generation = subtitleShiftGeneration.incrementAndGet()
        val lang = activeSubtitleLang ?: "und"
        val label = activeSubtitleLabel ?: "Phụ đề"

        Thread {
            if (isDisposed || generation != subtitleShiftGeneration.get()) return@Thread

            val rawText = loadSubtitleText(sourceUrl) ?: return@Thread
            if (isDisposed || generation != subtitleShiftGeneration.get()) return@Thread

            val shiftedText = if (clampedDelayMs == 0L) {
                rawText
            } else {
                shiftSubtitleTimestamps(rawText, format, clampedDelayMs)
            }

            val ext = if (format == "srt") "srt" else "vtt"
            val outFile = File(context.cacheDir, "shifted_sub.$ext")
            try {
                outFile.writeText(shiftedText, Charsets.UTF_8)
            } catch (_: Exception) {
                return@Thread
            }

            val shiftedUri = Uri.fromFile(outFile)
            val mimeType = if (format == "srt") MimeTypes.APPLICATION_SUBRIP else MimeTypes.TEXT_VTT
            mainHandler.post {
                if (isDisposed || generation != subtitleShiftGeneration.get()) return@post
                val player = exoPlayer ?: return@post
                val currentItem = player.currentMediaItem ?: return@post

                val subConfig = MediaItem.SubtitleConfiguration.Builder(shiftedUri)
                    .setMimeType(mimeType)
                    .setLanguage(lang)
                    .setLabel(label)
                    .setSelectionFlags(C.SELECTION_FLAG_DEFAULT)
                    .build()

                val existingConfigs = currentItem.localConfiguration?.subtitleConfigurations ?: emptyList()
                val updatedConfigs = existingConfigs.filterNot {
                    it.language == lang || it.uri == shiftedUri
                } + subConfig

                val savedPosition = player.currentPosition.coerceAtLeast(0L)
                val wasPlaying = player.playWhenReady

                val updatedItem = currentItem.buildUpon()
                    .setSubtitleConfigurations(updatedConfigs)
                    .build()

                player.setMediaItem(updatedItem, savedPosition)
                player.prepare()
                player.playWhenReady = wasPlaying

                val paramsBuilder = player.trackSelectionParameters.buildUpon()
                    .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
                    .setPreferredTextLanguage(lang)
                player.trackSelectionParameters = paramsBuilder.build()
            }
        }.start()
    }

    private fun loadSubtitleText(sourceUrl: String): String? {
        if (cachedSubtitleUrl == sourceUrl && cachedSubtitleRawText != null) {
            return cachedSubtitleRawText
        }
        val text: String? = try {
            when {
                sourceUrl.startsWith("http://") || sourceUrl.startsWith("https://") -> {
                    val conn = (URL(sourceUrl).openConnection() as HttpURLConnection).apply {
                        connectTimeout = 8000
                        readTimeout = 8000
                        requestMethod = "GET"
                    }
                    try {
                        if (conn.responseCode in 200..299) {
                            conn.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() }
                        } else {
                            null
                        }
                    } finally {
                        conn.disconnect()
                    }
                }
                sourceUrl.startsWith("file://") -> {
                    val filePath = Uri.parse(sourceUrl).path
                    if (filePath != null) File(filePath).readText(Charsets.UTF_8) else null
                }
                sourceUrl.startsWith("content://") -> {
                    context.contentResolver.openInputStream(Uri.parse(sourceUrl))
                        ?.bufferedReader(Charsets.UTF_8)
                        ?.use { it.readText() }
                }
                else -> {
                    val file = File(sourceUrl)
                    if (file.exists()) file.readText(Charsets.UTF_8) else null
                }
            }
        } catch (_: Exception) {
            null
        }
        if (text != null) {
            cachedSubtitleUrl = sourceUrl
            cachedSubtitleRawText = text
        }
        return text
    }

    private fun shiftSubtitleTimestamps(rawText: String, format: String, delayMs: Long): String {
        val pattern = if (format == "srt") {
            Regex("""(\d{2}:\d{2}:\d{2},\d{3})\s*-->\s*(\d{2}:\d{2}:\d{2},\d{3})""")
        } else {
            Regex("""((?:\d{2}:)?\d{2}:\d{2}\.\d{3})\s*-->\s*((?:\d{2}:)?\d{2}:\d{2}\.\d{3})""")
        }
        val useComma = format == "srt"
        return pattern.replace(rawText) { match ->
            val startMs = parseCueTimestampMs(match.groupValues[1])
            val endMs = parseCueTimestampMs(match.groupValues[2])
            if (startMs == null || endMs == null) {
                match.value
            } else {
                val shiftedStart = (startMs + delayMs).coerceAtLeast(0L)
                val shiftedEnd = (endMs + delayMs).coerceAtLeast(shiftedStart)
                "${formatCueTimestampMs(shiftedStart, useComma)} --> ${formatCueTimestampMs(shiftedEnd, useComma)}"
            }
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
            val millis = secParts[1].toLong()
            ((hours * 3600L) + (minutes * 60L) + seconds) * 1000L + millis
        } catch (_: NumberFormatException) {
            null
        }
    }

    private fun formatCueTimestampMs(totalMs: Long, useComma: Boolean): String {
        val clamped = totalMs.coerceAtLeast(0L)
        val hours = clamped / 3_600_000L
        val minutes = (clamped % 3_600_000L) / 60_000L
        val seconds = (clamped % 60_000L) / 1_000L
        val millis = clamped % 1_000L
        val sep = if (useComma) ',' else '.'
        return String.format(
            Locale.ROOT,
            "%02d:%02d:%02d%c%03d",
            hours,
            minutes,
            seconds,
            sep,
            millis,
        )
    }

    fun setSubtitleStyle(args: Map<String, Any?>) {
        val subtitleView = playerView.subtitleView ?: return
        val fontSize = (args["fontSize"] as? Number)?.toFloat()?.coerceIn(12f, 40f) ?: 22f
        val colorHex = (args["colorHex"] as? Number)?.toLong()?.toInt() ?: Color.WHITE
        val opacity = (args["backgroundOpacity"] as? Number)?.toFloat()?.coerceIn(0f, 1f) ?: 0.65f
        val bgAlpha = (opacity * 255f).toInt().coerceIn(0, 255)
        val bgColor = Color.argb(bgAlpha, 0, 0, 0)

        val captionStyle = CaptionStyleCompat(
            colorHex,
            bgColor,
            Color.TRANSPARENT,
            CaptionStyleCompat.EDGE_TYPE_OUTLINE,
            Color.BLACK,
            null,
        )
        subtitleView.setStyle(captionStyle)
        subtitleView.setFixedTextSize(TypedValue.COMPLEX_UNIT_SP, fontSize)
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
        playerView.resizeMode = when (mode) {
            "cover" -> AspectRatioFrameLayout.RESIZE_MODE_ZOOM
            "fill" -> AspectRatioFrameLayout.RESIZE_MODE_FILL
            else -> AspectRatioFrameLayout.RESIZE_MODE_FIT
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

    override fun getView(): View = playerView

    override fun dispose() {
        if (isDisposed) return
        isDisposed = true
        mainHandler.removeCallbacksAndMessages(null)
        playerView.player = null
        mediaSession?.release()
        mediaSession = null
        exoPlayer?.release()
        exoPlayer = null
    }
}
