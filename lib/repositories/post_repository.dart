import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mahakka/memo/base/memo_accountant.dart';
import 'package:mahakka/memo/base/memo_publisher.dart';
import 'package:mahakka/memo/base/memo_verifier.dart';
import 'package:mahakka/memo/firebase/post_service_feed.dart';
import 'package:mahakka/memo/firebase/post_service_profile.dart';
import 'package:mahakka/memo/model/memo_model_post.dart';
import 'package:mahakka/provider/feed_posts_provider.dart';

import '../repositories/feed_post_cache.dart';

final postServiceProfileProvider = Provider((ref) => PostServiceProfile());
final postServiceFeedProvider = Provider((ref) => PostServiceFeed());
final postRepositoryProvider = Provider((ref) => PostRepository(ref));

class PostRepository {
  final Ref ref;

  PostRepository(this.ref);

  Future<MemoPublishResult> publishReplyTopic(MemoModelPost post) async {
    MemoVerificationResponse verifier = MemoVerifier(post.text!).checkAllPostValidations(ref);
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
    MemoVerificationResponse verifier = MemoVerifier(post.text!).checkAllPostValidations(ref);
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
      MemoVerificationResponse res = MemoVerifier(post.text!).checkAllPostValidations(ref);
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

  Future<void> _commitLocally(MemoModelPost draft, String txId) async {
    final canonical = draft.copyWith(id: txId);
    // Write to Isar first. If this throws, the feed state is not mutated.
    await ref.read(feedPostCacheProvider).saveFeedPosts([canonical]);
    ref.read(feedPostsProvider.notifier).addLocallyPublishedPost(canonical);
  }
}