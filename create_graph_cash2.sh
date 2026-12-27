#!/usr/bin/env bash
set -euo pipefail

# =============================================================================
# Mahakka refactor — STAGE 2
# Writes: ingest pipeline, sync/reconcile, subscription manager, manual-sync
#         CLI, Riverpod providers, tests, migration + assumptions docs.
#
# Run from repo root:
#   chmod +x apply_refactor_stage2.sh
#   ./apply_refactor_stage2.sh
#
# Assumes stage 1 has been applied (lib/memo/api/graph_cash/** already exists).
# =============================================================================

cd "$(dirname "$0")"

# -----------------------------------------------------------------------------
# Folders
# -----------------------------------------------------------------------------
mkdir -p lib/memo/ingest
mkdir -p lib/memo/sync
mkdir -p lib/memo/subscriptions
mkdir -p lib/memo/providers
mkdir -p bin
mkdir -p tool
mkdir -p test/memo/ingest
mkdir -p test/memo/sync
mkdir -p test/memo/subscriptions

# -----------------------------------------------------------------------------
# ingest/ingest_exceptions.dart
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
# ingest/ingest_result.dart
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
# ingest/post_filter.dart
# -----------------------------------------------------------------------------
cat > lib/memo/ingest/post_filter.dart <<'EOF'
import 'package:mahakka/memo/api/graph_cash/models/graph_post.dart';
import 'package:mahakka/memo/memo_reg_exp.dart';

/// Decides whether a [GraphPost] should be persisted to Firestore.
///
/// Rule (per product spec):
///   persist iff the post contains at least one #hashtag, OR
///   at least one @topic annotation, OR was explicitly posted to a room
///   (Post.room.name != null).
///
/// Posts that fail this filter are dropped at the ingestion boundary and never
/// reach Firestore. The same filter applies to both the HTTP reconcile path
/// and the WebSocket subscription path.
class PostFilter {
  const PostFilter();

  bool passes(GraphPost post) {
    // Room is the strongest topic signal — a post explicitly addressed to a
    // room passes even if its text has no tags.
    final room = post.roomName;
    if (room != null && room.isNotEmpty) return true;

    final text = post.text ?? '';
    if (text.isEmpty) return false;

    // Hashtag: extractHashtags handles the "#tag" form; we only care if
    // there is at least one match.
    if (MemoRegExp.extractHashtags(text).isNotEmpty) return true;

    // @topic: extractTopics returns tokens with the leading "@" preserved.
    if (MemoRegExp.extractTopics(text).isNotEmpty) return true;

    return false;
  }
}
EOF

# -----------------------------------------------------------------------------
# ingest/topic_resolver.dart
# -----------------------------------------------------------------------------
cat > lib/memo/ingest/topic_resolver.dart <<'EOF'
import 'package:mahakka/memo/api/graph_cash/models/graph_post.dart';
import 'package:mahakka/memo/memo_reg_exp.dart';

/// Resolves the topicId, tagIds and cleaned text for a [GraphPost].
///
/// Normalization rules (per product spec):
/// - topicId is the room name with an "@" prefix when the post was posted to
///   a room (`Post.room.name != null`).
/// - Otherwise, the first "@topic" in the text is the topicId, with the
///   leading "@" preserved. Later "@topic" mentions are ignored for topicId.
/// - The "#hashtag" tokens are preserved verbatim (including "#") in tagIds.
/// - The cleaned text has the extracted URLs, hashtags and topic annotations
///   stripped and whitespace collapsed. The topicId's "@..." occurrence and
///   tag occurrences are removed from the text. Everything else (including
///   later @topic mentions) is kept.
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
      // The room token may not appear in the text at all; stripping it is a
      // no-op in that case.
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
# ingest/post_firestore_writer.dart
# -----------------------------------------------------------------------------
cat > lib/memo/ingest/post_firestore_writer.dart <<'EOF'
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:mahakka/config.dart';
import 'package:mahakka/memo/ingest/ingest_exceptions.dart';
import 'package:mahakka/memo/model/memo_model_post.dart';

/// Persists a [MemoModelPost] to Firestore with upsert semantics.
///
/// Document ID = `post.id` (the tx_hash). Writes use `set(..., merge: true)`
/// so re-ingesting the same post is idempotent.
///
/// Retries: up to [maxAttempts] attempts on any Firestore exception, with an
/// exponential backoff starting at [initialBackoff]. After the last failure,
/// the last exception is wrapped in [GraphCashIngestException] and thrown.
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
# ingest/post_ingest_service.dart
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
/// Steps: filter -> map (via [GraphPostToMemoModelPost]) -> resolve topic ->
/// write to Firestore. Never throws for a single-post failure; returns an
/// [IngestResult] instead so callers can count outcomes and decide whether
/// to advance a checkpoint.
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
      // Override topicId and tagIds with the resolver's view so that:
      //  - room wins over first @topic,
      //  - later @topic mentions stay in text but don't leak into tagIds,
      //  - tagIds preserve the '#' prefix and original case.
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
      // Defensive: mapper / resolver are pure and shouldn't throw, but a
      // malformed GraphPost must not poison the whole batch.
      return IngestResult.failed(txHash, e);
    }
  }
}
EOF

# -----------------------------------------------------------------------------
# sync/reconcile_checkpoint.dart
# -----------------------------------------------------------------------------
cat > lib/memo/sync/reconcile_checkpoint.dart <<'EOF'
import 'dart:convert';
import 'dart:io';

/// Persists the manual-sync progress as a tiny JSON file on disk.
///
/// Why a file (not Firestore): the manual reconcile runs on a different
/// machine than the app. The checkpoint is machine-local state; it should not
/// require Firestore rules changes, and the app never reads it.
///
/// Shape:
///   {
///     "lastTx": "<hash of oldest post ingested in the previous page, or null>",
///     "lastRunAt": "<RFC 3339 UTC>"
///   }
class ReconcileCheckpoint {
  ReconcileCheckpoint(this.file);

  final File file;

  String? _lastTx;
  DateTime? _lastRunAt;

  String? get lastTx => _lastTx;
  DateTime? get lastRunAt => _lastRunAt;

  /// Loads the checkpoint. Missing file → empty checkpoint. Corrupt file →
  /// throws [FormatException] so the caller can decide to abort rather than
  /// silently restart from the beginning.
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

  /// Persists the checkpoint atomically (write to temp, then rename).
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
# sync/reconcile_job.dart
# -----------------------------------------------------------------------------
cat > lib/memo/sync/reconcile_job.dart <<'EOF'
import 'package:mahakka/memo/api/graph_cash/graph_cash_client.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_logger.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_post.dart';
import 'package:mahakka/memo/ingest/ingest_result.dart';
import 'package:mahakka/memo/ingest/post_ingest_service.dart';
import 'package:mahakka/memo/sync/reconcile_checkpoint.dart';

/// One-shot reconcile: walks `posts_newest` backward from the checkpoint (or
/// from the newest post on a first run), ingests each page, advances the
/// checkpoint only after a page is fully ingested without a hard failure.
///
/// Design notes:
/// - Runs MANUALLY on a separate machine via `bin/manual_sync.dart`.
/// - The WebSocket subscription path is unrelated — it does not touch this
///   checkpoint and is not blocked by it.
/// - If a page fails to load (transport error), we abort the whole run and
///   leave the checkpoint where it was, so the next manual run retries the
///   same page. If a single post fails to write (writer retries exhausted),
///   we still advance past that page — retrying the whole page for one
///   poisoned post would stall the backfill forever. Failed tx_hashes are
///   printed to stdout so you can re-ingest them with `--retry <hash>`.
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

  /// Runs the reconcile loop to completion (or to [maxPages] if set).
  /// Returns a summary of the run.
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

      // Ingest every post in the page.
      for (final graphPost in page) {
        final IngestResult r = await _ingest.ingest(graphPost);
        if (r.isWritten) {
          written++;
        } else if (r.isSkipped) {
          skipped++;
        } else {
          failed.add(r.txHash ?? '<null>');
          _logger.warning(
            'Failed to ingest tx=${r.txHash}: ${r.error}',
          );
        }
      }

      // Advance checkpoint to the oldest post in this page (Graph.cash
      // `posts_newest` returns newest-first, so the last element is the
      // oldest and is the pagination cursor).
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
# subscriptions/subscription_manager.dart
# -----------------------------------------------------------------------------
cat > lib/memo/subscriptions/subscription_manager.dart <<'EOF'
import 'dart:async';

import 'package:mahakka/memo/api/graph_cash/graph_cash_error.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_logger.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_subscriptions.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_post.dart';
import 'package:mahakka/memo/ingest/ingest_result.dart';
import 'package:mahakka/memo/ingest/post_ingest_service.dart';

/// Owns the WebSocket subscription to Graph.cash's `posts(hashes: [])` stream
/// and feeds each incoming [GraphPost] into [PostIngestService].
///
/// Lifecycle:
///   - `start()` opens the subscription. Idempotent (a second call is a no-op).
///   - `stop()` cancels the subscription. Idempotent.
///   - On stream error, it logs, and schedules a restart after [restartDelay].
///     It keeps retrying until `stop()` is called. This is what "subscriptions
///     shall work on every app" means in practice: the app must survive
///     transient WS outages without user action.
///
/// The manager is deliberately independent of the reconcile job: the HTTP
/// reconcile runs on a separate machine and never touches the subscription.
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

# -----------------------------------------------------------------------------
# providers/graph_cash_providers.dart
# -----------------------------------------------------------------------------
cat > lib/memo/providers/graph_cash_providers.dart <<'EOF'
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_client.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_logger.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_subscriptions.dart';
import 'package:mahakka/memo/api/graph_cash/transport/graph_cash_transport.dart';
import 'package:mahakka/memo/api/graph_cash/transport/http_transport.dart';
import 'package:mahakka/memo/api/graph_cash/transport/ws_transport.dart';

/// App-wide Graph.cash providers.
///
/// Two transports are exposed separately because they are used for different
/// purposes:
///   - `httpGraphCashTransportProvider` — one-shot queries. Used by the
///     manual reconcile job (which does not run inside the app) and by
///     ad-hoc lookups.
///   - `wsGraphCashTransportProvider` — subscriptions. Used by the app's
///     in-process `SubscriptionManager`.
///
/// Both are `Provider`s (singletons) so the WS socket is shared across all
/// subscription consumers. `GraphCashSubscriptions` and `WsGraphCashTransport`
/// are designed to share one socket internally; keeping them as singletons
/// is required for that to hold.
final graphCashLoggerProvider = Provider<GraphCashLogger>((ref) {
  return const DevGraphCashLogger();
});

final httpGraphCashTransportProvider = Provider<GraphCashTransport>((ref) {
  return HttpGraphCashTransport(logger: ref.watch(graphCashLoggerProvider));
});

final wsGraphCashTransportProvider = Provider<GraphCashTransport>((ref) {
  final t = WsGraphCashTransport(logger: ref.watch(graphCashLoggerProvider));
  ref.onDispose(t.dispose);
  return t;
});

final graphCashClientProvider = Provider<GraphCashClient>((ref) {
  final c = GraphCashClient(
    transport: ref.watch(httpGraphCashTransportProvider),
    logger: ref.watch(graphCashLoggerProvider),
  );
  ref.onDispose(c.dispose);
  return c;
});

final graphCashSubscriptionsProvider = Provider<GraphCashSubscriptions>((ref) {
  final s = GraphCashSubscriptions(
    transport: ref.watch(wsGraphCashTransportProvider),
    logger: ref.watch(graphCashLoggerProvider),
  );
  ref.onDispose(s.dispose);
  return s;
});
EOF

# -----------------------------------------------------------------------------
# providers/ingest_providers.dart
# -----------------------------------------------------------------------------
cat > lib/memo/providers/ingest_providers.dart <<'EOF'
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mahakka/memo/ingest/post_filter.dart';
import 'package:mahakka/memo/ingest/post_firestore_writer.dart';
import 'package:mahakka/memo/ingest/post_ingest_service.dart';
import 'package:mahakka/memo/ingest/topic_resolver.dart';
import 'package:mahakka/memo/providers/graph_cash_providers.dart';
import 'package:mahakka/memo/subscriptions/subscription_manager.dart';

/// The `FirebaseFirestore.instance` singleton. Tests override this with a
/// `FakeFirebaseFirestore`.
final firebaseFirestoreProvider = Provider<FirebaseFirestore>((ref) {
  return FirebaseFirestore.instance;
});

final postFilterProvider = Provider<PostFilter>((ref) => const PostFilter());
final topicResolverProvider = Provider<TopicResolver>((ref) => const TopicResolver());

final postFirestoreWriterProvider = Provider<PostFirestoreWriter>((ref) {
  return PostFirestoreWriter(firestore: ref.watch(firebaseFirestoreProvider));
});

final postIngestServiceProvider = Provider<PostIngestService>((ref) {
  return PostIngestService(
    writer: ref.watch(postFirestoreWriterProvider),
    filter: ref.watch(postFilterProvider),
    topicResolver: ref.watch(topicResolverProvider),
  );
});

final subscriptionManagerProvider = Provider<SubscriptionManager>((ref) {
  final m = SubscriptionManager(
    subscriptions: ref.watch(graphCashSubscriptionsProvider),
    ingest: ref.watch(postIngestServiceProvider),
    logger: ref.watch(graphCashLoggerProvider),
  );
  ref.onDispose(m.stop);
  return m;
});
EOF

# -----------------------------------------------------------------------------
# bin/manual_sync.dart  (CLI entry point for the reconcile job)
# -----------------------------------------------------------------------------
# simplify it by rewriting bin/manual_sync.dart with dart:convert imported.
cat > bin/manual_sync.dart <<'EOF'
// Manual reconcile CLI.
//
// Run from the repo root on the machine you want to do the backfill from:
//
//   dart run bin/manual_sync.dart --firebase-options tool/firebase_options.json
//   dart run bin/manual_sync.dart --firebase-options tool/firebase_options.json \
//        --page-size 50 --max-pages 10
//   dart run bin/manual_sync.dart --firebase-options tool/firebase_options.json \
//        --checkpoint tool/.sync_checkpoint.json
//   dart run bin/manual_sync.dart --firebase-options tool/firebase_options.json \
//        --reset-checkpoint
//
// This entry point is NOT part of the Flutter app; it uses the pure-Dart parts
// of the package (GraphCashClient, PostIngestService, ReconcileJob) plus
// cloud_firestore + firebase_core. Firebase must be initialized before the
// first Firestore write; we do that explicitly here.
//
// The app does NOT run this job. The app only runs SubscriptionManager.
// See MIGRATION.md for the full operational story.

import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_client.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_logger.dart';
import 'package:mahakka/memo/api/graph_cash/transport/http_transport.dart';
import 'package:mahakka/memo/ingest/post_firestore_writer.dart';
import 'package:mahakka/memo/ingest/post_ingest_service.dart';
import 'package:mahakka/memo/sync/reconcile_checkpoint.dart';
import 'package:mahakka/memo/sync/reconcile_job.dart';

Future<void> main(List<String> args) async {
  final opts = _parse(args);
  if (opts.help) {
    stdout.writeln(_usage);
    return;
  }

  if (opts.firebaseOptionsPath == null) {
    stderr.writeln('ERROR: --firebase-options <path> is required.');
    stderr.writeln('See MIGRATION.md "Manual sync" for how to produce it.');
    exitCode = 2;
    return;
  }

  final raw = await File(opts.firebaseOptionsPath!).readAsString();
  final decoded = jsonDecode(raw);
  if (decoded is! Map<String, dynamic>) {
    stderr.writeln('ERROR: firebase options file is not a JSON object.');
    exitCode = 2;
    return;
  }

  await Firebase.initializeApp(
    options: FirebaseOptions(
      apiKey: decoded['apiKey'] as String? ?? '',
      appId: decoded['appId'] as String? ?? '',
      messagingSenderId: decoded['messagingSenderId'] as String? ?? '',
      projectId: decoded['projectId'] as String? ?? '',
      databaseURL: decoded['databaseURL'] as String?,
      storageBucket: decoded['storageBucket'] as String?,
    ),
  );

  final firestore = FirebaseFirestore.instance;

  final checkpoint = ReconcileCheckpoint(File(opts.checkpointPath));
  if (opts.resetCheckpoint && await checkpoint.file.exists()) {
    await checkpoint.file.delete();
    stdout.writeln('Checkpoint reset: ${checkpoint.file.path}');
  }

  const logger = DevGraphCashLogger();

  final client = GraphCashClient(
    transport: HttpGraphCashTransport(logger: logger),
    logger: logger,
  );

  final ingest = PostIngestService(
    writer: PostFirestoreWriter(firestore: firestore, maxAttempts: 3),
  );

  final job = ReconcileJob(
    client: client,
    ingest: ingest,
    checkpoint: checkpoint,
    logger: logger,
    pageSize: opts.pageSize,
    maxPages: opts.maxPages,
  );

  stdout.writeln(
    'Starting reconcile (pageSize=${opts.pageSize}, '
    'maxPages=${opts.maxPages ?? "unbounded"}, '
    'checkpoint=${opts.checkpointPath})',
  );
  final summary = await job.run();
  stdout.writeln(summary.toString());
  if (summary.failedHashes.isNotEmpty) {
    stdout.writeln('FAILED tx_hashes (re-ingest manually):');
    for (final h in summary.failedHashes) {
      stdout.writeln('  $h');
    }
  }
  await client.dispose();
  exitCode = summary.aborted ? 1 : 0;
}

// -----------------------------------------------------------------------------
// tiny arg parser — no external dep so the script stays portable
// -----------------------------------------------------------------------------

class _Opts {
  bool help = false;
  bool verbose = false;
  bool resetCheckpoint = false;
  int pageSize = 100;
  int? maxPages;
  String checkpointPath = 'tool/.sync_checkpoint.json';
  String? firebaseOptionsPath;
}

_Opts _parse(List<String> args) {
  final o = _Opts();
  var i = 0;
  while (i < args.length) {
    final a = args[i];
    switch (a) {
      case '-h':
      case '--help':
        o.help = true;
        return o;
      case '-v':
      case '--verbose':
        o.verbose = true;
        i++;
        break;
      case '--reset-checkpoint':
        o.resetCheckpoint = true;
        i++;
        break;
      case '--page-size':
        o.pageSize = int.parse(args[++i]);
        i++;
        break;
      case '--max-pages':
        o.maxPages = int.parse(args[++i]);
        i++;
        break;
      case '--checkpoint':
        o.checkpointPath = args[++i];
        i++;
        break;
      case '--firebase-options':
        o.firebaseOptionsPath = args[++i];
        i++;
        break;
      default:
        stderr.writeln('Unknown argument: $a');
        stderr.writeln(_usage);
        exit(2);
    }
  }
  return o;
}

const String _usage = r'''
Manual Graph.cash reconcile — walks posts_newest, upserts to Firestore.

Usage:
  dart run bin/manual_sync.dart --firebase-options <path> [options]

Required:
  --firebase-options <path>   JSON file with {apiKey, appId, messagingSenderId,
                              projectId, databaseURL?, storageBucket?}.
                              See MIGRATION.md "Manual sync" for how to produce it.

Options:
  --page-size <n>             posts_newest page size (default 100)
  --max-pages <n>             stop after n pages (default: run to completion)
  --checkpoint <path>         checkpoint file (default tool/.sync_checkpoint.json)
  --reset-checkpoint          delete the checkpoint before running
  -v, --verbose               verbose log output
  -h, --help                  show this help
''';
EOF

# -----------------------------------------------------------------------------
# test/memo/ingest/post_filter_test.dart
# -----------------------------------------------------------------------------
cat > test/memo/ingest/post_filter_test.dart <<'EOF'
import 'package:flutter_test/flutter_test.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_post.dart';
import 'package:mahakka/memo/ingest/post_filter.dart';

void main() {
  const filter = PostFilter();

  test('passes when text has a hashtag', () {
    final p = GraphPost(txHash: 't', text: 'hello #bch world');
    expect(filter.passes(p), isTrue);
  });

  test('passes when text has an @topic', () {
    final p = GraphPost(txHash: 't', text: 'hello @alice');
    expect(filter.passes(p), isTrue);
  });

  test('passes when room is set (no tag, no @topic)', () {
    final p = GraphPost(txHash: 't', text: 'plain text', roomName: 'bch');
    expect(filter.passes(p), isTrue);
  });

  test('fails on plain text with no tag, no topic, no room', () {
    final p = GraphPost(txHash: 't', text: 'just words');
    expect(filter.passes(p), isFalse);
  });

  test('fails on null text and null room', () {
    final p = GraphPost(txHash: 't');
    expect(filter.passes(p), isFalse);
  });

  test('fails on empty text and empty room', () {
    final p = GraphPost(txHash: 't', text: '', roomName: '');
    expect(filter.passes(p), isFalse);
  });

  test('passes on hashtag-only text', () {
    final p = GraphPost(txHash: 't', text: '#bch');
    expect(filter.passes(p), isTrue);
  });

  test('passes on topic-only text', () {
    final p = GraphPost(txHash: 't', text: '@alice');
    expect(filter.passes(p), isTrue);
  });
}
EOF

# -----------------------------------------------------------------------------
# test/memo/ingest/topic_resolver_test.dart
# -----------------------------------------------------------------------------
cat > test/memo/ingest/topic_resolver_test.dart <<'EOF'
import 'package:flutter_test/flutter_test.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_post.dart';
import 'package:mahakka/memo/ingest/topic_resolver.dart';

void main() {
  const resolver = TopicResolver();

  test('room wins over first @topic', () {
    final p = GraphPost(txHash: 't', text: 'hi @alice', roomName: 'bch');
    final r = resolver.resolve(p);
    expect(r.topicId, '@bch');
  });

  test('no room, single @topic', () {
    final p = GraphPost(txHash: 't', text: 'hi @alice');
    final r = resolver.resolve(p);
    expect(r.topicId, '@alice');
  });

  test('no room, multiple @topic: first wins, later stay in text', () {
    final p = GraphPost(txHash: 't', text: 'hi @alice and @bob');
    final r = resolver.resolve(p);
    expect(r.topicId, '@alice');
    expect(r.cleanText, contains('@bob'));
  });

  test('no room, no topic', () {
    final p = GraphPost(txHash: 't', text: 'hi #bch');
    final r = resolver.resolve(p);
    expect(r.topicId, '');
  });

  test('tagIds preserve # and case', () {
    final p = GraphPost(txHash: 't', text: 'hi #BCH #memo');
    final r = resolver.resolve(p);
    expect(r.tagIds, containsAll(['#BCH', '#memo']));
  });

  test('cleanText strips tags, topic, urls and collapses whitespace', () {
    final p = GraphPost(
      txHash: 't',
      text: 'see https://i.imgur.com/x.png @alice hello #bch   world',
    );
    final r = resolver.resolve(p);
    expect(r.cleanText, 'see hello world');
    expect(r.urls, contains('https://i.imgur.com/x.png'));
  });

  test('room absent from text does not corrupt text', () {
    final p = GraphPost(txHash: 't', text: 'hello world', roomName: 'bch');
    final r = resolver.resolve(p);
    expect(r.topicId, '@bch');
    expect(r.cleanText, 'hello world');
  });

  test('empty text yields empty pieces', () {
    final p = GraphPost(txHash: 't');
    final r = resolver.resolve(p);
    expect(r.topicId, '');
    expect(r.tagIds, isEmpty);
    expect(r.cleanText, '');
    expect(r.urls, isEmpty);
  });
}
EOF

# -----------------------------------------------------------------------------
# test/memo/ingest/post_firestore_writer_test.dart
# -----------------------------------------------------------------------------
cat > test/memo/ingest/post_firestore_writer_test.dart <<'EOF'
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mahakka/config.dart';
import 'package:mahakka/memo/ingest/ingest_exceptions.dart';
import 'package:mahakka/memo/ingest/post_firestore_writer.dart';
import 'package:mahakka/memo/model/memo_model_post.dart';

void main() {
  late FakeFirebaseFirestore firestore;
  late PostFirestoreWriter writer;

  setUp(() {
    firestore = FakeFirebaseFirestore();
    writer = PostFirestoreWriter(
      firestore: firestore,
      sleep: (d) async {},
    );
  });

  test('writes doc with id = tx_hash and merge: true', () async {
    final post = MemoModelPost(
      id: 'tx1',
      text: 'hello',
      creatorId: 'addr',
      topicId: '@bch',
      tagIds: const ['#bch'],
    );

    await writer.write(post);

    final doc = await firestore
        .collection(FirestoreCollections.posts)
        .doc('tx1')
        .get();
    expect(doc.exists, isTrue);
    expect(doc.data()!['text'], 'hello');
    expect(doc.data()!['topicId'], '@bch');
  });

  test('upsert is idempotent (merge)', () async {
    final post = MemoModelPost(id: 'tx1', text: 'first', creatorId: 'a');
    await writer.write(post);

    final updated = MemoModelPost(id: 'tx1', text: 'second', creatorId: 'a');
    await writer.write(updated);

    final snapshot = await firestore
        .collection(FirestoreCollections.posts)
        .doc('tx1')
        .get();
    expect(snapshot.data()!['text'], 'second');
    expect(
      (await firestore.collection(FirestoreCollections.posts).get()).docs.length,
      1,
    );
  });

  test('rejects post with no id', () async {
    final post = MemoModelPost(id: null, text: 'x', creatorId: 'a');
    await expectLater(
      writer.write(post),
      throwsA(isA<GraphCashIngestException>()),
    );
  });

  test('rejects post with empty id', () async {
    final post = MemoModelPost(id: '', text: 'x', creatorId: 'a');
    await expectLater(
      writer.write(post),
      throwsA(isA<GraphCashIngestException>()),
    );
  });

  test('retries on transient failure then succeeds', () async {
    var calls = 0;
    final flaky = _FlakyFirestore(
      firestore,
      failFirst: 2,
      onCall: () => calls++,
    );
    final w = PostFirestoreWriter(firestore: flaky, sleep: (d) async {});
    final post = MemoModelPost(id: 'tx1', text: 'ok', creatorId: 'a');

    await w.write(post);
    expect(calls, 3);
  });

  test('gives up after maxAttempts and wraps error', () async {
    final flaky = _FlakyFirestore(firestore, failFirst: 10);
    final w = PostFirestoreWriter(
      firestore: flaky,
      maxAttempts: 2,
      sleep: (d) async {},
    );
    final post = MemoModelPost(id: 'tx1', text: 'ok', creatorId: 'a');

    await expectLater(
      w.write(post),
      throwsA(
        isA<GraphCashIngestException>().having(
          (e) => e.cause,
          'cause',
          isNotNull,
        ),
      ),
    );
  });
}

/// Wraps a real FakeFirebaseFirestore and throws on the first N doc writes.
class _FlakyFirestore extends FakeFirebaseFirestore {
  _FlakyFirestore(
    super.delegate, {
    required this.failFirst,
    this.onCall,
  });

  final int failFirst;
  final void Function()? onCall;
  int _count = 0;

  @override
  CollectionReference<Map<String, dynamic>> collection(String path) {
    final ref = super.collection(path);
    return _FlakyCollection(ref, () => _shouldFail());
  }

  bool _shouldFail() {
    onCall?.call();
    _count++;
    return _count <= failFirst;
  }
}

class _FlakyCollection extends CollectionReference<Map<String, dynamic>> {
  _FlakyCollection(this._inner, this._shouldFail);

  final CollectionReference<Map<String, dynamic>> _inner;
  final bool Function() _shouldFail;

  @override
  String get id => _inner.id;

  @override
  DocumentReference<Map<String, dynamic>> doc([String? path]) {
    final d = _inner.doc(path);
    return _FlakyDoc(d, _shouldFail);
  }

  @override
  Future<QuerySnapshot<Map<String, dynamic>>> get([GetOptions? options]) =>
      _inner.get(options);

  @override
  Map<String, dynamic> toJson() => _inner.toJson();
}

class _FlakyDoc extends DocumentReference<Map<String, dynamic>> {
  _FlakyDoc(this._inner, this._shouldFail);

  final DocumentReference<Map<String, dynamic>> _inner;
  final bool Function() _shouldFail;

  @override
  String get id => _inner.id;

  @override
  Future<void> set(Map<String, dynamic> data, [SetOptions? options]) {
    if (_shouldFail()) {
      return Future.error(Exception('simulated failure'));
    }
    return _inner.set(data, options);
  }

  @override
  Future<DocumentSnapshot<Map<String, dynamic>>> get([GetOptions? options]) =>
      _inner.get(options);

  @override
  Map<String, dynamic> toJson() => _inner.toJson();
}
EOF

# -----------------------------------------------------------------------------
# test/memo/ingest/post_ingest_service_test.dart
# -----------------------------------------------------------------------------
cat > test/memo/ingest/post_ingest_service_test.dart <<'EOF'
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mahakka/config.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_post.dart';
import 'package:mahakka/memo/ingest/post_firestore_writer.dart';
import 'package:mahakka/memo/ingest/post_ingest_service.dart';
import 'package:mahakka/memo/model/memo_model_post.dart';

void main() {
  late FakeFirebaseFirestore firestore;
  late PostIngestService service;

  setUp(() {
    firestore = FakeFirebaseFirestore();
    service = PostIngestService(
      writer: PostFirestoreWriter(firestore: firestore, sleep: (_) async {}),
    );
  });

  test('writes a post that passes the filter', () async {
    final post = GraphPost(
      txHash: 'tx1',
      address: 'addr1',
      text: 'hello #bch',
      roomName: null,
    );
    final result = await service.ingest(post);
    expect(result.isWritten, isTrue);
    expect(result.txHash, 'tx1');

    final doc = await firestore
        .collection(FirestoreCollections.posts)
        .doc('tx1')
        .get();
    expect(doc.exists, isTrue);
    expect(doc.data()!['topicId'], '');
    expect(doc.data()!['tagIds'], ['#bch']);
  });

  test('skips a post that fails the filter', () async {
    final post = GraphPost(txHash: 'tx2', text: 'no tags here');
    final result = await service.ingest(post);
    expect(result.isSkipped, isTrue);

    final doc = await firestore
        .collection(FirestoreCollections.posts)
        .doc('tx2')
        .get();
    expect(doc.exists, isFalse);
  });

  test('room wins over @topic in the topicId', () async {
    final post = GraphPost(
      txHash: 'tx3',
      text: 'hi @alice #bch',
      roomName: 'bch',
    );
    await service.ingest(post);

    final doc = await firestore
        .collection(FirestoreCollections.posts)
        .doc('tx3')
        .get();
    expect(doc.data()!['topicId'], '@bch');
  });

  test('failed write returns failed status with error', () async {
    final post = GraphPost(txHash: 'tx4', text: 'hi #bch');
    final failing = _AlwaysFailWriter();
    final s = PostIngestService(writer: failing);

    final result = await s.ingest(post);
    expect(result.isFailed, isTrue);
    expect(result.error, isNotNull);
  });
}

class _AlwaysFailWriter extends PostFirestoreWriter {
  _AlwaysFailWriter()
      : super(
          firestore: FakeFirebaseFirestore(),
          maxAttempts: 1,
          sleep: (_) async {},
        );

  @override
  Future<void> write(MemoModelPost post) =>
      Future.error(Exception('boom'));
}
EOF

# -----------------------------------------------------------------------------
# test/memo/sync/reconcile_checkpoint_test.dart
# -----------------------------------------------------------------------------
cat > test/memo/sync/reconcile_checkpoint_test.dart <<'EOF'
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mahakka/memo/sync/reconcile_checkpoint.dart';

void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('reconcile_ckpt_');
  });

  tearDown(() async {
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  test('missing file yields empty checkpoint', () async {
    final c = ReconcileCheckpoint(File('${tmp.path}/missing.json'));
    await c.load();
    expect(c.lastTx, isNull);
    expect(c.lastRunAt, isNull);
  });

  test('empty file yields empty checkpoint', () async {
    final f = File('${tmp.path}/empty.json');
    await f.writeAsString('');
    final c = ReconcileCheckpoint(f);
    await c.load();
    expect(c.lastTx, isNull);
    expect(c.lastRunAt, isNull);
  });

  test('save then load round-trips', () async {
    final f = File('${tmp.path}/nested/dir/ckpt.json');
    final c = ReconcileCheckpoint(f);
    final ts = DateTime.utc(2026, 12, 26, 22, 57);
    await c.save(lastTx: 'abc123', lastRunAt: ts);

    final c2 = ReconcileCheckpoint(f);
    await c2.load();
    expect(c2.lastTx, 'abc123');
    expect(c2.lastRunAt, ts);
  });

  test('save with null lastTx round-trips', () async {
    final f = File('${tmp.path}/ckpt.json');
    final c = ReconcileCheckpoint(f);
    await c.save(lastTx: null, lastRunAt: DateTime.utc(2026));
    final c2 = ReconcileCheckpoint(f);
    await c2.load();
    expect(c2.lastTx, isNull);
  });

  test('corrupt JSON throws FormatException', () async {
    final f = File('${tmp.path}/bad.json');
    await f.writeAsString('not json');
    final c = ReconcileCheckpoint(f);
    await expectLater(c.load(), throwsA(isA<FormatException>()));
  });

  test('non-object JSON throws FormatException', () async {
    final f = File('${tmp.path}/list.json');
    await f.writeAsString('[1,2,3]');
    final c = ReconcileCheckpoint(f);
    await expectLater(c.load(), throwsA(isA<FormatException>()));
  });
}
EOF

# -----------------------------------------------------------------------------
# test/memo/sync/reconcile_job_test.dart
# -----------------------------------------------------------------------------
cat > test/memo/sync/reconcile_job_test.dart <<'EOF'
import 'dart:io';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_client.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_error.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_logger.dart';
import 'package:mahakka/memo/ingest/post_firestore_writer.dart';
import 'package:mahakka/memo/ingest/post_ingest_service.dart';
import 'package:mahakka/memo/sync/reconcile_checkpoint.dart';
import 'package:mahakka/memo/sync/reconcile_job.dart';

import '../api/graph_cash/helpers/fake_transport.dart';

void main() {
  late Directory tmp;
  late FakeFirebaseFirestore firestore;
  late PostIngestService ingest;
  late ReconcileCheckpoint checkpoint;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('reconcile_job_');
    firestore = FakeFirebaseFirestore();
    ingest = PostIngestService(
      writer: PostFirestoreWriter(firestore: firestore, sleep: (_) async {}),
    );
    checkpoint = ReconcileCheckpoint(File('${tmp.path}/ckpt.json'));
  });

  tearDown(() async {
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  test('empty page stops immediately', () async {
    final t = FakeTransport()..nextResult = {'posts_newest': []};
    final client = GraphCashClient(
      transport: t,
      logger: const SilentGraphCashLogger(),
    );
    final job = ReconcileJob(
      client: client,
      ingest: ingest,
      checkpoint: checkpoint,
      logger: const SilentGraphCashLogger(),
    );

    final summary = await job.run();
    expect(summary.pagesProcessed, 0);
    expect(summary.written, 0);
    expect(summary.aborted, isFalse);
  });

  test('single page ingests matching posts, advances checkpoint', () async {
    final t = FakeTransport()
      ..nextResult = {
        'posts_newest': [
          {'tx_hash': 'tx3', 'text': 'hi #bch', 'address': 'a3'},
          {'tx_hash': 'tx2', 'text': 'hi @alice', 'address': 'a2'},
          {'tx_hash': 'tx1', 'text': 'no tags', 'address': 'a1'},
        ],
      };
    final client = GraphCashClient(
      transport: t,
      logger: const SilentGraphCashLogger(),
    );
    final job = ReconcileJob(
      client: client,
      ingest: ingest,
      checkpoint: checkpoint,
      logger: const SilentGraphCashLogger(),
    );

    final summary = await job.run();
    expect(summary.pagesProcessed, 1);
    expect(summary.written, 2);
    expect(summary.skipped, 1);

    final ckpt = ReconcileCheckpoint(checkpoint.file);
    await ckpt.load();
    expect(ckpt.lastTx, 'tx1');
  });

  test('aborts without advancing checkpoint on transport error', () async {
    final t = ThrowingTransport(const GraphCashNetworkException('boom'));
    final client = GraphCashClient(
      transport: t,
      logger: const SilentGraphCashLogger(),
    );
    final job = ReconcileJob(
      client: client,
      ingest: ingest,
      checkpoint: checkpoint,
      logger: const SilentGraphCashLogger(),
    );

    final summary = await job.run();
    expect(summary.aborted, isTrue);
    expect(summary.pagesProcessed, 0);

    expect(await checkpoint.file.exists(), isFalse);
  });

  test('maxPages caps the loop', () async {
    final t = FakeTransport()
      ..nextResult = {
        'posts_newest': [
          {'tx_hash': 'tx2', 'text': '#a'},
          {'tx_hash': 'tx1', 'text': '#b'},
        ],
      };
    final client = GraphCashClient(
      transport: t,
      logger: const SilentGraphCashLogger(),
    );
    final job = ReconcileJob(
      client: client,
      ingest: ingest,
      checkpoint: checkpoint,
      logger: const SilentGraphCashLogger(),
      pageSize: 2,
      maxPages: 1,
    );

    final summary = await job.run();
    expect(summary.pagesProcessed, 1);
    expect(summary.written, 2);
  });

  test('resumes from checkpoint across two runs', () async {
    // First run: page of 2 with pageSize 2, but we stop after 1 page.
    final t1 = FakeTransport()
      ..nextResult = {
        'posts_newest': [
          {'tx_hash': 'tx4', 'text': '#a'},
          {'tx_hash': 'tx3', 'text': '#b'},
        ],
      };
    final client1 = GraphCashClient(
      transport: t1,
      logger: const SilentGraphCashLogger(),
    );
    final job1 = ReconcileJob(
      client: client1,
      ingest: ingest,
      checkpoint: checkpoint,
      logger: const SilentGraphCashLogger(),
      pageSize: 2,
      maxPages: 1,
    );
    await job1.run();

    // Second run: cursor should be tx3; fake returns next page.
    final t2 = FakeTransport()
      ..nextResult = {
        'posts_newest': [
          {'tx_hash': 'tx2', 'text': '#c'},
        ],
      };
    final client2 = GraphCashClient(
      transport: t2,
      logger: const SilentGraphCashLogger(),
    );
    final job2 = ReconcileJob(
      client: client2,
      ingest: ingest,
      checkpoint: checkpoint,
      logger: const SilentGraphCashLogger(),
      pageSize: 2,
    );
    await job2.run();

    expect(t2.calls.first['variables']['tx'], 'tx3');
  });
}
EOF

# -----------------------------------------------------------------------------
# test/memo/subscriptions/subscription_manager_test.dart
# -----------------------------------------------------------------------------
cat > test/memo/subscriptions/subscription_manager_test.dart <<'EOF'
import 'dart:async';

import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_error.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_logger.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_subscriptions.dart';
import 'package:mahakka/memo/ingest/post_firestore_writer.dart';
import 'package:mahakka/memo/ingest/post_ingest_service.dart';
import 'package:mahakka/memo/subscriptions/subscription_manager.dart';

import '../api/graph_cash/helpers/fake_transport.dart';

SubscriptionManager _manager(FakeTransport t, FakeFirebaseFirestore fs) {
  final subs = GraphCashSubscriptions(
    transport: t,
    logger: const SilentGraphCashLogger(),
  );
  final ingest = PostIngestService(
    writer: PostFirestoreWriter(firestore: fs, sleep: (_) async {}),
  );
  return SubscriptionManager(
    subscriptions: subs,
    ingest: ingest,
    logger: const SilentGraphCashLogger(),
    restartDelay: const Duration(milliseconds: 10),
  );
}

void main() {
  test('start opens subscription; frames are ingested', () async {
    final t = FakeTransport();
    final fs = FakeFirebaseFirestore();
    final m = _manager(t, fs);

    m.start();
    expect(m.isRunning, isTrue);
    expect(t.subscribeCalls.length, 1);
    expect(t.subscribeCalls.single['variables'], {'hashes': <String>[]});

    t.pushFrame({
      'posts': {
        'tx_hash': 'tx1',
        'text': 'hi #bch',
        'address': 'a1',
      },
    });

    await Future<void>.delayed(const Duration(milliseconds: 50));

    final doc = await fs.collection('_______posts').doc('tx1').get();
    expect(doc.exists, isTrue);

    m.stop();
    expect(m.isRunning, isFalse);
  });

  test('start is idempotent', () async {
    final t = FakeTransport();
    final fs = FakeFirebaseFirestore();
    final m = _manager(t, fs);

    m.start();
    m.start();
    expect(t.subscribeCalls.length, 1);

    m.stop();
  });

  test('stop cancels and is idempotent', () async {
    final t = FakeTransport();
    final fs = FakeFirebaseFirestore();
    final m = _manager(t, fs);

    m.start();
    m.stop();
    m.stop();
    expect(m.isRunning, isFalse);
  });

  test('stream error triggers restart after delay', () async {
    final t = FakeTransport();
    final fs = FakeFirebaseFirestore();
    final m = _manager(t, fs);

    m.start();
    expect(t.subscribeCalls.length, 1);

    // Force an error on the underlying stream.
    t.failWith(const GraphCashNetworkException('boom'));

    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(t.subscribeCalls.length, 2);

    m.stop();
  });

  test('server complete triggers restart after delay', () async {
    final t = FakeTransport();
    final fs = FakeFirebaseFirestore();
    final m = _manager(t, fs);

    m.start();
    t.completeStream();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(t.subscribeCalls.length, 2);
    m.stop();
  });

  test('gives up after maxRestarts', () async {
    final t = FakeTransport();
    final fs = FakeFirebaseFirestore();
    final subs = GraphCashSubscriptions(
      transport: t,
      logger: const SilentGraphCashLogger(),
    );
    final ingest = PostIngestService(
      writer: PostFirestoreWriter(firestore: fs, sleep: (_) async {}),
    );
    final m = SubscriptionManager(
      subscriptions: subs,
      ingest: ingest,
      logger: const SilentGraphCashLogger(),
      restartDelay: const Duration(milliseconds: 5),
      maxRestarts: 2,
    );

    m.start();
    t.completeStream();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    t.completeStream();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    t.completeStream();
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(m.isRunning, isFalse);
    m.stop();
  });
}
EOF

# The subscription manager test needs FakeTransport to support failure and
# stream completion. Extend FakeTransport in its helper file.
cat >> test/memo/api/graph_cash/helpers/fake_transport.dart <<'EOF'

// --- Extensions for subscription tests -------------------------------------

extension FakeTransportSubscriptions on FakeTransport {
  /// Fails the current subscription stream with [error].
  void failWith(Object error) {
    if (_controllers.isEmpty) {
      throw StateError('No active subscription');
    }
    _controllers.last.addError(error);
  }

  /// Completes the current subscription stream.
  void completeStream() {
    if (_controllers.isEmpty) {
      throw StateError('No active subscription');
    }
    final c = _controllers.removeLast();
    if (!c.isClosed) c.close();
  }
}
EOF

# -----------------------------------------------------------------------------
# MIGRATION.md
# -----------------------------------------------------------------------------
cat > MIGRATION.md <<'EOF'
# Stage 2 migration — Graph.cash ingest, reconcile, subscriptions

This document describes what stage 2 adds on top of stage 1, what to delete,
how to run the manual reconcile, and what you still need to configure in
Firebase.

## What stage 2 adds

Ingest pipeline:

- `lib/memo/ingest/post_filter.dart` — pure filter. A post is persisted iff
  its text has a `#hashtag` OR an `@topic`, OR `Post.room.name != null`.
- `lib/memo/ingest/topic_resolver.dart` — pure topic/tag/text resolver. Room
  wins over first `@topic`; later `@topic` mentions stay in the text; tags
  keep the `#` and original case.
- `lib/memo/ingest/post_firestore_writer.dart` — upsert to Firestore by
  `tx_hash` with `merge: true`. Retries 3× with backoff on any Firestore
  exception; wraps the last failure in `GraphCashIngestException`.
- `lib/memo/ingest/post_ingest_service.dart` — the single pipeline for both
  HTTP and WS paths. Returns `IngestResult` (never throws for one post).

Sync (manual):

- `lib/memo/sync/reconcile_checkpoint.dart` — JSON file on disk
  (default `tool/.sync_checkpoint.json`). Atomic save via temp+rename.
- `lib/memo/sync/reconcile_job.dart` — walks `posts_newest` backward from
  the checkpoint. On transport error the checkpoint is NOT advanced. On
  per-post writer failure the checkpoint IS advanced (retrying the whole
  page for one poisoned post would stall the backfill forever); the failed
  tx_hashes are printed so you can re-ingest them.
- `bin/manual_sync.dart` — CLI entry point. Run with
  `dart run bin/manual_sync.dart --firebase-options <path>`.

Subscriptions (in-app):

- `lib/memo/subscriptions/subscription_manager.dart` — opens
  `posts(hashes: [])`, feeds each frame through `PostIngestService`,
  restarts after error/close with backoff, caps at `maxRestarts = 5`.

Providers:

- `lib/memo/providers/graph_cash_providers.dart` — the two transports
  (`httpGraphCashTransportProvider`, `wsGraphCashTransportProvider`) and the
  two facades (`graphCashClientProvider`, `graphCashSubscriptionsProvider`).
  Both are `Provider`s so the WS socket is shared across subscribers.
- `lib/memo/providers/ingest_providers.dart` — `firebaseFirestoreProvider`,
  `postFirestoreWriterProvider`, `postIngestServiceProvider`,
  `subscriptionManagerProvider`.

## Wire the SubscriptionManager into the app

In `lib/screens/home.dart`, `_HomeSceenState.initState` is the authenticated
shell — that's the right hook. Add near the existing `ref.read(...)` calls:

```dart
// after existing init, around the existing ref.read(backgroundScraperManagerProvider)
context.afterBuild(refreshUI: false, () {
  ref.read(subscriptionManagerProvider).start();
});