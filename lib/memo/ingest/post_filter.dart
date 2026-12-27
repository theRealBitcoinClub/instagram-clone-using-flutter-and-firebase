import 'package:mahakka/memo/api/graph_cash/models/graph_post.dart';
import 'package:mahakka/memo/memo_reg_exp.dart';

/// Decides whether a [GraphPost] should be persisted to Firestore.
///
/// Rule: persist iff the post contains at least one #hashtag, OR at least one
/// @topic annotation, OR was explicitly posted to a room (Post.room.name != null).
///
/// Posts that fail this filter are dropped at the ingestion boundary and never
/// reach Firestore. The same filter applies to both the HTTP reconcile path
/// and the WebSocket subscription path.
class PostFilter {
  const PostFilter();

  bool passes(GraphPost post) {
    final room = post.roomName;
    if (room != null && room.isNotEmpty) return true;

    final text = post.text ?? '';
    if (text.isEmpty) return false;

    if (MemoRegExp.extractHashtags(text).isNotEmpty) return true;
    if (MemoRegExp.extractTopics(text).isNotEmpty) return true;

    return false;
  }
}
