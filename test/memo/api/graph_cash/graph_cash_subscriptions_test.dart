import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_logger.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_subscriptions.dart';
import 'package:mahakka/memo/api/graph_cash/operations/subscriptions.dart';

import 'helpers/fake_transport.dart';

GraphCashSubscriptions _subs(FakeTransport t) => GraphCashSubscriptions(
      transport: t,
      logger: const SilentGraphCashLogger(),
    );

void main() {
  group('subscribePosts', () {
    test('forwards hashes variable and maps payload', () async {
      final t = FakeTransport();
      final s = _subs(t);
      final events = <dynamic>[];
      final sub = s.subscribePosts(hashes: ['h1']).listen(events.add);

      expect(t.subscribeCalls.single['query'], GraphCashSubscriptionDocuments.posts);
      expect(t.subscribeCalls.single['variables'], {'hashes': ['h1']});

      t.pushFrame({
        'posts': {
          'tx_hash': 'p1',
          'text': 't',
        },
      });
      await Future<void>.delayed(Duration.zero);
      expect(events.single.txHash, 'p1');

      await sub.cancel();
      await s.dispose();
    });

    test('drops non-object payloads', () async {
      final t = FakeTransport();
      final s = _subs(t);
      final events = <dynamic>[];
      final sub = s.subscribePosts(hashes: []).listen(events.add);

      t.pushFrame({'posts': 'oops'});
      t.pushFrame({
        'posts': {'tx_hash': 'p2'},
      });
      await Future<void>.delayed(Duration.zero);

      expect(events.length, 1);
      expect(events.single.txHash, 'p2');

      await sub.cancel();
      await s.dispose();
    });
  });

  group('subscribeBlocks', () {
    test('maps blocks payload', () async {
      final t = FakeTransport();
      final s = _subs(t);
      final events = <dynamic>[];
      final sub = s.subscribeBlocks().listen(events.add);

      expect(t.subscribeCalls.single['query'], GraphCashSubscriptionDocuments.blocks);
      expect(t.subscribeCalls.single['variables'], isNull);

      t.pushFrame({
        'blocks': {'hash': 'b1', 'height': 1},
      });
      await Future<void>.delayed(Duration.zero);
      expect(events.single.hash, 'b1');

      await sub.cancel();
      await s.dispose();
    });
  });

  group('subscribeAddress / Addresses', () {
    test('address maps to Tx', () async {
      final t = FakeTransport();
      final s = _subs(t);
      final events = <dynamic>[];
      final sub = s.subscribeAddress('addr').listen(events.add);
      t.pushFrame({
        'address': {'hash': 'h', 'seen': '2026-12-27T02:01:21-08:00'},
      });
      await Future<void>.delayed(Duration.zero);
      expect(events.single.hash, 'h');
      await sub.cancel();
      await s.dispose();
    });

    test('addresses passes list', () async {
      final t = FakeTransport();
      final s = _subs(t);
      final sub = s.subscribeAddresses(['a', 'b']).listen((_) {});
      expect(t.subscribeCalls.single['variables'], {'addresses': ['a', 'b']});
      await sub.cancel();
      await s.dispose();
    });
  });

  group('subscribeProfiles / rooms / tx', () {
    test('profiles maps to Profile', () async {
      final t = FakeTransport();
      final s = _subs(t);
      final events = <dynamic>[];
      final sub = s.subscribeProfiles(['a']).listen(events.add);
      t.pushFrame({
        'profiles': {
          'address': 'a',
          'name': {'name': 'Alice'},
        },
      });
      await Future<void>.delayed(Duration.zero);
      expect(events.single.name, 'Alice');
      await sub.cancel();
      await s.dispose();
    });

    test('rooms maps to Post', () async {
      final t = FakeTransport();
      final s = _subs(t);
      final events = <dynamic>[];
      final sub = s.subscribeRooms(['lobby']).listen(events.add);
      t.pushFrame({
        'rooms': {'tx_hash': 'p1', 'text': 'hi'},
      });
      await Future<void>.delayed(Duration.zero);
      expect(events.single.txHash, 'p1');
      await sub.cancel();
      await s.dispose();
    });

    test('tx maps to Tx', () async {
      final t = FakeTransport();
      final s = _subs(t);
      final events = <dynamic>[];
      final sub = s.subscribeTx('h').listen(events.add);
      t.pushFrame({
        'tx': {'hash': 'h'},
      });
      await Future<void>.delayed(Duration.zero);
      expect(events.single.hash, 'h');
      await sub.cancel();
      await s.dispose();
    });
  });

  group('dispose', () {
    test('delegates to transport', () async {
      final t = FakeTransport();
      await _subs(t).dispose();
      expect(t.disposeCount, 1);
    });
  });
}
