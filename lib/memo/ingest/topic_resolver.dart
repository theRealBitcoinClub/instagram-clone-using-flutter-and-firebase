import 'package:mahakka/memo/api/graph_cash/models/graph_post.dart';
import 'package:mahakka/memo/memo_reg_exp.dart';

/// Resolves the topicId, tagIds and cleaned text for a [GraphPost].
///
/// Rules:
/// - topicId is "@<room>" when the post was posted to a room
///   (Post.room.name != null).
/// - Otherwise, the first "@topic" in the text is the topicId (with "@" kept).
///   Later "@topic" mentions are ignored for topicId but stay in the text.
/// - "#hashtag" tokens are preserved verbatim (case + "#") in tagIds.
/// - cleanText has URLs, hashtags and the topic token stripped, whitespace
///   collapsed.
class TopicResolver {
  const TopicResolver();

  ResolvedTopic resolve(GraphPost post) {
    final text = post.text ?? '';

    final room = post.roomName;
    final topics = MemoRegExp.extractTopics(text);
    final tags = MemoRegExp.extractHashtags(text);
    final urls = MemoRegExp.extractUrlsGenerously(text);

    final String topicId;
    final String topicTokenToStrip;
    if (room != null && room.isNotEmpty) {
      // Room names may or may not already be prefixed with '@'.
      // Normalize so topicId always has exactly one leading '@'.
      topicId = room.startsWith('@') ? room : '@$room';
      topicTokenToStrip = topicId;
    } else if (topics.isNotEmpty) {
      topicId = topics.first;
      topicTokenToStrip = topicId;
    } else {
      topicId = '';
      topicTokenToStrip = '';
    }

    String clean = text;
    for (final u in urls) {
      clean = clean.replaceAll(u, '');
    }
    for (final t in tags) {
      clean = clean.replaceAll(t, '');
    }
    if (topicTokenToStrip.isNotEmpty) {
      clean = clean.replaceAll(topicTokenToStrip, '');
    }
    clean = clean.replaceAll(RegExp(r'\s+'), ' ').trim();

    return ResolvedTopic(
      topicId: topicId,
      tagIds: tags,
      cleanText: clean,
      urls: urls,
    );
  }
}

class ResolvedTopic {
  const ResolvedTopic({
    required this.topicId,
    required this.tagIds,
    required this.cleanText,
    required this.urls,
  });

  final String topicId;
  final List<String> tagIds;
  final String cleanText;
  final List<String> urls;
}
