part of 'watch_view_model.dart';

extension WatchViewModelSubtitlesDub on WatchViewModel {
  Future<void> updateSubtitleStyle(SubtitleStyleConfig style) async {
    _subtitleStyle = style;
    await _playerEngine.setSubtitleStyle(style);
    final repo = settingsRepository;
    if (repo != null) {
      await repo.update(
        repo.current.copyWith(
          subtitleFontSize: style.fontSize,
          subtitleColorHex: style.colorHex,
          subtitleBgOpacity: style.backgroundOpacity,
          subtitleOutlineEnabled: style.outlineEnabled,
          subtitleBottomOffset: style.bottomOffset,
        ),
      );
    } else if (!_disposed) {
      _notifyStateChanged();
    }
  }

  void _setAiDubError(String message) {
    final trimmed = message.trim();
    final effective = trimmed.isNotEmpty
        ? trimmed
        : 'Không thể phát âm thanh lồng tiếng lúc này.';
    final alreadySameError =
        aiDubState == AiDubState.error && aiDubError == effective;
    aiDubState = AiDubState.error;
    aiDubError = effective;
    if (!alreadySameError) {
      final concise = effective.length <= 76
          ? 'Lồng tiếng AI: $effective'
          : 'Lồng tiếng AI tạm gián đoạn. Mở bảng Lồng tiếng để thử lại.';
      _showPlayerNotice(concise);
    }
  }

  Future<void> loadExternalSubtitle({
    required String pathOrUrl,
    String label = 'Phụ đề ngoài',
  }) async {
    if (!capabilities.supportsSubtitles) {
      throw StateError('Nguồn phát hiện tại không hỗ trợ phụ đề.');
    }
    final trimmed = pathOrUrl.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('Đường dẫn phụ đề không được để trống.');
    }

    final isUri = trimmed.startsWith('http://') ||
        trimmed.startsWith('https://') ||
        trimmed.startsWith('file://') ||
        trimmed.startsWith('content://');

    if (isUri) {
      final parsed = Uri.tryParse(trimmed);
      if (parsed == null || !parsed.hasScheme) {
        throw const FormatException('Liên kết phụ đề không hợp lệ.');
      }
    } else {
      if (!PlatformInfo.localFileExistsSync(trimmed)) {
        throw StateError(
          PlatformInfo.isWeb
              ? 'Trình duyệt Web chỉ hỗ trợ phụ đề dạng liên kết (https://...).'
              : 'Không tìm thấy tệp phụ đề trên thiết bị.',
        );
      }
    }

    final lower = trimmed.toLowerCase();
    final format = lower.endsWith('.srt')
        ? 'srt'
        : (lower.endsWith('.ass') || lower.endsWith('.ssa'))
            ? 'ass'
            : 'vtt';

    final track = SubtitleTrack(
      id: 'ext-${DateTime.now().millisecondsSinceEpoch}',
      languageCode: 'ext',
      label: label.trim().isEmpty ? 'Phụ đề ngoài' : label.trim(),
      format: format,
      url: trimmed,
      isDefault: true,
    );

    externalSubtitles = [
      ...externalSubtitles.where((s) => s.url != trimmed),
      track,
    ];
    selectedSubtitle = track;
    subtitleDelaySeconds = 0.0;
    onUserInteraction();
    await _playerEngine.addExternalSubtitle(track);
    await _playerEngine.setSubtitleDelay(0.0);
    _updateSecondarySubtitleText(playerSnapshot.position);
    _persistEpisodeSubtitleDelay(0.0, immediate: true);
    unawaited(_loadPrimarySubtitleCues(track));
    if (!_disposed) {
      _notifyStateChanged();
    }
  }

  String? get _currentDelayEpisodeKey =>
      currentEpisode?.id ?? offlineRecord?.episodeId;

  double _savedDelaySecondsForEpisode(String? episodeId) {
    if (episodeId == null || episodeId.isEmpty) return 0.0;
    final savedMap = settingsRepository?.current.episodeSubtitleDelayMs;
    if (savedMap != null && savedMap.containsKey(episodeId)) {
      final sec = (savedMap[episodeId]! / 1000.0).clamp(-10.0, 10.0).toDouble();
      _episodeSubtitleDelayCache[episodeId] = sec;
      return sec;
    }
    return _episodeSubtitleDelayCache[episodeId] ?? 0.0;
  }

  void _persistEpisodeSubtitleDelay(
    double delaySeconds, {
    required bool immediate,
  }) {
    final epId = _currentDelayEpisodeKey;
    if (epId == null || epId.isEmpty) return;
    final delayMs = (delaySeconds * 1000).round().clamp(-10000, 10000);
    if (delayMs == 0) {
      _episodeSubtitleDelayCache.remove(epId);
    } else {
      _episodeSubtitleDelayCache[epId] = delayMs / 1000.0;
    }
    AppSettings updater(AppSettings s) {
      final nextMap = Map<String, int>.from(s.episodeSubtitleDelayMs);
      if (delayMs == 0) {
        nextMap.remove(epId);
      } else {
        nextMap.remove(epId);
        nextMap[epId] = delayMs;
        while (nextMap.length > 100) {
          nextMap.remove(nextMap.keys.first);
        }
      }
      return s.copyWith(episodeSubtitleDelayMs: nextMap);
    }

    if (immediate) {
      _saveSettingsImmediate(updater);
    } else {
      _scheduleSettingsSave(updater);
    }
  }

  Future<void> adjustSubtitleDelay(double deltaSeconds) async {
    final next = ((subtitleDelaySeconds + deltaSeconds) * 10).round() / 10.0;
    subtitleDelaySeconds = next.clamp(-10.0, 10.0).toDouble();
    if (isAiDubbingEnabled && !_isAiDubSpeaking) {
      _spokenCueKeys.clear();
      _lastSpokenCueStartSeconds = -1.0;
      _lastSpokenCueEndSeconds = -1.0;
      _lastSpokenNormalizedText = null;
    }
    onUserInteraction();
    await _playerEngine.setSubtitleDelay(subtitleDelaySeconds);
    _updateSecondarySubtitleText(playerSnapshot.position);
    _persistEpisodeSubtitleDelay(subtitleDelaySeconds, immediate: false);
    if (!_disposed) {
      _notifyStateChanged();
    }
  }

  Future<void> resetSubtitleDelay() async {
    subtitleDelaySeconds = 0.0;
    if (isAiDubbingEnabled && !_isAiDubSpeaking) {
      _spokenCueKeys.clear();
      _lastSpokenCueStartSeconds = -1.0;
      _lastSpokenCueEndSeconds = -1.0;
      _lastSpokenNormalizedText = null;
    }
    onUserInteraction();
    await _playerEngine.setSubtitleDelay(0.0);
    _updateSecondarySubtitleText(playerSnapshot.position);
    _persistEpisodeSubtitleDelay(0.0, immediate: true);
    if (!_disposed) {
      _notifyStateChanged();
    }
  }

  void _clearSecondarySubtitleState() {
    _secondarySubtitleEpoch += 1;
    secondarySubtitle = null;
    _secondarySubtitleCues = const [];
    _secondarySubtitleMaxDurationSec = 0.0;
    if (secondarySubtitleTextNotifier.value != null) {
      secondarySubtitleTextNotifier.value = null;
    }
  }

  void _clearPrimarySubtitleCues() {
    _primarySubtitleCuesEpoch += 1;
    primarySubtitleCues = const [];
    isLoadingPrimarySubtitleCues = false;
  }

  void _updateSecondarySubtitleText(Duration position) {
    if (secondarySubtitle == null || _secondarySubtitleCues.isEmpty) {
      if (secondarySubtitleTextNotifier.value != null) {
        secondarySubtitleTextNotifier.value = null;
      }
      return;
    }
    final effectiveSec =
        (position.inMilliseconds / 1000.0) - subtitleDelaySeconds;
    final nextText = findActiveSubtitleCueText(
      _secondarySubtitleCues,
      effectiveSec,
      maxCueDurationSeconds: _secondarySubtitleMaxDurationSec,
    );
    if (secondarySubtitleTextNotifier.value != nextText) {
      secondarySubtitleTextNotifier.value = nextText;
    }
  }

  Future<void> selectSecondarySubtitle(SubtitleTrack? track) async {
    if (!capabilities.supportsSubtitles) return;
    final epoch = ++_secondarySubtitleEpoch;
    if (track == null) {
      secondarySubtitle = null;
      _secondarySubtitleCues = const [];
      _secondarySubtitleMaxDurationSec = 0.0;
      secondarySubtitleTextNotifier.value = null;
      if (!_disposed) _notifyStateChanged();
      return;
    }
    secondarySubtitle = track;
    _secondarySubtitleCues = const [];
    _secondarySubtitleMaxDurationSec = 0.0;
    secondarySubtitleTextNotifier.value = null;
    onUserInteraction();
    if (!_disposed) _notifyStateChanged();

    final raw = await _playbackRepository.fetchRawSubtitleVtt(track.url);
    if (_disposed ||
        epoch != _secondarySubtitleEpoch ||
        secondarySubtitle?.url != track.url) {
      return;
    }
    if (raw == null || raw.trim().isEmpty) {
      _secondarySubtitleCues = const [];
      secondarySubtitleTextNotifier.value = null;
      _notifyStateChanged();
      return;
    }
    final cues = parseSubtitleCues(raw);
    var maxDur = 0.0;
    for (final cue in cues) {
      final dur = cue.endSeconds - cue.startSeconds;
      if (dur > maxDur) maxDur = dur;
    }
    _secondarySubtitleCues = cues;
    _secondarySubtitleMaxDurationSec = maxDur;
    _updateSecondarySubtitleText(playerSnapshot.position);
    if (!_disposed) {
      _notifyStateChanged();
    }
  }

  Future<void> _loadPrimarySubtitleCues(SubtitleTrack? track) async {
    final epoch = ++_primarySubtitleCuesEpoch;
    if (track == null || track.url.trim().isEmpty) {
      primarySubtitleCues = const [];
      isLoadingPrimarySubtitleCues = false;
      return;
    }
    isLoadingPrimarySubtitleCues = true;
    final raw = await _playbackRepository.fetchRawSubtitleVtt(track.url);
    if (_disposed ||
        epoch != _primarySubtitleCuesEpoch ||
        selectedSubtitle?.url != track.url) {
      return;
    }
    primarySubtitleCues =
        (raw != null && raw.trim().isNotEmpty) ? parseSubtitleCues(raw) : const [];
    isLoadingPrimarySubtitleCues = false;
    if (!_disposed) {
      _notifyStateChanged();
    }
  }

  List<SubtitleCue> searchPrimarySubtitleCues(String query) {
    final clean = normalizeViText(query);
    if (clean.isEmpty) return primarySubtitleCues;
    return primarySubtitleCues
        .where((cue) => normalizeViText(cue.text).contains(clean))
        .toList(growable: false);
  }

  Future<void> jumpToSubtitleCue(SubtitleCue cue) async {
    final ms = (cue.startSeconds * 1000).round();
    await seekTo(Duration(milliseconds: ms < 0 ? 0 : ms));
  }

  String _subtitleIdentityKey(SubtitleTrack track) =>
      '${track.languageCode.trim().toLowerCase()}|${track.label.trim().toLowerCase()}';

  Map<String, dynamic> _buildSubtitleContext() {
    final d = detail;
    return {
      'titleSlug': slug,
      if (d != null) ...{
        'title': d.title,
        if (d.originalTitle != null && d.originalTitle!.trim().isNotEmpty)
          'originalTitle': d.originalTitle!.trim(),
        if (d.synopsis != null && d.synopsis!.trim().isNotEmpty)
          'synopsis': d.synopsis!.trim(),
        if (d.countryName != null && d.countryName!.trim().isNotEmpty)
          'countryName': d.countryName!.trim(),
        if (d.genres.isNotEmpty)
          'genres': d.genres.map((g) => g.name).toList(growable: false),
      },
    };
  }

  Future<List<SubtitleTrack>> _applyDiscoveredSubtitles(
    List<SubtitleTrack> fetched,
  ) async {
    final existingUrls = {
      ...(activeSession?.subtitles ?? const <SubtitleTrack>[]).map((s) => s.url),
      ...externalSubtitles.map((s) => s.url),
    };
    final existingKeys = {
      ...(activeSession?.subtitles ?? const <SubtitleTrack>[])
          .map(_subtitleIdentityKey),
      ...externalSubtitles.map(_subtitleIdentityKey),
    };
    final deduped = <SubtitleTrack>[];
    for (final track in fetched) {
      final identityKey = _subtitleIdentityKey(track);
      if (!existingUrls.contains(track.url) &&
          !existingKeys.contains(identityKey)) {
        existingUrls.add(track.url);
        existingKeys.add(identityKey);
        deduped.add(track);
      }
    }
    _discoveredSubtitles = deduped;

    final merged = allSubtitles;
    if (subtitlesEnabled && selectedSubtitle == null && merged.isNotEmpty) {
      final preferred = merged.cast<SubtitleTrack?>().firstWhere(
            (s) =>
                s != null &&
                (s.languageCode.toLowerCase().startsWith('vi') || s.isDefault),
            orElse: () => merged.first,
          );
      if (preferred != null) {
        selectedSubtitle = preferred;
        await _playerEngine.selectSubtitle(preferred);
        unawaited(_loadPrimarySubtitleCues(preferred));
        if (subtitleDelaySeconds.abs() >= 0.01) {
          await _playerEngine.setSubtitleDelay(subtitleDelaySeconds);
        }
      }
    }
    if (!_disposed && isAiDubbingEnabled && selectedSubtitle != null) {
      await _loadCuesForSelectedSubtitle();
    }
    return merged;
  }

  Future<List<SubtitleTrack>> _fetchEpisodeSubtitlesShared(String episodeId) {
    final inFlight = _inFlightSubtitleSearchFuture;
    if (inFlight != null && _inFlightSubtitleSearchEpisodeId == episodeId) {
      return inFlight;
    }
    final context = _buildSubtitleContext();
    final token = ++_inFlightSubtitleSearchToken;
    final future = () async {
      try {
        return await _playbackRepository.fetchEpisodeSubtitles(
          episodeId,
          titleSlug: slug,
          context: context,
        );
      } finally {
        if (_inFlightSubtitleSearchToken == token) {
          _inFlightSubtitleSearchFuture = null;
          _inFlightSubtitleSearchEpisodeId = null;
        }
      }
    }();
    _inFlightSubtitleSearchEpisodeId = episodeId;
    _inFlightSubtitleSearchFuture = future;
    return future;
  }

  Future<void> _discoverSubtitlesInBackground(String episodeId) async {
    if (!capabilities.supportsSubtitles) return;
    try {
      final fetched = await _fetchEpisodeSubtitlesShared(episodeId);
      if (_disposed ||
          !capabilities.supportsSubtitles ||
          currentEpisode?.id != episodeId ||
          fetched.isEmpty) {
        return;
      }
      await _applyDiscoveredSubtitles(fetched);
      if (!_disposed) {
        _notifyStateChanged();
      }
    } catch (_) {}
  }

  Future<List<SubtitleTrack>> refreshAutoVietsub() async {
    final ep = currentEpisode;
    if (ep == null || !capabilities.supportsSubtitles) {
      return allSubtitles;
    }
    final epoch = ++_subtitleSearchEpoch;
    isSearchingSubtitles = true;
    _notifyStateChanged();
    try {
      final fetched = await _fetchEpisodeSubtitlesShared(ep.id);
      if (_disposed ||
          epoch != _subtitleSearchEpoch ||
          currentEpisode?.id != ep.id) {
        return allSubtitles;
      }
      final applied = await _applyDiscoveredSubtitles(fetched);
      if (_disposed ||
          epoch != _subtitleSearchEpoch ||
          currentEpisode?.id != ep.id) {
        return allSubtitles;
      }
      return applied;
    } catch (_) {
      return allSubtitles;
    } finally {
      if (!_disposed && epoch == _subtitleSearchEpoch) {
        isSearchingSubtitles = false;
        _notifyStateChanged();
      }
    }
  }

  Future<SubtitleTrack> importAndTranslateVietsub({
    String? url,
    String? content,
    String? localFilePath,
    String? label,
    bool translateToVi = true,
  }) async {
    if (!capabilities.supportsSubtitles) {
      throw StateError('Nguồn phát hiện tại không hỗ trợ phụ đề.');
    }
    final epoch = ++_subtitleImportEpoch;
    final targetEpisodeId = currentEpisode?.id;
    isTranslatingSubtitle = true;
    onUserInteraction();
    _notifyStateChanged();
    try {
      var resolvedUrl = url?.trim();
      var resolvedContent = content;
      final candidateLocal = (localFilePath != null &&
              localFilePath.trim().isNotEmpty)
          ? localFilePath.trim()
          : (resolvedContent == null &&
                  resolvedUrl != null &&
                  resolvedUrl.isNotEmpty &&
                  !resolvedUrl.startsWith('http://') &&
                  !resolvedUrl.startsWith('https://'))
              ? resolvedUrl
              : null;

      if (candidateLocal != null) {
        final localText = await PlatformInfo.readLocalFileText(candidateLocal);
        if (_disposed ||
            epoch != _subtitleImportEpoch ||
            currentEpisode?.id != targetEpisodeId) {
          throw StateError('Đã chuyển tập trong khi đọc phụ đề.');
        }
        if (localText == null || localText.trim().isEmpty) {
          throw StateError(
            PlatformInfo.isWeb
                ? 'Trình duyệt Web chỉ hỗ trợ phụ đề dạng liên kết (https://...).'
                : 'Không thể đọc tệp phụ đề trên thiết bị.',
          );
        }
        resolvedContent = localText;
        resolvedUrl = null;
      }

      final result = await _playbackRepository.createVietsubTrackWithProgress(
        url: resolvedUrl,
        content: resolvedContent,
        label: label,
        translateToVi: translateToVi,
        context: _buildSubtitleContext(),
        progressive: true,
        startSeconds: playerSnapshot.position.inSeconds,
      );
      final track = result.track;
      if (_disposed ||
          epoch != _subtitleImportEpoch ||
          currentEpisode?.id != targetEpisodeId) {
        return track;
      }
      externalSubtitles = [
        ...externalSubtitles.where((s) => s.url != track.url),
        track,
      ];
      selectedSubtitle = track;
      subtitleDelaySeconds = 0.0;
      await _playerEngine.addExternalSubtitle(track);
      if (_disposed ||
          epoch != _subtitleImportEpoch ||
          currentEpisode?.id != targetEpisodeId) {
        return track;
      }
      await _playerEngine.setSubtitleDelay(0.0);
      _persistEpisodeSubtitleDelay(0.0, immediate: true);
      unawaited(_loadPrimarySubtitleCues(track));
      if (_disposed ||
          epoch != _subtitleImportEpoch ||
          currentEpisode?.id != targetEpisodeId) {
        return track;
      }
      final progJob = result.progressiveJob;
      if (progJob != null && !progJob.isTerminal) {
        _attachAiSubtitleJobPoller(progJob);
      }
      if (isAiDubbingEnabled) {
        if (progJob != null && progJob.cues.isNotEmpty) {
          _setAiDubCues(progJob.cues);
          _loadedDubCueUrl = track.url;
          aiDubState = AiDubState.active;
          aiDubError = null;
          _prefetchUpcomingAiDubCues();
          _syncAiDubWithSnapshot(playerSnapshot);
        } else {
          await _loadCuesForSelectedSubtitle();
        }
      }
      return track;
    } finally {
      if (!_disposed && epoch == _subtitleImportEpoch) {
        isTranslatingSubtitle = false;
        _notifyStateChanged();
      }
    }
  }

  void _cancelAiSubtitleGeneration({bool clearStatus = true}) {
    _aiSubtitleJobEpoch += 1;
    _aiSubtitlePollTimer?.cancel();
    _aiSubtitlePollTimer = null;
    _activeAiSubtitleJobId = null;
    _lastAppliedAiSubRevision = 0;
    _lastAppliedAiSubJobId = null;
    _lastAiSubCueCount = 0;
    _lastAiSubProcessedSeconds = 0;
    _consecutiveAiSubPollErrors = 0;
    _isPollingAiSubtitles = false;
    isGeneratingAiSubtitles = false;
    if (clearStatus) {
      _retargetCooldownTimer?.cancel();
      _retargetCooldownTimer = null;
      _pendingRetargetSeconds = null;
      aiSubtitleStatusMessage = null;
      aiSubtitleProgress = null;
      _coveredAiSubtitleRanges = const [];
      _lastAutoRetargetAt = null;
    }
  }

  void _cancelBackendAiSubtitleJob() {
    final jobId = _activeAiSubtitleJobId;
    final shouldCancel =
        jobId != null && jobId.isNotEmpty && isGeneratingAiSubtitles;
    _cancelAiSubtitleGeneration(clearStatus: true);
    if (shouldCancel) {
      unawaited(
        _playbackRepository.cancelAutoGenerateVietsub(jobId).catchError((_) {}),
      );
    }
  }

  void _scheduleNextAiSubtitlePoll(
    String jobId,
    int jobEpoch,
    int cueCount,
    int processedSeconds,
  ) {
    _aiSubtitlePollTimer?.cancel();
    final int delayMs;
    if (cueCount <= 0) {
      delayMs = 1200;
    } else {
      final posSec = playerSnapshot.position.inMilliseconds / 1000.0;
      final aheadSec = processedSeconds - posSec;
      delayMs = aheadSec > 120.0 ? 4000 : 2500;
    }
    _aiSubtitlePollTimer = Timer(
      Duration(milliseconds: delayMs),
      () => unawaited(_pollAiSubtitleJob(jobId, jobEpoch)),
    );
  }

  void _attachAiSubtitleJobPoller(AiSubtitleJobSnapshot snapshot) {
    if (_disposed || snapshot.jobId.isEmpty || snapshot.isTerminal) return;
    _cancelAiSubtitleGeneration(clearStatus: false);
    final jobEpoch = _aiSubtitleJobEpoch;
    _activeAiSubtitleJobId = snapshot.jobId;
    _lastAppliedAiSubJobId = snapshot.jobId;
    _lastAppliedAiSubRevision = snapshot.revision;
    _lastAiSubCueCount = snapshot.cueCount;
    _lastAiSubProcessedSeconds = snapshot.processedSeconds;
    if (snapshot.coveredRanges.isNotEmpty) {
      _coveredAiSubtitleRanges = snapshot.coveredRanges;
    }
    isGeneratingAiSubtitles = true;
    aiSubtitleProgress = snapshot.progress;
    _consecutiveAiSubPollErrors = 0;
    _scheduleNextAiSubtitlePoll(
      snapshot.jobId,
      jobEpoch,
      snapshot.cueCount,
      snapshot.processedSeconds,
    );
  }

  Future<void> _pollAiSubtitleJob(String jobId, int jobEpoch) async {
    if (_disposed ||
        _activeAiSubtitleJobId != jobId ||
        jobEpoch != _aiSubtitleJobEpoch ||
        _isPollingAiSubtitles) {
      return;
    }
    _isPollingAiSubtitles = true;
    try {
      final next = await _playbackRepository.fetchAutoGenerateVietsubStatus(
        jobId,
        sinceRevision:
            _lastAppliedAiSubRevision > 0 ? _lastAppliedAiSubRevision : null,
      );
      if (_disposed ||
          _activeAiSubtitleJobId != jobId ||
          jobEpoch != _aiSubtitleJobEpoch) {
        return;
      }
      _consecutiveAiSubPollErrors = 0;
      await _applyAiSubtitleSnapshot(next);
      if (!next.isTerminal &&
          !_disposed &&
          _activeAiSubtitleJobId == jobId &&
          jobEpoch == _aiSubtitleJobEpoch) {
        _scheduleNextAiSubtitlePoll(
          jobId,
          jobEpoch,
          next.cueCount,
          next.processedSeconds,
        );
      }
    } catch (e) {
      if (_disposed ||
          _activeAiSubtitleJobId != jobId ||
          jobEpoch != _aiSubtitleJobEpoch) {
        return;
      }
      _consecutiveAiSubPollErrors += 1;
      if (_isTransientAiSubPollError(e) && _consecutiveAiSubPollErrors <= 5) {
        _scheduleNextAiSubtitlePoll(
          jobId,
          jobEpoch,
          _lastAiSubCueCount,
          _lastAiSubProcessedSeconds,
        );
        return;
      }
      _cancelAiSubtitleGeneration(clearStatus: false);
      aiSubtitleStatusMessage = formatUserError(e);
      if (isAiDubbingEnabled && selectedSubtitle == null) {
        _setAiDubError(aiSubtitleStatusMessage!);
      }
      _notifyStateChanged();
    } finally {
      _isPollingAiSubtitles = false;
    }
  }

  void _requestAutoRetarget(int targetSeconds) {
    final now = DateTime.now();
    final last = _lastAutoRetargetAt;
    if (last == null || now.difference(last).inSeconds >= 6) {
      _pendingRetargetSeconds = null;
      _retargetCooldownTimer?.cancel();
      _retargetCooldownTimer = null;
      unawaited(
        generateAutoVietsubFromAudio(
          autoEnableDub: isAiDubbingEnabled,
          forceStartSeconds: targetSeconds,
        ),
      );
      return;
    }
    _pendingRetargetSeconds = targetSeconds;
    if (_retargetCooldownTimer == null) {
      final elapsedMs = now.difference(last).inMilliseconds;
      final waitMs = math.max(50, 6000 - elapsedMs);
      _retargetCooldownTimer = Timer(Duration(milliseconds: waitMs), () {
        _retargetCooldownTimer = null;
        final pending = _pendingRetargetSeconds;
        _pendingRetargetSeconds = null;
        if (_disposed || pending == null) return;
        if (!capabilities.supportsSubtitles ||
            !capabilities.supportsAiDubbing ||
            offlineRecord != null ||
            _activeAiSubtitleJobId == null) {
          return;
        }
        if (!_isPositionCoveredByAiSubtitles(pending.toDouble())) {
          unawaited(
            generateAutoVietsubFromAudio(
              autoEnableDub: isAiDubbingEnabled,
              forceStartSeconds: pending,
            ),
          );
        }
      });
    }
  }

  bool _isTransientAiSubPollError(Object error) {
    if (error is TimeoutException) return true;
    if (error is DomainApiException) {
      final code = error.statusCode;
      if (code == 404 || code == 422 || code == 400 || code == 401 || code == 403) {
        return false;
      }
      return code == 408 || code == 0 || code == 429 || code >= 500;
    }
    return false;
  }

  Future<void> cancelAutoVietsub() async {
    final jobId = _activeAiSubtitleJobId;
    _cancelAiSubtitleGeneration(clearStatus: false);
    aiSubtitleProgress = null;
    aiSubtitleStatusMessage = 'Đã hủy tạo phụ đề AI.';
    if (isAiDubbingEnabled && selectedSubtitle == null) {
      aiDubState = AiDubState.noSubtitles;
      aiDubError =
          'Chưa có phụ đề để đọc. Hãy bấm Tìm Vietsub hoặc Nạp phụ đề ngoài.';
    }
    if (!_disposed) {
      _notifyStateChanged();
    }
    if (jobId != null && jobId.isNotEmpty) {
      try {
        await _playbackRepository.cancelAutoGenerateVietsub(jobId);
      } catch (_) {}
    }
  }

  bool _isPositionCoveredByAiSubtitles(double sec) {
    if (_coveredAiSubtitleRanges.isEmpty) return true;
    for (final range in _coveredAiSubtitleRanges) {
      if (range.length >= 2 && sec >= range[0] - 1.0 && sec <= range[1] + 1.0) {
        return true;
      }
    }
    return false;
  }

  Future<void> _applyAiSubtitleSnapshot(
    AiSubtitleJobSnapshot snapshot,
  ) async {
    if (_disposed) return;
    aiSubtitleProgress = snapshot.progress;
    _lastAiSubCueCount = snapshot.cueCount;
    _lastAiSubProcessedSeconds = snapshot.processedSeconds;
    if (snapshot.coveredRanges.isNotEmpty) {
      _coveredAiSubtitleRanges = snapshot.coveredRanges;
    }

    if (snapshot.status == 'error') {
      _cancelAiSubtitleGeneration(clearStatus: false);
      aiSubtitleStatusMessage =
          snapshot.error ?? 'Không thể tạo phụ đề AI từ âm thanh.';
      if (isAiDubbingEnabled && selectedSubtitle == null) {
        _setAiDubError(aiSubtitleStatusMessage!);
      }
      if (!_disposed) _notifyStateChanged();
      return;
    }

    final stageLabel = _playbackRepository.getAsrJobStageLabel(snapshot.jobId);
    if (snapshot.status == 'completed') {
      _aiSubtitlePollTimer?.cancel();
      _aiSubtitlePollTimer = null;
      _isPollingAiSubtitles = false;
      isGeneratingAiSubtitles = false;
      aiSubtitleProgress = 1.0;
      aiSubtitleStatusMessage =
          'Đã tạo xong ${snapshot.cueCount} câu phụ đề tiếng Việt';
    } else if (snapshot.status == 'paused') {
      _aiSubtitlePollTimer?.cancel();
      _aiSubtitlePollTimer = null;
      _isPollingAiSubtitles = false;
      isGeneratingAiSubtitles = false;
      aiSubtitleStatusMessage =
          'Đã dịch ${snapshot.cueCount} câu thoại (tạm dừng, sẽ tiếp tục khi xem tới)';
    } else if (snapshot.cueCount > 0) {
      final pct = snapshot.progress != null
          ? ' (${(snapshot.progress! * 100).round()}%)'
          : '';
      aiSubtitleStatusMessage = (stageLabel != null && stageLabel.isNotEmpty)
          ? '$stageLabel · ${snapshot.cueCount} câu$pct'
          : 'Đã nhận diện ${snapshot.cueCount} câu thoại, đang dịch tiếp$pct...';
    } else {
      aiSubtitleStatusMessage = (stageLabel != null && stageLabel.isNotEmpty)
          ? stageLabel
          : 'Đang nghe và nhận diện lời thoại từ âm thanh...';
    }

    final track = snapshot.track;
    final isNewJob =
        snapshot.jobId.isNotEmpty && snapshot.jobId != _lastAppliedAiSubJobId;
    final needsApplyTrack = !snapshot.cuesUnchanged &&
        track != null &&
        snapshot.cueCount > 0 &&
        (isNewJob ||
            snapshot.revision > _lastAppliedAiSubRevision ||
            selectedSubtitle == null ||
            (isAiDubbingEnabled && _aiDubCues.isEmpty));
    if (needsApplyTrack) {
      _lastAppliedAiSubJobId = snapshot.jobId;
      _lastAppliedAiSubRevision = snapshot.revision;
      final isSameTrack = selectedSubtitle?.id == track.id;
      final preservedDelay = isSameTrack ? subtitleDelaySeconds : 0.0;
      externalSubtitles = [
        ...externalSubtitles.where(
          (s) => s.id != track.id && s.label != track.label,
        ),
        track,
      ];
      selectedSubtitle = track;
      subtitleDelaySeconds = preservedDelay;
      await _playerEngine.addExternalSubtitle(track);
      await _playerEngine.setSubtitleDelay(preservedDelay);
      if (snapshot.cues.isNotEmpty) {
        primarySubtitleCues = [
          for (var i = 0; i < snapshot.cues.length; i += 1)
            SubtitleCue(
              index: i,
              startSeconds: snapshot.cues[i].startSeconds,
              endSeconds: snapshot.cues[i].endSeconds,
              text: snapshot.cues[i].text,
            ),
        ];
      } else {
        unawaited(_loadPrimarySubtitleCues(track));
      }

      if (!_disposed && isAiDubbingEnabled && snapshot.cues.isNotEmpty) {
        _setAiDubCues(snapshot.cues);
        _loadedDubCueUrl = track.url;
        aiDubState = AiDubState.active;
        aiDubError = null;
        _prefetchUpcomingAiDubCues();
        _syncAiDubWithSnapshot(playerSnapshot);
      }
    }

    if (!_disposed &&
        isAiDubbingEnabled &&
        aiDubState == AiDubState.loading &&
        (snapshot.status == 'completed' || snapshot.status == 'paused')) {
      if (_aiDubCues.isNotEmpty) {
        aiDubState = AiDubState.active;
        aiDubError = null;
        _prefetchUpcomingAiDubCues();
        _syncAiDubWithSnapshot(playerSnapshot);
      } else if (selectedSubtitle != null) {
        unawaited(_loadCuesForSelectedSubtitle());
      } else {
        aiDubState = AiDubState.noSubtitles;
        aiDubError =
            'Chưa có phụ đề để đọc. Hãy bấm Tìm Vietsub hoặc Nạp phụ đề ngoài.';
      }
    }

    if (!_disposed) {
      _notifyStateChanged();
    }
  }

  Future<bool> generateAutoVietsubFromAudio({
    bool autoEnableDub = false,
    int? forceStartSeconds,
  }) async {
    final ep = currentEpisode;
    if (ep == null ||
        !capabilities.supportsSubtitles ||
        !capabilities.supportsAiDubbing ||
        offlineRecord != null) {
      aiSubtitleStatusMessage =
          'Nguồn phát hiện tại không hỗ trợ nhận diện âm thanh trực tiếp.';
      if (isAiDubbingEnabled && selectedSubtitle == null) {
        aiDubState = AiDubState.noSubtitles;
        aiDubError = aiSubtitleStatusMessage;
      }
      if (!_disposed) _notifyStateChanged();
      return false;
    }

    if (autoEnableDub || isAiDubbingEnabled) {
      unawaited(_aiDubbingEngine.prime());
    }

    if (forceStartSeconds == null &&
        isGeneratingAiSubtitles &&
        _activeAiSubtitleJobId != null) {
      return true;
    }

    if (forceStartSeconds != null) {
      _lastAutoRetargetAt = DateTime.now();
      _pendingRetargetSeconds = null;
      _retargetCooldownTimer?.cancel();
      _retargetCooldownTimer = null;
    }
    final priorRevision = _lastAppliedAiSubRevision;
    final priorJobId = _lastAppliedAiSubJobId;
    final priorRanges = _coveredAiSubtitleRanges;
    final priorCueCount = _lastAiSubCueCount;
    final priorProcessedSeconds = _lastAiSubProcessedSeconds;
    _cancelAiSubtitleGeneration(clearStatus: false);
    final jobEpoch = _aiSubtitleJobEpoch;
    _lastAppliedAiSubRevision = priorRevision;
    _lastAppliedAiSubJobId = priorJobId;
    _coveredAiSubtitleRanges = priorRanges;
    _lastAiSubCueCount = priorCueCount;
    _lastAiSubProcessedSeconds = priorProcessedSeconds;
    isGeneratingAiSubtitles = true;
    aiSubtitleProgress = null;
    aiSubtitleStatusMessage = 'Đang kết nối bộ nhận diện lời thoại...';
    if ((autoEnableDub || isAiDubbingEnabled) && _aiDubCues.isEmpty) {
      aiDubState = AiDubState.loading;
      aiDubError = null;
    }
    onUserInteraction();
    _notifyStateChanged();

    try {
      final snapshot = await _playbackRepository.startAutoGenerateVietsub(
        episodeId: ep.id,
        sourceId: selectedSourceId,
        titleSlug: slug,
        startSeconds: forceStartSeconds ?? playerSnapshot.position.inSeconds,
        context: _buildSubtitleContext(),
      );
      if (_disposed ||
          currentEpisode?.id != ep.id ||
          jobEpoch != _aiSubtitleJobEpoch) {
        return false;
      }
      _activeAiSubtitleJobId = snapshot.jobId;
      _consecutiveAiSubPollErrors = 0;
      await _applyAiSubtitleSnapshot(snapshot);

      if (!snapshot.isTerminal &&
          _activeAiSubtitleJobId == snapshot.jobId &&
          jobEpoch == _aiSubtitleJobEpoch) {
        _scheduleNextAiSubtitlePoll(
          snapshot.jobId,
          jobEpoch,
          snapshot.cueCount,
          snapshot.processedSeconds,
        );
      }
      return true;
    } catch (e) {
      if (_disposed || jobEpoch != _aiSubtitleJobEpoch) return false;
      _cancelAiSubtitleGeneration(clearStatus: false);
      aiSubtitleStatusMessage = formatUserError(e);
      if (isAiDubbingEnabled && selectedSubtitle == null) {
        _setAiDubError(aiSubtitleStatusMessage!);
      }
      _notifyStateChanged();
      return false;
    }
  }

  double _computeNeuralServerRate() {
    return (aiDubSpeechRate * aiDubVoice.speedBias).clamp(0.75, 2.25).toDouble();
  }

  double _computeStableAiDubRate(double playbackSpeed) {
    final safeSpeed = playbackSpeed.clamp(0.5, 2.5).toDouble();
    return (_computeNeuralServerRate() * safeSpeed).clamp(0.6, 2.5).toDouble();
  }

  double? _computeCueMaxDuration(int cueIndex) {
    if (cueIndex < 0 || cueIndex >= _aiDubCues.length) return null;
    final cue = _aiDubCues[cueIndex];
    final cueDur = cue.endSeconds - cue.startSeconds;
    if (cueDur <= 0.1) return null;
    var available = cueDur + 0.45;
    if (cueIndex + 1 < _aiDubCues.length) {
      final gapUntilNext =
          _aiDubCues[cueIndex + 1].startSeconds - cue.startSeconds;
      available = gapUntilNext > 0.2
          ? math.min(cueDur + 0.45, gapUntilNext - 0.15)
          : cueDur;
    }
    final clamped = available.clamp(0.45, 30.0);
    return ((clamped * 20).round() / 20.0).toDouble();
  }

  void _setAiDubCues(List<AiDubCue> cues) {
    _aiDubCues = cues;
    if (cues.isEmpty) {
      _aiDubNormalizedTexts = const [];
      _aiDubCueKeys = const [];
      _maxAiDubCueDurationSeconds = 0.0;
      return;
    }
    final normalized = List<String>.filled(cues.length, '', growable: false);
    final keys = List<String>.filled(cues.length, '', growable: false);
    var maxDur = 0.0;
    for (var i = 0; i < cues.length; i += 1) {
      final cue = cues[i];
      final norm = _normalizeDubText(cue.text);
      normalized[i] = norm;
      keys[i] = '${(cue.startSeconds * 10).round()}|$norm';
      final dur = cue.endSeconds - cue.startSeconds;
      if (dur > maxDur) {
        maxDur = dur;
      }
    }
    _aiDubNormalizedTexts = normalized;
    _aiDubCueKeys = keys;
    _maxAiDubCueDurationSeconds = maxDur;
  }

  int _lowerBoundCueIndex(double targetSeconds) {
    final cues = _aiDubCues;
    if (cues.isEmpty) return 0;
    final threshold = targetSeconds - _maxAiDubCueDurationSeconds - 0.5;
    var low = 0;
    var high = cues.length;
    while (low < high) {
      final mid = (low + high) >> 1;
      if (cues[mid].startSeconds < threshold) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }

  void _prefetchUpcomingAiDubCues({
    int? fromIndex,
    double? overridePositionSeconds,
  }) {
    if (_aiDubCues.isEmpty) return;
    var startIdx = fromIndex;
    if (startIdx == null) {
      final baseSec = overridePositionSeconds ??
          (playerSnapshot.position.inMilliseconds / 1000.0);
      final sec = baseSec - subtitleDelaySeconds;
      final candidate = _lowerBoundCueIndex(sec);
      var found = -1;
      for (var i = candidate; i < _aiDubCues.length; i += 1) {
        if (_aiDubCues[i].endSeconds >= sec) {
          found = i;
          break;
        }
      }
      startIdx = found >= 0 ? found : (candidate < _aiDubCues.length ? candidate : 0);
    } else {
      startIdx += 1;
    }
    final serverRate = _computeNeuralServerRate();
    for (var offset = 0; offset < 4; offset += 1) {
      final idx = startIdx + offset;
      if (idx >= 0 && idx < _aiDubCues.length) {
        _aiDubbingEngine.prefetchUrl(
          _playbackRepository.buildAiDubTtsUrl(
            _aiDubCues[idx].text,
            voice: aiDubVoice.id,
            rate: serverRate,
            maxDuration: _computeCueMaxDuration(idx),
          ),
        );
      }
    }
  }

  void _scheduleDebouncedAiDubPrefetch() {
    _aiDubPrefetchDebounceTimer?.cancel();
    _aiDubPrefetchDebounceTimer = Timer(const Duration(milliseconds: 220), () {
      _aiDubPrefetchDebounceTimer = null;
      if (_disposed || !isAiDubbingEnabled || _aiDubCues.isEmpty) return;
      _prefetchUpcomingAiDubCues();
    });
  }

  String _normalizeDubText(String text) =>
      text.replaceAll(WatchViewModel._wsRegex, ' ').trim().toLowerCase();

  void _resetAiDubCursorForSeek() {
    _aiDubPlaybackEpoch += 1;
    _isAiDubSpeaking = false;
    _activeSpokenCueKey = null;
    _lastSpokenCueStartSeconds = -1.0;
    _lastSpokenCueEndSeconds = -1.0;
    _lastSpokenNormalizedText = null;
    _spokenCueKeys.clear();
    _isAiDubEnginePaused = false;
    aiDubActiveCueText = null;
    _aiDubbingEngine.cancelPrefetches();
    unawaited(_aiDubbingEngine.stop());
    unawaited(_setOriginalAudioDucked(false));
  }

  Future<void> unlockAiDubAudio() async {
    onUserInteraction();
    aiDubAutoplayBlocked = false;
    await _aiDubbingEngine.prime();
    _aiDubPlaybackEpoch += 1;
    _isAiDubSpeaking = false;
    _activeSpokenCueKey = null;
    _lastSpokenCueStartSeconds = -1.0;
    _lastSpokenCueEndSeconds = -1.0;
    _lastSpokenNormalizedText = null;
    _spokenCueKeys.clear();
    aiDubActiveCueText = null;
    if (!_disposed) {
      _notifyStateChanged();
      _syncAiDubWithSnapshot(playerSnapshot);
    }
  }

  Future<void> toggleAiDubbing(bool enabled) async {
    onUserInteraction();
    if (!enabled) {
      await _resetAiDubState(disable: true, clearCueCache: false);
      return;
    }
    if (!capabilities.supportsAiDubbing) {
      await _resetAiDubState(disable: true, clearCueCache: false);
      aiDubError = 'Nguồn phát hiện tại không hỗ trợ lồng tiếng AI.';
      if (!_disposed) _notifyStateChanged();
      return;
    }

    unawaited(_aiDubbingEngine.prime());
    isAiDubbingEnabled = true;
    aiDubError = null;
    aiDubAutoplayBlocked = false;
    _consecutiveAiDubTtsErrors = 0;
    if (aiDubState == AiDubState.error) {
      _spokenCueKeys.clear();
      _lastSpokenCueStartSeconds = -1.0;
      _lastSpokenCueEndSeconds = -1.0;
      _lastSpokenNormalizedText = null;
      _isAiDubSpeaking = false;
      _activeSpokenCueKey = null;
      aiDubActiveCueText = null;
    }
    _notifyStateChanged();

    var triedLoadDuringRefresh = false;
    if (selectedSubtitle == null) {
      if (allSubtitles.isEmpty) {
        try {
          await refreshAutoVietsub();
          triedLoadDuringRefresh = selectedSubtitle != null;
        } catch (_) {}
      } else {
        final viFirst = allSubtitles.cast<SubtitleTrack?>().firstWhere(
              (s) =>
                  s != null &&
                  (s.languageCode.toLowerCase().startsWith('vi') ||
                      s.label.toLowerCase().contains('việt')),
              orElse: () => allSubtitles.first,
            );
        if (viFirst != null) {
          selectedSubtitle = viFirst;
          await _playerEngine.selectSubtitle(viFirst);
        }
      }
    }

    if (_disposed || !isAiDubbingEnabled) return;
    final posSec = playerSnapshot.position.inMilliseconds / 1000.0;
    final needsRetarget = _activeAiSubtitleJobId != null &&
        _coveredAiSubtitleRanges.isNotEmpty &&
        !_isPositionCoveredByAiSubtitles(posSec);

    if (selectedSubtitle == null || needsRetarget) {
      if (capabilities.supportsSubtitles &&
          capabilities.supportsAiDubbing &&
          currentEpisode != null &&
          offlineRecord == null) {
        await generateAutoVietsubFromAudio(
          autoEnableDub: true,
          forceStartSeconds: needsRetarget ? playerSnapshot.position.inSeconds : null,
        );
        return;
      }
      if (selectedSubtitle == null) {
        await _loadCuesForSelectedSubtitle();
        return;
      }
    }

    if (triedLoadDuringRefresh) {
      if (aiDubState == AiDubState.active &&
          playerSnapshot.isPlaying &&
          !_disposed) {
        _syncAiDubWithSnapshot(playerSnapshot);
      }
      return;
    }

    final loaded = await _loadCuesForSelectedSubtitle();
    if (loaded && playerSnapshot.isPlaying && !_disposed) {
      _syncAiDubWithSnapshot(playerSnapshot);
    }
  }

  Future<bool> _loadCuesForSelectedSubtitle() async {
    final epoch = ++_aiDubCueLoadEpoch;
    final track = selectedSubtitle;
    if (track == null) {
      _setAiDubCues(const []);
      _loadedDubCueUrl = null;
      aiDubState = AiDubState.noSubtitles;
      aiDubError =
          'Chưa có phụ đề để đọc. Hãy bấm Tìm Vietsub hoặc Nạp phụ đề ngoài.';
      if (!_disposed) _notifyStateChanged();
      return false;
    }

    if (_loadedDubCueUrl == track.url && _aiDubCues.isNotEmpty) {
      aiDubState = AiDubState.active;
      aiDubError = null;
      if (!_disposed) _notifyStateChanged();
      return true;
    }

    aiDubState = AiDubState.loading;
    aiDubError = null;
    if (!_disposed) _notifyStateChanged();

    try {
      final lowerLang = track.languageCode.toLowerCase();
      final lowerLabel = track.label.toLowerCase();
      final lowerUrl = track.url.toLowerCase();
      final isViTrack = lowerLang.startsWith('vi') ||
          lowerLabel.contains('việt') ||
          lowerLabel.contains('vietsub') ||
          lowerUrl.contains('/subtitles/cached/');
      final trimmedUrl = track.url.trim();
      final isRemoteHttp = trimmedUrl.startsWith('http://') ||
          trimmedUrl.startsWith('https://');
      String? localText;
      if (!isRemoteHttp && !trimmedUrl.startsWith('content://')) {
        localText = await PlatformInfo.readLocalFileText(trimmedUrl);
        if (_disposed || epoch != _aiDubCueLoadEpoch) return false;
        if (localText == null || localText.trim().isEmpty) {
          if (!_disposed && isAiDubbingEnabled) {
            _setAiDubError('Không thể đọc tệp phụ đề cục bộ để lồng tiếng.');
            _notifyStateChanged();
          }
          return false;
        }
      }
      final result = await _playbackRepository.fetchAiDubCuesProgressive(
        vttUrl: localText != null ? null : trimmedUrl,
        vttText: localText,
        translateToVi: !isViTrack,
        context: _buildSubtitleContext(),
        startSeconds: playerSnapshot.position.inSeconds,
      );
      if (_disposed || epoch != _aiDubCueLoadEpoch || !isAiDubbingEnabled) {
        return false;
      }
      final cues = result.cues;
      _setAiDubCues(cues);
      if (result.track != null && result.track!.url.isNotEmpty) {
        final resolvedTrack = result.track!;
        externalSubtitles = [
          ...externalSubtitles.where(
            (s) => s.id != resolvedTrack.id && s.url != resolvedTrack.url,
          ),
          resolvedTrack,
        ];
        selectedSubtitle = resolvedTrack;
        _loadedDubCueUrl = resolvedTrack.url;
      } else {
        _loadedDubCueUrl = track.url;
      }
      final progJob = result.progressiveJob;
      if (progJob != null && !progJob.isTerminal) {
        _attachAiSubtitleJobPoller(progJob);
      }
      _aiDubPlaybackEpoch += 1;
      _consecutiveAiDubTtsErrors = 0;
      _activeSpokenCueKey = null;
      _lastSpokenCueStartSeconds = -1.0;
      _lastSpokenCueEndSeconds = -1.0;
      _lastSpokenNormalizedText = null;
      _spokenCueKeys.clear();
      _isAiDubSpeaking = false;
      aiDubActiveCueText = null;
      if (cues.isEmpty) {
        aiDubState = AiDubState.noSubtitles;
        aiDubError = 'Phụ đề hiện tại chưa có câu thoại nào để lồng tiếng.';
        _notifyStateChanged();
        return false;
      }
      aiDubState = AiDubState.active;
      _prefetchUpcomingAiDubCues();
      _notifyStateChanged();
      return true;
    } catch (e) {
      if (!_disposed && epoch == _aiDubCueLoadEpoch) {
        _setAiDubError(formatUserError(e));
        _notifyStateChanged();
      }
      return false;
    }
  }

  Future<void> setAiDubVoice(AiDubVoiceProfile voice) async {
    aiDubVoice = voice;
    onUserInteraction();
    _saveSettingsImmediate((s) => s.copyWith(aiDubVoice: voice.id));
    _aiDubbingEngine.cancelPrefetches();
    await _aiDubbingEngine.setRate(
      _computeStableAiDubRate(playerSnapshot.playbackSpeed),
      preservePitch: voice.preservePitch,
    );
    _scheduleDebouncedAiDubPrefetch();
    if (!_disposed) _notifyStateChanged();
  }

  Future<void> setAiDubSpeechRate(double nextRate) async {
    aiDubSpeechRate = nextRate.clamp(0.75, 2.25).toDouble();
    onUserInteraction();
    _aiDubbingEngine.cancelPrefetches();
    await _aiDubbingEngine.setRate(
      _computeStableAiDubRate(playerSnapshot.playbackSpeed),
      preservePitch: aiDubVoice.preservePitch,
    );
    _scheduleDebouncedAiDubPrefetch();
    if (!_disposed) _notifyStateChanged();
  }

  Future<void> setAiDubVolume(double nextVolume) async {
    aiDubVolume = nextVolume.clamp(0.0, 1.0);
    onUserInteraction();
    await _aiDubbingEngine.setVolume(aiDubVolume);
    if (!_disposed) _notifyStateChanged();
  }

  Future<void> setAiDubOriginalDuckRatio(double nextRatio) async {
    aiDubOriginalDuckRatio = nextRatio.clamp(0.0, 1.0);
    onUserInteraction();
    if (_isOriginalAudioDucked) {
      await _playerEngine.setVolume(_userTargetVolume * aiDubOriginalDuckRatio);
    }
    if (!_disposed) _notifyStateChanged();
  }

  Future<void> _setOriginalAudioDucked(bool duck) async {
    if (_isOriginalAudioDucked == duck) return;
    _isOriginalAudioDucked = duck;
    if (_userTargetVolume <= 0.001) return;
    final target = (duck
            ? (_userTargetVolume * aiDubOriginalDuckRatio)
            : _userTargetVolume)
        .clamp(0.0, 1.0);
    if (!duck) {
      _isRestoringDuckVolume = true;
    }
    try {
      await _playerEngine.setVolume(target);
    } finally {
      if (!duck) {
        _isRestoringDuckVolume = false;
      }
    }
  }

  void _syncAiDubWithSnapshot(PlayerSnapshot snapshot) {
    final posSec = snapshot.position.inMilliseconds / 1000.0;
    final durSec = snapshot.duration.inSeconds;
    final lookaheadSec = durSec > 0
        ? math.min(posSec + 25.0, durSec.toDouble())
        : (posSec + 25.0);
    if (!isGeneratingAiSubtitles &&
        _activeAiSubtitleJobId != null &&
        _coveredAiSubtitleRanges.isNotEmpty &&
        !_isPositionCoveredByAiSubtitles(lookaheadSec) &&
        capabilities.supportsSubtitles &&
        capabilities.supportsAiDubbing &&
        offlineRecord == null) {
      _requestAutoRetarget(snapshot.position.inSeconds);
    }

    if (!capabilities.supportsAiDubbing ||
        !isAiDubbingEnabled ||
        aiDubState != AiDubState.active ||
        _aiDubCues.isEmpty) {
      _lastObservedPosition = snapshot.position;
      return;
    }

    if (!snapshot.isPlaying) {
      _lastObservedPosition = snapshot.position;
      if (!_isAiDubEnginePaused) {
        _isAiDubEnginePaused = true;
        unawaited(_aiDubbingEngine.pause());
        unawaited(_setOriginalAudioDucked(false));
      }
      return;
    }

    final safeSpeed = snapshot.playbackSpeed.clamp(0.5, 2.5).toDouble();
    final deltaMs = (snapshot.position - _lastObservedPosition).inMilliseconds;
    final forwardJumpThresholdMs = (4000 * safeSpeed).round();
    if ((deltaMs < -1200 || deltaMs > forwardJumpThresholdMs) &&
        (_isAiDubSpeaking || _spokenCueKeys.isNotEmpty)) {
      _resetAiDubCursorForSeek();
    }
    _lastObservedPosition = snapshot.position;

    if (_isAiDubSpeaking) {
      if (_isAiDubEnginePaused && aiDubActiveCueText != null) {
        _isAiDubEnginePaused = false;
        unawaited(_aiDubbingEngine.resume());
        unawaited(_setOriginalAudioDucked(true));
      }
      return;
    }

    final effectiveSec =
        (snapshot.position.inMilliseconds / 1000.0) - subtitleDelaySeconds;

    AiDubCue? nextToSpeak;
    var nextPos = -1;
    String? nextKey;
    String? nextNormText;

    final startIdx = _lowerBoundCueIndex(effectiveSec);
    for (var i = startIdx; i < _aiDubCues.length; i += 1) {
      final cue = _aiDubCues[i];
      if (cue.startSeconds > effectiveSec + 0.04) {
        break;
      }
      final normText = _aiDubNormalizedTexts[i];
      if (normText.isEmpty) {
        continue;
      }
      final key = _aiDubCueKeys[i];
      if (_spokenCueKeys.contains(key)) {
        continue;
      }
      if (_lastSpokenCueStartSeconds >= 0 &&
          cue.startSeconds < _lastSpokenCueStartSeconds - 0.05) {
        continue;
      }
      if (_lastSpokenNormalizedText == normText &&
          cue.startSeconds <= _lastSpokenCueEndSeconds + 0.25) {
        _spokenCueKeys.add(key);
        continue;
      }
      if (effectiveSec <= cue.endSeconds + 0.15) {
        nextToSpeak = cue;
        nextPos = i;
        nextKey = key;
        nextNormText = normText;
        break;
      }
    }

    if (nextToSpeak == null || nextKey == null) {
      if (_isOriginalAudioDucked) {
        unawaited(_setOriginalAudioDucked(false));
      }
      return;
    }

    final selectedCue = nextToSpeak;
    final key = nextKey;
    final epoch = _aiDubPlaybackEpoch;
    final prevStart = _lastSpokenCueStartSeconds;
    final prevEnd = _lastSpokenCueEndSeconds;
    final prevNormText = _lastSpokenNormalizedText;
    var droppedDueToPause = false;
    var cueFailed = false;
    _spokenCueKeys.add(key);
    _activeSpokenCueKey = key;
    _lastSpokenCueStartSeconds = selectedCue.startSeconds;
    _lastSpokenCueEndSeconds = selectedCue.endSeconds;
    _lastSpokenNormalizedText = nextNormText;
    _isAiDubSpeaking = true;
    _isAiDubEnginePaused = false;
    aiDubActiveCueText = selectedCue.text;
    aiDubAutoplayBlocked = false;

    _prefetchUpcomingAiDubCues(fromIndex: nextPos);

    final rate = _computeStableAiDubRate(safeSpeed);
    final serverRate = _computeNeuralServerRate();
    unawaited(
      _aiDubbingEngine.playUrl(
        _playbackRepository.buildAiDubTtsUrl(
          selectedCue.text,
          voice: aiDubVoice.id,
          rate: serverRate,
          maxDuration: _computeCueMaxDuration(nextPos),
        ),
        rate: rate,
        preservePitch: aiDubVoice.preservePitch,
        volume: aiDubVolume,
        onPlaybackStarted: () {
          if (_disposed ||
              epoch != _aiDubPlaybackEpoch ||
              _activeSpokenCueKey != key) {
            return;
          }
          unawaited(_setOriginalAudioDucked(true));
        },
        shouldStartPlayback: () {
          if (_disposed ||
              epoch != _aiDubPlaybackEpoch ||
              _activeSpokenCueKey != key ||
              !isAiDubbingEnabled) {
            return false;
          }
          if (!playerSnapshot.isPlaying) {
            droppedDueToPause = true;
            return false;
          }
          final currentEffectiveSec =
              (playerSnapshot.position.inMilliseconds / 1000.0) -
                  subtitleDelaySeconds;
          if (currentEffectiveSec > selectedCue.endSeconds + 1.20) {
            return false;
          }
          if (currentEffectiveSec > selectedCue.endSeconds + 0.50) {
            final startCheck = _lowerBoundCueIndex(currentEffectiveSec);
            for (var j = startCheck; j < _aiDubCues.length; j += 1) {
              final later = _aiDubCues[j];
              if (later.startSeconds > currentEffectiveSec + 0.04) break;
              if (later.startSeconds > selectedCue.startSeconds &&
                  _aiDubNormalizedTexts[j].isNotEmpty &&
                  currentEffectiveSec <= later.endSeconds + 0.15) {
                return false;
              }
            }
          }
          return true;
        },
        onError: () {
          if (_disposed ||
              epoch != _aiDubPlaybackEpoch ||
              _activeSpokenCueKey != key) {
            return;
          }
          cueFailed = true;
          _consecutiveAiDubTtsErrors += 1;
          if (_consecutiveAiDubTtsErrors >= 3) {
            final changed = aiDubState != AiDubState.error;
            _setAiDubError(
              'Không thể phát âm thanh lồng tiếng lúc này. Vui lòng kiểm tra kết nối và thử lại.',
            );
            if (changed && !_disposed) {
              _notifyStateChanged();
            }
          }
        },
        onCompleted: () {
          if (_disposed ||
              epoch != _aiDubPlaybackEpoch ||
              _activeSpokenCueKey != key) {
            return;
          }
          var shouldNotifyStatus = false;
          if (!cueFailed) {
            _consecutiveAiDubTtsErrors = 0;
            if (aiDubState == AiDubState.active && aiDubError != null) {
              aiDubError = null;
              shouldNotifyStatus = true;
            }
          }
          if (droppedDueToPause) {
            _spokenCueKeys.remove(key);
            _lastSpokenCueStartSeconds = prevStart;
            _lastSpokenCueEndSeconds = prevEnd;
            _lastSpokenNormalizedText = prevNormText;
          }
          _isAiDubSpeaking = false;
          _activeSpokenCueKey = null;
          aiDubActiveCueText = null;
          if (aiDubState == AiDubState.active) {
            _syncAiDubWithSnapshot(playerSnapshot);
          }
          if (!_isAiDubSpeaking) {
            unawaited(_setOriginalAudioDucked(false));
          }
          if (!_disposed && shouldNotifyStatus) {
            _notifyStateChanged();
          }
        },
        onAutoplayBlocked: () {
          if (_disposed ||
              epoch != _aiDubPlaybackEpoch ||
              _activeSpokenCueKey != key) {
            return;
          }
          _consecutiveAiDubTtsErrors = 0;
          _isAiDubSpeaking = false;
          _activeSpokenCueKey = null;
          _spokenCueKeys.remove(key);
          aiDubAutoplayBlocked = true;
          unawaited(_setOriginalAudioDucked(false));
          _notifyStateChanged();
        },
      ),
    );
  }

  Future<void> _resetAiDubState({
    bool disable = false,
    bool clearCueCache = true,
  }) async {
    _aiDubPlaybackEpoch += 1;
    _consecutiveAiDubTtsErrors = 0;
    _isAiDubSpeaking = false;
    _activeSpokenCueKey = null;
    _lastSpokenCueStartSeconds = -1.0;
    _lastSpokenCueEndSeconds = -1.0;
    _lastSpokenNormalizedText = null;
    _spokenCueKeys.clear();
    _isAiDubEnginePaused = false;
    aiDubAutoplayBlocked = false;
    aiDubActiveCueText = null;
    if (disable || clearCueCache) {
      _aiDubPrefetchDebounceTimer?.cancel();
      _aiDubPrefetchDebounceTimer = null;
    }
    if (clearCueCache) {
      _setAiDubCues(const []);
      _loadedDubCueUrl = null;
    }
    if (disable) {
      isAiDubbingEnabled = false;
      aiDubState = AiDubState.idle;
      aiDubError = null;
    }
    await _aiDubbingEngine.stop();
    if (disable) {
      await _aiDubbingEngine.releaseIdleResources();
    }
    await _setOriginalAudioDucked(false);
    if (!_disposed) _notifyStateChanged();
  }
}
