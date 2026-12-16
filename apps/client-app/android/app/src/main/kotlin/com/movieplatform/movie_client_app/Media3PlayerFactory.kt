package com.movieplatform.movie_client_app

import android.content.Context
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

class Media3PlayerFactory(
    messenger: BinaryMessenger,
    private val offlineManager: Media3OfflineManager,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE),
    MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler {

    private var activeView: Media3PlayerPlatformView? = null
    private var pendingLoadArgs: Map<String, Any?>? = null
    private var pendingSubtitleStyleArgs: Map<String, Any?>? = null
    private var pendingExternalSubtitleArgs: Map<String, Any?>? = null
    private var pendingSelectSubtitleArgs: Map<String, Any?>? = null
    private var pendingSubtitleDelayMs: Long? = null
    private var eventSink: EventChannel.EventSink? = null

    init {
        MethodChannel(messenger, "com.movieplatform/media3_player")
            .setMethodCallHandler(this)
        EventChannel(messenger, "com.movieplatform/media3_player_events")
            .setStreamHandler(this)
    }

    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val view = Media3PlayerPlatformView(
            context = context,
            offlineManager = offlineManager,
            eventSinkProvider = { eventSink },
        )
        activeView = view
        val queuedStyle = pendingSubtitleStyleArgs
        if (queuedStyle != null) {
            pendingSubtitleStyleArgs = null
            view.setSubtitleStyle(queuedStyle)
        }
        val queued = pendingLoadArgs
        if (queued != null) {
            pendingLoadArgs = null
            view.load(queued)
        }
        val queuedExtSub = pendingExternalSubtitleArgs
        if (queuedExtSub != null) {
            pendingExternalSubtitleArgs = null
            view.addExternalSubtitle(queuedExtSub)
        }
        val queuedSelectSub = pendingSelectSubtitleArgs
        if (queuedSelectSub != null) {
            pendingSelectSubtitleArgs = null
            view.selectSubtitle(queuedSelectSub)
        }
        val queuedDelayMs = pendingSubtitleDelayMs
        if (queuedDelayMs != null) {
            pendingSubtitleDelayMs = null
            view.setSubtitleDelay(queuedDelayMs)
        }
        return view
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "load" -> {
                val rawArgs = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
                val mapped = rawArgs.entries
                    .filter { it.key is String }
                    .associate { (it.key as String) to it.value }
                val view = activeView
                if (view != null) {
                    view.load(mapped)
                } else {
                    pendingLoadArgs = mapped
                    pendingExternalSubtitleArgs = null
                    pendingSelectSubtitleArgs = null
                    pendingSubtitleDelayMs = null
                }
                result.success(null)
            }
            "play" -> {
                activeView?.play()
                result.success(null)
            }
            "pause" -> {
                activeView?.pause()
                result.success(null)
            }
            "seekTo" -> {
                val positionMs = (call.argument<Number>("positionMs"))?.toLong() ?: 0L
                activeView?.seekTo(positionMs)
                result.success(null)
            }
            "setSpeed" -> {
                val speed = (call.argument<Number>("speed"))?.toFloat() ?: 1.0f
                activeView?.setSpeed(speed)
                result.success(null)
            }
            "setVolume" -> {
                val volume = (call.argument<Number>("volume"))?.toFloat() ?: 1.0f
                activeView?.setVolume(volume)
                result.success(null)
            }
            "selectSubtitle" -> {
                val rawArgs = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
                val mapped = rawArgs.entries
                    .filter { it.key is String }
                    .associate { (it.key as String) to it.value }
                val view = activeView
                if (view != null) {
                    view.selectSubtitle(mapped)
                } else {
                    pendingSelectSubtitleArgs = mapped
                }
                result.success(null)
            }
            "addExternalSubtitle" -> {
                val rawArgs = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
                val mapped = rawArgs.entries
                    .filter { it.key is String }
                    .associate { (it.key as String) to it.value }
                val view = activeView
                if (view != null) {
                    view.addExternalSubtitle(mapped)
                } else {
                    pendingExternalSubtitleArgs = mapped
                }
                result.success(null)
            }
            "setSubtitleStyle" -> {
                val rawArgs = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
                val mapped = rawArgs.entries
                    .filter { it.key is String }
                    .associate { (it.key as String) to it.value }
                val view = activeView
                if (view != null) {
                    view.setSubtitleStyle(mapped)
                } else {
                    pendingSubtitleStyleArgs = mapped
                }
                result.success(null)
            }
            "setSubtitleDelay" -> {
                val delayMs = (call.argument<Number>("delayMs"))?.toLong() ?: 0L
                val view = activeView
                if (view != null) {
                    view.setSubtitleDelay(delayMs)
                } else {
                    pendingSubtitleDelayMs = delayMs
                }
                result.success(null)
            }
            "selectVideoQuality" -> {
                val maxHeight = (call.argument<Number>("maxHeight"))?.toInt()
                activeView?.selectVideoQuality(maxHeight)
                result.success(null)
            }
            "selectAudioTrack" -> {
                val trackId = call.argument<String>("trackId")
                if (!trackId.isNullOrEmpty()) {
                    activeView?.selectAudioTrack(trackId)
                }
                result.success(null)
            }
            "setResizeMode" -> {
                val mode = call.argument<String>("mode") ?: "contain"
                activeView?.setResizeMode(mode)
                result.success(null)
            }
            "dispose" -> {
                pendingLoadArgs = null
                pendingSubtitleStyleArgs = null
                pendingExternalSubtitleArgs = null
                pendingSelectSubtitleArgs = null
                pendingSubtitleDelayMs = null
                activeView?.dispose()
                activeView = null
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }
}
