#!/usr/bin/env bash
set -euo pipefail

# =============================================================================
# Mahakka refactor — STAGE 2 — message 3 of 3
# Writes: test/memo/ingest/*.dart, test/memo/sync/*.dart,
#         test/memo/subscriptions/*.dart,
#         append to test/memo/api/graph_cash/helpers/fake_transport.dart,
#         MIGRATION.txt, ASSUMPTIONS.txt.
# Run from repo root (after messages 1 and 2).
# =============================================================================

cd "$(dirname "$0")"

mkdir -p test/memo/ingest
mkdir -p test/memo/sync
mkdir -p test/memo/subscriptions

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
      (await firestore.collection(FirestoreCollections.posts).get())
          .docs
          .length,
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
  Future<void> write(MemoModelPost post) => Future.error(Exception('boom'));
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

# -----------------------------------------------------------------------------
# test/memo/api/graph_cash/helpers/fake_transport.dart  (append-only)
# Adds failWith() and completeStream() used by the subscription test above.
# Uses a quoted delimiter that is not the literal word EOF, so any occurrence
# of "EOF" inside the appended Dart code cannot terminate the heredoc early.
# -----------------------------------------------------------------------------
if [ ! -f test/memo/api/graph_cash/helpers/fake_transport.dart ]; then
  echo "ERROR: test/memo/api/graph_cash/helpers/fake_transport.dart is missing."
  echo "       Stage 1 must be applied first."
  exit 1
fi

if grep -q "FakeTransportSubscriptions" test/memo/api/graph_cash/helpers/fake_transport.dart; then
  echo "  - fake_transport.dart: extension already present, skipping append."
else
cat >> test/memo/api/graph_cash/helpers/fake_transport.dart <<'FAKE_APPEND_DELIM'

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
FAKE_APPEND_DELIM
fi

# -----------------------------------------------------------------------------
# MIGRATION.txt  (plain text — no markdown, no fences, no EOF inside)
# -----------------------------------------------------------------------------
cat > MIGRATION.txt <<'MIGRATION_DELIM'
Stage 2 migration — Graph.cash ingest, reconcile, subscriptions

This document describes what stage 2 adds on top of stage 1, what to delete,
how to run the manual reconcile, and what you still need to configure in
Firebase.

WHAT STAGE 2 ADDS

Ingest pipeline:

- lib/memo/ingest/post_filter.dart — pure filter. A post is persisted iff its
  text has a #hashtag OR an @topic, OR Post.room.name != null.
- lib/memo/ingest/topic_resolver.dart — pure topic/tag/text resolver. Room
  wins over first @topic; later @topic mentions stay in the text; tags keep
  the # and original case.
- lib/memo/ingest/post_firestore_writer.dart — upsert to Firestore by
  tx_hash with merge: true. Retries 3x with backoff on any Firestore
  exception; wraps the last failure in GraphCashIngestException.
- lib/memo/ingest/post_ingest_service.dart — the single pipeline for both
  HTTP and WS paths. Returns IngestResult (never throws for one post).

Sync (manual):

- lib/memo/sync/reconcile_checkpoint.dart — JSON file on disk
  (default tool/.sync_checkpoint.json). Atomic save via temp+rename.
- lib/memo/sync/reconcile_job.dart — walks posts_newest backward from the
  checkpoint. On transport error the checkpoint is NOT advanced. On per-post
  writer failure the checkpoint IS advanced (retrying the whole page for one
  poisoned post would stall the backfill forever); the failed tx_hashes are
  printed so you can re-ingest them.
- bin/manual_sync.dart — CLI entry point. Run with:
  dart run bin/manual_sync.dart --firebase-options <path>

Subscriptions (in-app):

- lib/memo/subscriptions/subscription_manager.dart — opens posts(hashes: []),
  feeds each frame through PostIngestService, restarts after error/close
  with backoff, caps at maxRestarts = 5.

Providers:

- lib/memo/providers/graph_cash_providers.dart — the two transports
  (httpGraphCashTransportProvider, wsGraphCashTransportProvider) and the two
  facades (graphCashClientProvider, graphCashSubscriptionsProvider). Both are
  Provider singletons so the WS socket is shared across subscribers.
- lib/memo/providers/ingest_providers.dart — firebaseFirestoreProvider,
  postFirestoreWriterProvider, postIngestServiceProvider,
  subscriptionManagerProvider.

WIRE THE SUBSCRIPTION MANAGER INTO THE APP

In lib/screens/home.dart, _HomeSceenState.initState is the authenticated
shell. Add near the existing ref.read(backgroundScraperManagerProvider) call:

    context.afterBuild(refreshUI: false, () {
      ref.read(subscriptionManagerProvider).start();
    });

Add the import at the top of the file:

    import 'package:mahakka/memo/providers/ingest_providers.dart';

subscriptionManagerProvider registers ref.onDispose(m.stop) so leaving the
authenticated shell (logout) cleanly tears down the subscription.

WIRE THE MANUAL SYNC CLI

Prerequisites on the machine you run it from:

1. Dart SDK on PATH (same version as the app).
2. A Firebase client-options JSON. Grab the values from
   lib/firebase_options.dart (android or web) or from the Firebase console
   (Project settings -> General -> Your apps).

Create tool/firebase_options.json with:

    {
      "apiKey": "...",
      "appId": "...",
      "messagingSenderId": "...",
      "projectId": "bolicash",
      "databaseURL": "https://bolicash.firebaseio.com",
      "storageBucket": "bolicash.firebasestorage.app"
    }

Then:

    dart pub get
    dart run bin/manual_sync.dart --firebase-options tool/firebase_options.json

Options:
  --page-size <n>        posts_newest page size (default 100)
  --max-pages <n>        stop after N pages (omit to run to completion)
  --checkpoint <path>    checkpoint file (default tool/.sync_checkpoint.json)
  --reset-checkpoint     delete the checkpoint before running (fresh backfill)
  -v                     verbose log output

The checkpoint file is a plain JSON file. Keep it on your sync machine only
— it is machine-local state, NOT shared with the app.

FIRESTORE RULES

The firestore.rules file was not in the uploaded bundle. You MUST verify two
things:

1. The app can write _______posts/{txHash} via set(..., merge: true) from an
   authenticated user. If your rules say "only the creator can write", every
   SubscriptionManager ingest will get permission-denied and the writer will
   throw GraphCashIngestException after 3 retries.
2. The manual-sync machine must also be allowed. The CLI uses the client SDK
   (because it reuses FirebaseOptions), so your rules must allow writes from
   the client, OR you must run the CLI with a service account (not
   implemented here — see "Future work").

Simplest rule that works for both paths:

    match /_______posts/{txHash} {
      allow read: if true;
      allow write: if request.auth != null;
    }

If you are not comfortable with that (any authenticated user can write any
post doc), the alternative is a Cloud Function as the single writer, or an
Admin-SDK variant of bin/manual_sync.dart. Out of scope here.

WRITE AMPLIFICATION

Every running app writes every new post to Firestore as the subscription
fires. With N active apps and P posts/sec you get N*P Firestore writes per
second. That is the cost of "subscriptions shall work on every app" without
a coordinator.

Mitigations, in increasing order of effort:

1. Leave it. Firestore writes are cheap (~0.18 USD per 100k). If you have 100
   active apps and 1 post/sec, that is 8.6M writes/day ~ 15 USD/day. The same
   doc is written N times; Firestore dedups the content but still bills each
   write.
2. Leader election in the app: only one app holds a lock and writes.
   Complicated because every app needs Firestore transactions to elect a
   leader.
3. Cloud Function as the single writer: apps call a callable function with
   the post; the function writes to Firestore. Reads are from Firestore
   directly. Standard answer if write amplification matters.

Ship (1) first and revisit only if the bill is noticeable.

FILES YOU CAN NOW DELETE

The scraper-based ingestion path is fully superseded by stage 1 + stage 2:

- lib/memo/scraper/memo_post_scraper.dart
- lib/memo/scraper/memo_scraper_tag.dart
- lib/memo/scraper/memo_scraper_topics.dart
- lib/memo/scraper/memo_scraper_utils.dart
- lib/memo/scraper/brave_scraper_utils.dart
- lib/memo/scraper/old/*
- lib/memo/api/memo_model_post_api.dart (beta-api DTO)
- lib/memo/firebase/post_scraper_firebase_service.dart
- lib/provider/scraper_provider.dart (background scraper)
- lib/memo/firebase/tag_service.dart and topic_service.dart — these are the
  ones that call the scraper. Note: the app's tag/topic search UI still reads
  from _______tags and _______topics documents, which are written by your
  existing admin/manual flows. If those flows also used the scraper, you need
  a replacement; nothing in stage 2 covers tag/topic catalog ingestion.
- test/integration/graph_cash_test.dart — superseded by stage-1
  test/memo/api/graph_cash/integration/live_endpoint_test.dart

Do NOT delete:

- lib/memo/memo_reg_exp.dart (filter + resolver use it).
- lib/memo/model/* (models still used).
- lib/memo/isar/* (local cache still used by the UI).
- lib/memo/firebase/post_service_feed.dart, post_service_profile.dart,
  creator_service.dart, user_service.dart (UI reads from them).
- test/memo_regexp_unit_test.dart (MemoRegExp is unchanged).

TESTS TO RUN

    flutter test test/memo/ingest
    flutter test test/memo/sync
    flutter test test/memo/subscriptions

These use FakeTransport (stage 1) and fake_cloud_firestore (already in
dev_dependencies), so no live network is needed.

FUTURE WORK (not in this script)

- A retry mode for bin/manual_sync.dart that takes a list of tx_hashes from a
  previous run's "FAILED tx_hashes" output and re-ingests them without
  touching the checkpoint.
- An Admin-SDK variant of bin/manual_sync.dart if Firestore rules forbid
  client writes on your setup.
- A Cloud Function writer if write amplification becomes a problem.
MIGRATION_DELIM

# -----------------------------------------------------------------------------
# ASSUMPTIONS.txt  (append stage 2 assumptions — plain text, own delimiter)
# -----------------------------------------------------------------------------
cat >> ASSUMPTIONS.txt <<'ASSUMPTIONS_DELIM'

Stage 2 assumptions

- Post.room.name is the authoritative topic when present; it wins over any
  @topic in the text. The stored topicId keeps the @ prefix so it matches the
  form produced by @topic extraction (@bch, not bch).
- Hashtags (#tag) are stored verbatim (case preserved, # prefix kept). This
  matches what MemoModelPost.parseTagsClearText already does and what the UI
  expects.
- URLs in the post are extracted with MemoRegExp.extractUrlsGenerously and
  stored in MemoModelPost.urls (existing field). The mapper
  (GraphPostToMemoModelPost) already does this; the ingest service passes the
  resolver's urls list to copyWith so the two paths agree.
- Firestore doc shape is MemoModelPost.toJson() — identical to what the
  legacy PostScraperFirebaseService.savePost writes. No schema migration is
  needed.
- Firestore collection is FirestoreCollections.posts (_______posts).
- Firestore doc ID is tx_hash. Upserts use SetOptions(merge: true).
- The manual reconcile writes to the same Firestore project as the app, and
  uses client FirebaseOptions (not Admin SDK). Your Firestore rules must
  allow that; see MIGRATION.txt "FIRESTORE RULES".
- The bin/manual_sync.dart CLI takes a JSON file with the Firebase client
  options as a required argument. It does not use lib/firebase_options.dart
  directly because that file depends on Flutter (defaultTargetPlatform).
- On per-post writer failure, the reconcile advances the checkpoint. The
  failed tx_hashes are printed for manual re-ingestion. Retrying the whole
  page for one poisoned post would stall the backfill forever.
- On transport failure (page fetch), the reconcile aborts and does NOT
  advance the checkpoint. Next manual run retries the same page.
- Subscription restart on error/close is capped at 5 attempts. After that the
  manager stops itself. It does not restart after stop() is called (e.g., on
  logout).
ASSUMPTIONS_DELIM

echo ""
echo "Message 3 of 3 written: tests/ + MIGRATION.txt + ASSUMPTIONS.txt."
echo ""
echo "Next steps:"
echo "  1. flutter test test/memo/ingest test/memo/sync test/memo/subscriptions"
echo "  2. Wire SubscriptionManager into lib/screens/home.dart (see MIGRATION.txt)."
echo "  3. Create tool/firebase_options.json and run:"
echo "       dart run bin/manual_sync.dart --firebase-options tool/firebase_options.json"
echo "  4. Delete legacy scraper files listed in MIGRATION.txt."

# END OF MESSAGE 3