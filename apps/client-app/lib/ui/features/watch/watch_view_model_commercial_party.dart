part of 'watch_view_model.dart';

extension WatchViewModelCommercialParty on WatchViewModel {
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

    if (autoNextEnabled && hasNextEpisode) {
      _startAutoNextCountdown();
    }
  }

  void _startAutoNextCountdown() {
    _autoNextTimer?.cancel();
    autoNextCountdownSeconds = 5;
    _notifyStateChanged();
    _autoNextTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (_disposed) {
        timer.cancel();
        return;
      }
      final current = autoNextCountdownSeconds;
      if (current == null) {
        timer.cancel();
        return;
      }
      if (current <= 1) {
        timer.cancel();
        autoNextCountdownSeconds = null;
        _notifyStateChanged();
        playNextEpisode();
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
    if (autoNextCountdownSeconds != null) {
      autoNextCountdownSeconds = null;
    }
    if (!_disposed) {
      _notifyStateChanged();
    }
  }

  Future<void> playNextNow() async {
    cancelAutoNext();
    await playNextEpisode();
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
      _notifyStateChanged();
      unawaited(
        repo.recordAdImpression(
          campaignId: slot.campaignId,
          eventType: 'impression',
          episodeId: episode.id,
        ),
      );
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
          unawaited(
            repo.recordAdImpression(
              campaignId: slot.campaignId,
              eventType: 'complete',
              episodeId: episode.id,
            ),
          );
          _stopAdPlayback(clearSlot: true);
          _playerEngine.play();
        }
      });
    } catch (_) {}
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
      watchPartyErrorMessage = formatUserError(e);
      return false;
    } finally {
      if (!_disposed) {
        isWatchPartyConnecting = false;
        _notifyStateChanged();
      }
    }
  }

  Future<void> _connectWatchPartyRoom(
    WatchPartyRoom room, {
    required String name,
    required bool isHost,
  }) async {
    final repo = watchPartyRepository;
    if (repo == null) return;
    await _watchPartySub?.cancel();
    watchPartyRoom = room;
    watchPartyParticipants = room.participants;
    watchPartyMessages = room.messages;
    watchPartyIsHost = isHost;

    final stream = await repo.connectToRoom(
      code: room.code,
      name: name,
      isHost: isHost,
      hostToken: isHost ? _watchPartyHostToken : null,
    );
    _watchPartySub = stream.listen(_onWatchPartyEvent);
  }

  void _onWatchPartyEvent(WatchPartyWsEvent event) {
    if (_disposed) return;
    switch (event.type) {
      case 'room_snapshot':
        if (event.room != null) {
          watchPartyRoom = event.room;
          watchPartyParticipants = event.room!.participants;
          watchPartyMessages = event.room!.messages;
          final token = event.room!.hostToken?.trim();
          if (token != null && token.isNotEmpty) {
            _watchPartyHostToken = token;
          }
        }
        if (event.selfIsHost != null) {
          watchPartyIsHost = event.selfIsHost!;
        }
        if (!watchPartyIsHost &&
            watchPartySyncEnabled &&
            event.room != null) {
          _applyRemoteWatchPartyState(event.room!.state);
        }
        _notifyStateChanged();
      case 'participants_update':
        if (event.participants != null) {
          watchPartyParticipants = event.participants!;
          _notifyStateChanged();
        }
      case 'host_promoted':
        watchPartyIsHost = event.isHost ?? true;
        _notifyStateChanged();
      case 'state_sync':
        if (!watchPartyIsHost &&
            watchPartySyncEnabled &&
            event.state != null) {
          _applyRemoteWatchPartyState(event.state!);
        }
      case 'chat_message':
        if (event.message != null) {
          watchPartyMessages = [...watchPartyMessages, event.message!];
          _notifyStateChanged();
        }
      case 'error':
        watchPartyErrorMessage = event.errorMessage;
        _notifyStateChanged();
      case 'disconnected':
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
    _applyRemotePlaybackControls(state);
  }

  Future<void> _syncRemoteWatchPartyEpisode(
    EpisodeItem matchingEp,
    WatchPartyStateSnapshot state,
  ) async {
    try {
      await switchEpisode(matchingEp);
      if (_disposed || !watchPartySyncEnabled) return;
      _applyRemotePlaybackControls(state);
    } finally {
      if (_syncingWatchPartyEpisodeId == matchingEp.id) {
        _syncingWatchPartyEpisodeId = null;
      }
    }
  }

  void _applyRemotePlaybackControls(WatchPartyStateSnapshot state) {
    if ((playerSnapshot.playbackSpeed - state.playbackRate).abs() > 0.05) {
      _playerEngine.setPlaybackSpeed(state.playbackRate);
    }
    final diff = (playerSnapshot.position.inSeconds - state.positionSeconds).abs();
    if (diff > 2.5) {
      _playerEngine.seekTo(
        Duration(milliseconds: (state.positionSeconds * 1000).round()),
      );
    }
    if (state.playing && !playerSnapshot.isPlaying) {
      _playerEngine.play();
    } else if (!state.playing && playerSnapshot.isPlaying) {
      _playerEngine.pause();
    }
  }

  void _broadcastWatchPartySyncIfHost({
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
      playing: playerSnapshot.isPlaying,
      positionSeconds: playerSnapshot.position.inMilliseconds / 1000.0,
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

  Future<void> leaveWatchParty() async {
    await _watchPartySub?.cancel();
    _watchPartySub = null;
    await watchPartyRepository?.disconnect();
    watchPartyRoom = null;
    watchPartyParticipants = const [];
    watchPartyMessages = const [];
    watchPartyIsHost = false;
    watchPartyErrorMessage = null;
    _watchPartyHostToken = null;
    _syncingWatchPartyEpisodeId = null;
    if (!_disposed) {
      _notifyStateChanged();
    }
  }
}
