import 'package:mahakka/memo/api/graph_cash/graph_cash_client.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_logger.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_post.dart';
import 'package:mahakka/memo/ingest/ingest_result.dart';
import 'package:mahakka/memo/ingest/post_ingest_service.dart';
import 'package:mahakka/memo/sync/reconcile_checkpoint.dart';

/// One-shot reconcile: walks posts_newest backward from the checkpoint (or
/// from the newest post on a first run), ingests each page, advances the
/// checkpoint only after a page is fully ingested.
///
/// On transport error (page fetch): abort, do NOT advance the checkpoint.
/// On per-post writer failure: advance past the page anyway (retrying the
/// whole page for one poisoned post would stall the backfill), print the
/// failed tx_hashes.
class ReconcileJob {
  ReconcileJob({
    required GraphCashClient client,
    required PostIngestService ingest,
    required ReconcileCheckpoint checkpoint,
    GraphCashLogger logger = const DevGraphCashLogger(),
    int pageSize = 100,
    int? maxPages,
  })  : _client = client,
        _ingest = ingest,
        _checkpoint = checkpoint,
        _logger = logger,
        _pageSize = pageSize,
        _maxPages = maxPages;

  final GraphCashClient _client;
  final PostIngestService _ingest;
  final ReconcileCheckpoint _checkpoint;
  final GraphCashLogger _logger;
  final int _pageSize;
  final int? _maxPages;

  Future<ReconcileSummary> run() async {
    await _checkpoint.load();

    var pages = 0;
    var written = 0;
    var skipped = 0;
    final failed = <String>[];

    var cursor = _checkpoint.lastTx;
    final startedAt = DateTime.now().toUtc();

    while (true) {
      if (_maxPages != null && pages >= _maxPages!) {
        _logger.info('Reached maxPages=$_maxPages; stopping.');
        break;
      }

      final List<Post> page;
      try {
        page = await _client.getNewestPosts(
          tx: cursor,
          limit: _pageSize,
        );
      } catch (e, s) {
        _logger.error(
          'Failed to load page (cursor=$cursor). Aborting; checkpoint unchanged.',
          e,
          s,
        );
        return ReconcileSummary(
          pagesProcessed: pages,
          written: written,
          skipped: skipped,
          failedHashes: failed,
          aborted: true,
          startedAt: startedAt,
          finishedAt: DateTime.now().toUtc(),
        );
      }

      if (page.isEmpty) {
        _logger.info('Reached end of posts_newest.');
        break;
      }

      for (final graphPost in page) {
        final IngestResult r = await _ingest.ingest(graphPost);
        if (r.isWritten) {
          written++;
        } else if (r.isSkipped) {
          skipped++;
        } else {
          failed.add(r.txHash ?? '<null>');
          _logger.warning('Failed to ingest tx=${r.txHash}: ${r.error}');
        }
      }

      final oldest = page.last;
      cursor = oldest.txHash;
      await _checkpoint.save(lastTx: cursor, lastRunAt: DateTime.now().toUtc());

      pages++;
      _logger.info(
        'Page $pages done: wrote $written, skipped $skipped, failed ${failed.length} (cursor=$cursor)',
      );

      if (page.length < _pageSize) {
        _logger.info('Last page was partial; reached end.');
        break;
      }
    }

    return ReconcileSummary(
      pagesProcessed: pages,
      written: written,
      skipped: skipped,
      failedHashes: failed,
      aborted: false,
      startedAt: startedAt,
      finishedAt: DateTime.now().toUtc(),
    );
  }
}

class ReconcileSummary {
  const ReconcileSummary({
    required this.pagesProcessed,
    required this.written,
    required this.skipped,
    required this.failedHashes,
    required this.aborted,
    required this.startedAt,
    required this.finishedAt,
  });

  final int pagesProcessed;
  final int written;
  final int skipped;
  final List<String> failedHashes;
  final bool aborted;
  final DateTime startedAt;
  final DateTime finishedAt;

  @override
  String toString() {
    final dur = finishedAt.difference(startedAt);
    return 'ReconcileSummary('
        'pages=$pagesProcessed, '
        'written=$written, '
        'skipped=$skipped, '
        'failed=${failedHashes.length}, '
        'aborted=$aborted, '
        'duration=${dur.inSeconds}s'
        ')';
  }
}
