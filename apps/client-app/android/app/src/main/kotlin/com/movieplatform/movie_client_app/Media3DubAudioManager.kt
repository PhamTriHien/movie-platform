package com.movieplatform.movie_client_app

import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import androidx.annotation.OptIn
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.ExoPlayer
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

@OptIn(UnstableApi::class)
class Media3DubAudioManager(
    private val context: Context,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler {

    companion object {
        const val CHANNEL_NAME = "com.movieplatform/android_dub_audio"
    }

    private val channel = MethodChannel(messenger, CHANNEL_NAME)
    private val mainHandler = Handler(Looper.getMainLooper())
    private var exoPlayer: ExoPlayer? = null
    private var currentVolume: Float = 1.0f
    private var currentSpeed: Float = 1.0f
    private var playbackGeneration: Long = 0L
    private var activeGeneration: Long = 0L
    private var emittedPlayingForGeneration: Long = -1L
    private var emittedTerminalForGeneration: Long = -1L

    init {
        channel.setMethodCallHandler(this)
    }

    private fun ensurePlayer(): ExoPlayer {
        val existing = exoPlayer
        if (existing != null) {
            return existing
        }
        val loadControl = DefaultLoadControl.Builder()
            .setBufferDurationsMs(2_000, 10_000, 250, 500)
            .build()
        val attrs = AudioAttributes.Builder()
            .setUsage(C.USAGE_MEDIA)
            .setContentType(C.AUDIO_CONTENT_TYPE_SPEECH)
            .build()
        val created = ExoPlayer.Builder(context.applicationContext)
            .setLoadControl(loadControl)
            .build()
            .apply {
                setAudioAttributes(attrs, false)
                volume = currentVolume
                playbackParameters = PlaybackParameters(currentSpeed)
                addListener(object : Player.Listener {
                    override fun onIsPlayingChanged(isPlaying: Boolean) {
                        val gen = activeGeneration
                        if (isPlaying && gen > 0L && emittedPlayingForGeneration != gen) {
                            emittedPlayingForGeneration = gen
                            emitPlaybackState("playing", null)
                        }
                    }

                    override fun onPlaybackStateChanged(playbackState: Int) {
                        val gen = activeGeneration
                        if (gen <= 0L) return
                        if (playbackState == Player.STATE_ENDED &&
                            emittedTerminalForGeneration != gen
                        ) {
                            emittedTerminalForGeneration = gen
                            emitPlaybackState("completed", null)
                        }
                    }

                    override fun onPlayerError(error: PlaybackException) {
                        val gen = activeGeneration
                        if (gen <= 0L || emittedTerminalForGeneration == gen) return
                        emittedTerminalForGeneration = gen
                        emitPlaybackState(
                            "error",
                            error.message ?: "Không thể phát âm thanh lồng tiếng.",
                        )
                    }
                })
            }
        exoPlayer = created
        return created
    }

    private fun emitPlaybackState(state: String, error: String?) {
        val payload = mapOf(
            "state" to state,
            "error" to error,
        )
        if (Looper.myLooper() == Looper.getMainLooper()) {
            channel.invokeMethod("onPlaybackState", payload)
        } else {
            mainHandler.post {
                channel.invokeMethod("onPlaybackState", payload)
            }
        }
    }

    private fun resolveMediaUri(rawPath: String): Uri? {
        val trimmed = rawPath.trim()
        if (trimmed.isEmpty()) return null
        val lower = trimmed.lowercase()
        if (lower.startsWith("http://") ||
            lower.startsWith("https://") ||
            lower.startsWith("file://") ||
            lower.startsWith("content://")
        ) {
            return Uri.parse(trimmed)
        }
        val file = File(trimmed)
        if (!file.exists() || !file.isFile) {
            return null
        }
        return Uri.fromFile(file)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "playFile" -> {
                val rawPath = call.argument<String>("path")?.trim().orEmpty()
                val volumeArg = (call.argument<Number>("volume"))?.toFloat()
                val speedArg = (call.argument<Number>("speed"))?.toFloat()
                if (rawPath.isEmpty()) {
                    result.error("invalid_args", "Thiếu đường dẫn tệp lồng tiếng.", null)
                    return
                }
                val uri = resolveMediaUri(rawPath)
                if (uri == null) {
                    emitPlaybackState("error", "Không tìm thấy tệp âm thanh lồng tiếng.")
                    result.error("file_not_found", "Không tìm thấy tệp âm thanh lồng tiếng.", null)
                    return
                }
                mainHandler.post {
                    try {
                        val player = ensurePlayer()
                        if (volumeArg != null) {
                            currentVolume = volumeArg.coerceIn(0f, 1f)
                        }
                        if (speedArg != null) {
                            currentSpeed = speedArg.coerceIn(0.5f, 2.5f)
                        }
                        playbackGeneration += 1L
                        activeGeneration = playbackGeneration
                        emittedPlayingForGeneration = -1L
                        emittedTerminalForGeneration = -1L

                        player.stop()
                        player.clearMediaItems()
                        player.volume = currentVolume
                        player.playbackParameters = PlaybackParameters(currentSpeed)
                        player.setMediaItem(MediaItem.fromUri(uri))
                        player.prepare()
                        player.playWhenReady = true
                        result.success(null)
                    } catch (e: Exception) {
                        emitPlaybackState("error", e.message ?: "Lỗi phát âm thanh lồng tiếng.")
                        result.error("play_error", e.message, null)
                    }
                }
            }
            "pause" -> {
                mainHandler.post {
                    exoPlayer?.pause()
                    result.success(true)
                }
            }
            "resume" -> {
                mainHandler.post {
                    exoPlayer?.play()
                    result.success(true)
                }
            }
            "stop" -> {
                mainHandler.post {
                    activeGeneration = 0L
                    exoPlayer?.let { player ->
                        player.playWhenReady = false
                        player.stop()
                        player.clearMediaItems()
                    }
                    result.success(null)
                }
            }
            "setVolume" -> {
                val volumeArg = (call.argument<Number>("volume"))?.toFloat() ?: 1.0f
                mainHandler.post {
                    currentVolume = volumeArg.coerceIn(0f, 1f)
                    exoPlayer?.volume = currentVolume
                    result.success(null)
                }
            }
            "setSpeed" -> {
                val speedArg = (call.argument<Number>("speed"))?.toFloat() ?: 1.0f
                mainHandler.post {
                    currentSpeed = speedArg.coerceIn(0.5f, 2.5f)
                    exoPlayer?.setPlaybackSpeed(currentSpeed)
                    result.success(null)
                }
            }
            "dispose" -> {
                mainHandler.post {
                    releasePlayerOnly()
                    result.success(null)
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun releasePlayerOnly() {
        activeGeneration = 0L
        exoPlayer?.release()
        exoPlayer = null
    }

    fun release() {
        channel.setMethodCallHandler(null)
        if (Looper.myLooper() == Looper.getMainLooper()) {
            releasePlayerOnly()
        } else {
            mainHandler.post { releasePlayerOnly() }
        }
    }
}
