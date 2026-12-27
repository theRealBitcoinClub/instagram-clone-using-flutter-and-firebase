import 'package:mahakka/memo/api/graph_cash/graph_cash_client.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_logger.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_like.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_post.dart';
import 'package:mahakka/memo/api/graph_cash/transport/http_transport.dart';
import 'package:mahakka/memo/api/mappers/graph_post_to_memo_model_post.dart';
import 'package:mahakka/memo/model/memo_model_post.dart';

/// Fetches the latest server-side state of a single post from Graph.cash and
/// derives its popularity score.
///
/// `popularityScore` is the **total satoshi amount** tipped to the post, not a
/// like count. It is computed here as the sum of `Like.tip` amounts on the
/// `GraphPost.likes` list — the same value the old HTML scraper read from the
/// `.tip-button` text on memo.cash.
///
/// The fetcher creates and disposes its own [GraphCashClient] per call. It is
/// stateless and safe to call concurrently; the caller is expected to cache
/// results (e.g. via `PopularityScoreCache`).
class PostPopularityFetcher {
  const PostPopularityFetcher({
    GraphCashLogger logger = const DevGraphCashLogger(),
    GraphPostToMemoModelPost mapper = const GraphPostToMemoModelPost(),
  })  : _logger = logger,
        _mapper = mapper;

  final GraphCashLogger _logger;
  final GraphPostToMemoModelPost _mapper;

  /// Fetches the latest state of [postId] from Graph.cash and returns it as a
  /// [MemoModelPost] with `popularityScore` set to the sum of `likes[*].tip`.
  ///
  /// Returns `null` if the post is not found, the transport fails, or any
  /// other error occurs. On failure the caller should keep using whatever
  /// score it already has (matching the old scraper path: `scrapedPost ==
  /// null` → fall back to `post.popularityScore`).
  Future<MemoModelPost?> fetch(String postId) async {
    final GraphCashClient client = GraphCashClient(
      transport: HttpGraphCashTransport(logger: _logger),
      logger: _logger,
    );
    try {
      final List<Post> posts = await client.getPosts([postId]);
      if (posts.isEmpty) return null;

      final GraphPost graphPost = posts.first;
      final MemoModelPost mapped = _mapper.map(graphPost);
      final int tipSum = graphPost.likes
          ?.whereType<GraphLike>()
          .fold<int>(0, (sum, l) => sum + (l.tip ?? 0)) ??
          0;

      return mapped.copyWith(popularityScore: tipSum);
    } catch (e) {
      _logger.warning('PostPopularityFetcher.fetch($postId) failed: $e');
      return null;
    } finally {
      await client.dispose();
    }
  }
}