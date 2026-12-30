// lib/repositories/creator_repository.dart

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:isar_community/isar.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_client.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_logger.dart';
import 'package:mahakka/memo/api/graph_cash/transport/http_transport.dart';
import 'package:mahakka/memo/api/mappers/graph_profile_to_memo_model_creator.dart';
import 'package:mahakka/memo/base/memo_accountant.dart';
import 'package:mahakka/memo/base/memo_publisher.dart';
import 'package:mahakka/memo/base/memo_verifier.dart';
import 'package:mahakka/memo/firebase/creator_service.dart';
import 'package:mahakka/memo/isar/memo_model_creator_db.dart';
import 'package:mahakka/memo/model/memo_model_creator.dart';
import 'package:mahakka/memo/scraper/memo_creator_scraper.dart';

import '../main.dart';
import '../providers/avatar_refresh_provider.dart';

class CreatorRepository {
  final Ref ref;
  final Map<String, MemoModelCreator> _inMemoryCache = {};
  final Map<String, StreamController<MemoModelCreator?>> _creatorStreamControllers = {};
  // NEW: injectable for tests; defaults to the real client in production.
  final GraphCashClient Function() _clientFactory;

  CreatorRepository(this.ref, {GraphCashClient Function()? clientFactory})
      : _clientFactory = clientFactory ?? _defaultClientFactory;

  static GraphCashClient _defaultClientFactory() => GraphCashClient(
    transport: HttpGraphCashTransport(logger: const DevGraphCashLogger()),
    logger: const DevGraphCashLogger(),
  );

  Isar get _isar => ref.read(isarProvider);

  // --- STREAM SUPPORT ---

  /// Get a stream that emits whenever a creator is updated
  Stream<MemoModelCreator?> watchCreator(String creatorId) {
    if (!_creatorStreamControllers.containsKey(creatorId)) {
      _creatorStreamControllers[creatorId] = StreamController<MemoModelCreator?>.broadcast(
        onCancel: () {
          // Auto-close when no listeners remain
          if (_creatorStreamControllers[creatorId]?.hasListener == false) {
            _creatorStreamControllers[creatorId]?.close();
            _creatorStreamControllers.remove(creatorId);
            _print("INFO: Disposed stream controller for creator $creatorId");
          }
        },
      );
    }
    return _creatorStreamControllers[creatorId]!.stream;
  }

  /// Notify listeners that a creator has been updated
  void notifyCreatorUpdated(String creatorId, MemoModelCreator? creator) {
    if (creator == null) return;

    final controller = _creatorStreamControllers[creatorId];
    if (controller != null && !controller.isClosed) {
      // Check if there are active listeners before sending
      if (controller.hasListener) {
        controller.add(creator);
        _print("INFO: Notified stream listeners for creator $creatorId");
      } else {
        // No listeners, clean up the controller
        controller.close();
        _creatorStreamControllers.remove(creatorId);
        _print("INFO: Cleaned up unused stream controller for creator $creatorId");
      }
    }
  }

  // --- CACHE MANAGEMENT ---

  /// Gets a creator from cache (memory -> Isar).
  /// Returns the cached instance (callers must NOT mutate it — use copyWith).
  Future<MemoModelCreator?> _getFromCache(String creatorId) async {
    // Layer 1: Check in-memory cache
    if (_inMemoryCache.containsKey(creatorId)) {
      _print("INFO: Fetched creator $creatorId from in-memory cache.");
      return _inMemoryCache[creatorId];
    }

    // Layer 2: Check Isar cache
    final isar = await _isar;
    final cachedCreator = await isar.memoModelCreatorDbs.where().creatorIdEqualTo(creatorId).findFirst();

    if (cachedCreator != null) {
      _print("INFO: Fetched creator $creatorId from Isar cache.");
      final creator = cachedCreator.toAppModel();
      _inMemoryCache[creatorId] = creator; // Populate memory cache
      return creator;
    }

    return null;
  }

  Future<void> saveToCache(MemoModelCreator creator, {bool saveToFirebase = false}) async {
    // Save to Firebase if requested but if so do it first because the single source of truth is firebase
    if (saveToFirebase) {
      await ref.read(creatorServiceProvider).saveCreator(creator);
      _print("INFO: Saved creator ${creator.id} to Firebase.");
    }

    final isar = await _isar;

    // Save to Isar
    await isar.writeTxn(() async {
      await isar.memoModelCreatorDbs.put(MemoModelCreatorDb.fromAppModel(creator));
    });
    _print("INFO: Saved creator ${creator.id} to Isar cache.");

    // Save to in-memory cache
    _inMemoryCache[creator.id] = creator;
    _print("INFO: Saved creator ${creator.id} to in-memory cache.");

    // Notify stream listeners about the update
    notifyCreatorUpdated(creator.id, creator);
  }

  // --- PUBLIC API ---

  Future<MemoModelCreator?> getCreator(
      String creatorId, {
        bool saveToFirebase = false,
        bool forceScrape = false,
        bool useCache = true, // New parameter to control cache usage
      }) async {
    final cachedCreator = await _getFromCache(creatorId);
    if (useCache && cachedCreator != null
    // && !isIncompleteModel(cachedCreator)
    ) {
      // Defensive copy so callers can't mutate the shared cached instance.
      return cachedCreator.copyWith();
    }

    MemoModelCreator? resultCreator;
    resultCreator = cachedCreator?.copyWith() ?? MemoModelCreator(id: creatorId, name: "Loading...");
    MemoModelCreator? firebaseCreator;

    if (!forceScrape) {
      firebaseCreator = await ref.read(creatorServiceProvider).getCreatorOnce(creatorId);
      if (firebaseCreator != null) {
        _print("INFO: Fetched creator $creatorId from Firebase. Saving to cache.");
        await saveToCache(firebaseCreator, saveToFirebase: false); // Already in Firebase
        resultCreator = firebaseCreator;
        if (isIncompleteModel(resultCreator)) {
          forceScrape = true;
        }
      }
    }

    if (firebaseCreator == null || forceScrape) {
      _print("INFO: Fetching fresh data for creator $creatorId from scraper.");
      final scrapedCreator = await _getFreshScrapedCreator(resultCreator);
      if (scrapedCreator != null) {
        resultCreator = resultCreator.copyWith(profileText: scrapedCreator.profileText, name: scrapedCreator.name, profileImgurUrl: scrapedCreator.profileImgurUrl);
        await saveToCache(resultCreator, saveToFirebase: saveToFirebase);
      }
    }

    // Always hand back a defensive copy.
    return resultCreator.copyWith();
  }

  bool isIncompleteModel(MemoModelCreator resultCreator) => resultCreator.name.isEmpty || resultCreator.name.startsWith("https");

  Future<String?> refreshAndCacheAvatar(String creatorId, {bool forceRefreshAfterProfileUpdate = false, String? forceImageType}) async {
    ref.read(avatarRefreshStateProvider.notifier).setRefreshing(creatorId, true);
    final creator = await _getFromCache(creatorId);
    if (creator == null) return null;

    String oldUrl = creator.profileImageAvatar();
    await creator.refreshAvatar(forceRefreshAfterProfileUpdate: forceRefreshAfterProfileUpdate, forceImageType: forceImageType);

    //TODO MAYBE ADD BOOL TO ONLY SAVE ON PROFILE UPDATES BECAUSE OTHERWISE WHO CARES ABOUT CREATOR BEING ON FIREBASE AS THAT ONLY MATTERS IF THEY ARE REGISTERED USERS WITH CUSTOM IMAGE URL
    if (creator.profileImageAvatar().isNotEmpty && creator.profileImageAvatar() != oldUrl) {
      await saveToCache(creator.copyWith(), saveToFirebase: true);
      return creator.profileImageAvatar();
    }
    ref.read(avatarRefreshStateProvider.notifier).completeRefresh(creatorId);
    return oldUrl;
  }

  // Future<void> refreshCreatorCache(String creatorId) async {
  //   final scrapedCreator = await _getFreshScrapedCreator(MemoModelCreator(id: creatorId));
  //   if (scrapedCreator == null) {
  //     return;
  //   }
  //
  //   final cachedCreator = await _getFromCache(creatorId);
  //
  //   // Check if data has changed
  //   final hasSameData =
  //       cachedCreator != null && scrapedCreator.name == cachedCreator.name && scrapedCreator.profileText == cachedCreator.profileText;
  //
  //   if (hasSameData) {
  //     return;
  //   }
  //
  //   // Update creator data
  //   final updatedCreator = cachedCreator?.copyWith(name: scrapedCreator.name, profileText: scrapedCreator.profileText) ?? scrapedCreator;
  //
  //   _print("INFO: New data found for creator $creatorId. Updating all storage layers.");
  //   await saveToCache(updatedCreator, saveToFirebase: false);
  // }

  // --- PRIVATE METHODS ---

  // Future<MemoModelCreator?> _getFreshScrapedCreator(MemoModelCreator baseCreator) async {
  //   try {
  //     // Create minimal creator for scraping
  //     final scraperService = MemoCreatorScraper();
  //     return await scraperService.fetchCreatorDetails(baseCreator);
  //   } catch (e) {
  //     _print("ERROR: Failed to scrape creator ${baseCreator.id}: $e");
  //     return null;
  //   }
  // }

  // Future<MemoModelCreator?> _getFreshScrapedCreator(MemoModelCreator baseCreator) async {
  //   if (baseCreator.id.isEmpty) return null;
  //
  //   final GraphCashClient client = GraphCashClient(
  //     transport: HttpGraphCashTransport(logger: const DevGraphCashLogger()),
  //     logger: const DevGraphCashLogger(),
  //   );
  //   try {
  //     final profiles = await client.getProfiles([baseCreator.id]);
  //     if (profiles.isEmpty) return null;
  //     return const GraphProfileToMemoModelCreator().map(
  //       profiles.first,
  //       existing: baseCreator,
  //     );
  //   } catch (e) {
  //     _print("ERROR: Failed to scrape creator ${baseCreator.id}: $e");
  //     return null;
  //   } finally {
  //     await client.dispose();
  //   }
  // }
  // Test-only accessor. Prefer testing via getCreator in production tests.
  @visibleForTesting
  Future<MemoModelCreator?> debugGetFreshScrapedCreator(MemoModelCreator base) =>
      _getFreshScrapedCreator(base);

  Future<MemoModelCreator?> _getFreshScrapedCreator(MemoModelCreator baseCreator) async {
    if (baseCreator.id.isEmpty) return null;
    final GraphCashClient client = _clientFactory();
    try {
      // Collect all candidate ids to probe: primary first, then linked addresses.
      final candidateIds = <String>[baseCreator.id];
      final seenIds = <String>{baseCreator.id};

      // Seed from whatever we already know about this creator's links.
      for (final a in baseCreator.linkAddresses) {
        if (a.isNotEmpty && seenIds.add(a)) {
          candidateIds.add(a);
        }
      }

      // Accumulated creator across probes. Start from a clean base so a null
      // field in one profile never clobbers a good value from another.
      MemoModelCreator? merged;

      // Track which link addresses we've discovered while probing so we can
      // also explore links exposed by the returned profiles.
      final linkAddresses = <String>{...baseCreator.linkAddresses};

      // Probe loop. Index-based because candidateIds can grow as we discover links.
      for (int i = 0; i < candidateIds.length; i++) {
        final candidateId = candidateIds[i];

        final profiles = await client.getProfiles([candidateId]);
        if (profiles.isEmpty) continue;

        final profile = profiles.first;

        // Discover any new link addresses this profile exposes.
        for (final a in profile.dedupedLinkAddresses) {
          if (a.isNotEmpty && seenIds.add(a)) {
            candidateIds.add(a);
            linkAddresses.add(a);
          }
        }

        // Map into a fresh candidate, but keep whatever we've merged so far
        // so non-null fields from this probe override, and nulls are skipped.
        final mapped = const GraphProfileToMemoModelCreator().map(
          profile,
          existing: merged ?? MemoModelCreator(id: candidateId),
        );

        merged = _mergeNonEmpty(merged, mapped);

        // Early exit: all required fields are present.
        if (_isComplete(merged)) break;
      }

      if (merged == null) return null;

      // Attach the full set of discovered link addresses.
      merged.linkAddresses = linkAddresses.where((a) => a != baseCreator.id).toList();

      // Preserve the caller's id as the canonical id.
      merged.id = baseCreator.id;

      return merged;
    } catch (e) {
      _print("ERROR: Failed to scrape creator ${baseCreator.id}: $e");
      return null;
    } finally {
      await client.dispose();
    }
  }

  /// Merges `incoming` onto `current`, skipping empty/null fields so a sparse
  /// probe never overwrites good data.
  MemoModelCreator _mergeNonEmpty(MemoModelCreator? current, MemoModelCreator incoming) {
    if (current == null) return incoming.copyWith();

    return current.copyWith(
      name: incoming.name.isNotEmpty ? incoming.name : current.name,
      profileText: incoming.profileText.isNotEmpty ? incoming.profileText : current.profileText,
      profileImgurUrl: (incoming.profileImgurUrl != null && incoming.profileImgurUrl!.isNotEmpty)
          ? incoming.profileImgurUrl
          : current.profileImgurUrl,
    );
  }

  /// True when every required field has a value.
  bool _isComplete(MemoModelCreator? c) {
    if (c == null) return false;
    return c.name.isNotEmpty && c.profileText.isNotEmpty && c.profileImgurUrl != null && c.profileImgurUrl!.isNotEmpty;
  }

  Future<Map<String, dynamic>> updateProfile({required MemoModelCreator creator, String? name, String? text, String? avatar}) async {
    try {
      // final creator = user.creator;
      MemoModelCreator updatedCreator = creator;
      bool hasChanges = false;

      // Track individual operation results
      final Map<String, dynamic> successfulChanges = {};
      final Map<String, dynamic> failedChanges = {};

      // Execute blockchain operations SEQUENTIALLY
      if (name != null && name != creator.name) {
        final verification = MemoVerifier(name).verifyUserName();
        if (verification != MemoVerificationResponse.valid) {
          return {'result': verification.toString()};
        }

        final result = await _updateNameOnBlockchain(name);
        if (result == MemoAccountantResponse.yes) {
          successfulChanges['name'] = true;
          hasChanges = true;
        } else {
          failedChanges['name'] = result;
        }
      }

      if (text != null && text != creator.profileText) {
        await Future.delayed(Duration(seconds: 1));
        final verification = MemoVerifier(text).verifyProfileText();
        if (verification != MemoVerificationResponse.valid) {
          return {'result': verification.toString()};
        }

        final result = await _updateTextOnBlockchain(text);
        if (result == MemoAccountantResponse.yes) {
          successfulChanges['text'] = true;
          hasChanges = true;
        } else {
          failedChanges['text'] = result;
        }
      }

      if (avatar != null && avatar != creator.profileImgurUrl) {
        await Future.delayed(Duration(seconds: 1));
        avatar = await MemoVerifier(avatar).verifyAndBuildImgurUrl();
        if (avatar == MemoVerificationResponse.noImageNorVideo.toString()) {
          return {'result': avatar};
        }

        final result = await _updateAvatarOnBlockchain(avatar);
        if (result == MemoAccountantResponse.yes) {
          successfulChanges['avatar'] = true;
          hasChanges = true;
        } else {
          failedChanges['avatar'] = result;
        }
      }

      if (!hasChanges) {
        return {'result': "no_changes"};
      }

      // Apply successful changes to creator object
      updatedCreator = updatedCreator.copyWith(
        name: (successfulChanges.containsKey('name')) ? name : creator.name,
        profileText: (successfulChanges.containsKey('text')) ? text : creator.profileText,
        profileImgurUrl: (successfulChanges.containsKey('avatar')) ? avatar : creator.profileImgurUrl,
      );

      // Save to Firebase if ANY changes were successful
      if (hasChanges) {
        await saveToCache(updatedCreator, saveToFirebase: true);
      }

      // Return both result and updated creator
      if (successfulChanges.isNotEmpty && failedChanges.isEmpty) {
        return {'result': "success", 'updatedCreator': updatedCreator};
      } else if (successfulChanges.isNotEmpty && failedChanges.isNotEmpty) {
        return {'result': "partial_success: failed: ${failedChanges.keys.join(', ')}", 'updatedCreator': updatedCreator};
      } else {
        return {
          'result': "all_failed: ${failedChanges.values.join(', ')}",
          'updatedCreator': creator, // Return original creator since no changes
        };
      }
    } catch (e) {
      _print("Error updating profile: $e");
      return {'result': "error: $e"};
    }
  }

  Future<MemoPublishResult> _updateNameOnBlockchain(String name) async {
    final accountant = ref.read(memoAccountantProvider);
    return await accountant.profileSetName(name);
  }

  Future<MemoPublishResult> _updateTextOnBlockchain(String text) async {
    final accountant = ref.read(memoAccountantProvider);
    return await accountant.profileSetText(text);
  }

  Future<MemoPublishResult> _updateAvatarOnBlockchain(String avatar) async {
    final accountant = ref.read(memoAccountantProvider);
    return await accountant.profileSetAvatar(avatar);
  }

  Future<void> refreshUserHasRegistered(MemoModelCreator creator) async {
    creator.refreshUserHasRegistered(ref, this);
  }
}

void _print(String s) {
  if (kDebugMode) print(s);
}

final getCreatorProvider = FutureProvider.family<MemoModelCreator?, String>((ref, creatorId) async {
  final repository = ref.watch(creatorRepositoryProvider);
  return await repository.getCreator(creatorId);
});

final creatorRepositoryProvider = Provider((ref) => CreatorRepository(ref));

final creatorStreamProvider = StreamProvider.family<MemoModelCreator?, String>((ref, id) async* {
  final repo = ref.watch(creatorRepositoryProvider);
  // Emit current cached value immediately so the dialog has something on open.
  yield await repo.getCreator(id);
  // Then emit every subsequent saveToCache for this id.
  yield* repo.watchCreator(id);
});