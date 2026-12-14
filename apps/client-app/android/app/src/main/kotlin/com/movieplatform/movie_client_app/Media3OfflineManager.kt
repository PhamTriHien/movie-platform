package com.movieplatform.movie_client_app

import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.Base64
import androidx.annotation.OptIn
import androidx.media3.common.Format
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.database.StandaloneDatabaseProvider
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.datasource.cache.NoOpCacheEvictor
import androidx.media3.datasource.cache.SimpleCache
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.dash.DashUtil
import androidx.media3.exoplayer.drm.DrmSessionEventListener
import androidx.media3.exoplayer.drm.OfflineLicenseHelper
import androidx.media3.exoplayer.offline.Download
import androidx.media3.exoplayer.offline.DownloadHelper
import androidx.media3.exoplayer.offline.DownloadManager
import androidx.media3.exoplayer.offline.DownloadRequest
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors

@OptIn(UnstableApi::class)
class Media3OfflineManager(
    private val context: Context,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler {

    private val mainHandler = Handler(Looper.getMainLooper())
    private val executor = Executors.newFixedThreadPool(4)
    private val prefs = context.getSharedPreferences("media3_offline_keys", Context.MODE_PRIVATE)

    private val databaseProvider by lazy { StandaloneDatabaseProvider(context) }
    val downloadCache: SimpleCache by lazy {
        val dir = File(context.filesDir, "media3_offline_cache")
        SimpleCache(dir, NoOpCacheEvictor(), databaseProvider)
    }
    private val httpDataSourceFactory by lazy {
        DefaultHttpDataSource.Factory().setAllowCrossProtocolRedirects(true)
    }
    private var eventSink: EventChannel.EventSink? = null
    private var isTickerRunning = false

    private val progressTicker = object : Runnable {
        override fun run() {
            if (eventSink == null) {
                isTickerRunning = false
                return
            }
            val active = downloadManager.currentDownloads
            for (download in active) {
                emitDownloadEvent(download)
            }
            if (active.isNotEmpty()) {
                mainHandler.postDelayed(this, 600L)
            } else {
                isTickerRunning = false
            }
        }
    }

    private val downloadManager by lazy {
        DownloadManager(
            context,
            databaseProvider,
            downloadCache,
            httpDataSourceFactory,
            executor,
        ).apply {
            maxParallelDownloads = 2
            addListener(object : DownloadManager.Listener {
                override fun onDownloadChanged(
                    downloadManager: DownloadManager,
                    download: Download,
                    finalException: Exception?,
                ) {
                    emitDownloadEvent(download)
                    if (downloadManager.currentDownloads.isNotEmpty()) {
                        ensureTickerStarted()
                    }
                }

                override fun onDownloadRemoved(
                    downloadManager: DownloadManager,
                    download: Download,
                ) {
                    emitEventMap(
                        mapOf(
                            "id" to download.request.id,
                            "status" to "removing",
                            "progressPercent" to 0,
                            "bytesDownloaded" to 0L,
                            "contentLength" to -1L,
                        ),
                    )
                }
            })
            resumeDownloads()
        }
    }

    init {
        MethodChannel(messenger, "com.movieplatform/media3_offline")
            .setMethodCallHandler(this)
        EventChannel(messenger, "com.movieplatform/media3_offline_events")
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    eventSink = events
                    if (downloadManager.currentDownloads.isNotEmpty()) {
                        ensureTickerStarted()
                    }
                }

                override fun onCancel(arguments: Any?) {
                    eventSink = null
                    isTickerRunning = false
                    mainHandler.removeCallbacks(progressTicker)
                }
            })
    }

    private fun ensureTickerStarted() {
        if (eventSink == null || isTickerRunning) return
        isTickerRunning = true
        mainHandler.postDelayed(progressTicker, 600L)
    }

    private fun mapDownloadState(state: Int): String = when (state) {
        Download.STATE_COMPLETED -> "completed"
        Download.STATE_DOWNLOADING -> "downloading"
        Download.STATE_FAILED -> "failed"
        Download.STATE_REMOVING -> "removing"
        Download.STATE_STOPPED -> "stopped"
        else -> "queued"
    }

    private fun emitDownloadEvent(download: Download) {
        emitEventMap(
            mapOf(
                "id" to download.request.id,
                "status" to mapDownloadState(download.state),
                "progressPercent" to download.percentDownloaded.toInt().coerceIn(0, 100),
                "bytesDownloaded" to download.bytesDownloaded,
                "contentLength" to download.contentLength,
            ),
        )
    }

    private fun emitEventMap(payload: Map<String, Any?>) {
        val sink = eventSink ?: return
        if (Looper.myLooper() == Looper.getMainLooper()) {
            sink.success(payload)
        } else {
            mainHandler.post { eventSink?.success(payload) }
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "enqueueDownload" -> handleEnqueueDownload(call, result)
            "listDownloads" -> handleListDownloads(result)
            "removeDownload" -> handleRemoveDownload(call, result)
            "getStorageBytes" -> handleGetStorageBytes(result)
            "pauseDownload" -> handlePauseDownload(call, result)
            "resumeDownload" -> handleResumeDownload(call, result)
            else -> result.notImplemented()
        }
    }

    private fun handleEnqueueDownload(call: MethodCall, result: MethodChannel.Result) {
        val id = call.argument<String>("id")
        val manifestUrl = call.argument<String>("manifestUrl")
        val title = call.argument<String>("title") ?: ""
        val streamType = call.argument<String>("streamType")?.lowercase()
        val drmLicenseUrl = call.argument<String>("drmLicenseUrl")
        val drmToken = call.argument<String>("drmToken")

        if (id.isNullOrEmpty() || manifestUrl.isNullOrEmpty()) {
            result.error("invalid_args", "Thiếu thông tin tải xuống.", null)
            return
        }

        executor.execute {
            try {
                val manifestUri = Uri.parse(manifestUrl)
                var keySetBytes: ByteArray? = null
                var keySetBase64: String? = null

                if (!drmLicenseUrl.isNullOrEmpty()) {
                    val licenseHeaders = mutableMapOf<String, String>()
                    if (!drmToken.isNullOrEmpty()) {
                        licenseHeaders["x-drm-token"] = drmToken
                    }

                    val licenseHttpFactory = DefaultHttpDataSource.Factory()
                        .setAllowCrossProtocolRedirects(true)
                    if (licenseHeaders.isNotEmpty()) {
                        licenseHttpFactory.setDefaultRequestProperties(licenseHeaders)
                    }

                    val offlineLicenseHelper = OfflineLicenseHelper.newWidevineInstance(
                        drmLicenseUrl,
                        false,
                        licenseHttpFactory,
                        licenseHeaders,
                        DrmSessionEventListener.EventDispatcher(),
                    )
                    try {
                        val formatWithDrm = resolveDrmFormat(manifestUri, streamType)
                        if (formatWithDrm != null) {
                            keySetBytes = offlineLicenseHelper.downloadLicense(formatWithDrm)
                            keySetBase64 = Base64.encodeToString(keySetBytes, Base64.NO_WRAP)
                            prefs.edit()
                                .putString("key_$id", keySetBase64)
                                .putString("lic_$id", drmLicenseUrl)
                                .apply()
                        }
                    } finally {
                        offlineLicenseHelper.release()
                    }
                }

                val requestBuilder = DownloadRequest.Builder(id, manifestUri)
                    .setData(title.toByteArray(Charsets.UTF_8))
                when (streamType) {
                    "dash" -> requestBuilder.setMimeType(MimeTypes.APPLICATION_MPD)
                    "hls" -> requestBuilder.setMimeType(MimeTypes.APPLICATION_M3U8)
                }
                if (keySetBytes != null) {
                    requestBuilder.setKeySetId(keySetBytes)
                }
                val request = requestBuilder.build()

                mainHandler.post {
                    downloadManager.addDownload(request)
                    downloadManager.resumeDownloads()
                    ensureTickerStarted()
                    result.success(
                        mapOf(
                            "id" to id,
                            "localManifestPath" to manifestUrl,
                            "status" to "queued",
                            "keySetId" to keySetBase64,
                            "progressPercent" to 0,
                        ),
                    )
                }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error(
                        "download_error",
                        e.message ?: "Không thể khởi tạo tải xuống ngoại tuyến.",
                        null,
                    )
                }
            }
        }
    }

    private fun resolveDrmFormat(manifestUri: Uri, streamType: String?): Format? {
        val urlText = manifestUri.toString().lowercase()
        val isDash = streamType == "dash" || urlText.contains(".mpd")
        if (isDash) {
            val dataSource = httpDataSourceFactory.createDataSource()
            val manifest = DashUtil.loadManifest(dataSource, manifestUri)
            if (manifest.periodCount > 0) {
                return DashUtil.loadFormatWithDrmInitData(dataSource, manifest.getPeriod(0))
            }
        }

        val mediaItemBuilder = MediaItem.Builder().setUri(manifestUri)
        if (isDash) {
            mediaItemBuilder.setMimeType(MimeTypes.APPLICATION_MPD)
        } else if (streamType != "mp4") {
            mediaItemBuilder.setMimeType(MimeTypes.APPLICATION_M3U8)
        }
        val mediaItem = mediaItemBuilder.build()
        val helper = DownloadHelper.Factory()
            .setDataSourceFactory(httpDataSourceFactory)
            .setRenderersFactory(DefaultRenderersFactory(context))
            .create(mediaItem)
        val latch = CountDownLatch(1)
        var prepareFailure: IOException? = null
        mainHandler.post {
            helper.prepare(object : DownloadHelper.Callback {
                override fun onPrepared(helper: DownloadHelper, tracksInfoAvailable: Boolean) {
                    latch.countDown()
                }

                override fun onPrepareError(helper: DownloadHelper, e: IOException) {
                    prepareFailure = e
                    latch.countDown()
                }
            })
        }
        latch.await()
        try {
            prepareFailure?.let { throw it }
            for (periodIndex in 0 until helper.periodCount) {
                val trackGroups = helper.getTrackGroups(periodIndex)
                for (g in 0 until trackGroups.length) {
                    val group = trackGroups[g]
                    for (t in 0 until group.length) {
                        val format = group.getFormat(t)
                        if (format.drmInitData != null) {
                            return format
                        }
                    }
                }
            }
            return null
        } finally {
            mainHandler.post { helper.release() }
        }
    }

    private fun handleListDownloads(result: MethodChannel.Result) {
        executor.execute {
            try {
                val items = mutableListOf<Map<String, Any?>>()
                val cursor = downloadManager.downloadIndex.getDownloads()
                cursor.use {
                    while (it.moveToNext()) {
                        val download = it.download
                        val id = download.request.id
                        val status = when (download.state) {
                            Download.STATE_COMPLETED -> "completed"
                            Download.STATE_DOWNLOADING -> "downloading"
                            Download.STATE_FAILED -> "failed"
                            Download.STATE_REMOVING -> "removing"
                            Download.STATE_STOPPED -> "stopped"
                            else -> "queued"
                        }
                        val keySetId = prefs.getString("key_$id", null)
                        items.add(
                            mapOf(
                                "id" to id,
                                "localManifestPath" to download.request.uri.toString(),
                                "status" to status,
                                "keySetId" to keySetId,
                                "progressPercent" to download.percentDownloaded.toInt().coerceIn(0, 100),
                            ),
                        )
                    }
                }
                mainHandler.post { result.success(items) }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error("list_error", e.message, null)
                }
            }
        }
    }

    private fun handleRemoveDownload(call: MethodCall, result: MethodChannel.Result) {
        val id = call.argument<String>("id")
        if (id.isNullOrEmpty()) {
            result.error("invalid_args", "Thiếu mã bản tải để xóa.", null)
            return
        }

        executor.execute {
            try {
                val keySetBase64 = prefs.getString("key_$id", null)
                val licenseUrl = prefs.getString("lic_$id", null)
                if (!keySetBase64.isNullOrEmpty() && !licenseUrl.isNullOrEmpty()) {
                    val offlineLicenseHelper = OfflineLicenseHelper.newWidevineInstance(
                        licenseUrl,
                        false,
                        httpDataSourceFactory,
                        emptyMap(),
                        DrmSessionEventListener.EventDispatcher(),
                    )
                    try {
                        offlineLicenseHelper.releaseLicense(
                            Base64.decode(keySetBase64, Base64.DEFAULT),
                        )
                    } catch (_: Exception) {
                        // Local license removal should still proceed cleanly.
                    } finally {
                        offlineLicenseHelper.release()
                    }
                }
                prefs.edit().remove("key_$id").remove("lic_$id").apply()
                mainHandler.post {
                    downloadManager.removeDownload(id)
                    result.success(null)
                }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error("remove_error", e.message, null)
                }
            }
        }
    }

    private fun handleGetStorageBytes(result: MethodChannel.Result) {
        executor.execute {
            try {
                val cacheDir = File(context.filesDir, "media3_offline_cache")
                val totalBytes = sumDirectoryBytes(cacheDir)
                mainHandler.post { result.success(totalBytes) }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error("storage_error", e.message, null)
                }
            }
        }
    }

    private fun sumDirectoryBytes(dir: File): Long {
        if (!dir.exists()) return 0L
        if (dir.isFile) return dir.length()
        var total = 0L
        val children = dir.listFiles() ?: return 0L
        for (child in children) {
            total += if (child.isDirectory) sumDirectoryBytes(child) else child.length()
        }
        return total
    }

    private fun handlePauseDownload(call: MethodCall, result: MethodChannel.Result) {
        val id = call.argument<String>("id")
        if (id.isNullOrEmpty()) {
            result.error("invalid_args", "Thiếu mã bản tải để tạm dừng.", null)
            return
        }
        mainHandler.post {
            downloadManager.setStopReason(id, 1)
            result.success(null)
        }
    }

    private fun handleResumeDownload(call: MethodCall, result: MethodChannel.Result) {
        val id = call.argument<String>("id")
        if (id.isNullOrEmpty()) {
            result.error("invalid_args", "Thiếu mã bản tải để tiếp tục.", null)
            return
        }
        mainHandler.post {
            downloadManager.setStopReason(id, Download.STOP_REASON_NONE)
            downloadManager.resumeDownloads()
            ensureTickerStarted()
            result.success(null)
        }
    }
}
