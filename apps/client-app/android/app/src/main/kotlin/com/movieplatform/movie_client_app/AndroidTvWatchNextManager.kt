package com.movieplatform.movie_client_app

import android.app.UiModeManager
import android.content.Context
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.net.Uri
import android.os.Build
import androidx.tvprovider.media.tv.TvContractCompat
import androidx.tvprovider.media.tv.WatchNextProgram
import java.util.Locale

object AndroidTvWatchNextManager {

    private val PROJECTION = arrayOf(
        TvContractCompat.WatchNextPrograms._ID,
        TvContractCompat.WatchNextPrograms.COLUMN_INTERNAL_PROVIDER_ID,
    )

    fun isAndroidTv(context: Context): Boolean {
        val uiModeManager = context.getSystemService(Context.UI_MODE_SERVICE) as? UiModeManager
        return uiModeManager?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION ||
            context.packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
    }

    fun syncProgram(
        context: Context,
        internalProviderId: String,
        title: String,
        description: String?,
        posterArtUri: String?,
        lastPlaybackPositionMillis: Long,
        durationMillis: Long,
        intentUri: String,
        watchNextType: String?,
        contentType: String?,
        episodeTitle: String? = null,
        seasonNumber: Int? = null,
        episodeNumber: Int? = null,
        posterAspectRatio: String? = null,
    ): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        val appContext = context.applicationContext
        if (!isAndroidTv(appContext)) return false

        val cleanProviderId = internalProviderId.trim()
        val cleanTitle = title.trim()
        val cleanIntentUri = intentUri.trim()
        if (cleanProviderId.isEmpty() || cleanTitle.isEmpty() || cleanIntentUri.isEmpty()) {
            return false
        }

        val resolvedProgramType = when (contentType?.trim()?.lowercase(Locale.ROOT)) {
            "episode", "series", "tv_episode", "tv" -> TvContractCompat.WatchNextPrograms.TYPE_TV_EPISODE
            else -> TvContractCompat.WatchNextPrograms.TYPE_MOVIE
        }

        val resolvedWatchNextType = when (watchNextType?.trim()?.lowercase(Locale.ROOT)) {
            "next" -> TvContractCompat.WatchNextPrograms.WATCH_NEXT_TYPE_NEXT
            "new" -> TvContractCompat.WatchNextPrograms.WATCH_NEXT_TYPE_NEW
            "watchlist" -> TvContractCompat.WatchNextPrograms.WATCH_NEXT_TYPE_WATCHLIST
            else -> TvContractCompat.WatchNextPrograms.WATCH_NEXT_TYPE_CONTINUE
        }

        val builder = WatchNextProgram.Builder()
            .setType(resolvedProgramType)
            .setWatchNextType(resolvedWatchNextType)
            .setLastEngagementTimeUtcMillis(System.currentTimeMillis())
            .setTitle(cleanTitle)
            .setInternalProviderId(cleanProviderId)
            .setIntentUri(Uri.parse(cleanIntentUri))

        description?.trim()?.takeIf { it.isNotEmpty() }?.let {
            builder.setDescription(it)
        }

        val resolvedPosterAspectRatio = when (posterAspectRatio?.trim()?.lowercase(Locale.ROOT)) {
            "2:3" -> TvContractCompat.WatchNextPrograms.ASPECT_RATIO_2_3
            else -> TvContractCompat.WatchNextPrograms.ASPECT_RATIO_16_9
        }

        posterArtUri?.trim()?.takeIf { it.isNotEmpty() }?.let { rawArtwork ->
            val parsedArtwork = runCatching { Uri.parse(rawArtwork) }.getOrNull()
            if (parsedArtwork != null && !parsedArtwork.scheme.isNullOrBlank()) {
                builder.setPosterArtUri(parsedArtwork)
                builder.setPosterArtAspectRatio(resolvedPosterAspectRatio)
            }
        }

        val safeDuration = durationMillis.coerceAtLeast(0L).coerceAtMost(Int.MAX_VALUE.toLong()).toInt()
        val safePosition = lastPlaybackPositionMillis
            .coerceAtLeast(0L)
            .let { pos -> if (safeDuration > 0) pos.coerceAtMost(safeDuration.toLong()) else pos }
            .coerceAtMost(Int.MAX_VALUE.toLong())
            .toInt()

        if (safeDuration > 0) {
            builder.setDurationMillis(safeDuration)
            if (safePosition > 0) {
                builder.setLastPlaybackPositionMillis(safePosition)
            }
        }

        if (resolvedProgramType == TvContractCompat.WatchNextPrograms.TYPE_TV_EPISODE) {
            episodeTitle?.trim()?.takeIf { it.isNotEmpty() }?.let {
                builder.setEpisodeTitle(it)
            }
            if (seasonNumber != null && seasonNumber > 0) {
                builder.setSeasonNumber(seasonNumber)
            }
            if (episodeNumber != null && episodeNumber > 0) {
                builder.setEpisodeNumber(episodeNumber)
            }
        }

        val values = builder.build().toContentValues()
        return try {
            val resolver = appContext.contentResolver
            val existingIds = findExistingProgramIds(appContext, cleanProviderId)
            if (existingIds.isNotEmpty()) {
                val primaryId = existingIds.first()
                val updateUri = TvContractCompat.buildWatchNextProgramUri(primaryId)
                val updated = resolver.update(updateUri, values, null, null)
                for (duplicateId in existingIds.drop(1)) {
                    runCatching {
                        resolver.delete(
                            TvContractCompat.buildWatchNextProgramUri(duplicateId),
                            null,
                            null,
                        )
                    }
                }
                updated > 0
            } else {
                resolver.insert(TvContractCompat.WatchNextPrograms.CONTENT_URI, values) != null
            }
        } catch (_: SecurityException) {
            false
        } catch (_: IllegalArgumentException) {
            false
        } catch (_: UnsupportedOperationException) {
            false
        } catch (_: Exception) {
            false
        }
    }

    fun removeProgram(context: Context, internalProviderId: String): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        val appContext = context.applicationContext
        if (!isAndroidTv(appContext)) return false

        val cleanProviderId = internalProviderId.trim()
        if (cleanProviderId.isEmpty()) return false

        return try {
            val resolver = appContext.contentResolver
            val matchingIds = findExistingProgramIds(appContext, cleanProviderId)
            if (matchingIds.isEmpty()) return false
            var deletedCount = 0
            for (programId in matchingIds) {
                deletedCount += resolver.delete(
                    TvContractCompat.buildWatchNextProgramUri(programId),
                    null,
                    null,
                )
            }
            deletedCount > 0
        } catch (_: SecurityException) {
            false
        } catch (_: IllegalArgumentException) {
            false
        } catch (_: UnsupportedOperationException) {
            false
        } catch (_: Exception) {
            false
        }
    }

    private fun findExistingProgramIds(context: Context, internalProviderId: String): List<Long> {
        val matches = mutableListOf<Long>()
        val cursor = context.contentResolver.query(
            TvContractCompat.WatchNextPrograms.CONTENT_URI,
            PROJECTION,
            null,
            null,
            null,
        ) ?: return matches

        cursor.use {
            val idIdx = it.getColumnIndex(TvContractCompat.WatchNextPrograms._ID)
            val providerIdx = it.getColumnIndex(
                TvContractCompat.WatchNextPrograms.COLUMN_INTERNAL_PROVIDER_ID,
            )
            if (idIdx < 0 || providerIdx < 0) return matches
            while (it.moveToNext()) {
                if (it.getString(providerIdx) == internalProviderId) {
                    matches.add(it.getLong(idIdx))
                }
            }
        }
        return matches
    }
}
