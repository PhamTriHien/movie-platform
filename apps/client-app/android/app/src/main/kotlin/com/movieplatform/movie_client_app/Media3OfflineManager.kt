package com.movieplatform.movie_client_app

import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.annotation.OptIn
import androidx.media3.common.Format
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.StreamKey
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.datasource.cache.SimpleCache
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.dash.DashUtil
import androidx.media3.exoplayer.drm.DrmSessionEventListener
import androidx.media3.exoplayer.drm.OfflineLicenseHelper
import androidx.media3.exoplayer.offline.Download
import androidx.media3.exoplayer.offline.DownloadHelper
import androidx.media3.exoplayer.offline.DownloadManager
import androidx.media3.exoplayer.offline.DownloadRequest
import androidx.media3.exoplayer.offline.DownloadService
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.nio.charset.StandardCharsets
import java.security.KeyStore
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.ExecutorService
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

@OptIn(UnstableApi::class)
class Media3OfflineManager(
    private val context: Context,
    messenger: BinaryMessenger,
    private val secureStorage: AndroidKeystoreStorage? = null,
) : MethodChannel.MethodCallHandler {

    companion object {
        private const val LEGACY_PREFS_NAME = "media3_offline_keys"
        private const val FALLBACK_ENC_PREFS_NAME = "media3_offline_keys_enc"
        private const val FALLBACK_KEY_ALIAS = "movie_platform_offline_drm_key_v1"
        private const val KEYSTORE_PROVIDER = "AndroidKeyStore"
        private const val TRANSFORMATION = "AES/GCM/NoPadding"
        private const val GCM_TAG_LENGTH_BITS = 128
        private const val SECURE_KEY_PREFIX = "media3_offline_key_"
        private const val SECURE_LIC_PREFIX = "media3_offline_lic_"
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val executor: ExecutorService
        get() = Media3DownloadService.getDownloadExecutor()
    private val legacyPrefs =
        context.getSharedPreferences(LEGACY_PREFS_NAME, Context.MODE_PRIVATE)
    private val fallbackEncPrefs =
        context.getSharedPreferences(FALLBACK_ENC_PREFS_NAME, Context.MODE_PRIVATE)
    private val keystoreLock = Any()

    val downloadCache: SimpleCache
        get() = Media3DownloadService.getDownloadCache(context)

    private val httpDataSourceFactory: DefaultHttpDataSource.Factory
        get() = Media3DownloadService.getHttpDataSourceFactory()

    private val methodChannel = MethodChannel(messenger, "com.movieplatform/media3_offline")
    private val eventChannel = EventChannel(messenger, "com.movieplatform/media3_offline_events")
    private val offlineStreamKeysByUri = ConcurrentHashMap<String, List<StreamKey>>()
    private var eventSink: EventChannel.EventSink? = null
    private var isTickerRunning = false

    fun getOfflineStreamKeys(manifestUrl: String): List<StreamKey> =
        offlineStreamKeysByUri[manifestUrl].orEmpty()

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

    private val downloadManagerListener = object : DownloadManager.Listener {
        override fun onDownloadChanged(
            downloadManager: DownloadManager,
            download: Download,
            finalException: Exception?,
        ) {
            if (download.request.streamKeys.isNotEmpty()) {
                offlineStreamKeysByUri[download.request.uri.toString()] = download.request.streamKeys
            }
            emitDownloadEvent(download)
            if (downloadManager.currentDownloads.isNotEmpty()) {
                ensureTickerStarted()
            }
        }

        override fun onDownloadRemoved(
            downloadManager: DownloadManager,
            download: Download,
        ) {
            offlineStreamKeysByUri.remove(download.request.uri.toString())
            emitEventMap(
                mapOf(
                    "id" to download.request.id,
                    "status" to "removing",
                    "progressPercent" to 0,
                    "bytesDownloaded" to 0L,
                    "contentLength" to -1L,
                ),
            )
            executor.execute {
                cleanupDownloadDiskArtifacts(download.request)
            }
        }
    }

    private val downloadManagerLazy = lazy {
        Media3DownloadService.ensureNotificationChannel(context)
        Media3DownloadService.getDownloadManager(context).apply {
            addListener(downloadManagerListener)
            resumeDownloads()
            executor.execute { preloadOfflineStreamKeys(this) }
        }
    }

    private val downloadManager: DownloadManager
        get() = downloadManagerLazy.value

    private fun preloadOfflineStreamKeys(manager: DownloadManager) {
        try {
            manager.downloadIndex.getDownloads().use { cursor ->
                while (cursor.moveToNext()) {
                    val req = cursor.download.request
                    if (req.streamKeys.isNotEmpty()) {
                        offlineStreamKeysByUri[req.uri.toString()] = req.streamKeys
                    }
                }
            }
        } catch (_: Exception) {
        }
    }

    init {
        methodChannel.setMethodCallHandler(this)
        eventChannel.setStreamHandler(object : EventChannel.StreamHandler {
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

    fun dispose() {
        eventSink = null
        isTickerRunning = false
        mainHandler.removeCallbacks(progressTicker)
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        if (downloadManagerLazy.isInitialized()) {
            try {
                downloadManagerLazy.value.removeListener(downloadManagerListener)
            } catch (_: Exception) {
            }
        }
    }

    private fun invokeSecureStorage(method: String, args: Map<String, Any?>): String? {
        val storage = secureStorage ?: return null
        var output: String? = null
        synchronized(keystoreLock) {
            storage.onMethodCall(
                MethodCall(method, args),
                object : MethodChannel.Result {
                    override fun success(result: Any?) {
                        output = result as? String
                    }

                    override fun error(errorCode: String, errorMessage: String?, errorDetails: Any?) {
                        output = null
                    }

                    override fun notImplemented() {
                        output = null
                    }
                },
            )
        }
        return output
    }

    private fun getOrCreateFallbackSecretKey(): SecretKey {
        val keyStore = KeyStore.getInstance(KEYSTORE_PROVIDER).apply { load(null) }
        val existing = keyStore.getKey(FALLBACK_KEY_ALIAS, null) as? SecretKey
        if (existing != null) {
            return existing
        }
        val keyGenerator = KeyGenerator.getInstance(
            KeyProperties.KEY_ALGORITHM_AES,
            KEYSTORE_PROVIDER,
        )
        val spec = KeyGenParameterSpec.Builder(
            FALLBACK_KEY_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build()
        keyGenerator.init(spec)
        return keyGenerator.generateKey()
    }

    private fun writeSecureValue(secureKey: String, legacyKey: String, value: String) {
        if (secureStorage != null) {
            invokeSecureStorage("write", mapOf("key" to secureKey, "value" to value))
        } else {
            synchronized(keystoreLock) {
                val cipher = Cipher.getInstance(TRANSFORMATION)
                cipher.init(Cipher.ENCRYPT_MODE, getOrCreateFallbackSecretKey())
                val ivEncoded = Base64.encodeToString(cipher.iv, Base64.NO_WRAP)
                val dataEncoded = Base64.encodeToString(
                    cipher.doFinal(value.toByteArray(StandardCharsets.UTF_8)),
                    Base64.NO_WRAP,
                )
                fallbackEncPrefs.edit().putString(secureKey, "$ivEncoded:$dataEncoded").apply()
            }
        }
        if (legacyPrefs.contains(legacyKey)) {
            legacyPrefs.edit().remove(legacyKey).apply()
        }
    }

    private fun readSecureValue(secureKey: String, legacyKey: String): String? {
        val stored = if (secureStorage != null) {
            invokeSecureStorage("read", mapOf("key" to secureKey))
        } else {
            synchronized(keystoreLock) {
                val encoded = fallbackEncPrefs.getString(secureKey, null) ?: return@synchronized null
                val parts = encoded.split(":")
                if (parts.size != 2) return@synchronized null
                try {
                    val iv = Base64.decode(parts[0], Base64.NO_WRAP)
                    val cipherBytes = Base64.decode(parts[1], Base64.NO_WRAP)
                    val cipher = Cipher.getInstance(TRANSFORMATION)
                    cipher.init(
                        Cipher.DECRYPT_MODE,
                        getOrCreateFallbackSecretKey(),
                        GCMParameterSpec(GCM_TAG_LENGTH_BITS, iv),
                    )
                    String(cipher.doFinal(cipherBytes), StandardCharsets.UTF_8)
                } catch (_: Exception) {
                    null
                }
            }
        }
        if (!stored.isNullOrEmpty()) {
            return stored
        }

        val legacy = legacyPrefs.getString(legacyKey, null)
        if (!legacy.isNullOrEmpty()) {
            try {
                writeSecureValue(secureKey, legacyKey, legacy)
            } catch (_: Exception) {
            }
            return legacy
        }
        return null
    }

    private fun deleteSecureValue(secureKey: String, legacyKey: String) {
        if (secureStorage != null) {
            invokeSecureStorage("delete", mapOf("key" to secureKey))
        } else {
            fallbackEncPrefs.edit().remove(secureKey).apply()
        }
        if (legacyPrefs.contains(legacyKey)) {
            legacyPrefs.edit().remove(legacyKey).apply()
        }
    }

    private fun cleanupDownloadDiskArtifacts(request: DownloadRequest) {
        try {
            val cacheKey = request.customCacheKey
            if (!cacheKey.isNullOrEmpty()) {
                downloadCache.removeResource(cacheKey)
            }
            downloadCache.removeResource(request.uri.toString())
        } catch (_: Exception) {
        }

        try {
            if (request.uri.scheme == "file") {
                val filePath = request.uri.path
                if (!filePath.isNullOrEmpty()) {
                    val target = File(filePath).canonicalFile
                    val appFiles = context.filesDir.canonicalFile
                    val appCache = context.cacheDir.canonicalFile
                    val isInsideAppStorage =
                        target.path.startsWith(appFiles.path + File.separator) ||
                            target.path.startsWith(appCache.path + File.separator)
                    if (isInsideAppStorage && target.exists()) {
                        target.deleteRecursively()
                    }
                }
            }
        } catch (_: Exception) {
        }

        try {
            val cacheDir = Media3DownloadService.getCacheDirectory(context)
            pruneEmptySubdirectories(cacheDir, keepRoot = true)
        } catch (_: Exception) {
        }
    }

    private fun pruneEmptySubdirectories(dir: File, keepRoot: Boolean) {
        if (!dir.exists() || !dir.isDirectory) return
        val children = dir.listFiles() ?: return
        for (child in children) {
            if (child.isDirectory) {
                pruneEmptySubdirectories(child, keepRoot = false)
            }
        }
        if (!keepRoot && dir.listFiles()?.isEmpty() == true) {
            dir.delete()
        }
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
            "purgeExpired" -> handlePurgeExpired(call, result)
            "getStorageBytes" -> handleGetStorageBytes(result)
            "pauseDownload" -> handlePauseDownload(call, result)
            "resumeDownload" -> handleResumeDownload(call, result)
            "setWifiOnly" -> handleSetWifiOnly(call, result)
            else -> result.notImplemented()
        }
    }

    private fun dispatchAddDownload(request: DownloadRequest) {
        downloadManager
        try {
            DownloadService.sendAddDownload(
                context,
                Media3DownloadService::class.java,
                request,
                false,
            )
        } catch (_: Exception) {
            downloadManager.addDownload(request)
            downloadManager.resumeDownloads()
        }
    }

    private fun dispatchRemoveDownload(id: String) {
        downloadManager
        try {
            DownloadService.sendRemoveDownload(
                context,
                Media3DownloadService::class.java,
                id,
                false,
            )
        } catch (_: Exception) {
            downloadManager.removeDownload(id)
        }
    }

    private fun dispatchSetStopReason(id: String, stopReason: Int) {
        downloadManager
        try {
            DownloadService.sendSetStopReason(
                context,
                Media3DownloadService::class.java,
                id,
                stopReason,
                false,
            )
        } catch (_: Exception) {
            downloadManager.setStopReason(id, stopReason)
        }
    }

    private fun dispatchResumeDownloads() {
        downloadManager
        try {
            DownloadService.sendResumeDownloads(
                context,
                Media3DownloadService::class.java,
                false,
            )
        } catch (_: Exception) {
            downloadManager.resumeDownloads()
        }
    }

    private fun handleEnqueueDownload(call: MethodCall, result: MethodChannel.Result) {
        val id = call.argument<String>("id")
        val manifestUrl = call.argument<String>("manifestUrl")
        val title = call.argument<String>("title") ?: ""
        val streamType = call.argument<String>("streamType")?.lowercase()
        val drmLicenseUrl = call.argument<String>("drmLicenseUrl")
        val drmToken = call.argument<String>("drmToken")
        val maxHeight = (call.argument<Number>("maxHeight"))?.toInt()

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
                            writeSecureValue(
                                "$SECURE_KEY_PREFIX$id",
                                "key_$id",
                                keySetBase64,
                            )
                            writeSecureValue(
                                "$SECURE_LIC_PREFIX$id",
                                "lic_$id",
                                drmLicenseUrl,
                            )
                        }
                    } finally {
                        offlineLicenseHelper.release()
                    }
                }

                val lowerUrl = manifestUrl.lowercase()
                val isAdaptive = streamType == "dash" ||
                    streamType == "hls" ||
                    lowerUrl.contains(".mpd") ||
                    lowerUrl.contains(".m3u8")
                val request = if (maxHeight != null && maxHeight > 0 && isAdaptive) {
                    buildQualityCappedDownloadRequest(
                        id = id,
                        manifestUri = manifestUri,
                        title = title,
                        streamType = streamType,
                        maxHeight = maxHeight,
                        keySetBytes = keySetBytes,
                    ) ?: buildRawDownloadRequest(
                        id = id,
                        manifestUri = manifestUri,
                        title = title,
                        streamType = streamType,
                        keySetBytes = keySetBytes,
                    )
                } else {
                    buildRawDownloadRequest(
                        id = id,
                        manifestUri = manifestUri,
                        title = title,
                        streamType = streamType,
                        keySetBytes = keySetBytes,
                    )
                }
                if (request.streamKeys.isNotEmpty()) {
                    offlineStreamKeysByUri[request.uri.toString()] = request.streamKeys
                }

                mainHandler.post {
                    dispatchAddDownload(request)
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

    private fun buildRawDownloadRequest(
        id: String,
        manifestUri: Uri,
        title: String,
        streamType: String?,
        keySetBytes: ByteArray?,
    ): DownloadRequest {
        val requestBuilder = DownloadRequest.Builder(id, manifestUri)
            .setData(title.toByteArray(Charsets.UTF_8))
        when (streamType) {
            "dash" -> requestBuilder.setMimeType(MimeTypes.APPLICATION_MPD)
            "hls" -> requestBuilder.setMimeType(MimeTypes.APPLICATION_M3U8)
        }
        if (keySetBytes != null) {
            requestBuilder.setKeySetId(keySetBytes)
        }
        return requestBuilder.build()
    }

    private fun buildQualityCappedDownloadRequest(
        id: String,
        manifestUri: Uri,
        title: String,
        streamType: String?,
        maxHeight: Int,
        keySetBytes: ByteArray?,
    ): DownloadRequest? {
        val mediaItemBuilder = MediaItem.Builder().setUri(manifestUri)
        val lowerUrl = manifestUri.toString().lowercase()
        if (streamType == "dash" || lowerUrl.contains(".mpd")) {
            mediaItemBuilder.setMimeType(MimeTypes.APPLICATION_MPD)
        } else if (streamType == "hls" || lowerUrl.contains(".m3u8")) {
            mediaItemBuilder.setMimeType(MimeTypes.APPLICATION_M3U8)
        }
        val trackParams = DownloadHelper.DEFAULT_TRACK_SELECTOR_PARAMETERS
            .buildUpon()
            .setMaxVideoSize(Int.MAX_VALUE, maxHeight)
            .build()
        val helper = DownloadHelper.Factory()
            .setDataSourceFactory(httpDataSourceFactory)
            .setRenderersFactory(DefaultRenderersFactory(context))
            .setTrackSelectionParameters(trackParams)
            .create(mediaItemBuilder.build())

        val latch = CountDownLatch(1)
        val released = AtomicBoolean(false)
        val preparedRequestRef = AtomicReference<DownloadRequest?>(null)

        fun releaseOnce() {
            if (released.compareAndSet(false, true)) {
                try {
                    helper.release()
                } catch (_: Exception) {
                }
            }
        }

        mainHandler.post {
            if (released.get()) {
                latch.countDown()
                return@post
            }
            try {
                helper.prepare(object : DownloadHelper.Callback {
                    override fun onPrepared(
                        preparedHelper: DownloadHelper,
                        tracksInfoAvailable: Boolean,
                    ) {
                        try {
                            if (tracksInfoAvailable && preparedHelper.periodCount > 0) {
                                for (periodIndex in 0 until preparedHelper.periodCount) {
                                    preparedHelper.replaceTrackSelections(periodIndex, trackParams)
                                }
                                val built = preparedHelper.getDownloadRequest(
                                    id,
                                    title.toByteArray(Charsets.UTF_8),
                                )
                                preparedRequestRef.set(
                                    if (keySetBytes != null) built.copyWithKeySetId(keySetBytes) else built,
                                )
                            }
                        } catch (_: Exception) {
                            preparedRequestRef.set(null)
                        } finally {
                            releaseOnce()
                            latch.countDown()
                        }
                    }

                    override fun onPrepareError(preparedHelper: DownloadHelper, e: IOException) {
                        preparedRequestRef.set(null)
                        releaseOnce()
                        latch.countDown()
                    }
                })
            } catch (_: Exception) {
                preparedRequestRef.set(null)
                releaseOnce()
                latch.countDown()
            }
        }

        val completed = try {
            latch.await(15L, TimeUnit.SECONDS)
        } catch (_: InterruptedException) {
            Thread.currentThread().interrupt()
            false
        }
        if (!completed) {
            mainHandler.post { releaseOnce() }
            return null
        }
        return preparedRequestRef.get()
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
        val released = AtomicBoolean(false)
        val prepareFailure = AtomicReference<Throwable?>(null)
        val formatRef = AtomicReference<Format?>(null)

        fun releaseOnce() {
            if (released.compareAndSet(false, true)) {
                try {
                    helper.release()
                } catch (_: Exception) {
                }
            }
        }

        mainHandler.post {
            if (released.get()) {
                latch.countDown()
                return@post
            }
            try {
                helper.prepare(object : DownloadHelper.Callback {
                    override fun onPrepared(
                        preparedHelper: DownloadHelper,
                        tracksInfoAvailable: Boolean,
                    ) {
                        try {
                            if (tracksInfoAvailable) {
                                outer@ for (periodIndex in 0 until preparedHelper.periodCount) {
                                    val trackGroups = preparedHelper.getTrackGroups(periodIndex)
                                    for (g in 0 until trackGroups.length) {
                                        val group = trackGroups[g]
                                        for (t in 0 until group.length) {
                                            val format = group.getFormat(t)
                                            if (format.drmInitData != null) {
                                                formatRef.set(format)
                                                break@outer
                                            }
                                        }
                                    }
                                }
                            }
                        } catch (e: Exception) {
                            prepareFailure.set(e)
                        } finally {
                            releaseOnce()
                            latch.countDown()
                        }
                    }

                    override fun onPrepareError(preparedHelper: DownloadHelper, e: IOException) {
                        prepareFailure.set(e)
                        releaseOnce()
                        latch.countDown()
                    }
                })
            } catch (e: Exception) {
                prepareFailure.set(e)
                releaseOnce()
                latch.countDown()
            }
        }

        val completed = try {
            latch.await(15L, TimeUnit.SECONDS)
        } catch (e: InterruptedException) {
            Thread.currentThread().interrupt()
            mainHandler.post { releaseOnce() }
            throw IOException("Quá trình chuẩn bị DRM bị gián đoạn.", e)
        }
        if (!completed) {
            mainHandler.post { releaseOnce() }
            throw IOException("Hết thời gian chờ chuẩn bị thông tin DRM (15 giây).")
        }
        prepareFailure.get()?.let { failure ->
            if (failure is IOException) {
                throw failure
            }
            throw IOException(failure.message ?: "Không thể chuẩn bị thông tin DRM.", failure)
        }
        return formatRef.get()
    }

    private fun handleListDownloads(result: MethodChannel.Result) {
        executor.execute {
            try {
                val items = mutableListOf<Map<String, Any?>>()
                val cursor = downloadManager.downloadIndex.getDownloads()
                cursor.use {
                    while (it.moveToNext()) {
                        val download = it.download
                        if (download.request.streamKeys.isNotEmpty()) {
                            offlineStreamKeysByUri[download.request.uri.toString()] =
                                download.request.streamKeys
                        }
                        val id = download.request.id
                        val status = mapDownloadState(download.state)
                        val keySetId = readSecureValue("$SECURE_KEY_PREFIX$id", "key_$id")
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

    private fun releaseAndPurgeDownloadOnWorker(id: String) {
        val keySetBase64 = readSecureValue("$SECURE_KEY_PREFIX$id", "key_$id")
        val licenseUrl = readSecureValue("$SECURE_LIC_PREFIX$id", "lic_$id")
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
            } finally {
                offlineLicenseHelper.release()
            }
        }
        deleteSecureValue("$SECURE_KEY_PREFIX$id", "key_$id")
        deleteSecureValue("$SECURE_LIC_PREFIX$id", "lic_$id")

        val existing = try {
            downloadManager.downloadIndex.getDownload(id)
        } catch (_: Exception) {
            null
        }
        if (existing != null) {
            cleanupDownloadDiskArtifacts(existing.request)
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
                releaseAndPurgeDownloadOnWorker(id)
                mainHandler.post {
                    dispatchRemoveDownload(id)
                    result.success(null)
                }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error("remove_error", e.message, null)
                }
            }
        }
    }

    private fun handlePurgeExpired(call: MethodCall, result: MethodChannel.Result) {
        val rawIds = call.argument<List<*>>("ids") ?: emptyList<Any>()
        val ids = rawIds.mapNotNull { (it as? String)?.trim()?.takeIf { value -> value.isNotEmpty() } }
        executor.execute {
            try {
                for (id in ids) {
                    releaseAndPurgeDownloadOnWorker(id)
                }
                mainHandler.post {
                    for (id in ids) {
                        dispatchRemoveDownload(id)
                    }
                    result.success(ids.size)
                }
            } catch (e: Exception) {
                mainHandler.post {
                    result.error("purge_error", e.message, null)
                }
            }
        }
    }

    private fun handleGetStorageBytes(result: MethodChannel.Result) {
        executor.execute {
            try {
                val cacheDir = Media3DownloadService.getCacheDirectory(context)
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
            dispatchSetStopReason(id, 1)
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
            dispatchSetStopReason(id, Download.STOP_REASON_NONE)
            dispatchResumeDownloads()
            ensureTickerStarted()
            result.success(null)
        }
    }

    private fun handleSetWifiOnly(call: MethodCall, result: MethodChannel.Result) {
        val enabled = (call.arguments as? Boolean)
            ?: call.argument<Boolean>("enabled")
            ?: false
        try {
            Media3DownloadService.setWifiOnly(context, enabled)
            result.success(true)
        } catch (e: Exception) {
            result.error(
                "wifi_only_error",
                e.message ?: "Không thể cập nhật chế độ chỉ tải qua Wi-Fi.",
                null,
            )
        }
    }
}
