#!/usr/bin/env bash
set -euo pipefail

# =============================================================================
# Mahakka refactor — STAGE 2 — message 1 of 3
# Writes: lib/memo/ingest/*, lib/memo/sync/*, lib/memo/subscriptions/*
# Run from repo root (after stage 1 has been applied).
# =============================================================================

cd "$(dirname "$0")"

mkdir -p lib/memo/ingest
mkdir -p lib/memo/sync
mkdir -p lib/memo/subscriptions

# -----------------------------------------------------------------------------
# lib/memo/ingest/ingest_exceptions.dart
# -----------------------------------------------------------------------------
cat > lib/memo/ingest/ingest_exceptions.dart <<'EOF'
/// Thrown by [PostFirestoreWriter] when a Firestore write fails after retries.
class GraphCashIngestException implements Exception {
  const GraphCashIngestException(this.message, {this.cause});
  final String message;
  final Object? cause;

  @override
  String toString() => 'GraphCashIngestException: $message';
}
EOF

# -----------------------------------------------------------------------------
# lib/memo/ingest/ingest_result.dart
# -----------------------------------------------------------------------------
cat > lib/memo/ingest/ingest_result.dart <<'EOF'
/// Outcome of an ingest attempt for one [GraphPost].
class IngestResult {
  const IngestResult._(this.status, {this.txHash, this.error});

  final IngestStatus status;
  final String? txHash;
  final Object? error;

  factory IngestResult.written(String txHash) =>
      IngestResult._(IngestStatus.written, txHash: txHash);

  factory IngestResult.skipped(String txHash) =>
      IngestResult._(IngestStatus.skipped, txHash: txHash);

  factory IngestResult.failed(String txHash, Object error) =>
      IngestResult._(IngestStatus.failed, txHash: txHash, error: error);

  bool get isWritten => status == IngestStatus.written;
  bool get isSkipped => status == IngestStatus.skipped;
  bool get isFailed => status == IngestStatus.failed;
}

enum IngestStatus { written, skipped, failed }
EOF

# -----------------------------------------------------------------------------
# lib/memo/ingest/post_filter.dart
# -----------------------------------------------------------------------------
cat > lib/memo/ingest/post_filter.dart <<'EOF'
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
EOF

# -----------------------------------------------------------------------------
# lib/memo/ingest/topic_resolver.dart
# -----------------------------------------------------------------------------
cat > lib/memo/ingest/topic_resolver.dart <<'EOF'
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
      topicId = '@$room';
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
EOF

# -----------------------------------------------------------------------------
# lib/memo/ingest/post_firestore_writer.dart
# -----------------------------------------------------------------------------
cat > lib/memo/ingest/post_firestore_writer.dart <<'EOF'
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:mahakka/config.dart';
import 'package:mahakka/memo/ingest/ingest_exceptions.dart';
import 'package:mahakka/memo/model/memo_model_post.dart';

/// Persists a [MemoModelPost] to Firestore with upsert semantics.
///
/// Document ID = post.id (the tx_hash). Writes use set(..., merge: true) so
/// re-ingesting the same post is idempotent.
///
/// Retries: up to maxAttempts attempts on any Firestore exception, with an
/// exponential backoff starting at initialBackoff. After the last failure the
/// last exception is wrapped in GraphCashIngestException and thrown.
class PostFirestoreWriter {
  PostFirestoreWriter({
    required FirebaseFirestore firestore,
    String collectionName = FirestoreCollections.posts,
    int maxAttempts = 3,
    Duration initialBackoff = const Duration(milliseconds: 200),
    Future<void> Function(Duration)? sleep,
  })  : _firestore = firestore,
        _collectionName = collectionName,
        _maxAttempts = maxAttempts,
        _initialBackoff = initialBackoff,
        _sleep = sleep ?? Future<void>.delayed;

  final FirebaseFirestore _firestore;
  final String _collectionName;
  final int _maxAttempts;
  final Duration _initialBackoff;
  final Future<void> Function(Duration) _sleep;

  Future<void> write(MemoModelPost post) async {
    final id = post.id;
    if (id == null || id.isEmpty) {
      throw const GraphCashIngestException(
        'Post has no id; cannot write to Firestore',
      );
    }

    final docRef = _firestore.collection(_collectionName).doc(id);
    final data = post.toJson();

    Object? lastError;
    var delay = _initialBackoff;

    for (var attempt = 1; attempt <= _maxAttempts; attempt++) {
      try {
        await docRef.set(data, SetOptions(merge: true));
        return;
      } catch (e) {
        lastError = e;
        if (attempt < _maxAttempts) {
          await _sleep(delay);
          delay = delay * 2;
        }
      }
    }

    throw GraphCashIngestException(
      'Failed to write post $id after $_maxAttempts attempts',
      cause: lastError,
    );
  }
}
EOF

# -----------------------------------------------------------------------------
# lib/memo/ingest/post_ingest_service.dart
# -----------------------------------------------------------------------------
cat > lib/memo/ingest/post_ingest_service.dart <<'EOF'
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
EOF

# -----------------------------------------------------------------------------
# lib/memo/sync/reconcile_checkpoint.dart
# -----------------------------------------------------------------------------
cat > lib/memo/sync/reconcile_checkpoint.dart <<'EOF'
import 'dart:convert';
import 'dart:io';

/// Persists the manual-sync progress as a tiny JSON file on disk.
///
/// Shape: { "lastTx": "<hash or null>", "lastRunAt": "<RFC 3339 UTC>" }
///
/// Missing file -> empty checkpoint. Corrupt file -> FormatException (so the
/// caller can decide to abort rather than silently restart from the
/// beginning).
class ReconcileCheckpoint {
  ReconcileCheckpoint(this.file);

  final File file;

  String? _lastTx;
  DateTime? _lastRunAt;

  String? get lastTx => _lastTx;
  DateTime? get lastRunAt => _lastRunAt;

  Future<void> load() async {
    if (!await file.exists()) {
      _lastTx = null;
      _lastRunAt = null;
      return;
    }
    final raw = await file.readAsString();
    if (raw.trim().isEmpty) {
      _lastTx = null;
      _lastRunAt = null;
      return;
    }
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Checkpoint is not a JSON object');
    }
    _lastTx = decoded['lastTx'] as String?;
    final ts = decoded['lastRunAt'] as String?;
    _lastRunAt = ts == null ? null : DateTime.parse(ts);
  }

  Future<void> save({required String? lastTx, required DateTime lastRunAt}) async {
    _lastTx = lastTx;
    _lastRunAt = lastRunAt;

    final parent = file.parent;
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }

    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(jsonEncode({
      'lastTx': lastTx,
      'lastRunAt': lastRunAt.toUtc().toIso8601String(),
    }));
    await tmp.rename(file.path);
  }
}
EOF

# -----------------------------------------------------------------------------
# lib/memo/sync/reconcile_job.dart
# -----------------------------------------------------------------------------
cat > lib/memo/sync/reconcile_job.dart <<'EOF'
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
EOF

# -----------------------------------------------------------------------------
# lib/memo/subscriptions/subscription_manager.dart
# -----------------------------------------------------------------------------
cat > lib/memo/subscriptions/subscription_manager.dart <<'EOF'
import 'dart:async';

import 'package:mahakka/memo/api/graph_cash/graph_cash_error.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_logger.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_subscriptions.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_post.dart';
import 'package:mahakka/memo/ingest/ingest_result.dart';
import 'package:mahakka/memo/ingest/post_ingest_service.dart';

/// Owns the WebSocket subscription to Graph.cash's posts(hashes: []) stream
/// and feeds each incoming GraphPost into PostIngestService.
///
/// start() opens the subscription (idempotent). stop() cancels (idempotent).
/// On stream error or close, restarts after restartDelay, up to maxRestarts
/// times. If maxRestarts is exceeded, the manager stops itself.
class SubscriptionManager {
  SubscriptionManager({
    required GraphCashSubscriptions subscriptions,
    required PostIngestService ingest,
    GraphCashLogger logger = const DevGraphCashLogger(),
    Duration restartDelay = const Duration(seconds: 5),
    int maxRestarts = 5,
  })  : _subscriptions = subscriptions,
        _ingest = ingest,
        _logger = logger,
        _restartDelay = restartDelay,
        _maxRestarts = maxRestarts;

  final GraphCashSubscriptions _subscriptions;
  final PostIngestService _ingest;
  final GraphCashLogger _logger;
  final Duration _restartDelay;
  final int _maxRestarts;

  StreamSubscription<Post>? _sub;
  Timer? _restartTimer;
  int _restartCount = 0;
  bool _running = false;

  bool get isRunning => _running;

  void start() {
    if (_running) return;
    _running = true;
    _open();
  }

  void stop() {
    _running = false;
    _restartTimer?.cancel();
    _restartTimer = null;
    _sub?.cancel();
    _sub = null;
    _restartCount = 0;
  }

  void _open() {
    if (!_running) return;
    _logger.info('Subscription: opening posts(hashes: [])');
    try {
      _sub = _subscriptions.subscribePosts(hashes: const []).listen(
        _handlePost,
        onError: _handleError,
        onDone: _handleDone,
        cancelOnError: false,
      );
    } catch (e, s) {
      _logger.error('Subscription: failed to open', e, s);
      _scheduleRestart();
    }
  }

  Future<void> _handlePost(Post post) async {
    final IngestResult r = await _ingest.ingest(post);
    if (r.isWritten) {
      _logger.info('Subscription: ingested ${r.txHash}');
    } else if (r.isSkipped) {
      _logger.info('Subscription: skipped ${r.txHash}');
    } else {
      _logger.warning('Subscription: failed to ingest ${r.txHash}: ${r.error}');
    }
  }

  void _handleError(Object error, StackTrace stack) {
    if (error is GraphCashSubscriptionException) {
      _logger.warning('Subscription: server-side error frame: ${error.message}');
    } else if (error is GraphCashNetworkException) {
      _logger.warning('Subscription: network error: ${error.message}');
    } else {
      _logger.error('Subscription: unexpected error', error, stack);
    }
    _scheduleRestart();
  }

  void _handleDone() {
    if (!_running) return;
    _logger.warning('Subscription: stream closed by server; will restart');
    _scheduleRestart();
  }

  void _scheduleRestart() {
    if (!_running) return;
    if (_restartCount >= _maxRestarts) {
      _logger.error('Subscription: reached maxRestarts=$_maxRestarts; giving up');
      _running = false;
      return;
    }
    _restartCount++;
    _sub?.cancel();
    _sub = null;
    _restartTimer?.cancel();
    _restartTimer = Timer(_restartDelay, () {
      if (_running) _open();
    });
  }
}
EOF

echo "Message 1 of 3 written: ingest/ + sync/ + subscriptions/."

# END OF MESSAGE 1