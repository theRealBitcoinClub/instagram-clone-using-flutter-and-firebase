import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mahakka/main.dart';
import 'package:mahakka/memo/base/memo_accountant.dart';
import 'package:mahakka/memo/base/memo_publisher.dart';
import 'package:mahakka/memo/base/memo_verifier.dart';
import 'package:mahakka/memo/firebase/post_service_feed.dart';
import 'package:mahakka/memo/firebase/post_service_profile.dart';
import 'package:mahakka/memo/model/memo_model_post.dart';
import 'package:mahakka/provider/feed_posts_provider.dart';
import 'package:mahakka/provider/profile_data_model_provider.dart';
import 'package:mahakka/providers/token_limits_provider.dart';

import '../repositories/feed_post_cache.dart';
import '../repositories/profile_post_cache.dart';

final postServiceProfileProvider = Provider((ref) => PostServiceProfile());
final postServiceFeedProvider = Provider((ref) => PostServiceFeed());
final postRepositoryProvider = Provider((ref) => PostRepository(ref));

class PostRepository {
  final Ref ref;

  PostRepository(this.ref);

  Future<MemoPublishResult> publishReplyTopic(MemoModelPost post) async {
    MemoVerificationResponse verifier = MemoVerifier(post.text!).checkAllPostValidations(post.topicId, ref);
    if (verifier == MemoVerificationResponse.valid) {
      final result = await ref.read(memoAccountantProvider).publishReplyTopic(post);
      if (result.response == MemoAccountantResponse.yes && result.txId != null) {
        await _commitLocally(post, result.txId!);
      }
      return result;
    } else {
      return MemoPublishResult(MemoAccountantResponse.connectionError);
    }
  }

  Future<MemoPublishResult> publishReplyHashtags(MemoModelPost post) async {
    MemoVerificationResponse verifier = MemoVerifier(post.text!).checkAllPostValidations(post.topicId, ref);
    if (verifier != MemoVerificationResponse.valid) {
      return MemoPublishResult(MemoAccountantResponse.connectionError);
    }
    final result = await ref.read(memoAccountantProvider).publishReplyHashtags(post);
    if (result.response == MemoAccountantResponse.yes && result.txId != null) {
      await _commitLocally(post, result.txId!);
    }
    return result;
  }

  Future<MemoPublishResult> publishImageOrVideo(MemoModelPost post, {bool validate = false}) async {
    if (validate) {
      MemoVerificationResponse res = MemoVerifier(post.text!).checkAllPostValidations(post.topicId, ref);
      if (res != MemoVerificationResponse.valid) {
        return MemoPublishResult(MemoAccountantResponse.connectionError);
      }
    }
    final topic = post.topicId.isNotEmpty ? post.topicId : null;
    final result = await ref.read(memoAccountantProvider).publishImgurOrYoutube(topic, post.text!);
    if (result.response == MemoAccountantResponse.yes && result.txId != null) {
      await _commitLocally(post, result.txId!);
    }
    return result;
  }

  //TODO MAKE SURE COMMIT LOCALLY STORES THE SAME TEXT WITH COUNTRYFLAGS AND WITHOUT URLS APPENDED
  /// Commit a successfully published post to the local caches and to the
  /// in-memory feed and profile state.
  ///
  /// Each cache write is conditioned on the previous write succeeding, and
  /// each count bump is conditioned on its corresponding cache write.
  Future<void> _commitLocally(MemoModelPost draft, String txId) async {
    final canonical = draft.copyWith(id: txId);

    // Feed cache. State and count are updated only if the write succeeded.
    final feedWriteSucceeded = await ref.read(feedPostCacheProvider).saveFeedPosts([canonical]);
    if (feedWriteSucceeded) {
      ref.read(feedPostsProvider.notifier).addLocallyPublishedPost(canonical);
      await ref.read(feedPostsProvider.notifier).bumpFeedPostCount();
    }

    // Profile cache. State and count are updated only if the write succeeded.
    final profileWriteSucceeded = await ref.read(profilePostCacheProvider).upsertProfilePosts([canonical]);
    if (profileWriteSucceeded) {
      await _bumpProfilePostCount(canonical.creatorId);
      // Inject into the in-memory profile state. The notifier is a no-op if
      // the currently loaded profile is not the author's.
      ref.read(profileDataNotifier.notifier).addLocallyPublishedPost(canonical);
    }
  }

  /// Increment the stored post count for [creatorId] at the current profile
  /// limit, so the next profile open does not re-fetch from Firebase. Skips
  /// when the count has never been stored (profile never loaded), so the
  /// first open still fetches the full list.
  Future<void> _bumpProfilePostCount(String creatorId) async {
    final profileLimit = ref.read(profileLimitProvider);
    final prefs = ref.read(sharedPreferencesProvider);
    final countKey = profilePostCountKey(profileLimit, creatorId);
    final stored = prefs.getInt(countKey) ?? 0;
    if (stored > 0) {
      await prefs.setInt(countKey, stored + 1);
    }
  }
}
