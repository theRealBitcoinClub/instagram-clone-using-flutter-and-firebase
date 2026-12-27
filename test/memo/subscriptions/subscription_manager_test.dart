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
