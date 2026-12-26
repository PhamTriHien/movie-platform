package com.movieplatform.movie_client_app

import android.app.ForegroundServiceStartNotAllowedException
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.annotation.OptIn
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import androidx.media3.common.FlagSet
import androidx.media3.common.ForwardingPlayer
import androidx.media3.common.MediaMetadata
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DataSourceBitmapLoader
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.session.CacheBitmapLoader
import androidx.media3.session.DefaultMediaNotificationProvider
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import java.util.concurrent.CopyOnWriteArraySet

@OptIn(UnstableApi::class)
class Media3PlaybackService : MediaSessionService() {

    companion object {
        private const val SESSION_ID = "movie_platform_playback_session"
        private const val SESSION_ACTIVITY_REQUEST_CODE = 4201
        private const val FALLBACK_CHANNEL_ID = "movie_platform_playback_fallback"
        private const val FALLBACK_CHANNEL_NAME = "Phát video"
        private const val FALLBACK_NOTIFICATION_ID = 4202

        private val mainHandler = Handler(Looper.getMainLooper())

        @Volatile
        private var serviceInstance: Media3PlaybackService? = null

        @Volatile
        private var activePlayer: ExoPlayer? = null

        @Volatile
        private var mediaCommandListener: ((String) -> Unit)? = null

        @Volatile
        private var metadataTitle: String? = null

        @Volatile
        private var metadataSubtitle: String? = null

        @Volatile
        private var metadataArtworkUrl: String? = null

        @Volatile
        private var canGoNext: Boolean = false

        @Volatile
        private var canGoPrevious: Boolean = false

        fun setMediaCommandListener(listener: ((String) -> Unit)?) {
            mediaCommandListener = listener
        }

        private fun dispatchMediaCommand(command: String) {
            val listener = mediaCommandListener ?: return
            if (Looper.myLooper() == Looper.getMainLooper()) {
                listener.invoke(command)
            } else {
                mainHandler.post { mediaCommandListener?.invoke(command) }
            }
        }

        fun attachPlayer(context: Context, player: ExoPlayer) {
            val appContext = context.applicationContext
            runOnMain {
                activePlayer = player
                val instance = serviceInstance
                if (instance != null) {
                    instance.bindPlayer(player)
                } else {
                    startPlaybackServiceSafely(appContext)
                }
            }
        }

        fun detachPlayer(player: ExoPlayer) {
            runOnMain {
                if (activePlayer === player) {
                    activePlayer = null
                    metadataTitle = null
                    metadataSubtitle = null
                    metadataArtworkUrl = null
                    canGoNext = false
                    canGoPrevious = false
                    serviceInstance?.bindPlayer(null)
                }
            }
        }

        fun onPrimaryMediaLoaded(
            context: Context,
            player: ExoPlayer,
            title: String?,
            subtitle: String?,
            artworkUrl: String?,
        ) {
            val appContext = context.applicationContext
            runOnMain {
                activePlayer = player
                if (!title.isNullOrBlank()) {
                    metadataTitle = title.trim()
                }
                if (subtitle != null) {
                    metadataSubtitle = subtitle.trim().takeIf { it.isNotEmpty() }
                }
                if (artworkUrl != null) {
                    metadataArtworkUrl = artworkUrl.trim().takeIf { it.isNotEmpty() }
                }
                val instance = serviceInstance
                if (instance != null) {
                    instance.bindPlayer(player)
                    instance.notifyMetadataChanged()
                } else {
                    startPlaybackServiceSafely(appContext)
                }
            }
        }

        fun updateMetadata(
            context: Context,
            title: String?,
            subtitle: String?,
            artworkUrl: String?,
            canGoNext: Boolean?,
            canGoPrevious: Boolean?,
        ) {
            val appContext = context.applicationContext
            runOnMain {
                if (title != null) {
                    metadataTitle = title.trim().takeIf { it.isNotEmpty() }
                }
                if (subtitle != null) {
                    metadataSubtitle = subtitle.trim().takeIf { it.isNotEmpty() }
                }
                if (artworkUrl != null) {
                    metadataArtworkUrl = artworkUrl.trim().takeIf { it.isNotEmpty() }
                }
                if (canGoNext != null) {
                    this.canGoNext = canGoNext
                }
                if (canGoPrevious != null) {
                    this.canGoPrevious = canGoPrevious
                }

                val instance = serviceInstance
                val player = activePlayer
                if (instance != null) {
                    if (player != null) {
                        instance.bindPlayer(player)
                    }
                    instance.notifyMetadataChanged()
                } else if (player != null) {
                    startPlaybackServiceSafely(appContext)
                }
            }
        }

        private fun startPlaybackServiceSafely(appContext: Context) {
            val intent = Intent(appContext, Media3PlaybackService::class.java)
            val player = activePlayer
            val shouldStartForeground = player != null &&
                (player.isPlaying || (player.playWhenReady && player.playbackState != Player.STATE_IDLE))
            try {
                if (shouldStartForeground) {
                    ContextCompat.startForegroundService(appContext, intent)
                } else {
                    appContext.startService(intent)
                }
            } catch (e: IllegalStateException) {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                    e is ForegroundServiceStartNotAllowedException
                ) {
                    return
                }
            } catch (_: SecurityException) {
            }
        }

        private fun runOnMain(block: () -> Unit) {
            if (Looper.myLooper() == Looper.getMainLooper()) {
                block()
            } else {
                mainHandler.post(block)
            }
        }
    }

    private inner class PlaybackForwardingPlayer(
        val targetPlayer: ExoPlayer,
    ) : ForwardingPlayer(targetPlayer) {

        private val registeredListeners = CopyOnWriteArraySet<Player.Listener>()

        override fun addListener(listener: Player.Listener) {
            registeredListeners.add(listener)
            super.addListener(listener)
        }

        override fun removeListener(listener: Player.Listener) {
            registeredListeners.remove(listener)
            super.removeListener(listener)
        }

        override fun getMediaMetadata(): MediaMetadata {
            val base = super.getMediaMetadata()
            val title = metadataTitle
            val subtitle = metadataSubtitle
            val artwork = metadataArtworkUrl
            if (title == null && subtitle == null && artwork == null) {
                return base
            }
            val builder = base.buildUpon()
            if (title != null) {
                builder.setTitle(title)
                builder.setDisplayTitle(title)
            }
            if (subtitle != null) {
                builder.setSubtitle(subtitle)
                builder.setArtist(subtitle)
            }
            if (artwork != null) {
                try {
                    builder.setArtworkUri(Uri.parse(artwork))
                } catch (_: Exception) {
                }
            }
            return builder.build()
        }

        override fun getAvailableCommands(): Player.Commands {
            val builder = super.getAvailableCommands().buildUpon()
                .add(Player.COMMAND_PLAY_PAUSE)
                .add(Player.COMMAND_STOP)
                .add(Player.COMMAND_GET_METADATA)
                .add(Player.COMMAND_GET_CURRENT_MEDIA_ITEM)
            if (canGoNext) {
                builder.add(Player.COMMAND_SEEK_TO_NEXT)
                builder.add(Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM)
            } else {
                builder.remove(Player.COMMAND_SEEK_TO_NEXT)
                builder.remove(Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM)
            }
            if (canGoPrevious) {
                builder.add(Player.COMMAND_SEEK_TO_PREVIOUS)
                builder.add(Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM)
            } else {
                builder.remove(Player.COMMAND_SEEK_TO_PREVIOUS)
                builder.remove(Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM)
            }
            return builder.build()
        }

        override fun isCommandAvailable(command: Int): Boolean {
            return when (command) {
                Player.COMMAND_SEEK_TO_NEXT,
                Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM -> canGoNext
                Player.COMMAND_SEEK_TO_PREVIOUS,
                Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM -> canGoPrevious
                else -> super.isCommandAvailable(command)
            }
        }

        override fun hasNextMediaItem(): Boolean = canGoNext || super.hasNextMediaItem()

        override fun hasPreviousMediaItem(): Boolean = canGoPrevious || super.hasPreviousMediaItem()

        override fun play() {
            dispatchMediaCommand("play")
            super.play()
        }

        override fun pause() {
            dispatchMediaCommand("pause")
            super.pause()
        }

        override fun stop() {
            dispatchMediaCommand("stop")
            super.pause()
            stopPlaybackAndNotification()
        }

        override fun seekToNext() {
            if (canGoNext) {
                dispatchMediaCommand("next")
            } else {
                super.seekToNext()
            }
        }

        override fun seekToNextMediaItem() {
            if (canGoNext) {
                dispatchMediaCommand("next")
            } else {
                super.seekToNextMediaItem()
            }
        }

        override fun seekToPrevious() {
            if (canGoPrevious) {
                dispatchMediaCommand("previous")
            } else {
                super.seekToPrevious()
            }
        }

        override fun seekToPreviousMediaItem() {
            if (canGoPrevious) {
                dispatchMediaCommand("previous")
            } else {
                super.seekToPreviousMediaItem()
            }
        }

        fun notifyMetadataAndCommandsChanged() {
            val currentMetadata = mediaMetadata
            val currentCommands = availableCommands
            val events = Player.Events(
                FlagSet.Builder()
                    .addAll(
                        Player.EVENT_MEDIA_METADATA_CHANGED,
                        Player.EVENT_AVAILABLE_COMMANDS_CHANGED,
                    )
                    .build(),
            )
            for (listener in registeredListeners) {
                listener.onMediaMetadataChanged(currentMetadata)
                listener.onAvailableCommandsChanged(currentCommands)
                listener.onEvents(this, events)
            }
        }
    }

    private inner class PlaybackSessionCallback : MediaSession.Callback {
        override fun onConnect(
            session: MediaSession,
            controller: MediaSession.ControllerInfo,
        ): MediaSession.ConnectionResult {
            val playerCommands = MediaSession.ConnectionResult.DEFAULT_PLAYER_COMMANDS
                .buildUpon()
                .add(Player.COMMAND_PLAY_PAUSE)
                .add(Player.COMMAND_STOP)
                .add(Player.COMMAND_SEEK_TO_NEXT)
                .add(Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM)
                .add(Player.COMMAND_SEEK_TO_PREVIOUS)
                .add(Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM)
                .build()
            return MediaSession.ConnectionResult.AcceptedResultBuilder(session, controller)
                .setAvailablePlayerCommands(playerCommands)
                .build()
        }
    }

    private var mediaSession: MediaSession? = null
    private var forwardingPlayer: PlaybackForwardingPlayer? = null

    override fun onCreate() {
        super.onCreate()
        serviceInstance = this
        val notificationProvider = DefaultMediaNotificationProvider.Builder(this)
            .build()
            .apply {
                setSmallIcon(R.drawable.ic_notification_movie)
            }
        setMediaNotificationProvider(notificationProvider)
        activePlayer?.let { bindPlayer(it) }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val player = activePlayer
        if (player == null) {
            promoteMinimalForegroundAndStop(startId)
            return START_NOT_STICKY
        }
        bindPlayer(player)
        return super.onStartCommand(intent, flags, startId)
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? {
        if (mediaSession == null) {
            activePlayer?.let { bindPlayer(it) }
        }
        return mediaSession
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        val player = activePlayer
        if (player == null || !player.playWhenReady || player.playbackState == Player.STATE_ENDED) {
            stopSelf()
        }
    }

    override fun onDestroy() {
        if (serviceInstance === this) {
            serviceInstance = null
        }
        releaseSessionOnly()
        super.onDestroy()
    }

    private fun bindPlayer(player: ExoPlayer?) {
        if (player == null) {
            stopPlaybackAndNotification()
            return
        }
        val existingForwarder = forwardingPlayer
        val existingSession = mediaSession
        if (existingForwarder != null && existingForwarder.targetPlayer === player && existingSession != null) {
            existingForwarder.notifyMetadataAndCommandsChanged()
            return
        }

        val nextForwarder = PlaybackForwardingPlayer(player)
        forwardingPlayer = nextForwarder
        if (existingSession != null) {
            existingSession.player = nextForwarder
            nextForwarder.notifyMetadataAndCommandsChanged()
            return
        }

        val launchIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val sessionActivityPendingIntent = PendingIntent.getActivity(
            this,
            SESSION_ACTIVITY_REQUEST_CODE,
            launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val bitmapLoader = CacheBitmapLoader(
            DataSourceBitmapLoader.Builder(this)
                .setMaximumOutputDimension(512)
                .build(),
        )
        val created = MediaSession.Builder(this, nextForwarder)
            .setId(SESSION_ID)
            .setSessionActivity(sessionActivityPendingIntent)
            .setCallback(PlaybackSessionCallback())
            .setBitmapLoader(bitmapLoader)
            .build()
        mediaSession = created
        addSession(created)
        nextForwarder.notifyMetadataAndCommandsChanged()
    }

    private fun notifyMetadataChanged() {
        forwardingPlayer?.notifyMetadataAndCommandsChanged()
    }

    private fun ensureFallbackNotificationChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val manager = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            ?: return
        if (manager.getNotificationChannel(FALLBACK_CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            FALLBACK_CHANNEL_ID,
            FALLBACK_CHANNEL_NAME,
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            setShowBadge(false)
        }
        manager.createNotificationChannel(channel)
    }

    private fun promoteMinimalForegroundAndStop(startId: Int) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            ensureFallbackNotificationChannel()
            val notification = NotificationCompat.Builder(this, FALLBACK_CHANNEL_ID)
                .setSmallIcon(R.drawable.ic_notification_movie)
                .setContentTitle("Rạp Phim Trực Tuyến")
                .setPriority(NotificationCompat.PRIORITY_LOW)
                .setSilent(true)
                .build()
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    startForeground(
                        FALLBACK_NOTIFICATION_ID,
                        notification,
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK,
                    )
                } else {
                    startForeground(FALLBACK_NOTIFICATION_ID, notification)
                }
            } catch (_: Exception) {
            }
            try {
                ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
            } catch (_: Exception) {
            }
        }
        stopSelf(startId)
    }

    private fun stopPlaybackAndNotification() {
        releaseSessionOnly()
        try {
            ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        } catch (_: Exception) {
        }
        stopSelf()
    }

    private fun releaseSessionOnly() {
        val session = mediaSession
        mediaSession = null
        forwardingPlayer = null
        if (session != null) {
            try {
                removeSession(session)
            } catch (_: Exception) {
            }
            try {
                session.release()
            } catch (_: Exception) {
            }
        }
    }
}
