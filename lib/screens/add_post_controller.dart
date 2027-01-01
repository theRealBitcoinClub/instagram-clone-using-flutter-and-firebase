import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:mahakka/app_utils.dart';
import 'package:mahakka/memo/base/memo_accountant.dart';
import 'package:mahakka/memo/memo_reg_exp.dart';
import 'package:mahakka/provider/url_input_verification_notifier.dart';
import 'package:mahakka/provider/user_provider.dart';
import 'package:mahakka/utils/snackbar.dart';
import 'package:mahakka/views_taggable/taggable_providers.dart';
import 'package:mahakka/views_taggable/widgets/qr_code_dialog.dart';
import 'package:mahakka/widgets/memo_confetti.dart';

import '../config_ipfs.dart';
import '../memo/base/memo_verifier.dart';
import '../memo/base/text_input_verifier.dart';
import '../memo/model/memo_model_post.dart';
import '../provider/telegram_bot_publisher.dart';
import '../provider/translation_service.dart';
import '../repositories/post_repository.dart';
import '../widgets/add/publish_confirmation_activity.dart';
import 'add/add_post_providers.dart';
import 'ipfs_gallery_screen.dart';
import 'ipfs_pin_claim_screen.dart';

// Provider for AddPostController
final addPostControllerProvider = StateNotifierProvider<AddPostController, void>((ref) {
  return AddPostController(ref: ref);
});

class AddPostController extends StateNotifier<void> {
  final Ref ref;
  late BuildContext _context;

  AddPostController({required this.ref}) : super(null);

  void setContext(BuildContext context) {
    _context = context;
  }

  // Helper method to show snackbars
  void _showSnackBar(String message, {bool isError = false}) {
    if (_context.mounted) {
      ref.read(snackbarServiceProvider).showTranslatedSnackBar(message, type: isError ? SnackbarType.error : SnackbarType.success);
    }
  }

  // Publish functionality
  Future<void> publishPost() async {
    String textContent = ref.read(taggableControllerProvider).text.trim();
    if (ref.read(isPublishingProvider)) return;
    ref.read(isPublishingProvider.notifier).state = true;

    try {
      var verification = _handleVerification(textContent);

      if (verification != MemoVerificationResponse.valid) {
        _showSnackBar(verification.message, isError: true);
        return;
      }
      final post = createPostFromCurrentState(textContent, MemoRegExp.extractFirstTopic(textContent));
      post.parseUrlsTagsTopicClearText();
      //save ipfs cid whatever happens
      ref.read(userNotifierProvider.notifier).addIpfsUrlAndUpdate(ref.read(ipfsCidProvider));

      final shouldPublish = await PublishConfirmationActivity.show(_context, post: post, isPostCreationNotReply: true);
      if (shouldPublish != true) {
        if (shouldPublish == false) {
          ref.read(snackbarServiceProvider).showTranslatedSnackBar(type: SnackbarType.info, 'Publication canceled');
        }
        return;
      }

      final user = ref.read(userProvider)!;
      MemoModelPost copyPost = ref.read(postCreationTranslationProvider).applyTranslationAndAppendMediaUrl(post: post, mediaUrl: getMediaUrl());

      copyPost.appendTagsTopicToText();

      //VERIFY AGAIN THAT TEXT FITS AFTER TRANSLATION
      verification = _handleVerification(copyPost.text!.trim());
      if (verification != MemoVerificationResponse.valid) {
        _showSnackBar(verification.message, isError: true);
        return;
      }

      copyPost.appendUrlsToText();

      // Pass the complete canonical model so the repository can commit it locally.
      final result = await ref.read(postRepositoryProvider).publishImageOrVideo(copyPost);

      if (result.response == MemoAccountantResponse.yes) {
        MemoConfetti().launch(_context);
        ref.read(urlInputVerificationProvider.notifier).reset();
        _showSnackBar('Successfully published!');
        ref.read(taggableControllerProvider).text = '';
        ref.read(telegramBotPublisherProvider).publishPost(postText: copyPost.text!, mediaUrl: null);
        clearMediaAfterPublish();
      } else {
        _showSnackBar('Publish failed: ${result.response.message}', isError: true);
        if (result.response != MemoAccountantResponse.connectionError)
          showQrCodeDialog(ctx: _context, user: user, memoOnly: true, withDelay: true);
      }
    } catch (e, s) {
      print("Error during publish: $e\n$s");
      _showSnackBar('Error during publish: $e', isError: true);
    } finally {
      ref.read(translationServiceProvider).resetTranslationStateAfterPublish();
      ref.read(isPublishingProvider.notifier).state = false;
    }
  }

  MemoModelPost createPostFromCurrentState(String textContent, String? topic) {
    final imgUrl = ref.read(imgUrlProvider);
    final imgurUrl = imgUrl.contains("imgur.com") ? imgUrl : "";
    final youtubeId = ref.read(youtubeVideoIdProvider);
    final ipfsCid = ref.read(ipfsCidProvider);
    final videoUrl = ref.read(videoUrlProvider);

    return MemoModelPost(
      id: null,
      text: textContent,
      imgurUrl: imgurUrl.isNotEmpty ? imgurUrl : null,
      youtubeId: youtubeId.isNotEmpty ? youtubeId : null,
      imageUrl: imgurUrl.isEmpty ? (imgUrl.isNotEmpty ? imgUrl : null) : null,
      videoUrl: videoUrl.isNotEmpty ? videoUrl : null,
      ipfsCid: ipfsCid.isNotEmpty ? ipfsCid : null,
      tagIds: MemoRegExp.extractHashtags(textContent),
      topicId: topic ?? "",
      created: DateTime.now().toUtc().toString(),
      creatorId: ref.read(userProvider)!.id,
    );
  }

  MemoVerificationResponse _handleVerification(String textContent) {
    final verifier = MemoVerifierDecorator(textContent)
        .addValidator(InputValidators.verifyPostLength)
        .addValidator(InputValidators.verifyMinWordCount)
        .addValidator(InputValidators.verifyHashtags)
        .addValidator(InputValidators.verifyNoTopicNorTag)
        .addValidator(InputValidators.verifyTopics)
        .addValidator(InputValidators.verifyOffensiveWords);

    return verifier.getResult();
  }

  String getMediaUrl() {
    final videoUrl = ref.read(videoUrlProvider);
    final imgurUrl = ref.read(imgUrlProvider);
    final youtubeId = ref.read(youtubeVideoIdProvider);
    final ipfsCid = ref.read(ipfsCidProvider);

    if (youtubeId.isNotEmpty) {
      return " https://youtu.be/$youtubeId";
    } else if (imgurUrl.isNotEmpty) {
      return " $imgurUrl";
    } else if (videoUrl.isNotEmpty) {
      return " $videoUrl";
    } else if (ipfsCid.isNotEmpty) {
      return " ${IpfsConfig.rewriteUrl}$ipfsCid";
    }
    return "";
  }

  void clearMediaAfterPublish() {
    _context.afterLayout(refreshUI: true, () {
      ref.read(imgUrlProvider.notifier).state = '';
      ref.read(youtubeVideoIdProvider.notifier).state = '';
      ref.read(ipfsCidProvider.notifier).state = '';
      ref.read(videoUrlProvider.notifier).state = '';
    });
  }

  bool hasAddedMediaToPublish() {
    final imgurUrl = ref.read(imgUrlProvider);
    final youtubeId = ref.read(youtubeVideoIdProvider);
    final ipfsCid = ref.read(ipfsCidProvider);
    final videoUrl = ref.read(videoUrlProvider);

    return imgurUrl.isNotEmpty || youtubeId.isNotEmpty || ipfsCid.isNotEmpty || videoUrl.isNotEmpty;
  }

  void showIpfsUploadScreen() {
    IpfsPinClaimScreen.show(_context);
  }

  void showIpfsGallery() {
    final user = ref.read(userProvider);
    if (user == null || user.ipfsCids.isEmpty) {
      _showSnackBar('No IPFS images found in your gallery', isError: true);
      return;
    }

    Navigator.push(_context, MaterialPageRoute(builder: (context) => IPFSGalleryScreen(ipfsCids: user.ipfsCids)));
  }
}
