package com.movieplatform.movie_client_app

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.annotation.OptIn
import androidx.media3.common.util.UnstableApi
import androidx.media3.database.StandaloneDatabaseProvider
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.datasource.cache.NoOpCacheEvictor
import androidx.media3.datasource.cache.SimpleCache
import androidx.media3.exoplayer.offline.Download
import androidx.media3.exoplayer.offline.DownloadManager
import androidx.media3.exoplayer.offline.DownloadNotificationHelper
import androidx.media3.exoplayer.offline.DownloadService
import androidx.media3.exoplayer.scheduler.PlatformScheduler
import androidx.media3.exoplayer.scheduler.Requirements
import androidx.media3.exoplayer.scheduler.Scheduler
import java.io.File
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

@OptIn(UnstableApi::class)
class Media3DownloadService : DownloadService(
    FOREGROUND_NOTIFICATION_ID,
    DEFAULT_FOREGROUND_NOTIFICATION_UPDATE_INTERVAL,
) {

    companion object {
        const val CHANNEL_ID = "movie_platform_downloads"
        private const val CHANNEL_NAME = "Tải xuống ngoại tuyến"
        private const val CHANNEL_DESCRIPTION = "Hiển thị tiến trình tải phim ngoại tuyến"
        private const val FOREGROUND_NOTIFICATION_ID = 4102
        private const val JOB_ID = 4103
        private const val CACHE_DIR_NAME = "media3_offline_cache"
        private const val PREFS_NAME = "media3_download_settings"
        private const val KEY_WIFI_ONLY = "wifi_only"

        @Volatile
        private var databaseProvider: StandaloneDatabaseProvider? = null

        @Volatile
        private var downloadCache: SimpleCache? = null

        @Volatile
        private var downloadManager: DownloadManager? = null

        @Volatile
        private var httpDataSourceFactory: DefaultHttpDataSource.Factory? = null

        @Volatile
        private var downloadExecutor: ExecutorService? = null

        fun getCacheDirectory(context: Context): File =
            File(context.applicationContext.filesDir, CACHE_DIR_NAME)

        @Synchronized
        fun getDatabaseProvider(context: Context): StandaloneDatabaseProvider {
            return databaseProvider ?: StandaloneDatabaseProvider(context.applicationContext).also {
                databaseProvider = it
            }
        }

        @Synchronized
        fun getDownloadCache(context: Context): SimpleCache {
            return downloadCache ?: SimpleCache(
                getCacheDirectory(context),
                NoOpCacheEvictor(),
                getDatabaseProvider(context),
            ).also {
                downloadCache = it
            }
        }

        @Synchronized
        fun getHttpDataSourceFactory(): DefaultHttpDataSource.Factory {
            return httpDataSourceFactory ?: DefaultHttpDataSource.Factory()
                .setAllowCrossProtocolRedirects(true)
                .also { httpDataSourceFactory = it }
        }

        @Synchronized
        fun getDownloadExecutor(): ExecutorService {
            return downloadExecutor ?: Executors.newFixedThreadPool(4).also {
                downloadExecutor = it
            }
        }

        fun isWifiOnly(context: Context): Boolean {
            return context.applicationContext
                .getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .getBoolean(KEY_WIFI_ONLY, false)
        }

        private fun buildRequirements(wifiOnly: Boolean): Requirements =
            if (wifiOnly) {
                Requirements(Requirements.NETWORK_UNMETERED)
            } else {
                Requirements(Requirements.NETWORK)
            }

        fun setWifiOnly(context: Context, enabled: Boolean) {
            val appContext = context.applicationContext
            appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit()
                .putBoolean(KEY_WIFI_ONLY, enabled)
                .apply()
            val requirements = buildRequirements(enabled)
            getDownloadManager(appContext).requirements = requirements
            try {
                DownloadService.sendSetRequirements(
                    appContext,
                    Media3DownloadService::class.java,
                    requirements,
                    false,
                )
            } catch (_: Exception) {
            }
        }

        @Synchronized
        fun getDownloadManager(context: Context): DownloadManager {
            return downloadManager ?: DownloadManager(
                context.applicationContext,
                getDatabaseProvider(context),
                getDownloadCache(context),
                getHttpDataSourceFactory(),
                getDownloadExecutor(),
            ).apply {
                maxParallelDownloads = 2
                requirements = buildRequirements(isWifiOnly(context))
            }.also {
                downloadManager = it
            }
        }

        fun ensureNotificationChannel(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                ?: return
            if (manager.getNotificationChannel(CHANNEL_ID) != null) return
            val channel = NotificationChannel(
                CHANNEL_ID,
                CHANNEL_NAME,
                NotificationManager.IMPORTANCE_LOW,
            ).apply {
                description = CHANNEL_DESCRIPTION
                setShowBadge(false)
            }
            manager.createNotificationChannel(channel)
        }
    }

    private lateinit var notificationHelper: DownloadNotificationHelper

    override fun onCreate() {
        ensureNotificationChannel(this)
        notificationHelper = DownloadNotificationHelper(this, CHANNEL_ID)
        super.onCreate()
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        try {
            downloadManager.pauseDownloads()
        } catch (_: Exception) {
        }
        stopSelf(startId)
    }

    override fun getDownloadManager(): DownloadManager =
        Media3DownloadService.getDownloadManager(applicationContext)

    @SuppressLint("MissingPermission")
    override fun getScheduler(): Scheduler = PlatformScheduler(this, JOB_ID)

    override fun getForegroundNotification(
        downloads: MutableList<Download>,
        notMetRequirements: Int,
    ): Notification {
        val launchIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val contentIntent = PendingIntent.getActivity(
            this,
            FOREGROUND_NOTIFICATION_ID,
            launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        return notificationHelper.buildProgressNotification(
            this,
            android.R.drawable.stat_sys_download,
            contentIntent,
            null,
            downloads,
            notMetRequirements,
        )
    }
}
