import 'package:mahakka/memo/api/graph_cash/models/graph_post.dart';
import 'package:mahakka/memo/api/mappers/graph_post_to_memo_model_post.dart';
import 'package:mahakka/memo/ingest/ingest_exceptions.dart';
import 'package:mahakka/memo/ingest/ingest_result.dart';
import 'package:mahakka/memo/ingest/post_filter.dart';
import 'package:mahakka/memo/ingest/post_firestore_writer.dart';
import 'package:mahakka/memo/ingest/topic_resolver.dart';
import 'package:mahakka/memo/model/memo_model_post.dart';

/// Single pipeline for both ingestion paths (HTTP reconcile + WS subscription).
///
/// Steps: filter -> map -> resolve topic -> write to Firestore. Never throws
/// for a single-post failure; returns an IngestResult instead.
class PostIngestService {
  PostIngestService({
    required PostFirestoreWriter writer,
    PostFilter filter = const PostFilter(),
    TopicResolver topicResolver = const TopicResolver(),
    GraphPostToMemoModelPost mapper = const GraphPostToMemoModelPost(),
  })  : _writer = writer,
        _filter = filter,
        _topicResolver = topicResolver,
        _mapper = mapper;

  final PostFirestoreWriter _writer;
  final PostFilter _filter;
  final TopicResolver _topicResolver;
  final GraphPostToMemoModelPost _mapper;

  Future<IngestResult> ingest(GraphPost post) async {
    final txHash = post.txHash ?? '';

    if (!_filter.passes(post)) {
      return IngestResult.skipped(txHash);
    }

    try {
      final resolved = _topicResolver.resolve(post);

      final MemoModelPost mapped = _mapper.map(post);
      final MemoModelPost normalized = mapped.copyWith(
        topicId: resolved.topicId,
        tagIds: resolved.tagIds,
        urls: resolved.urls,
      );

      await _writer.write(normalized);
      return IngestResult.written(txHash);
    } on GraphCashIngestException catch (e) {
      return IngestResult.failed(txHash, e);
    } catch (e) {
      return IngestResult.failed(txHash, e);
    }
  }
}
