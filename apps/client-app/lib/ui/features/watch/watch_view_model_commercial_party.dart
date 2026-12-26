part of 'watch_view_model.dart';

extension WatchViewModelCommercialParty on WatchViewModel {
  void _triggerSmartDownloadOnCompleted({
    EpisodeItem? completedEpisodeOverride,
    EpisodeItem? nextEpisodeOverride,
  }) {
    final completedEpId = completedEpisodeOverride?.id ??
        currentEpisode?.id ??
        offlineRecord?.episodeId;
    if (completedEpId == null ||
        settingsRepository?.current.smartDownloadsEnabled != true) {
      return;
    }
    final targetNext = nextEpisodeOverride ?? nextEpisode;
    final targetDetail = detail;
    unawaited(
      Future<void>(() async {
        try {
          await _offlineRepository.handleSmartDownloadOnCompleted(
            completedEpisodeId: completedEpId,
            nextEpisode: targetNext,
            titleDetail: targetDetail,
          );
        } catch (_) {}
      }),
    );
  }

  void _handlePlaybackCompleted() {
    _saveLocalProgress(forceCompleted: true);
    commercialRepository?.recordTelemetryEvent(
      eventType: 'complete',
      titleSlug: slug,
      episodeId: currentEpisode?.id,
      sourceId: selectedSourceId,
    );

    if (sleepTimerPreset == SleepTimerPreset.endOfEpisode) {
      sleepTimerPreset = SleepTimerPreset.off;
      sleepTimerRemaining = null;
      cancelAutoNext();
      return;
    }

    _triggerSmartDownloadOnCompleted();

    if (autoNextEnabled && hasNextEpisode && _canAutoAdvanceOrSkip) {
      _startAutoNextCountdown();
    }
  }

  void _startAutoNextCountdown({bool fromOutro = false}) {
    _autoNextTimer?.cancel();
    _autoNextTimer = null;
    _autoNextTriggeredFromOutro = fromOutro;
    if (!autoNextEnabled || !hasNextEpisode || !_canAutoAdvanceOrSkip) {
      _autoNextTriggeredFromOutro = false;
      autoNextCountdownSeconds = null;
      _notifyStateChanged();
      return;
    }
    final countdown = bingeCountdownSeconds;
    if (countdown <= 0) {
      _autoNextTriggeredFromOutro = false;
      autoNextCountdownSeconds = null;
      _notifyStateChanged();
      if (fromOutro) {
        _triggerSmartDownloadOnCompleted();
      }
      unawaited(playNextEpisode(markPreviousCompleted: true));
      return;
    }
    autoNextCountdownSeconds = countdown;
    _notifyStateChanged();
    _autoNextTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_disposed) {
        timer.cancel();
        return;
      }
      if (!autoNextEnabled || !hasNextEpisode || !_canAutoAdvanceOrSkip) {
        timer.cancel();
        _autoNextTimer = null;
        _autoNextTriggeredFromOutro = false;
        autoNextCountdownSeconds = null;
        _notifyStateChanged();
        return;
      }
      final current = autoNextCountdownSeconds;
      if (current == null) {
        timer.cancel();
        return;
      }
      if (current <= 1) {
        timer.cancel();
        _autoNextTimer = null;
        final triggeredFromOutro = _autoNextTriggeredFromOutro;
        _autoNextTriggeredFromOutro = false;
        autoNextCountdownSeconds = null;
        _notifyStateChanged();
        if (triggeredFromOutro) {
          _triggerSmartDownloadOnCompleted();
        }
        unawaited(playNextEpisode(markPreviousCompleted: true));
      } else {
        autoNextCountdownSeconds = current - 1;
      }
    });
  }

  void setAutoNextEnabled(bool enabled) {
    autoNextEnabled = enabled;
    if (!enabled) {
      cancelAutoNext();
    } else {
      _notifyStateChanged();
    }
    final repo = settingsRepository;
    if (repo != null && repo.current.autoPlayNext != enabled) {
      repo.update(repo.current.copyWith(autoPlayNext: enabled));
    }
  }

  void cancelAutoNext() {
    _autoNextTimer?.cancel();
    _autoNextTimer = null;
    _autoNextTriggeredFromOutro = false;
    if (autoNextCountdownSeconds != null) {
      autoNextCountdownSeconds = null;
    }
    if (!_disposed) {
      _notifyStateChanged();
    }
  }

  Future<void> playNextNow() async {
    final fromOutro = _autoNextTriggeredFromOutro;
    final fromAutoNext = isAutoNextCountdownActive || fromOutro;
    cancelAutoNext();
    if (fromOutro) {
      _triggerSmartDownloadOnCompleted();
    }
    await playNextEpisode(markPreviousCompleted: fromAutoNext);
  }

  void setSleepTimer(SleepTimerPreset preset) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    sleepTimerPreset = preset;
    onUserInteraction();

    if (preset == SleepTimerPreset.off ||
        preset == SleepTimerPreset.endOfEpisode) {
      sleepTimerRemaining = null;
      _notifyStateChanged();
      return;
    }

    final minutes = preset.minutes ?? 0;
    sleepTimerRemaining = Duration(minutes: minutes);
    _notifyStateChanged();

    _sleepTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_disposed) {
        timer.cancel();
        return;
      }
      final remaining = sleepTimerRemaining;
      if (remaining == null) {
        timer.cancel();
        return;
      }
      final next = remaining - const Duration(seconds: 1);
      if (next <= Duration.zero) {
        timer.cancel();
        _sleepTimer = null;
        sleepTimerPreset = SleepTimerPreset.off;
        sleepTimerRemaining = null;
        cancelAutoNext();
        _playerEngine.pause();
        _notifyStateChanged();
      } else {
        sleepTimerRemaining = next;
      }
    });
  }

  Future<void> _loadCoinContext(String titleSlug) async {
    final repo = coinRepository;
    if (repo == null) return;
    try {
      final unlocks = await repo.fetchTitleUnlocks(titleSlug);
      if (_disposed) return;
      unlockedEpisodeIds
        ..clear()
        ..addAll(unlocks.unlockedEpisodeIds);
      unlockedEpisodeNumbers
        ..clear()
        ..addAll(unlocks.unlockedEpisodeNumbers);
      _notifyStateChanged();
    } catch (_) {}
    try {
      final wallet = await repo.fetchWallet();
      if (_disposed) return;
      coinBalance = wallet.balance;
      _notifyStateChanged();
    } catch (_) {}
  }

  Future<void> refreshEntitlementAndUnlocks() async {
    if (_disposed) return;
    await _loadCoinContext(detail?.slug ?? slug);
    if (_disposed) return;
    if (lockedEpisodeDetails != null ||
        (activeSession != null && !hasUnlimitedEpisodesAccess)) {
      await retryCurrentPlayback();
    }
  }

  Future<bool> unlockCurrentEpisodeWithCoins() async {
    final repo = coinRepository;
    final ep = currentEpisode;
    if (repo == null || ep == null || isUnlockingWithCoins) return false;

    isUnlockingWithCoins = true;
    unlockErrorMessage = null;
    _notifyStateChanged();

    try {
      final res = await repo.unlockEpisode(
        episodeId: ep.id,
        titleSlug: slug,
        episodeNumber: ep.episodeNumber,
      );
      if (_disposed) return true;
      unlockedEpisodeIds.add(ep.id);
      if (ep.episodeNumber > 0) {
        unlockedEpisodeNumbers.add(ep.episodeNumber);
      }
      if (res.wallet != null) {
        coinBalance = res.wallet!.balance;
      }
      lockedEpisodeDetails = null;
      isUnlockingWithCoins = false;
      await switchEpisode(ep);
      return true;
    } on DomainApiException catch (e) {
      if (_disposed) return false;
      unlockErrorMessage = e.message;
      final balanceRaw = e.details?['currentBalance'];
      if (balanceRaw is num && lockedEpisodeDetails != null) {
        coinBalance = balanceRaw.toInt();
        lockedEpisodeDetails =
            lockedEpisodeDetails!.copyWith(currentBalance: coinBalance);
      }
      return false;
    } catch (e) {
      if (_disposed) return false;
      unlockErrorMessage = formatUserError(e);
      return false;
    } finally {
      if (!_disposed) {
        isUnlockingWithCoins = false;
        _notifyStateChanged();
      }
    }
  }

  Future<void> startRewardAdForUnlock() async {
    final repo = coinRepository;
    final ep = currentEpisode;
    if (repo == null ||
        ep == null ||
        isStartingUnlockAd ||
        activeUnlockAdSession != null) {
      return;
    }

    isStartingUnlockAd = true;
    unlockErrorMessage = null;
    _notifyStateChanged();

    try {
      final session = await repo.startAdReward(
        episodeId: ep.id,
        titleSlug: slug,
      );
      if (_disposed) return;
      activeUnlockAdSession = session;
      adCountdownSeconds = session.minWatchSeconds;
      _cancelUnlockAdTimer();
      if (adCountdownSeconds > 0) {
        _unlockAdTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
          if (_disposed || activeUnlockAdSession == null) {
            timer.cancel();
            return;
          }
          if (adCountdownSeconds <= 1) {
            adCountdownSeconds = 0;
            timer.cancel();
          } else {
            adCountdownSeconds -= 1;
          }
          _notifyStateChanged();
        });
      }
    } on DomainApiException catch (e) {
      if (_disposed) return;
      unlockErrorMessage = e.message;
    } catch (e) {
      if (_disposed) return;
      unlockErrorMessage = formatUserError(e);
    } finally {
      if (!_disposed) {
        isStartingUnlockAd = false;
        _notifyStateChanged();
      }
    }
  }

  void cancelRewardAdForUnlock() {
    _cancelUnlockAdTimer();
    activeUnlockAdSession = null;
    adCountdownSeconds = 0;
    _notifyStateChanged();
  }

  void _cancelUnlockAdTimer() {
    _unlockAdTimer?.cancel();
    _unlockAdTimer = null;
  }

  Future<bool> completeRewardAdForUnlock() async {
    final repo = coinRepository;
    final ep = currentEpisode;
    final session = activeUnlockAdSession;
    if (repo == null ||
        ep == null ||
        session == null ||
        adCountdownSeconds > 0 ||
        isClaimingUnlockAd) {
      return false;
    }

    isClaimingUnlockAd = true;
    unlockErrorMessage = null;
    _notifyStateChanged();

    try {
      final res = await repo.completeAdReward(
        tokenId: session.tokenId,
        autoUnlockEpisodeId: ep.id,
        titleSlug: slug,
        episodeNumber: ep.episodeNumber,
      );
      if (_disposed) return true;
      _cancelUnlockAdTimer();
      activeUnlockAdSession = null;
      adCountdownSeconds = 0;
      unlockedEpisodeIds.add(res.unlockedEpisodeId ?? ep.id);
      if (ep.episodeNumber > 0) {
        unlockedEpisodeNumbers.add(ep.episodeNumber);
      }
      if (res.wallet != null) {
        coinBalance = res.wallet!.balance;
      }
      lockedEpisodeDetails = null;
      isClaimingUnlockAd = false;
      await switchEpisode(ep);
      return true;
    } on DomainApiException catch (e) {
      if (_disposed) return false;
      unlockErrorMessage = e.message;
      return false;
    } catch (e) {
      if (_disposed) return false;
      unlockErrorMessage = formatUserError(e);
      return false;
    } finally {
      if (!_disposed) {
        isClaimingUnlockAd = false;
        _notifyStateChanged();
      }
    }
  }

  Future<void> _checkAndPlayPreRollAd(EpisodeItem episode) async {
    final repo = commercialRepository;
    if (repo == null || offlineRecord != null) return;
    try {
      final schedule = await repo.fetchAdSchedule(
        titleSlug: slug,
        episodeId: episode.id,
      );
      if (_disposed || schedule.adFree || schedule.slots.isEmpty) return;
      final slot = schedule.slots.first;
      activeAdSlot = slot;
      adSecondsRemaining = slot.durationSeconds;
      adElapsedSeconds = 0;
      _adCountdownStarted = false;
      _notifyStateChanged();
    } catch (_) {}
  }

  void startPreRollAdCountdown() {
    final slot = activeAdSlot;
    final repo = commercialRepository;
    if (_disposed || slot == null || _adCountdownStarted) return;
    _adCountdownStarted = true;
    final episodeId = currentEpisode?.id;
    if (repo != null) {
      unawaited(
        repo.recordAdImpression(
          campaignId: slot.campaignId,
          eventType: 'impression',
          episodeId: episodeId,
        ),
      );
    }
    _adTimer?.cancel();
    _adTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_disposed || activeAdSlot == null) {
        timer.cancel();
        return;
      }
      adElapsedSeconds += 1;
      adSecondsRemaining = math.max(0, adSecondsRemaining - 1);
      if (adSecondsRemaining <= 0) {
        timer.cancel();
        if (repo != null) {
          unawaited(
            repo.recordAdImpression(
              campaignId: slot.campaignId,
              eventType: 'complete',
              episodeId: episodeId,
            ),
          );
        }
        _stopAdPlayback(clearSlot: true);
        _playerEngine.play();
      }
    });
  }

  void skipAd() {
    final slot = activeAdSlot;
    if (slot == null || !canSkipAd) return;
    commercialRepository?.recordAdImpression(
      campaignId: slot.campaignId,
      eventType: 'skip',
      episodeId: currentEpisode?.id,
    );
    _stopAdPlayback(clearSlot: true);
    _playerEngine.play();
  }

  String? recordAdClick() {
    final slot = activeAdSlot;
    if (slot == null) return null;
    commercialRepository?.recordAdImpression(
      campaignId: slot.campaignId,
      eventType: 'click',
      episodeId: currentEpisode?.id,
    );
    return slot.clickUrl;
  }

  void _stopAdPlayback({bool clearSlot = false}) {
    _adTimer?.cancel();
    _adTimer = null;
    _adCountdownStarted = false;
    if (clearSlot && activeAdSlot != null) {
      activeAdSlot = null;
      adSecondsRemaining = 0;
      adElapsedSeconds = 0;
      if (!_disposed) {
        _notifyStateChanged();
      }
    }
  }

  Future<bool> createWatchParty({String? hostName}) async {
    final repo = watchPartyRepository;
    final episode = currentEpisode;
    if (repo == null || episode == null) {
      watchPartyErrorMessage = 'Tính năng xem chung chưa sẵn sàng.';
      _notifyStateChanged();
      return false;
    }

    isWatchPartyConnecting = true;
    watchPartyConnectionState = WatchPartyConnectionState.connecting;
    watchPartyErrorMessage = null;
    _notifyStateChanged();

    try {
      final resolvedName =
          (hostName != null && hostName.trim().isNotEmpty)
              ? hostName.trim()
              : defaultAuthorName;
      final room = await repo.createRoom(
        titleSlug: slug,
        titleName: detail?.title ?? slug,
        episodeId: episode.id,
        episodeNumber: episode.episodeNumber,
        hostName: resolvedName,
      );
      _watchPartyHostToken = room.hostToken;
      await _connectWatchPartyRoom(room, name: resolvedName, isHost: true);
      return true;
    } catch (e) {
      watchPartyConnectionState = WatchPartyConnectionState.disconnected;
      watchPartyErrorMessage = formatUserError(e);
      return false;
    } finally {
      if (!_disposed) {
        isWatchPartyConnecting = false;
        _notifyStateChanged();
      }
    }
  }

  Future<bool> joinWatchParty({
    required String code,
    String? guestName,
  }) async {
    final repo = watchPartyRepository;
    final cleanCode = code.trim().toUpperCase();
    if (repo == null || cleanCode.isEmpty) {
      watchPartyErrorMessage = 'Vui lòng nhập mã phòng hợp lệ.';
      _notifyStateChanged();
      return false;
    }

    isWatchPartyConnecting = true;
    watchPartyConnectionState = WatchPartyConnectionState.connecting;
    watchPartyErrorMessage = null;
    _notifyStateChanged();

    try {
      final resolvedName =
          (guestName != null && guestName.trim().isNotEmpty)
              ? guestName.trim()
              : defaultAuthorName;
      final room = await repo.fetchRoom(cleanCode);
      _watchPartyHostToken = null;
      await _connectWatchPartyRoom(room, name: resolvedName, isHost: false);
      return true;
    } catch (e) {
      watchPartyConnectionState = WatchPartyConnectionState.disconnected;
      watchPartyErrorMessage = formatUserError(e);
      return false;
    } finally {
      if (!_disposed) {
        isWatchPartyConnecting = false;
        _notifyStateChanged();
      }
    }
  }

  void _startWatchPartyHostSyncTimer() {
    _watchPartyHostSyncTimer?.cancel();
    if (!watchPartyIsHost || watchPartyRoom == null || _disposed) {
      _watchPartyHostSyncTimer = null;
      return;
    }
    _watchPartyHostSyncTimer = Timer.periodic(
      const Duration(seconds: 10),
      (_) {
        if (_disposed || !watchPartyIsHost || watchPartyRoom == null) {
          _stopWatchPartyHostSyncTimer();
          return;
        }
        if (watchPartySyncEnabled && playerSnapshot.isPlaying) {
          _broadcastWatchPartySyncIfHost();
        }
      },
    );
  }

  void _stopWatchPartyHostSyncTimer() {
    _watchPartyHostSyncTimer?.cancel();
    _watchPartyHostSyncTimer = null;
  }

  void _clearWatchPartyReactionTimers() {
    for (final timer in _watchPartyReactionTimers) {
      timer.cancel();
    }
    _watchPartyReactionTimers.clear();
  }

  void _pushWatchPartyReaction(WatchPartyReaction reaction) {
    if (_disposed || reaction.emoji.isEmpty) return;
    final next = <WatchPartyReaction>[
      ...watchPartyReactionsNotifier.value,
      reaction,
    ];
    watchPartyReactionsNotifier.value =
        next.length > 24 ? next.sublist(next.length - 24) : next;
    late final Timer cleanupTimer;
    cleanupTimer = Timer(const Duration(milliseconds: 2600), () {
      _watchPartyReactionTimers.remove(cleanupTimer);
      if (_disposed) return;
      final remaining = watchPartyReactionsNotifier.value
          .where((item) => item.id != reaction.id)
          .toList(growable: false);
      watchPartyReactionsNotifier.value = remaining;
    });
    _watchPartyReactionTimers.add(cleanupTimer);
  }

  Future<void> _connectWatchPartyRoom(
    WatchPartyRoom room, {
    required String name,
    required bool isHost,
  }) async {
    final repo = watchPartyRepository;
    if (repo == null) return;
    await _watchPartySub?.cancel();
    _stopWatchPartyHostSyncTimer();
    _clearWatchPartyReactionTimers();
    watchPartyReactionsNotifier.value = const [];
    watchPartyRoom = room;
    watchPartyParticipants = room.participants;
    watchPartyMessages = room.messages;
    watchPartyIsHost = isHost;
    watchPartySelfClientId = null;
    watchPartyUnreadCountNotifier.value = 0;
    watchPartyReconnectAttempt = null;
    watchPartyReconnectDelaySeconds = null;
    watchPartyConnectionState = WatchPartyConnectionState.connecting;

    final stream = await repo.connectToRoom(
      code: room.code,
      name: name,
      isHost: isHost,
      hostToken: isHost ? _watchPartyHostToken : null,
    );
    watchPartyConnectionState = WatchPartyConnectionState.connected;
    watchPartyReconnectAttempt = null;
    watchPartyReconnectDelaySeconds = null;
    _watchPartySub = stream.listen(_onWatchPartyEvent);
    if (watchPartyIsHost) {
      _startWatchPartyHostSyncTimer();
    }
  }

  void setWatchPartyPanelOpen(bool open) {
    _isWatchPartyPanelOpen = open;
    if (open && watchPartyUnreadCountNotifier.value != 0) {
      watchPartyUnreadCountNotifier.value = 0;
    }
  }

  Future<void> reconnectWatchParty() async {
    final repo = watchPartyRepository;
    if (repo == null ||
        watchPartyRoom == null ||
        isWatchPartyConnecting ||
        _disposed) {
      return;
    }
    isWatchPartyConnecting = true;
    watchPartyConnectionState = WatchPartyConnectionState.reconnecting;
    watchPartyErrorMessage = null;
    _notifyStateChanged();
    try {
      await repo.reconnectNow();
      if (_disposed || watchPartyRoom == null) return;
      watchPartyConnectionState = repo.isConnected
          ? WatchPartyConnectionState.connected
          : WatchPartyConnectionState.disconnected;
      watchPartyReconnectAttempt = null;
      watchPartyReconnectDelaySeconds = null;
      if (watchPartyConnectionState == WatchPartyConnectionState.connected &&
          watchPartyIsHost) {
        _startWatchPartyHostSyncTimer();
      }
    } catch (e) {
      if (!_disposed) {
        watchPartyConnectionState = WatchPartyConnectionState.disconnected;
        watchPartyErrorMessage = formatUserError(e);
      }
    } finally {
      isWatchPartyConnecting = false;
      if (!_disposed) {
        _notifyStateChanged();
      }
    }
  }

  void _onWatchPartyEvent(WatchPartyWsEvent event) {
    if (_disposed) return;
    switch (event.type) {
      case 'room_snapshot':
      case 'room_state':
        watchPartyConnectionState = WatchPartyConnectionState.connected;
        watchPartyReconnectAttempt = null;
        watchPartyReconnectDelaySeconds = null;
        watchPartyErrorMessage = null;
        if (event.room != null) {
          watchPartyRoom = event.room;
          watchPartyParticipants = event.room!.participants;
          if (event.room!.messages.isNotEmpty || watchPartyMessages.isEmpty) {
            watchPartyMessages = event.room!.messages;
          }
          final token = event.room!.hostToken?.trim();
          if (token != null && token.isNotEmpty) {
            _watchPartyHostToken = token;
          }
        } else if (event.participants != null) {
          watchPartyParticipants = event.participants!;
        }
        if (event.selfClientId != null && event.selfClientId!.isNotEmpty) {
          watchPartySelfClientId = event.selfClientId;
        }
        if (event.selfIsHost != null) {
          watchPartyIsHost = event.selfIsHost!;
        }
        if (watchPartyIsHost) {
          _startWatchPartyHostSyncTimer();
        } else {
          _stopWatchPartyHostSyncTimer();
        }
        final syncState = event.state ?? event.room?.state;
        if (!watchPartyIsHost && watchPartySyncEnabled && syncState != null) {
          _applyRemoteWatchPartyState(syncState);
        }
        _notifyStateChanged();
      case 'participants_update':
        if (event.participants != null) {
          watchPartyParticipants = event.participants!;
          _notifyStateChanged();
        }
      case 'reaction':
        if (event.reaction != null) {
          _pushWatchPartyReaction(event.reaction!);
        }
      case 'host_promoted':
        watchPartyIsHost = event.isHost ?? true;
        final nextToken = event.hostToken?.trim();
        if (nextToken != null && nextToken.isNotEmpty) {
          _watchPartyHostToken = nextToken;
        }
        if (watchPartyIsHost) {
          _startWatchPartyHostSyncTimer();
          _showPlayerNotice('Bạn đã trở thành chủ phòng xem chung.');
        }
        _notifyStateChanged();
      case 'host_changed':
        if (watchPartySelfClientId != null && event.newHostClientId != null) {
          watchPartyIsHost = event.newHostClientId == watchPartySelfClientId;
        }
        if (watchPartyIsHost) {
          _startWatchPartyHostSyncTimer();
        } else {
          _stopWatchPartyHostSyncTimer();
        }
        final newHostName = event.newHostName?.trim();
        if (newHostName != null && newHostName.isNotEmpty) {
          _showPlayerNotice('Chủ phòng mới: $newHostName');
        }
        _notifyStateChanged();
      case 'kicked':
        _stopWatchPartyHostSyncTimer();
        _clearWatchPartyReactionTimers();
        watchPartyReactionsNotifier.value = const [];
        unawaited(_watchPartySub?.cancel());
        _watchPartySub = null;
        unawaited(watchPartyRepository?.disconnect());
        watchPartyRoom = null;
        watchPartyParticipants = const [];
        watchPartyMessages = const [];
        watchPartyIsHost = false;
        watchPartySelfClientId = null;
        watchPartyConnectionState = WatchPartyConnectionState.disconnected;
        watchPartyReconnectAttempt = null;
        watchPartyReconnectDelaySeconds = null;
        watchPartyUnreadCountNotifier.value = 0;
        _watchPartyHostToken = null;
        _syncingWatchPartyEpisodeId = null;
        final reason = (event.reason != null && event.reason!.trim().isNotEmpty)
            ? event.reason!.trim()
            : 'Chủ phòng đã mời bạn khỏi phòng xem chung.';
        watchPartyErrorMessage = reason;
        _showPlayerNotice(reason);
        _notifyStateChanged();
      case 'state_sync':
        final wasNotConnected =
            watchPartyConnectionState != WatchPartyConnectionState.connected;
        watchPartyConnectionState = WatchPartyConnectionState.connected;
        watchPartyReconnectAttempt = null;
        watchPartyReconnectDelaySeconds = null;
        if (wasNotConnected) {
          if (watchPartyIsHost) {
            _startWatchPartyHostSyncTimer();
          }
          _notifyStateChanged();
        }
        if (!watchPartyIsHost &&
            watchPartySyncEnabled &&
            event.state != null) {
          _applyRemoteWatchPartyState(event.state!);
        }
      case 'chat_message':
        if (event.message != null) {
          watchPartyMessages = [...watchPartyMessages, event.message!];
          if (!_isWatchPartyPanelOpen) {
            watchPartyUnreadCountNotifier.value =
                watchPartyUnreadCountNotifier.value + 1;
          } else {
            _notifyStateChanged();
          }
        }
      case 'reconnecting':
        _stopWatchPartyHostSyncTimer();
        if (watchPartyRoom != null) {
          watchPartyConnectionState = WatchPartyConnectionState.reconnecting;
          watchPartyReconnectAttempt = event.reconnectAttempt;
          watchPartyReconnectDelaySeconds = event.reconnectDelaySeconds;
          _notifyStateChanged();
        }
      case 'error':
        watchPartyErrorMessage = event.errorMessage;
        if (watchPartyRoom != null &&
            !(watchPartyRepository?.isConnected ?? false)) {
          watchPartyConnectionState = WatchPartyConnectionState.reconnecting;
        }
        _notifyStateChanged();
      case 'disconnected':
        _stopWatchPartyHostSyncTimer();
        watchPartyReconnectAttempt = null;
        watchPartyReconnectDelaySeconds = null;
        if (watchPartyRoom != null) {
          watchPartyConnectionState = WatchPartyConnectionState.disconnected;
        }
        _notifyStateChanged();
    }
  }

  void _applyRemoteWatchPartyState(WatchPartyStateSnapshot state) {
    if (state.episodeId.isNotEmpty &&
        state.episodeId != currentEpisode?.id &&
        _syncingWatchPartyEpisodeId != state.episodeId) {
      final episodes = detail?.allEpisodes ?? const <EpisodeItem>[];
      final matchingEp = episodes.cast<EpisodeItem?>().firstWhere(
            (e) => e?.id == state.episodeId,
            orElse: () => null,
          );
      if (matchingEp != null) {
        _syncingWatchPartyEpisodeId = matchingEp.id;
        unawaited(_syncRemoteWatchPartyEpisode(matchingEp, state));
        return;
      }
    }
    unawaited(_applyRemotePlaybackControls(state));
  }

  Future<void> _syncRemoteWatchPartyEpisode(
    EpisodeItem matchingEp,
    WatchPartyStateSnapshot state,
  ) async {
    try {
      await switchEpisode(matchingEp);
      if (_disposed || !watchPartySyncEnabled) return;
      await _applyRemotePlaybackControls(state);
    } finally {
      if (_syncingWatchPartyEpisodeId == matchingEp.id) {
        _syncingWatchPartyEpisodeId = null;
      }
    }
  }

  Future<void> _applyRemotePlaybackControls(
    WatchPartyStateSnapshot state,
  ) async {
    final speedChanged =
        (playerSnapshot.playbackSpeed - state.playbackRate).abs() > 0.05;
    if (speedChanged) {
      await _playerEngine.setPlaybackSpeed(state.playbackRate);
      if (_disposed) return;
      if (isAiDubbingEnabled) {
        final activeVoice = _activeSpokenVoice ?? aiDubVoice;
        await _aiDubbingEngine.setRate(
          _computeStableAiDubRate(state.playbackRate, activeVoice),
          preservePitch: activeVoice.preservePitch,
        );
        if (_disposed) return;
      }
    }
    var projectedPosition = state.positionSeconds;
    final serverMs = state.serverTimeMs;
    if (state.playing && serverMs != null && serverMs > 0) {
      final calibratedNowMs =
          watchPartyRepository?.calibratedServerNow.millisecondsSinceEpoch ??
              DateTime.now().millisecondsSinceEpoch;
      final driftSeconds = (calibratedNowMs - serverMs) / 1000.0;
      if (driftSeconds > 0 && driftSeconds < 60.0) {
        projectedPosition =
            state.positionSeconds + driftSeconds * state.playbackRate;
      }
    }
    final currentSeconds = playerSnapshot.position.inMilliseconds / 1000.0;
    final diff = (currentSeconds - projectedPosition).abs();
    final targetPosition = Duration(
      milliseconds: math.max(0, (projectedPosition * 1000).round()),
    );
    final didSeek = diff > 1.5;
    if (didSeek) {
      if (isAiDubbingEnabled || isPreviewingAiDubVoice) {
        _resetAiDubCursorForSeek();
        _lastObservedPosition = targetPosition;
      }
      await _playerEngine.seekTo(targetPosition);
      if (_disposed) return;
      if (isAiDubbingEnabled && _aiDubCues.isNotEmpty) {
        _prefetchUpcomingAiDubCues(
          overridePositionSeconds: targetPosition.inMilliseconds / 1000.0,
        );
      }
    }
    var playStateChanged = false;
    if (state.playing && !playerSnapshot.isPlaying) {
      playStateChanged = true;
      await _playerEngine.play();
      if (_disposed) return;
    } else if (!state.playing && playerSnapshot.isPlaying) {
      playStateChanged = true;
      await _playerEngine.pause();
      if (_disposed) return;
    }
    if (playStateChanged) {
      _syncWindowMediaAndPipState(forceMetadata: true);
    }
    if (didSeek || speedChanged || playStateChanged) {
      _syncWindowMediaPositionState(
        force: true,
        overridePosition: didSeek ? targetPosition : null,
        overridePlaybackRate: state.playing ? state.playbackRate : 0.0,
      );
    }
  }

  void _broadcastWatchPartySyncIfHost({
    bool? overridePlaying,
    double? overridePositionSeconds,
    double? overrideSpeed,
    String? overrideEpisodeId,
  }) {
    if (!capabilities.supportsWatchParty ||
        !watchPartyIsHost ||
        !watchPartySyncEnabled ||
        watchPartyRoom == null) {
      return;
    }
    watchPartyRepository?.sendStateSync(
      playing: overridePlaying ?? playerSnapshot.isPlaying,
      positionSeconds: overridePositionSeconds ??
          (playerSnapshot.position.inMilliseconds / 1000.0),
      playbackRate: overrideSpeed ?? playerSnapshot.playbackSpeed,
      episodeId: overrideEpisodeId ?? currentEpisode?.id,
    );
  }

  void syncWatchPartyPlaybackNow() {
    _broadcastWatchPartySyncIfHost();
  }

  void setWatchPartySyncEnabled(bool enabled) {
    watchPartySyncEnabled = enabled;
    _notifyStateChanged();
  }

  void sendWatchPartyChat(String text) {
    watchPartyRepository?.sendChat(text);
  }

  void sendWatchPartyReaction(String emoji) {
    if (watchPartyRoom == null) return;
    watchPartyRepository?.sendReaction(emoji);
  }

  void kickWatchPartyParticipant(String clientId) {
    if (!watchPartyIsHost || watchPartyRoom == null) return;
    watchPartyRepository?.kickParticipant(clientId);
  }

  void transferWatchPartyHost(String clientId) {
    if (!watchPartyIsHost || watchPartyRoom == null) return;
    watchPartyRepository?.transferHost(clientId);
  }

  Future<void> leaveWatchParty() async {
    _stopWatchPartyHostSyncTimer();
    _clearWatchPartyReactionTimers();
    watchPartyReactionsNotifier.value = const [];
    await _watchPartySub?.cancel();
    _watchPartySub = null;
    await watchPartyRepository?.disconnect();
    watchPartyRoom = null;
    watchPartyParticipants = const [];
    watchPartyMessages = const [];
    watchPartyIsHost = false;
    watchPartySelfClientId = null;
    watchPartyErrorMessage = null;
    watchPartyReconnectAttempt = null;
    watchPartyReconnectDelaySeconds = null;
    watchPartyConnectionState = WatchPartyConnectionState.disconnected;
    watchPartyUnreadCountNotifier.value = 0;
    _watchPartyHostToken = null;
    _syncingWatchPartyEpisodeId = null;
    if (!_disposed) {
      _notifyStateChanged();
    }
  }
}
