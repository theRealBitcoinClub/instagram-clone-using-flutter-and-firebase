import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mahakka/memo/model/memo_model_creator.dart';
import 'package:mahakka/provider/profile_data_model_provider.dart';
import 'package:mahakka/repositories/creator_repository.dart';

import '../providers/token_limits_provider.dart';

final profileBalanceProvider =
NotifierProvider<ProfileBalanceProvider, void>(ProfileBalanceProvider.new);

class ProfileBalanceProvider extends Notifier<void> {
  // Balance-related timers only
  Timer? _balanceRefreshTimer;
  Timer? _qrDialogRefreshTimer;
  final Duration _refreshBalanceInterval = Duration(seconds: kDebugMode ? 60 : 6);
  final Duration _qrRefreshInterval = Duration(seconds: kDebugMode ? 30 : 3);
  bool _isQrDialogOpen = false;
  bool _isQrCashtokenMode = false;

  /// Whether the periodic profile timer was running when the QR dialog opened.
  bool _resumeProfileTimerOnQrClose = false;

  /// Monotonic request sequence per profile. Any response whose seq is lower
  /// than the latest issued seq for that profile is dropped.
  final Map<String, int> _balanceReqSeq = {};

  // Debug mode
  final bool _debugMode = kDebugMode;

  @override
  void build() {
    _print('🔄 PBP: 🏗️ ProfileBalanceProvider build() called');
    ref.onDispose(() {
      _print('🗑️ PBP: ♻️ ProfileBalanceProvider disposed - stopping timers');
      stopBalanceTimers();
    });
    // NOTE: do NOT call startAutoRefreshBalanceProfile() here.
    // Starting a periodic timer inside build() creates a circular dependency
    // with profileDataNotifier (timer → refreshBalances → profileDataNotifier
    // → ... → profileBalanceProvider). Timers are started from the widget
    // that needs them instead. See startAutoRefreshBalanceProfile() below.
  }

  // Encapsulated print method
  void _print(String message) {
    if (_debugMode) {
      print(message);
    }
  }

  // --- SEQUENCING HELPERS ---

  /// Returns a new monotonic sequence number for the given profile.
  int _nextSeq(String profileId) {
    final next = (_balanceReqSeq[profileId] ?? 0) + 1;
    _balanceReqSeq[profileId] = next;
    return next;
  }

  /// True if [seq] is still the latest issued sequence for [profileId].
  bool _isLatestSeq(String profileId, int seq) {
    return (_balanceReqSeq[profileId] ?? 0) == seq;
  }

  // Balance-related methods only
  void stopBalanceTimers() {
    _print('⏹️ PBP: ⏰ Stopping all balance timers');
    _print(
      '📊 PBP: 📈 Timer states before stop - Balance: ${_balanceRefreshTimer != null ? "RUNNING" : "STOPPED"}, QR: ${_qrDialogRefreshTimer != null ? "RUNNING" : "STOPPED"}',
    );

    _stopProfileRefreshTimer();
    _stopQrDialogTimer();

    _print('✅ PBP: ⏰ All timers stopped successfully');
  }

  Future<void> refreshBalances() async {
    _print('🔄 PBP: 💰 refreshBalances() called');
    _print('🌳 PBP: 📍 Execution path: refreshBalances() → getCreator() → refreshBalances() → notifyStateUpdateCreator()');

    final profileId = ref.read(currentProfileIdProvider);
    _print('👤 PBP: 🔍 Current profile ID: ${profileId ?? "NULL"}');

    if (profileId != null && profileId.isNotEmpty) {
      _print('✅ PBP: 👤 Valid profile ID found, proceeding with balance refresh');
      var creatorRepository = ref.read(creatorRepositoryProvider);
      _print('🔧 PBP: 🛠️ Creator repository obtained');

      final seq = _nextSeq(profileId);

      final creator = await creatorRepository.getCreator(profileId, saveToFirebase: false);
      _print('👤 PBP: 🔍 Creator fetched: ${creator != null ? "SUCCESS" : "FAILED"}');

      if (creator == null) {
        _print('❌ PBP: 👤 Creator is null, skipping balance refresh');
        _print('✅ PBP: 💰 refreshBalances() completed');
        return;
      }

      _print('🔄 PBP: 💾 Starting balance refresh for creator: ${creator.id}');
      MemoModelCreator? updated;
      try {
        updated = await creator.refreshBalances(ref, creatorRepository);
      } catch (e) {
        _print('❌ PBP: 🚨 Balance refresh failed: $e');
        _print('✅ PBP: 💰 refreshBalances() completed');
        return;
      }

      // Drop stale responses.
      if (!_isLatestSeq(profileId, seq)) {
        _print('🚫 PBP: ⏭️ Dropping stale balance refresh (seq=$seq) for $profileId');
        _print('✅ PBP: 💰 refreshBalances() completed');
        return;
      }

      _print('✅ PBP: 💰 Balance refresh completed for creator: ${creator.id}');

      _print('📢 PBP: 🔄 Notifying state update for creator');
      ref.read(profileDataNotifier.notifier).notifyStateUpdateCreator(c: updated);
      _print('📢 PBP: 🔄 Notifying creator repository of update');
      ref.read(creatorRepositoryProvider).notifyCreatorUpdated(profileId, updated);

      _print('📢 PBP: 🔄 Handling token limits update');
      ref.read(tokenLimitsProvider.notifier).handleCreatorUpdateOnlyIfOwnCreator(updated);
      _print('✅ PBP: 📢 All notifications sent');
    } else {
      _print('❌ PBP: 👤 No valid profile ID, skipping balance refresh');
    }

    _print('✅ PBP: 💰 refreshBalances() completed');
  }

  Future<MemoModelCreator?> refreshMahakkaBalance(String profileId) async {
    _print('🔄 PBP: 🪙 refreshMahakkaBalance() called for profile: $profileId');
    _print('🌳 PBP: 📍 Execution path: refreshMahakkaBalance() → getCreator() → refreshBalanceMahakka()');

    final creator = await ref.read(creatorRepositoryProvider).getCreator(profileId, saveToFirebase: false);
    _print('👤 PBP: 🔍 Creator fetched for Mahakka balance: ${creator != null ? "SUCCESS" : "FAILED"}');

    if (creator != null && creator.hasRegisteredAsUserFixed) {
      _print('✅ PBP: 👤 Creator is registered user, refreshing Mahakka balance');
      // _refreshBalanceMahakka is private; use refreshBalances() which refreshes both.
      try {
        final updated = await creator.refreshBalances(ref, ref.read(creatorRepositoryProvider));
        _print('✅ PBP: 🪙 Mahakka balance refresh completed');
        return updated;
      } catch (e) {
        _print('❌ PBP: 🚨 Mahakka balance refresh failed: $e');
        return null;
      }
    } else {
      if (creator == null) {
        _print('❌ PBP: 👤 Creator is null, cannot refresh Mahakka balance');
      } else {
        _print(
          '❌ PBP: 👤 Creator not registered as user (hasRegisteredAsUserFixed: ${creator.hasRegisteredAsUserFixed}), skipping Mahakka balance refresh',
        );
      }
      return null;
    }
  }

  Future<MemoModelCreator?> refreshMemoBalance(String profileId) async {
    _print('🔄 PBP: 📝 refreshMemoBalance() called for profile: $profileId');
    _print('🌳 PBP: 📍 Execution path: refreshMemoBalance() → getCreator() → refreshBalanceMemo()');

    final creator = await ref.read(creatorRepositoryProvider).getCreator(profileId, saveToFirebase: false);
    _print('👤 PBP: 🔍 Creator fetched for Memo balance: ${creator != null ? "SUCCESS" : "FAILED"}');

    if (creator != null) {
      _print('✅ PBP: 👤 Creator found, refreshing Memo balance');
      try {
        final updated = await creator.refreshBalances(ref, ref.read(creatorRepositoryProvider));
        _print('✅ PBP: 📝 Memo balance refresh completed');
        return updated;
      } catch (e) {
        _print('❌ PBP: 🚨 Memo balance refresh failed: $e');
        return null;
      }
    } else {
      _print('❌ PBP: 👤 Creator is null, cannot refresh Memo balance');
      return null;
    }
  }

  void startQrDialogRefresh(bool isCashtokenMode, String profileId) {
    _print('🔄 PBP: 📱 startQrDialogRefresh() called');
    _print('⚙️ PBP: 🔧 Parameters - isCashtokenMode: $isCashtokenMode, profileId: $profileId');
    _print('🌳 PBP: 📍 Execution path: startQrDialogRefresh() → _stopQrDialogTimer() → Timer.periodic() → _refreshQrDialogBalance()');

    _isQrDialogOpen = true;
    _isQrCashtokenMode = isCashtokenMode;
    _print('📱 PBP: 🎯 QR Dialog state - Open: $_isQrDialogOpen, CashtokenMode: $_isQrCashtokenMode');

    // Pause the profile timer while the QR dialog is open so only one writer
    // runs per profile. Remember whether it was running so we can restore it.
    _resumeProfileTimerOnQrClose = _balanceRefreshTimer != null;
    if (_resumeProfileTimerOnQrClose) {
      _print('⏸️ PBP: ⏰ Pausing profile balance timer while QR dialog is open');
      _stopProfileRefreshTimer();
    }

    _stopQrDialogTimer();
    _print('⏹️ PBP: ⏰ Previous QR timer stopped');

    _qrDialogRefreshTimer = Timer.periodic(_qrRefreshInterval, (_) {
      _print('🔄 PBP: 🔄 QR Dialog timer tick - Open: $_isQrDialogOpen');
      if (_isQrDialogOpen) {
        _print('✅ PBP: 🎯 Conditions met, refreshing QR dialog balance');
        _refreshQrDialogBalance(profileId);
      } else {
        _print('❌ PBP: 🚫 Conditions not met - QR dialog closed or context unmounted');
      }
    });

    _print('✅ PBP: ⏰ QR Dialog refresh timer started with interval: ${_qrRefreshInterval.inSeconds}s');
    _refreshQrDialogBalance(profileId);
    _print('✅ PBP: 📱 startQrDialogRefresh() completed');
  }

  void stopQrDialogRefresh() {
    _print('🔄 PBP: 📱 stopQrDialogRefresh() called');
    _print('🌳 PBP: 📍 Execution path: stopQrDialogRefresh() → _stopQrDialogTimer()');

    _isQrDialogOpen = false;
    _print('📱 PBP: 🎯 QR Dialog state set to closed');

    _stopQrDialogTimer();

    // Restore the profile timer if it was running before the dialog opened.
    if (_resumeProfileTimerOnQrClose) {
      _resumeProfileTimerOnQrClose = false;
      _print('▶️ PBP: ⏰ Resuming profile balance timer after QR dialog close');
      _startBalanceRefreshTimerProfile();
    }

    _print('✅ PBP: 📱 stopQrDialogRefresh() completed');
  }

  void setQrDialogMode(bool isCashtokenMode, String profileId) {
    _print('🔄 PBP: ⚙️ setQrDialogMode() called');
    _print('⚙️ PBP: 🔧 New mode - isCashtokenMode: $isCashtokenMode, profileId: $profileId');
    _print('🌳 PBP: 📍 Execution path: setQrDialogMode() → _refreshQrDialogBalance()');

    _isQrCashtokenMode = isCashtokenMode;
    _print('📱 PBP: 🎯 QR Dialog mode updated to CashtokenMode: $_isQrCashtokenMode');

    _refreshQrDialogBalance(profileId);
    _print('✅ PBP: ⚙️ setQrDialogMode() completed');
  }

  void _refreshQrDialogBalance(String profileId) async {
    _print('🔄 PBP: 📱 _refreshQrDialogBalance() called');
    _print('📱 PBP: 🎯 Current state - QR Dialog Open: $_isQrDialogOpen');

    if (!_isQrDialogOpen) {
      _print('❌ PBP: 🚫 Conditions not met for QR dialog refresh');
      return;
    }

    _print('✅ PBP: 🎯 Conditions met, proceeding with QR balance refresh');
    final seq = _nextSeq(profileId);

    MemoModelCreator? creator;

    if (_isQrCashtokenMode) {
      _print('🔄 PBP: 🪙 Refreshing Mahakka balance for QR dialog');
      creator = await refreshMahakkaBalance(profileId);
    } else {
      _print('🔄 PBP: 📝 Refreshing Memo balance for QR dialog');
      creator = await refreshMemoBalance(profileId);
    }

    _print('👤 PBP: 🔍 QR Dialog balance refresh result - Creator: ${creator != null ? "SUCCESS" : "NULL"}');

    // Drop stale responses.
    if (!_isLatestSeq(profileId, seq)) {
      _print('🚫 PBP: ⏭️ Dropping stale QR balance refresh (seq=$seq) for $profileId');
      return;
    }

    if (creator != null) {
      _print('📢 PBP: 🔄 Notifying profile data state update');
      ref.read(profileDataNotifier.notifier).notifyStateUpdateCreator(c: creator);

      _print('📢 PBP: 🔄 Notifying creator repository of update');
      ref.read(creatorRepositoryProvider).notifyCreatorUpdated(profileId, creator);

      _print('📢 PBP: 🔄 Handling token limits update');
      ref.read(tokenLimitsProvider.notifier).handleCreatorUpdateOnlyIfOwnCreator(creator);
    } else {
      _print('❌ PBP: 🚫 Creator is null, skipping notifications');
    }

    _print('✅ PBP: 📱 _refreshQrDialogBalance() completed');
  }

  void _stopQrDialogTimer() {
    _print('🔄 PBP: ⏰ _stopQrDialogTimer() called');
    _print('📊 PBP: 📈 QR Timer state before stop: ${_qrDialogRefreshTimer != null ? "RUNNING" : "STOPPED"}');

    _qrDialogRefreshTimer?.cancel();
    _qrDialogRefreshTimer = null;

    _print('✅ PBP: ⏰ QR Dialog timer stopped');
  }

  void startAutoRefreshBalanceProfile() {
    _print('🔄 PBP: ▶️ startAutoRefreshBalanceProfile() called');
    _print('🌳 PBP: 📍 Execution path: startAutoRefreshBalanceProfile() → _stopProfileRefreshTimer() → _startBalanceRefreshTimerProfile()');

    _stopProfileRefreshTimer();
    _startBalanceRefreshTimerProfile();
    _print('✅ PBP: ▶️ startAutoRefreshBalanceProfile() completed');
  }

  void _startBalanceRefreshTimerProfile() {
    _print('🔄 PBP: ⏰ _startBalanceRefreshTimerProfile() called');
    _print('📊 PBP: 📈 Balance Timer state before start: ${_balanceRefreshTimer != null ? "RUNNING" : "STOPPED"}');

    _balanceRefreshTimer?.cancel();
    _balanceRefreshTimer = Timer.periodic(_refreshBalanceInterval, (_) async {
      _print('🔄 PBP: 🔄 Profile balance timer tick');
      await _refreshBalancesPeriodicallyOnProfile();
    });

    _print('✅ PBP: ⏰ Profile balance refresh timer started with interval: ${_refreshBalanceInterval.inSeconds}s');
  }

  void _stopProfileRefreshTimer() {
    _print('🔄 PBP: ⏰ _stopProfileRefreshTimer() called');
    _print('📊 PBP: 📈 Profile Timer state before stop: ${_balanceRefreshTimer != null ? "RUNNING" : "STOPPED"}');

    _balanceRefreshTimer?.cancel();
    _balanceRefreshTimer = null;

    _print('✅ PBP: ⏰ Profile refresh timer stopped');
  }

  Future<void> _refreshBalancesPeriodicallyOnProfile() async {
    _print('🔄 PBP: 🔄 _refreshBalancesPeriodicallyOnProfile() called');
    _print('🌳 PBP: 📍 Execution path: _refreshBalancesPeriodicallyOnProfile() → refreshBalances()');

    final profileId = ref.read(currentProfileIdProvider);
    _print('👤 PBP: 🔍 Current profile ID for periodic refresh: ${profileId ?? "NULL"}');

    if (profileId == null || profileId.isEmpty) {
      _print('❌ PBP: 👤 No profile ID available for periodic refresh');
      return;
    }

    try {
      _print('✅ PBP: 👤 Valid creator found, scheduling balance refresh');
      Future.microtask(() async {
        _print('🔄 PBP: 🔄 Microtask executing balance refresh');
        await refreshBalances();
        _print('✅ PBP: 🔄 Microtask balance refresh completed');
      });
    } catch (e) {
      _print('❌ PBP: 🚨 Periodic balance refresh failed: $e');
    }

    _print('✅ PBP: 🔄 _refreshBalancesPeriodicallyOnProfile() completed');
  }
}