part of 'watch_view_model.dart';

extension WatchViewModelPlaybackLifecycle on WatchViewModel {
  Future<void> _loadOffline(String id, {int? expectedEpoch}) async {
    _loadedMediaEpisodeId = null;
    _autoSkippedIntroEpisodeId = null;
    _autoSkippedRecapEpisodeId = null;
    _autoSkippedOutroEpisodeId = null;
    _suppressAutoOutroForCurrentEpisode = false;
    _autoNextTriggeredFromOutro = false;
    _mediaSessionClearedByStop = false;
    subtitleAutoSyncMessage = null;
    _appliedPreferredAudioForEpisode = false;
    _clearTrickplayState();
    concurrentLimitReached = false;
    activeConcurrentSessions = const [];
    final record = await _offlineRepository.getLocalDownloadById(id);
    if (_disposed ||
        (expectedEpoch != null && expectedEpoch != _playbackEpoch)) {
      return;
    }
    if (record == null) {
      throw StateError('Không tìm thấy bản tải ngoại tuyến.');
    }
    offlineRecord = record;
    _clearSecondarySubtitleState();
    _clearPrimarySubtitleCues();
    abLoopStart = null;
    abLoopEnd = null;
    _isLoopSeeking = false;
    subtitleDelaySeconds = _savedDelaySecondsForEpisode(record.episodeId);

    final prevVault = _vaultSession;
    _vaultSession = null;
    await prevVault?.close();
    if (_disposed ||
        (expectedEpoch != null && expectedEpoch != _playbackEpoch)) {
      return;
    }

    final prepared = await _offlineRepository.prepareOfflinePlayback(record);
    if (_disposed ||
        (expectedEpoch != null && expectedEpoch != _playbackEpoch)) {
      await prepared.vaultSession?.close();
      return;
    }
    final staleVault = _vaultSession;
    _vaultSession = prepared.vaultSession;
    if (staleVault != null && !identical(staleVault, prepared.vaultSession)) {
      await staleVault.close();
    }
    final localResume =
        await _playbackRepository.getLocalResumeSeconds(record.episodeId);
    if (_disposed ||
        (expectedEpoch != null && expectedEpoch != _playbackEpoch)) {
      return;
    }
    final int? overrideInitialResume = (!_hasConsumedInitialResume &&
            initialResumeSeconds != null &&
            initialResumeSeconds! > 0)
        ? initialResumeSeconds
        : null;
    if (overrideInitialResume != null) {
      _hasConsumedInitialResume = true;
    }
    final resumeSeconds = overrideInitialResume ?? localResume;

    SubtitleTrack? offlineSub;
    final localSubPath = prepared.localSubtitlePath?.trim();
    if (localSubPath != null && localSubPath.isNotEmpty) {
      final lower = localSubPath.toLowerCase();
      final fmt = lower.endsWith('.srt')
          ? 'srt'
          : (lower.endsWith('.ass') || lower.endsWith('.ssa'))
              ? 'ass'
              : 'vtt';
      offlineSub = SubtitleTrack(
        id: 'offline-sub-${record.episodeId}',
        languageCode: (prepared.subtitleLanguage?.trim().isNotEmpty ?? false)
            ? prepared.subtitleLanguage!.trim()
            : 'vi',
        label: (prepared.subtitleLabel?.trim().isNotEmpty ?? false)
            ? prepared.subtitleLabel!.trim()
            : 'Phụ đề ngoại tuyến',
        format: fmt,
        url: localSubPath,
        isDefault: true,
      );
      externalSubtitles = [offlineSub];
      selectedSubtitle = subtitlesEnabled ? offlineSub : null;
    } else {
      externalSubtitles = [];
      selectedSubtitle = null;
    }

    _pendingResumePosition = Duration(seconds: resumeSeconds);
    _appliedDefaultQualityForEpisode = false;
    await _playerEngine.load(
      PlayerMediaSource(
        uri: prepared.uri,
        streamType: prepared.streamType,
        drmLicenseUrl: prepared.drmLicenseUrl,
        drmToken: prepared.drmToken,
        isOffline: true,
        offlineKeySetId: prepared.offlineKeySetId,
        subtitles: (subtitlesEnabled && offlineSub != null)
            ? [offlineSub]
            : const [],
        initialPosition: Duration(seconds: resumeSeconds),
        title: record.titleName,
        subtitle: record.episodeTitle.trim().isNotEmpty
            ? record.episodeTitle.trim()
            : null,
        artworkUrl: record.posterUrl != null && record.posterUrl!.trim().isNotEmpty
            ? _resolvePlayableUrl(record.posterUrl!)
            : null,
      ),
    );
    if (_disposed ||
        (expectedEpoch != null && expectedEpoch != _playbackEpoch)) {
      return;
    }
    if (subtitlesEnabled && offlineSub != null) {
      await _playerEngine.addExternalSubtitle(offlineSub);
      if (_disposed ||
          (expectedEpoch != null && expectedEpoch != _playbackEpoch)) {
        return;
      }
      if (subtitleDelaySeconds.abs() >= 0.01) {
        await _playerEngine.setSubtitleDelay(subtitleDelaySeconds);
      }
      unawaited(_loadPrimarySubtitleCues(offlineSub));
    }
    _loadedMediaEpisodeId = record.episodeId;
    unawaited(
      momentsController.loadForEpisode(
        episodeId: record.episodeId,
        titleSlug: record.titleSlug,
      ),
    );
    _syncWindowMediaAndPipState(forceMetadata: true);
    _broadcastSelfPlaybackState(force: true);
  }

  Future<void> _loadOnline({int? expectedEpoch}) async {
    final titleDetail = await _catalogRepository.fetchTitleDetail(slug);
    if (_disposed ||
        (expectedEpoch != null && expectedEpoch != _playbackEpoch)) {
      return;
    }
    detail = titleDetail;
    if (profileRepository?.activeProfile.isKids == true &&
        !isKidsSafeTitle(titleDetail)) {
      kidsRestrictedMessage = 'Nội dung này không phù hợp với Hồ sơ Trẻ em.';
      await _playerEngine.pause();
      _notifyStateChanged();
      return;
    }
    kidsRestrictedMessage = null;
    unawaited(_initOnlineCommunityAndStatus(titleDetail));
    unawaited(_loadCoinContext(titleDetail.slug));

    final episodes = titleDetail.allEpisodes;
    if (episodes.isEmpty) {
      throw StateError('Phim hiện chưa có tập khả dụng.');
    }

    final targetEpisode = episodes.firstWhere(
      (e) => e.id == initialEpisodeId,
      orElse: () => episodes.first,
    );

    await switchEpisode(targetEpisode);
  }

  PlaybackSource? _pickNextBackupSource() {
    final session = activeSession;
    if (session == null || offlineRecord != null || _isAutoFailingOver) {
      return null;
    }
    final currentId = selectedSourceId;
    for (final src in session.sources) {
      if (src.id.isEmpty ||
          src.id == currentId ||
          _failedSourceIdsForEpisode.contains(src.id)) {
        continue;
      }
      if (src.manifestUrl.trim().isNotEmpty ||
          src.directManifestUrl.trim().isNotEmpty) {
        return src;
      }
    }
    return null;
  }

  Future<void> _performAutoFailover(
    String backupSourceId,
    int expectedEpoch,
  ) async {
    try {
      if (_disposed || expectedEpoch != _playbackEpoch) return;
      await switchServer(backupSourceId, fromFailover: true);
    } finally {
      _isAutoFailingOver = false;
    }
  }

  Future<void> switchEpisode(
    EpisodeItem episode, {
    bool forceTakeover = false,
    bool markPreviousCompleted = false,
  }) async {
    final epoch = ++_playbackEpoch;
    cancelAutoNext();
    _failedSourceIdsForEpisode.clear();
    _isAutoFailingOver = false;
    _prewarmedNextForEpisodeId = null;
    _autoSkippedIntroEpisodeId = null;
    _autoSkippedRecapEpisodeId = null;
    _autoSkippedOutroEpisodeId = null;
    _suppressAutoOutroForCurrentEpisode = false;
    _autoNextTriggeredFromOutro = false;
    _mediaSessionClearedByStop = false;
    subtitleAutoSyncMessage = null;
    _appliedPreferredAudioForEpisode = false;
    _speedBeforeTemporaryBoost = null;
    speakerVoiceOverrides.clear();
    detectedDubSpeakers = const <DetectedDubSpeaker>[];
    _clearTrickplayState();
    concurrentLimitReached = false;
    activeConcurrentSessions = const [];
    final previousEpisode = ((_loadedMediaEpisodeId != null &&
                currentEpisode != null &&
                _loadedMediaEpisodeId == currentEpisode!.id) ||
            (markPreviousCompleted && currentEpisode != null))
        ? currentEpisode
        : null;
    if (previousEpisode != null) {
      await _saveLocalProgress(
        forceCompleted: markPreviousCompleted,
        episodeOverride: previousEpisode,
      );
      if (_disposed || epoch != _playbackEpoch) return;
    }
    _loadedMediaEpisodeId = null;
    _pendingResumePosition = null;
    await _releaseActiveResources();
    if (_disposed || epoch != _playbackEpoch) return;
    currentEpisode = episode;
    selectedSourceId = null;
    _cancelBackendAiSubtitleJob();
    _discoveredSubtitles = [];
    externalSubtitles = [];
    _clearSecondarySubtitleState();
    _clearPrimarySubtitleCues();
    abLoopStart = null;
    abLoopEnd = null;
    _isLoopSeeking = false;
    subtitleDelaySeconds = _savedDelaySecondsForEpisode(episode.id);
    await _resetAiDubState(disable: false, clearCueCache: true);
    if (_disposed || epoch != _playbackEpoch) return;
    errorMessage = null;
    lockedEpisodeDetails = null;
    unlockErrorMessage = null;
    _cancelUnlockAdTimer();
    activeUnlockAdSession = null;
    adCountdownSeconds = 0;
    isLoading = true;
    showControls = true;
    _appliedDefaultQualityForEpisode = false;
    _episodeLoadStartedAt = DateTime.now();
    _startupTelemetrySent = false;
    _wasBuffering = false;
    _stopAdPlayback(clearSlot: true);
    _notifyStateChanged();
    unawaited(
      momentsController.loadForEpisode(
        episodeId: episode.id,
        titleSlug: detail?.slug ?? slug,
      ),
    );
    unawaited(_onEpisodeChangedForCommunity(episode));

    try {
      final cleanInitialSourceId =
          !_hasConsumedInitialSourceId ? initialSourceId?.trim() : null;
      final requestedSourceId =
          (cleanInitialSourceId != null && cleanInitialSourceId.isNotEmpty)
              ? cleanInitialSourceId
              : null;
      final session = await _playbackRepository.createSession(
        episode.id,
        sourceId: requestedSourceId,
        titleSlug: slug,
        preferredLanguage: settingsRepository?.current.preferredServerLanguage,
        forceTakeover: forceTakeover,
      );
      if (_disposed || epoch != _playbackEpoch) {
        unawaited(
          _playbackRepository
              .releaseSession(session.sessionId)
              .catchError((_) {}),
        );
        return;
      }
      _hasConsumedInitialSourceId = true;

      await _checkAndPlayPreRollAd(episode);
      if (_disposed || epoch != _playbackEpoch) {
        unawaited(
          _playbackRepository
              .releaseSession(session.sessionId)
              .catchError((_) {}),
        );
        return;
      }

      activeSession = session;
      selectedSourceId = session.activeSourceId ??
          (session.sources.isNotEmpty ? session.sources.first.id : null);

      if (session.drm != null && !PlatformInfo.isAndroid) {
        errorMessage =
            'Nội dung có bảo vệ bản quyền hiện chỉ hỗ trợ phát trên ứng dụng Android.';
        return;
      }

      final localResume =
          await _playbackRepository.getLocalResumeSeconds(episode.id);
      if (_disposed || epoch != _playbackEpoch) return;
      final int? overrideInitialResume = (!_hasConsumedInitialResume &&
              initialResumeSeconds != null &&
              initialResumeSeconds! > 0)
          ? initialResumeSeconds
          : null;
      if (overrideInitialResume != null) {
        _hasConsumedInitialResume = true;
      }
      final resumeSeconds = overrideInitialResume ??
          (session.resumePositionSeconds > 0
              ? session.resumePositionSeconds
              : localResume);

      _pendingResumePosition = Duration(seconds: resumeSeconds);
      await _loadSessionMedia(
        session,
        initialPosition: Duration(seconds: resumeSeconds),
      );
      if (_disposed || epoch != _playbackEpoch) return;
      _loadedMediaEpisodeId = episode.id;
      if (!capabilities.supportsSubtitles) {
        await _syncSubtitlesAndDubAfterMediaLoad(
          episodeId: episode.id,
          expectedEpoch: epoch,
        );
      } else {
        unawaited(
          _syncSubtitlesAndDubAfterMediaLoad(
            episodeId: episode.id,
            expectedEpoch: epoch,
          ),
        );
      }
      if (_disposed || epoch != _playbackEpoch) return;
      if (capabilities.supportsWatchParty) {
        _broadcastWatchPartySyncIfHost(
          overrideEpisodeId: episode.id,
          overridePositionSeconds: resumeSeconds.toDouble(),
        );
        final pendingPartyCode = initialPartyCode?.trim();
        if (!_hasAttemptedInitialPartyJoin &&
            pendingPartyCode != null &&
            pendingPartyCode.isNotEmpty &&
            offlineRecord == null &&
            watchPartyRepository != null &&
            watchPartyRoom == null) {
          _hasAttemptedInitialPartyJoin = true;
          unawaited(joinWatchParty(code: pendingPartyCode));
        }
      }
      if (activeAdSlot != null) {
        await _playerEngine.pause();
        if (_disposed || epoch != _playbackEpoch) return;
      }
      if (capabilities.supportsProgressTracking) {
        _startHeartbeat();
      } else {
        _stopHeartbeat();
      }
      _syncWindowMediaAndPipState(forceMetadata: true);
      _broadcastSelfPlaybackState(force: true);
    } on DomainApiException catch (e) {
      if (_disposed || epoch != _playbackEpoch) return;
      final effectiveCode =
          (e.code ?? e.details?['code']?.toString() ?? '').toUpperCase();
      if (e.statusCode == 402 && effectiveCode == 'EPISODE_LOCKED') {
        lockedEpisodeDetails = LockedEpisodeDetails.fromDetails(
          e.details ?? const <String, dynamic>{},
          fallbackEpisodeId: episode.id,
          fallbackEpisodeNumber: episode.episodeNumber,
        );
        coinBalance = lockedEpisodeDetails!.currentBalance;
        errorMessage = null;
      } else if (e.statusCode == 429 &&
          effectiveCode == 'CONCURRENT_STREAM_LIMIT') {
        concurrentLimitReached = true;
        activeConcurrentSessions = _parseActiveSessions(e.details);
        errorMessage = formatUserError(e);
      } else {
        errorMessage = formatUserError(e);
      }
    } catch (e) {
      if (_disposed || epoch != _playbackEpoch) return;
      errorMessage = formatUserError(e);
    } finally {
      if (!_disposed && epoch == _playbackEpoch) {
        isLoading = false;
        _notifyStateChanged();
        if (activeAdSlot != null) {
          startPreRollAdCountdown();
        }
      }
    }
  }

  Future<void> _syncSubtitlesAndDubAfterMediaLoad({
    required String episodeId,
    int? expectedEpoch,
  }) async {
    if (_disposed ||
        (expectedEpoch != null && expectedEpoch != _playbackEpoch) ||
        currentEpisode?.id != episodeId) {
      return;
    }
    if (!capabilities.supportsSubtitles) {
      _discoveredSubtitles = [];
      externalSubtitles = [];
      selectedSubtitle = null;
      _cancelBackendAiSubtitleJob();
      await _resetAiDubState(disable: true, clearCueCache: true);
      return;
    }

    if (!capabilities.supportsAiDubbing && isAiDubbingEnabled) {
      await _resetAiDubState(disable: true, clearCueCache: false);
    }

    if (_disposed ||
        (expectedEpoch != null && expectedEpoch != _playbackEpoch) ||
        currentEpisode?.id != episodeId) {
      return;
    }

    if (capabilities.supportsAiDubbing && isAiDubbingEnabled) {
      if (selectedSubtitle == null && allSubtitles.isEmpty) {
        try {
          await refreshAutoVietsub();
        } catch (_) {}
      }
      if (_disposed ||
          (expectedEpoch != null && expectedEpoch != _playbackEpoch) ||
          currentEpisode?.id != episodeId) {
        return;
      }
      if (selectedSubtitle == null) {
        if (offlineRecord == null) {
          await generateAutoVietsubFromAudio(autoEnableDub: true);
        } else {
          await _loadCuesForSelectedSubtitle();
        }
      } else {
        await _loadCuesForSelectedSubtitle();
      }
      return;
    }

    if (selectedSubtitle == null &&
        allSubtitles.isEmpty &&
        offlineRecord == null) {
      unawaited(_discoverSubtitlesInBackground(episodeId));
    }
  }

  Future<void> switchServer(
    String sourceId, {
    bool fromFailover = false,
  }) async {
    final episode = currentEpisode;
    if (episode == null || sourceId == selectedSourceId) return;
    _hasConsumedInitialSourceId = true;
    if (!fromFailover) {
      _failedSourceIdsForEpisode.remove(sourceId);
    }

    final epoch = ++_playbackEpoch;
    cancelAutoNext();
    _mediaSessionClearedByStop = false;
    final preservedPosition = playerSnapshot.position > Duration.zero
        ? playerSnapshot.position
        : (_pendingResumePosition ?? Duration.zero);
    _pendingResumePosition = preservedPosition;
    _loadedMediaEpisodeId = null;
    final preservedExternalSubtitle = (selectedSubtitle != null &&
            externalSubtitles.any((s) => s.url == selectedSubtitle!.url))
        ? selectedSubtitle
        : null;
    final preservedDelay = subtitleDelaySeconds;
    final currentSession = activeSession;
    final targetSource = currentSession?.sources.cast<PlaybackSource?>().firstWhere(
          (s) => s?.id == sourceId,
          orElse: () => null,
        );
    final canSwitchClientSide = currentSession != null &&
        targetSource != null &&
        currentSession.expiresAt
            .isAfter(DateTime.now().toUtc().add(const Duration(seconds: 30))) &&
        (targetSource.manifestUrl.trim().isNotEmpty ||
            targetSource.directManifestUrl.trim().isNotEmpty);

    _cancelBackendAiSubtitleJob();
    await _resetAiDubState(disable: false, clearCueCache: true);
    if (_disposed || epoch != _playbackEpoch) return;
    if (!canSwitchClientSide) {
      await _releaseActiveResources();
      if (_disposed || epoch != _playbackEpoch) return;
    }
    errorMessage = null;
    concurrentLimitReached = false;
    activeConcurrentSessions = const [];
    isLoading = true;
    showControls = true;
    _appliedDefaultQualityForEpisode = false;
    _appliedPreferredAudioForEpisode = false;
    _notifyStateChanged();

    try {
      final PlaybackSession session;
      if (canSwitchClientSide) {
        session = PlaybackSession(
          sessionId: currentSession.sessionId,
          episodeId: currentSession.episodeId,
          streamType: targetSource.streamType,
          manifestUrl: targetSource.manifestUrl.trim().isNotEmpty
              ? targetSource.manifestUrl
              : currentSession.manifestUrl,
          directManifestUrl: targetSource.directManifestUrl.trim().isNotEmpty
              ? targetSource.directManifestUrl
              : currentSession.directManifestUrl,
          maxResolution: currentSession.maxResolution,
          resumePositionSeconds: currentSession.resumePositionSeconds,
          drm: currentSession.drm,
          subtitles: currentSession.subtitles,
          expiresAt: currentSession.expiresAt,
          activeSourceId: targetSource.id,
          sources: currentSession.sources,
          skipMarkers: currentSession.skipMarkers,
          trickplayUrl: currentSession.trickplayUrl,
          entitlement: currentSession.entitlement,
          capabilities: PlaybackCapabilities.fromJson(
            null,
            isEmbed: targetSource.isEmbed,
            hasDownloadableSource:
                !targetSource.isEmbed && currentSession.drm == null,
            hasDrm: currentSession.drm != null,
            isWeb: PlatformInfo.isWeb,
          ),
        );
      } else {
        final created = await _playbackRepository.createSession(
          episode.id,
          sourceId: sourceId,
          titleSlug: slug,
        );
        if (_disposed || epoch != _playbackEpoch) {
          unawaited(
            _playbackRepository
                .releaseSession(created.sessionId)
                .catchError((_) {}),
          );
          return;
        }
        session = created;
      }
      activeSession = session;
      selectedSourceId = session.activeSourceId ?? sourceId;

      if (session.drm != null && !PlatformInfo.isAndroid) {
        errorMessage =
            'Nội dung có bảo vệ bản quyền hiện chỉ hỗ trợ phát trên ứng dụng Android.';
        return;
      }

      await _loadSessionMedia(session, initialPosition: preservedPosition);
      if (_disposed || epoch != _playbackEpoch) return;
      _loadedMediaEpisodeId = episode.id;
      if (capabilities.supportsSubtitles && preservedExternalSubtitle != null) {
        selectedSubtitle = preservedExternalSubtitle;
        subtitleDelaySeconds = preservedDelay;
        await _playerEngine.addExternalSubtitle(preservedExternalSubtitle);
        if (_disposed || epoch != _playbackEpoch) return;
        if (preservedDelay.abs() >= 0.01) {
          await _playerEngine.setSubtitleDelay(preservedDelay);
          if (_disposed || epoch != _playbackEpoch) return;
        }
      }
      if (!capabilities.supportsSubtitles) {
        await _syncSubtitlesAndDubAfterMediaLoad(
          episodeId: episode.id,
          expectedEpoch: epoch,
        );
      } else {
        unawaited(
          _syncSubtitlesAndDubAfterMediaLoad(
            episodeId: episode.id,
            expectedEpoch: epoch,
          ),
        );
      }
      if (_disposed || epoch != _playbackEpoch) return;
      if (capabilities.supportsProgressTracking) {
        _startHeartbeat();
      } else {
        _stopHeartbeat();
      }
      _syncWindowMediaAndPipState(forceMetadata: true);
      _broadcastSelfPlaybackState(force: true);
    } on DomainApiException catch (e) {
      if (_disposed || epoch != _playbackEpoch) return;
      final effectiveCode =
          (e.code ?? e.details?['code']?.toString() ?? '').toUpperCase();
      if (e.statusCode == 429 && effectiveCode == 'CONCURRENT_STREAM_LIMIT') {
        concurrentLimitReached = true;
        activeConcurrentSessions = _parseActiveSessions(e.details);
      }
      errorMessage = formatUserError(e);
    } catch (e) {
      if (_disposed || epoch != _playbackEpoch) return;
      errorMessage = formatUserError(e);
    } finally {
      if (!_disposed && epoch == _playbackEpoch) {
        isLoading = false;
        _notifyStateChanged();
      }
    }
  }

  List<ActivePlaybackSession> _parseActiveSessions(
    Map<String, dynamic>? details,
  ) {
    final raw = details?['activeSessions'];
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map(
          (item) => ActivePlaybackSession.fromJson(
            Map<String, dynamic>.from(item),
          ),
        )
        .toList(growable: false);
  }

  Future<void> takeoverAndRetryPlayback() async {
    if (isTakingOverSession) return;
    final episode = currentEpisode;
    if (episode == null) {
      await retryCurrentPlayback();
      return;
    }
    isTakingOverSession = true;
    _notifyStateChanged();
    try {
      await switchEpisode(episode, forceTakeover: true);
    } finally {
      if (!_disposed) {
        isTakingOverSession = false;
        _notifyStateChanged();
      }
    }
  }

  Future<void> retryCurrentPlayback() async {
    if (offlineRecord != null) {
      await initialize();
      return;
    }
    final episode = currentEpisode;
    if (episode != null) {
      await switchEpisode(episode);
      return;
    }
    await initialize();
  }

  Future<void> _loadSessionMedia(
    PlaybackSession session, {
    required Duration initialPosition,
  }) async {
    final effectiveStreamType =
        (activeSource?.streamType ?? session.streamType).toLowerCase();
    if (effectiveStreamType == 'embed') {
      selectedSubtitle = null;
      if (PlatformInfo.isWeb) {
        final embedUri = activeEmbedUrl ??
            _resolvePlayableUrl(
              session.manifestUrl.isNotEmpty
                  ? session.manifestUrl
                  : session.directManifestUrl,
            );
        await _playerEngine.load(
          PlayerMediaSource(
            uri: embedUri,
            streamType: 'embed',
            initialPosition: initialPosition,
          ),
        );
      } else {
        await _playerEngine.pause();
      }
      return;
    }

    SubtitleTrack? defaultSub;
    var matchedPreferredSub = false;
    if (subtitlesEnabled && session.subtitles.isNotEmpty) {
      final prefSubLang = settingsRepository?.current.preferredSubtitleLanguage
          ?.trim()
          .toLowerCase();
      if (prefSubLang != null && prefSubLang.isNotEmpty) {
        defaultSub = session.subtitles.cast<SubtitleTrack?>().firstWhere(
              (s) => s != null && _languageMatches(s.languageCode, prefSubLang),
              orElse: () => null,
            );
        matchedPreferredSub = defaultSub != null;
      }
      defaultSub ??= session.subtitles.cast<SubtitleTrack?>().firstWhere(
            (s) => s?.isDefault ?? false,
            orElse: () => null,
          );
    }
    selectedSubtitle = defaultSub;

    final rawStreamUri = session.drm != null
        ? session.directManifestUrl
        : session.manifestUrl;
    final streamUri = _resolvePlayableUrl(rawStreamUri);

    final headers = <String, String>{};
    if (_shouldAttachAuthHeader(streamUri)) {
      final token = await _authSession.getValidAccessToken();
      if (token != null && token.isNotEmpty) {
        headers['Authorization'] = 'Bearer $token';
      }
    }

    await _playerEngine.load(
      PlayerMediaSource(
        uri: streamUri,
        streamType: effectiveStreamType.isNotEmpty
            ? effectiveStreamType
            : session.streamType,
        headers: headers,
        drmLicenseUrl: session.drm?.licenseUrl,
        drmToken: session.drm?.drmToken,
        subtitles: subtitlesEnabled ? session.subtitles : const [],
        initialPosition: initialPosition,
        autoPlay: activeAdSlot == null,
        title: detail?.title,
        subtitle: _currentMediaSubtitle(),
        artworkUrl: _currentMediaArtworkUrl(),
      ),
    );
    if (_disposed) return;
    if (subtitlesEnabled && selectedSubtitle != null) {
      if (matchedPreferredSub && !selectedSubtitle!.isDefault) {
        await _playerEngine.selectSubtitle(selectedSubtitle);
      }
      unawaited(_loadPrimarySubtitleCues(selectedSubtitle));
      if (subtitleDelaySeconds.abs() >= 0.01) {
        await _playerEngine.setSubtitleDelay(subtitleDelaySeconds);
      }
    }
    final immediateAudioTracks = _playerEngine.currentSnapshot.audioTracks;
    if (!_appliedPreferredAudioForEpisode && immediateAudioTracks.length > 1) {
      _appliedPreferredAudioForEpisode = true;
      _applyPreferredAudioIfConfigured(immediateAudioTracks);
    }
    unawaited(
      _loadTrickplayForSession(
        session,
        streamUri: streamUri,
        headers: headers,
        expectedEpoch: _playbackEpoch,
      ),
    );
  }

  void _clearTrickplayState() {
    _trickplayEpoch += 1;
    _trickplayPollTimer?.cancel();
    _trickplayPollTimer = null;
    _requestedTrickplayEpisodeId = null;
    trickplayImageHeaders = null;
    TrickplaySpriteCache.instance.clear();
    if (trickplayCuesNotifier.value.isNotEmpty) {
      trickplayCuesNotifier.value = const <TrickplayCue>[];
    }
  }

  Future<void> _loadTrickplayForSession(
    PlaybackSession session, {
    required String streamUri,
    required Map<String, String> headers,
    required int expectedEpoch,
  }) async {
    if (_disposed || offlineRecord != null || expectedEpoch != _playbackEpoch) {
      return;
    }
    final streamType =
        (activeSource?.streamType ?? session.streamType).toLowerCase();
    if (streamType == 'embed') return;
    final trickplayEpoch = ++_trickplayEpoch;
    _trickplayPollTimer?.cancel();
    _trickplayPollTimer = null;

    Future<void> updateHeadersForUrl(String url) async {
      final parsed = Uri.tryParse(url.trim());
      if (parsed != null && parsed.path.contains('/v1/playback/trickplay/')) {
        trickplayImageHeaders = null;
        return;
      }
      if (_shouldAttachAuthHeader(url)) {
        final token = await _authSession.getValidAccessToken();
        if (token != null && token.isNotEmpty) {
          trickplayImageHeaders = <String, String>{
            'Authorization': 'Bearer $token',
          };
          return;
        }
      }
      trickplayImageHeaders = null;
    }

    Future<bool> fetchAndApply(String vttUrl) async {
      final cues = await _playbackRepository.fetchTrickplayCues(vttUrl);
      if (_disposed ||
          expectedEpoch != _playbackEpoch ||
          trickplayEpoch != _trickplayEpoch) {
        return false;
      }
      if (cues.isEmpty) return false;
      await updateHeadersForUrl(cues.first.sheetUrl);
      if (_disposed ||
          expectedEpoch != _playbackEpoch ||
          trickplayEpoch != _trickplayEpoch) {
        return false;
      }
      trickplayCuesNotifier.value = cues;
      return true;
    }

    void unlatchEpisodeRequest() {
      if (trickplayEpoch == _trickplayEpoch &&
          _requestedTrickplayEpisodeId == session.episodeId) {
        _requestedTrickplayEpisodeId = null;
      }
    }

    try {
      final existingUrl = session.trickplayUrl?.trim();
      if (existingUrl != null && existingUrl.isNotEmpty) {
        if (await fetchAndApply(existingUrl)) return;
      }
      if (_disposed ||
          expectedEpoch != _playbackEpoch ||
          trickplayEpoch != _trickplayEpoch) {
        return;
      }
      final sourceDirect = activeSource?.directManifestUrl.trim();
      final sessionDirect = session.directManifestUrl.trim();
      final rawTrickplayUrl = (sourceDirect != null && sourceDirect.isNotEmpty)
          ? sourceDirect
          : (sessionDirect.isNotEmpty ? sessionDirect : streamUri.trim());
      final trickplayStreamUrl = _resolvePlayableUrl(rawTrickplayUrl);
      if (session.drm != null ||
          _requestedTrickplayEpisodeId == session.episodeId ||
          (!trickplayStreamUrl.startsWith('http://') &&
              !trickplayStreamUrl.startsWith('https://'))) {
        return;
      }
      final sanitizedHeaders = <String, String>{
        for (final entry in headers.entries)
          if (entry.key.toLowerCase() != 'authorization')
            entry.key: entry.value,
      };
      _requestedTrickplayEpisodeId = session.episodeId;
      final generated = await _playbackRepository.requestTrickplay(
        episodeId: session.episodeId,
        streamUrl: trickplayStreamUrl,
        headers: sanitizedHeaders.isNotEmpty ? sanitizedHeaders : null,
      );
      if (_disposed ||
          expectedEpoch != _playbackEpoch ||
          trickplayEpoch != _trickplayEpoch) {
        return;
      }
      final initialUrl = generated.trickplayUrl?.trim();
      if (generated.status == 'ready') {
        if (initialUrl == null ||
            initialUrl.isEmpty ||
            !(await fetchAndApply(initialUrl))) {
          unlatchEpisodeRequest();
        }
        return;
      }
      if (generated.status == 'error') {
        unlatchEpisodeRequest();
        return;
      }
      final cacheId = generated.cacheId.trim();
      if (cacheId.isEmpty) {
        unlatchEpisodeRequest();
        return;
      }

      const pollDelaysSeconds = <int>[
        4,
        6,
        8,
        10,
        10,
        10,
        12,
        12,
        12,
        12,
        12,
        12,
      ];
      var attempt = 0;

      void scheduleNextPoll() {
        if (_disposed ||
            expectedEpoch != _playbackEpoch ||
            trickplayEpoch != _trickplayEpoch) {
          return;
        }
        if (attempt >= pollDelaysSeconds.length) {
          unlatchEpisodeRequest();
          return;
        }
        final delaySeconds = pollDelaysSeconds[attempt];
        attempt += 1;
        _trickplayPollTimer?.cancel();
        _trickplayPollTimer = Timer(
          Duration(seconds: delaySeconds),
          () async {
            _trickplayPollTimer = null;
            if (_disposed ||
                expectedEpoch != _playbackEpoch ||
                trickplayEpoch != _trickplayEpoch) {
              return;
            }
            try {
              final st = await _playbackRepository.getTrickplayStatus(cacheId);
              if (_disposed ||
                  expectedEpoch != _playbackEpoch ||
                  trickplayEpoch != _trickplayEpoch) {
                return;
              }
              if (st.status == 'ready') {
                final readyUrl = (st.trickplayUrl?.trim().isNotEmpty ?? false)
                    ? st.trickplayUrl!.trim()
                    : initialUrl;
                if (readyUrl == null ||
                    readyUrl.isEmpty ||
                    !(await fetchAndApply(readyUrl))) {
                  unlatchEpisodeRequest();
                }
                return;
              }
              if (st.status == 'error') {
                unlatchEpisodeRequest();
                return;
              }
            } catch (_) {}
            scheduleNextPoll();
          },
        );
      }

      scheduleNextPoll();
    } catch (_) {
      unlatchEpisodeRequest();
    }
  }

  void _startHeartbeat() {
    if (!capabilities.supportsProgressTracking) {
      _stopHeartbeat();
      return;
    }
    _heartbeatTimer?.cancel();
    _heartbeatTimer = Timer.periodic(
      const Duration(seconds: 15),
      (_) => _sendHeartbeatTick(),
    );
  }

  void _stopHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
  }

  Future<void> _sendHeartbeatTick() async {
    if (!capabilities.supportsProgressTracking) {
      _stopHeartbeat();
      return;
    }
    await _saveLocalProgress(syncRemote: true);

    final session = activeSession;
    final episode = currentEpisode;
    if (session == null || episode == null) return;

    final posSec = playerSnapshot.position.inSeconds;
    final durSec = playerSnapshot.duration.inSeconds;

    try {
      final hb = await _playbackRepository.sendHeartbeat(
        sessionId: session.sessionId,
        positionSeconds: posSec >= 0 ? posSec : 0,
        durationSeconds: durSec > 0 ? durSec : episode.durationSeconds,
      );
      if (!_disposed && activeSession?.sessionId == session.sessionId) {
        _applyHeartbeatResponse(hb);
      }
    } catch (_) {}
  }

  void _applyHeartbeatResponse(PlaybackHeartbeatResponse hb) {
    final session = activeSession;
    if (session == null) return;
    final tokens = hb.refreshedTokens;
    var nextManifest = session.manifestUrl;
    var nextDrm = session.drm;
    var nextSources = session.sources;

    if (tokens != null) {
      if (tokens.streamUrl != null && tokens.streamUrl!.isNotEmpty) {
        if (session.streamType.toLowerCase() != 'embed') {
          nextManifest = tokens.streamUrl!;
        }
        nextSources = session.sources
            .map((src) {
              if (!src.isEmbed &&
                  (src.id == selectedSourceId ||
                      src.id == session.activeSourceId)) {
                return PlaybackSource(
                  id: src.id,
                  label: src.label,
                  serverName: src.serverName,
                  streamType: src.streamType,
                  manifestUrl: tokens.streamUrl!,
                  directManifestUrl: src.directManifestUrl,
                  isDefault: src.isDefault,
                  healthScore: src.healthScore,
                  latencyMs: src.latencyMs,
                );
              }
              return src;
            })
            .toList(growable: false);
      }
      if (tokens.embedUrl != null && tokens.embedUrl!.isNotEmpty) {
        if (session.streamType.toLowerCase() == 'embed') {
          nextManifest = tokens.embedUrl!;
        }
        nextSources = nextSources
            .map((src) {
              if (src.isEmbed &&
                  (src.id == selectedSourceId ||
                      src.id == session.activeSourceId)) {
                return PlaybackSource(
                  id: src.id,
                  label: src.label,
                  serverName: src.serverName,
                  streamType: src.streamType,
                  manifestUrl: tokens.embedUrl!,
                  directManifestUrl: src.directManifestUrl,
                  isDefault: src.isDefault,
                  healthScore: src.healthScore,
                  latencyMs: src.latencyMs,
                );
              }
              return src;
            })
            .toList(growable: false);
      }
      if (tokens.drmLicenseToken != null &&
          tokens.drmLicenseToken!.isNotEmpty &&
          session.drm != null) {
        nextDrm = DrmConfig(
          scheme: session.drm!.scheme,
          licenseUrl: session.drm!.licenseUrl,
          drmToken: tokens.drmLicenseToken!,
        );
      }
    }

    activeSession = session.copyWith(
      manifestUrl: nextManifest,
      drm: nextDrm,
      expiresAt: hb.expiresAt,
      sources: nextSources,
    );
  }

  void prepareForSwitchOut() {
    if (_disposed) return;
    unawaited(_playerEngine.pause());
    unawaited(_playerEngine.setVolume(0.0));
    unawaited(_aiDubbingEngine.stop());
  }

  Future<void> flushProgressBeforeExit() {
    final active = _inFlightExitFlush;
    if (active != null) {
      return active;
    }
    final future = _performFlushProgressBeforeExit().whenComplete(() {
      _inFlightExitFlush = null;
    });
    _inFlightExitFlush = future;
    return future;
  }

  Future<void> _performFlushProgressBeforeExit() async {
    if (_disposed) return;
    try {
      await _saveLocalProgress(syncRemote: true).timeout(
        const Duration(milliseconds: 1500),
        onTimeout: () {},
      );
    } catch (_) {}
    activityBus?.notifyWatchProgressChanged();
  }

  EpisodeItem? _nextEpisodeAfter(EpisodeItem episode) {
    final episodes = detail?.allEpisodes;
    if (episodes == null || episodes.isEmpty) return null;
    final index = episodes.indexWhere((e) => e.id == episode.id);
    if (index < 0 || index + 1 >= episodes.length) return null;
    return episodes[index + 1];
  }

  String? _mediaSubtitleForEpisode(EpisodeItem ep) {
    final genericLabel = 'Tập ${ep.episodeNumber}';
    final epTitle = ep.title.trim();
    final hasMeaningfulTitle = epTitle.isNotEmpty &&
        epTitle.toLowerCase() != genericLabel.toLowerCase() &&
        epTitle.toLowerCase() != 'full';
    if (hasMeaningfulTitle) {
      return '$genericLabel · $epTitle';
    }
    final episodesCount = detail?.allEpisodes.length ?? 0;
    return episodesCount <= 1 ? null : genericLabel;
  }

  ({String? url, String aspectRatio}) _watchNextArtwork({
    String? backdropUrl,
    String? posterUrl,
  }) {
    final cleanBackdrop = backdropUrl?.trim();
    if (cleanBackdrop != null && cleanBackdrop.isNotEmpty) {
      return (url: _resolvePlayableUrl(cleanBackdrop), aspectRatio: '16:9');
    }
    final cleanPoster = posterUrl?.trim();
    if (cleanPoster != null && cleanPoster.isNotEmpty) {
      return (url: _resolvePlayableUrl(cleanPoster), aspectRatio: '2:3');
    }
    return (url: null, aspectRatio: '16:9');
  }

  bool _isOfflineSeriesEpisode(LocalOfflineRecord offline) {
    if (detail != null) {
      return detail!.type == TitleType.series;
    }
    final cleanEp = offline.episodeTitle.trim();
    final normalizedEp = normalizeViText(cleanEp);
    final normalizedTitle = normalizeViText(offline.titleName);
    final isGenericMovieLabel = normalizedEp.isEmpty ||
        normalizedEp == 'full' ||
        normalizedEp == 'full hd' ||
        normalizedEp == 'fhd' ||
        normalizedEp == 'hd' ||
        normalizedEp == '4k' ||
        normalizedEp == 'sd' ||
        normalizedEp == 'cam' ||
        normalizedEp == 'movie' ||
        normalizedEp == normalizedTitle ||
        normalizedEp.startsWith('full ');
    if (isGenericMovieLabel) {
      return false;
    }
    if (RegExp(
      r'(?:^|\b)(?:tap|ep|episode|phan|season|chuong)\s*0*\d+|\bs\d+\s*e\d+\b',
    ).hasMatch(normalizedEp)) {
      return true;
    }
    return RegExp(
      r'(?:^|[-_:])(?:ep|tap|s\d+e)[-_]?0*\d+$',
      caseSensitive: false,
    ).hasMatch(offline.episodeId.trim());
  }

  void _syncWatchNextForOnline({
    required TitleDetail titleDetail,
    required EpisodeItem episode,
    required int posSec,
    required int durSec,
    required bool completed,
  }) {
    final watchNextProviderId = 'title:${titleDetail.slug}';
    final artwork = _watchNextArtwork(
      backdropUrl: titleDetail.backdropUrl,
      posterUrl: titleDetail.posterUrl,
    );
    final encodedSlug = Uri.encodeComponent(titleDetail.slug);

    if (completed) {
      final upcoming = _nextEpisodeAfter(episode);
      if (titleDetail.type == TitleType.series && upcoming != null) {
        final encodedNextEp = Uri.encodeComponent(upcoming.id);
        unawaited(
          _windowControl
              .syncWatchNextProgram(
                internalProviderId: watchNextProviderId,
                title: titleDetail.title,
                intentUri:
                    'movieplatform://watch/$encodedSlug?episodeId=$encodedNextEp',
                description: titleDetail.synopsis,
                posterArtUri: artwork.url,
                posterAspectRatio: artwork.aspectRatio,
                lastPlaybackPositionMillis: 0,
                durationMillis: upcoming.durationSeconds > 0
                    ? upcoming.durationSeconds * 1000
                    : 0,
                watchNextType: 'next',
                contentType: 'tv_episode',
                episodeTitle: _mediaSubtitleForEpisode(upcoming) ?? upcoming.title,
                seasonNumber: upcoming.seasonNumber,
                episodeNumber: upcoming.episodeNumber,
              )
              .catchError((_) => false),
        );
        return;
      }
      unawaited(
        _windowControl
            .removeWatchNextProgram(watchNextProviderId)
            .catchError((_) => false),
      );
      return;
    }

    if (posSec < 1) return;
    final encodedEp = Uri.encodeComponent(episode.id);
    unawaited(
      _windowControl
          .syncWatchNextProgram(
            internalProviderId: watchNextProviderId,
            title: titleDetail.title,
            intentUri:
                'movieplatform://watch/$encodedSlug?episodeId=$encodedEp&resume=$posSec',
            description: titleDetail.synopsis,
            posterArtUri: artwork.url,
            posterAspectRatio: artwork.aspectRatio,
            lastPlaybackPositionMillis: posSec * 1000,
            durationMillis: durSec > 0 ? durSec * 1000 : 0,
            watchNextType: 'continue',
            contentType: titleDetail.type == TitleType.series
                ? 'tv_episode'
                : 'movie',
            episodeTitle: _mediaSubtitleForEpisode(episode) ?? episode.title,
            seasonNumber: episode.seasonNumber,
            episodeNumber: episode.episodeNumber,
          )
          .catchError((_) => false),
    );
  }

  void _syncWatchNextForOffline({
    required LocalOfflineRecord offline,
    required int posSec,
    required int durSec,
    required bool completed,
  }) {
    final watchNextProviderId = 'title:${offline.titleSlug}';
    if (completed) {
      unawaited(
        _windowControl
            .removeWatchNextProgram(watchNextProviderId)
            .catchError((_) => false),
      );
      return;
    }
    if (posSec < 1) return;
    final encodedSlug = Uri.encodeComponent(offline.titleSlug);
    final encodedEp = Uri.encodeComponent(offline.episodeId);
    final encodedOfflineId = Uri.encodeComponent(offline.id);
    final artwork = _watchNextArtwork(posterUrl: offline.posterUrl);
    final contentType =
        _isOfflineSeriesEpisode(offline) ? 'tv_episode' : 'movie';
    unawaited(
      _windowControl
          .syncWatchNextProgram(
            internalProviderId: watchNextProviderId,
            title: offline.titleName,
            intentUri:
                'movieplatform://watch/$encodedSlug?episodeId=$encodedEp&resume=$posSec&offlineId=$encodedOfflineId',
            posterArtUri: artwork.url,
            posterAspectRatio: artwork.aspectRatio,
            lastPlaybackPositionMillis: posSec * 1000,
            durationMillis: durSec > 0 ? durSec * 1000 : 0,
            watchNextType: 'continue',
            contentType: contentType,
            episodeTitle: offline.episodeTitle,
          )
          .catchError((_) => false),
    );
  }

  Future<void> _saveLocalProgress({
    bool forceCompleted = false,
    bool syncRemote = true,
    EpisodeItem? episodeOverride,
  }) async {
    if (offlineRecord == null &&
        !capabilities.supportsProgressTracking &&
        !forceCompleted) {
      return;
    }
    final posSec = playerSnapshot.position.inSeconds;
    if (posSec < 1 && !forceCompleted) return;

    final titleDetail = detail;
    final episode = episodeOverride ?? currentEpisode;
    if (titleDetail != null && episode != null) {
      if (episodeOverride == null && _loadedMediaEpisodeId != episode.id) {
        return;
      }
      final durSec = playerSnapshot.duration.inSeconds > 0
          ? playerSnapshot.duration.inSeconds
          : episode.durationSeconds;
      final completed = forceCompleted ||
          (durSec > 0 && posSec >= (durSec * 0.95).round());

      try {
        await _playbackRepository.saveLocalWatchProgress(
          ContinueWatchingItem(
            episodeId: episode.id,
            titleId: titleDetail.id,
            titleSlug: titleDetail.slug,
            episodeSlug: episode.slug,
            title: titleDetail.title,
            episodeTitle: episode.title,
            posterUrl: titleDetail.posterUrl,
            backdropUrl: titleDetail.backdropUrl,
            positionSeconds: posSec,
            durationSeconds: durSec,
            completed: completed,
            updatedAt: DateTime.now().toUtc(),
          ),
        );
      } catch (_) {}

      _syncWatchNextForOnline(
        titleDetail: titleDetail,
        episode: episode,
        posSec: posSec,
        durSec: durSec,
        completed: completed,
      );

      if (syncRemote && _authSession.isSignedIn && (posSec > 0 || completed)) {
        try {
          await _playbackRepository.saveWatchProgress(
            episodeId: episode.id,
            titleId: titleDetail.id,
            titleSlug: titleDetail.slug,
            episodeSlug: episode.slug,
            title: titleDetail.title,
            episodeTitle: episode.title,
            posterUrl: titleDetail.posterUrl,
            backdropUrl: titleDetail.backdropUrl,
            positionSeconds: posSec,
            durationSeconds: durSec,
            completed: completed,
          );
        } catch (_) {}
      }
      return;
    }

    final offline = offlineRecord;
    if (offline != null) {
      if (episodeOverride == null && _loadedMediaEpisodeId != offline.episodeId) {
        return;
      }
      final durSec = playerSnapshot.duration.inSeconds;
      final completed = forceCompleted ||
          (durSec > 0 && posSec >= (durSec * 0.95).round());
      try {
        await _playbackRepository.saveLocalWatchProgress(
          ContinueWatchingItem(
            episodeId: offline.episodeId,
            titleId: offline.titleSlug,
            titleSlug: offline.titleSlug,
            episodeSlug: offline.episodeId,
            title: offline.titleName,
            episodeTitle: offline.episodeTitle,
            posterUrl: offline.posterUrl,
            positionSeconds: posSec,
            durationSeconds: durSec,
            completed: completed,
            updatedAt: DateTime.now().toUtc(),
          ),
        );
      } catch (_) {}
      _syncWatchNextForOffline(
        offline: offline,
        posSec: posSec,
        durSec: durSec,
        completed: completed,
      );
    }
  }

  Future<void> _releaseActiveResources() async {
    _stopHeartbeat();

    final session = activeSession;
    activeSession = null;
    if (session != null) {
      try {
        await _playbackRepository.releaseSession(session.sessionId);
      } catch (_) {}
    }

    final vault = _vaultSession;
    _vaultSession = null;
    if (vault != null) {
      await vault.close();
    }
  }
}
