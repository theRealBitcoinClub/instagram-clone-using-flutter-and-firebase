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
