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
    private val messenger: BinaryMessenger,
    private val offlineManager: Media3OfflineManager,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE),
    MethodChannel.MethodCallHandler,
    EventChannel.StreamHandler {

    companion object {
        const val LEGACY_METHOD_CHANNEL = "com.movieplatform/media3_player"
        const val LEGACY_EVENT_CHANNEL = "com.movieplatform/media3_player_events"
        const val VIEW_METHOD_CHANNEL_PREFIX = "com.movieplatform/media3_player_"
        const val VIEW_EVENT_CHANNEL_PREFIX = "com.movieplatform/media3_player_events_"
    }

    private val legacyMethodChannel = MethodChannel(messenger, LEGACY_METHOD_CHANNEL)
    private val legacyEventChannel = EventChannel(messenger, LEGACY_EVENT_CHANNEL)

    private val viewsById = LinkedHashMap<Int, Media3PlayerPlatformView>()
    private val viewMethodChannels = HashMap<Int, MethodChannel>()
    private val viewEventChannels = HashMap<Int, EventChannel>()
    private val viewEventSinks = HashMap<Int, EventChannel.EventSink?>()
    private var primaryViewId: Int? = null

    private var pendingLoadArgs: Map<String, Any?>? = null
    private var pendingSubtitleStyleArgs: Map<String, Any?>? = null
    private var pendingExternalSubtitleArgs: Map<String, Any?>? = null
    private var pendingSelectSubtitleArgs: Map<String, Any?>? = null
    private var pendingSubtitleDelayMs: Long? = null
    private var legacyEventSink: EventChannel.EventSink? = null

    init {
        legacyMethodChannel.setMethodCallHandler(this)
        legacyEventChannel.setStreamHandler(this)
    }

    private fun resolvePrimaryView(): Media3PlayerPlatformView? {
        val current = primaryViewId?.let { viewsById[it] }?.takeIf { !it.disposed }
        if (current != null) return current
        val fallback = viewsById.entries.lastOrNull { !it.value.disposed }
        if (fallback != null) {
            primaryViewId = fallback.key
            fallback.value.setPrimary(true)
            return fallback.value
        }
        primaryViewId = null
        return null
    }

    private fun resolveEventSink(viewId: Int): EventChannel.EventSink? {
        val scoped = viewEventSinks[viewId]
        if (scoped != null) return scoped
        return if (primaryViewId == viewId) legacyEventSink else null
    }

    private fun promoteViewToPrimary(viewId: Int) {
        val target = viewsById[viewId]?.takeIf { !it.disposed } ?: return
        val previousId = primaryViewId
        if (previousId != null && previousId != viewId) {
            viewsById[previousId]?.setPrimary(false)
        }
        primaryViewId = viewId
        target.setPrimary(true)
    }

    private fun handleViewDisposed(viewId: Int, disposedView: Media3PlayerPlatformView) {
        viewMethodChannels.remove(viewId)?.setMethodCallHandler(null)
        viewEventChannels.remove(viewId)?.setStreamHandler(null)
        viewEventSinks.remove(viewId)
        if (viewsById[viewId] === disposedView) {
            viewsById.remove(viewId)
        }
        if (primaryViewId == viewId) {
            val nextPrimary = viewsById.entries.lastOrNull { !it.value.disposed }
            if (nextPrimary != null) {
                primaryViewId = nextPrimary.key
                nextPrimary.value.setPrimary(true)
            } else {
                primaryViewId = null
            }
        }
    }

    private fun toStringAnyMap(raw: Any?): Map<String, Any?> {
        val rawMap = raw as? Map<*, *> ?: return emptyMap()
        return rawMap.entries
            .filter { it.key is String }
            .associate { (it.key as String) to it.value }
    }

    private fun parseDoubleList(raw: Any?): List<Double> {
        val list = raw as? List<*> ?: return emptyList()
        return list.mapNotNull { (it as? Number)?.toDouble() }
    }

    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val creationParams = args as? Map<*, *>
        val bufferProfile = Media3PlayerPlatformView.normalizeBufferProfile(
            creationParams?.get("bufferProfile") as? String,
        )
        val requestedPrimary = (creationParams?.get("isPrimary") as? Boolean) ?: true
        val makePrimary = requestedPrimary || viewsById.isEmpty()

        if (makePrimary) {
            primaryViewId?.let { prevId ->
                if (prevId != viewId) {
                    viewsById[prevId]?.setPrimary(false)
                }
            }
        }

        val view = Media3PlayerPlatformView(
            context = context,
            offlineManager = offlineManager,
            eventSinkProvider = { resolveEventSink(viewId) },
            initialBufferProfile = bufferProfile,
            initialPrimary = makePrimary,
            onDisposeCallback = { disposedView -> handleViewDisposed(viewId, disposedView) },
        )
        viewsById[viewId] = view
        if (makePrimary) {
            primaryViewId = viewId
        }

        val scopedMethodChannel = MethodChannel(messenger, "$VIEW_METHOD_CHANNEL_PREFIX$viewId")
        scopedMethodChannel.setMethodCallHandler { call, result ->
            dispatchMethodToView(viewId, view, call, result, isLegacyChannel = false)
        }
        viewMethodChannels[viewId] = scopedMethodChannel

        val scopedEventChannel = EventChannel(messenger, "$VIEW_EVENT_CHANNEL_PREFIX$viewId")
        scopedEventChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                viewEventSinks[viewId] = events
            }

            override fun onCancel(arguments: Any?) {
                viewEventSinks.remove(viewId)
            }
        })
        viewEventChannels[viewId] = scopedEventChannel

        if (makePrimary) {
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
        }
        return view
    }

    private fun dispatchMethodToView(
        viewId: Int?,
        view: Media3PlayerPlatformView,
        call: MethodCall,
        result: MethodChannel.Result,
        isLegacyChannel: Boolean,
    ) {
        when (call.method) {
            "load" -> {
                view.load(toStringAnyMap(call.arguments))
                result.success(null)
            }
            "play" -> {
                view.play()
                result.success(null)
            }
            "pause" -> {
                view.pause()
                result.success(null)
            }
            "seekTo" -> {
                val positionMs = (call.argument<Number>("positionMs"))?.toLong() ?: 0L
                view.seekTo(positionMs)
                result.success(null)
            }
            "setSpeed" -> {
                val speed = (call.argument<Number>("speed"))?.toFloat() ?: 1.0f
                view.setSpeed(speed)
                result.success(null)
            }
            "setVolume" -> {
                val volume = (call.argument<Number>("volume"))?.toFloat() ?: 1.0f
                view.setVolume(volume)
                result.success(null)
            }
            "setAudioEnhancement" -> {
                val mode = call.argument<String>("mode") ?: "normal"
                val defaultBoost = if (mode.equals("boost", ignoreCase = true)) 60 else 0
                val boostPercent =
                    (call.argument<Number>("boostPercent"))?.toInt() ?: defaultBoost
                view.setAudioEnhancement(mode, boostPercent)
                result.success(null)
            }
            "setVideoTrackDisabled" -> {
                val disabled = (call.arguments as? Boolean)
                    ?: call.argument<Boolean>("disabled")
                    ?: false
                result.success(view.setVideoTrackDisabled(disabled))
            }
            "setEqualizerBands" -> {
                val raw = call.argument<Any>("gainsDb") ?: call.arguments
                result.success(view.setEqualizerBands(parseDoubleList(raw)))
            }
            "captureFrame" -> {
                view.captureFrame { bytes -> result.success(bytes) }
            }
            "getPlaybackStats" -> {
                result.success(view.getPlaybackStats())
            }
            "setAspectRatioPreset" -> {
                val preset = call.argument<String>("preset") ?: "default"
                view.setAspectRatioPreset(preset)
                result.success(null)
            }
            "selectSubtitle" -> {
                view.selectSubtitle(toStringAnyMap(call.arguments))
                result.success(null)
            }
            "addExternalSubtitle" -> {
                view.addExternalSubtitle(toStringAnyMap(call.arguments))
                result.success(null)
            }
            "setSubtitleStyle" -> {
                view.setSubtitleStyle(toStringAnyMap(call.arguments))
                result.success(null)
            }
            "setSubtitleDelay" -> {
                val delayMs = (call.argument<Number>("delayMs"))?.toLong() ?: 0L
                view.setSubtitleDelay(delayMs)
                result.success(null)
            }
            "selectVideoQuality" -> {
                val maxHeight = (call.argument<Number>("maxHeight"))?.toInt()
                view.selectVideoQuality(maxHeight)
                result.success(null)
            }
            "selectAudioTrack" -> {
                val trackId = call.argument<String>("trackId")
                if (!trackId.isNullOrEmpty()) {
                    view.selectAudioTrack(trackId)
                }
                result.success(null)
            }
            "setResizeMode" -> {
                val mode = call.argument<String>("mode") ?: "contain"
                view.setResizeMode(mode)
                result.success(null)
            }
            "setPrimary" -> {
                val primary = (call.arguments as? Boolean)
                    ?: call.argument<Boolean>("isPrimary")
                    ?: true
                if (primary && viewId != null) {
                    promoteViewToPrimary(viewId)
                } else if (!primary) {
                    view.setPrimary(false)
                    if (primaryViewId == viewId) {
                        val nextPrimary = viewsById.entries.lastOrNull {
                            it.key != viewId && !it.value.disposed
                        }
                        primaryViewId = nextPrimary?.key
                        nextPrimary?.value?.setPrimary(true)
                    }
                }
                result.success(true)
            }
            "dispose" -> {
                if (isLegacyChannel) {
                    clearLegacyPendingQueues()
                }
                view.dispose()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun clearLegacyPendingQueues() {
        pendingLoadArgs = null
        pendingSubtitleStyleArgs = null
        pendingExternalSubtitleArgs = null
        pendingSelectSubtitleArgs = null
        pendingSubtitleDelayMs = null
        Media3PlayerPlatformView.clearPendingAudioEnhancement()
        Media3PlayerPlatformView.clearPendingAspectRatioPreset()
        Media3PlayerPlatformView.clearPendingVideoTrackDisabled()
        Media3PlayerPlatformView.clearPendingEqualizerBands()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val view = resolvePrimaryView()
        if (view != null) {
            dispatchMethodToView(primaryViewId, view, call, result, isLegacyChannel = true)
            return
        }
        when (call.method) {
            "load" -> {
                pendingLoadArgs = toStringAnyMap(call.arguments)
                pendingExternalSubtitleArgs = null
                pendingSelectSubtitleArgs = null
                pendingSubtitleDelayMs = null
                result.success(null)
            }
            "selectSubtitle" -> {
                pendingSelectSubtitleArgs = toStringAnyMap(call.arguments)
                result.success(null)
            }
            "addExternalSubtitle" -> {
                pendingExternalSubtitleArgs = toStringAnyMap(call.arguments)
                result.success(null)
            }
            "setSubtitleStyle" -> {
                pendingSubtitleStyleArgs = toStringAnyMap(call.arguments)
                result.success(null)
            }
            "setSubtitleDelay" -> {
                pendingSubtitleDelayMs = (call.argument<Number>("delayMs"))?.toLong() ?: 0L
                result.success(null)
            }
            "setAudioEnhancement" -> {
                val mode = call.argument<String>("mode") ?: "normal"
                val defaultBoost = if (mode.equals("boost", ignoreCase = true)) 60 else 0
                val boostPercent =
                    (call.argument<Number>("boostPercent"))?.toInt() ?: defaultBoost
                Media3PlayerPlatformView.applyOrQueueAudioEnhancement(mode, boostPercent)
                result.success(null)
            }
            "getPlaybackStats" -> {
                result.success(Media3PlayerPlatformView.getActivePlaybackStats())
            }
            "setAspectRatioPreset" -> {
                val preset = call.argument<String>("preset") ?: "default"
                Media3PlayerPlatformView.applyOrQueueAspectRatioPreset(preset)
                result.success(null)
            }
            "setVideoTrackDisabled" -> {
                val disabled = (call.arguments as? Boolean)
                    ?: call.argument<Boolean>("disabled")
                    ?: false
                result.success(Media3PlayerPlatformView.applyOrQueueVideoTrackDisabled(disabled))
            }
            "setEqualizerBands" -> {
                val raw = call.argument<Any>("gainsDb") ?: call.arguments
                result.success(Media3PlayerPlatformView.applyOrQueueEqualizerBands(parseDoubleList(raw)))
            }
            "captureFrame" -> {
                result.success(null)
            }
            "play", "pause", "seekTo", "setSpeed", "setVolume",
            "selectVideoQuality", "selectAudioTrack", "setResizeMode", "setPrimary" -> {
                result.success(null)
            }
            "dispose" -> {
                clearLegacyPendingQueues()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        legacyEventSink = events
    }

    override fun onCancel(arguments: Any?) {
        legacyEventSink = null
    }

    fun release() {
        legacyMethodChannel.setMethodCallHandler(null)
        legacyEventChannel.setStreamHandler(null)
        legacyEventSink = null
        clearLegacyPendingQueues()
        val snapshot = viewsById.values.toList()
        for (view in snapshot) {
            view.dispose()
        }
        viewsById.clear()
        viewMethodChannels.values.forEach { it.setMethodCallHandler(null) }
        viewMethodChannels.clear()
        viewEventChannels.values.forEach { it.setStreamHandler(null) }
        viewEventChannels.clear()
        viewEventSinks.clear()
        primaryViewId = null
    }
}
