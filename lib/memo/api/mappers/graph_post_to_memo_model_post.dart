import 'package:mahakka/memo/api/graph_cash/models/graph_post.dart';
import 'package:mahakka/memo/memo_reg_exp.dart';
import 'package:mahakka/memo/model/memo_model_post.dart';

class GraphPostToMemoModelPost {
  const GraphPostToMemoModelPost();

  MemoModelPost map(GraphPost post) {
    final text = post.text ?? '';
    final memoRegExp = MemoRegExp(text);

    final allUrls = MemoRegExp.extractUrlsGenerously(text);
    final tags = MemoRegExp.extractHashtags(text);
    final topics = MemoRegExp.extractTopics(text);
    final mainTopic = topics.isNotEmpty ? topics.first : '';

    final imgurUrl = memoRegExp.extractValidImgurOrGiphyUrl();
    //TODO odysee urls shall be be treated as normal urls with a linkpreview and external launcher
    // final odyseeUrl = memoRegExp.extractOdyseeUrl();
    final youtubeUrl = memoRegExp.extractYoutubeUrl();
    final ipfsCid = memoRegExp.extractIpfsCid();
    final firstImageUrl = memoRegExp.extractFirstWhitelistedImageUrl();
    final firstVideoUrl = memoRegExp.extractFirstWhitelistedVideoUrl();

    String? youtubeId;
    if (youtubeUrl.isNotEmpty) {
      final match = RegExp(r'(?:youtube\.com/watch\?v=|youtu\.be/)([a-zA-Z0-9_-]+)', caseSensitive: false).firstMatch(youtubeUrl);
      youtubeId = match?.group(1);
    }

    String cleanText = text;
    for (final url in allUrls) {
      cleanText = cleanText.replaceAll(url, '');
    }
    for (final tag in tags) {
      cleanText = cleanText.replaceAll(tag, '');
    }
    for (final topic in topics) {
      cleanText = cleanText.replaceAll(topic, '');
    }
    cleanText = cleanText.replaceAll(RegExp(r'\s+'), ' ').trim();

    final imageUrl = imgurUrl.isNotEmpty ? imgurUrl : firstImageUrl;
    // final videoUrl = odyseeUrl.isNotEmpty ? odyseeUrl : firstVideoUrl;
    final videoUrl = firstVideoUrl;

    final seen = post.seen;
    final createdString = seen?.toIso8601String();

    return MemoModelPost(
      id: post.txHash,
      text: cleanText,
      imgurUrl: imgurUrl.isNotEmpty ? imgurUrl : null,
      youtubeId: youtubeId,
      imageUrl: imageUrl,
      videoUrl: videoUrl,
      ipfsCid: ipfsCid.isNotEmpty ? ipfsCid : null,
      createdDateTime: seen,
      popularityScore: 0,
      likeCounter: post.likes?.length ?? 0,
      replyCounter: post.replies?.length ?? 0,
      creatorId: post.address ?? '',
      topicId: mainTopic,
      tagIds: tags,
      urls: allUrls,
      created: createdString,
    );
  }
}
