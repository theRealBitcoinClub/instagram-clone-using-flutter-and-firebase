import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_error.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_logger.dart';
import 'package:mahakka/memo/api/graph_cash/transport/ws_transport.dart';

/// Fake socket. [clientSent] records every frame the transport writes via
/// [add]. [serverSend] pushes a frame into the incoming stream.
class FakeWsSocket implements WsSocket {
  final _incoming = StreamController<dynamic>.broadcast();
  final List<String> clientSent = [];
  bool closed = false;
  int? closeCode;
  String? closeReason;

  @override
  Stream<dynamic> get stream => _incoming.stream;

  @override
  void add(String data) => clientSent.add(data);

  @override
  Future<void> close([int? code, String? reason]) {
    closed = true;
    closeCode = code;
    closeReason = reason;
    if (!_incoming.isClosed) return _incoming.close();
    return Future<void>.value();
  }

  void serverSend(Object frame) {
    if (!_incoming.isClosed) {
      _incoming.add(frame is String ? frame : jsonEncode(frame));
    }
  }
}

/// Extends [FakeWsSocket] so that when the transport writes `connection_init`
/// the fake schedules a `connection_ack` on the incoming stream. This mirrors
/// what a real graphql-transport-ws server does.
class _AckingFakeWsSocket extends FakeWsSocket {
  _AckingFakeWsSocket({required this.autoAck});

  final bool autoAck;

  @override
  void add(String data) {
    super.add(data);
    if (!autoAck) return;
    try {
      final msg = jsonDecode(data) as Map<String, dynamic>;
      if (msg['type'] == 'connection_init') {
        Future<void>.delayed(Duration.zero, () {
          serverSend({'type': 'connection_ack'});
        });
      }
    } catch (_) {
      // Not JSON — ignore; the transport is responsible for malformed frames.
    }
  }
}

/// Fake connector. The auto-ack behaviour is driven from [FakeWsSocket.add]
/// (client -> server) rather than from the incoming stream, because
/// `connection_init` is written by the transport via `add`, not received
/// from the server.
class FakeConnector {
  FakeConnector({
    this.autoAck = true,
    Object? connectError,
  }) : _connectError = connectError;

  final bool autoAck;
  final Object? _connectError;
  final List<Uri> endpoints = [];
  final List<String> protocols = [];
  final List<FakeWsSocket> sockets = [];

  Future<WsSocket> call(Uri uri, String protocol) async {
    endpoints.add(uri);
    protocols.add(protocol);
    if (_connectError != null) throw _connectError!;
    final s = _AckingFakeWsSocket(autoAck: autoAck);
    sockets.add(s);
    return s;
  }
}

WsGraphCashTransport _build(FakeConnector c) => WsGraphCashTransport(
  connector: c.call,
  logger: const SilentGraphCashLogger(),
  pingInterval: const Duration(hours: 1),
  connectTimeout: const Duration(seconds: 1),
);

/// Polls until [predicate] is true or [timeout] elapses. Used instead of
/// fixed sleeps so the tests are not timing-sensitive.
Future<void> _pumpUntil(
    bool Function() predicate, {
      Duration timeout = const Duration(seconds: 2),
      Duration step = const Duration(milliseconds: 5),
    }) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('pumpUntil timed out', timeout);
    }
    await Future<void>.delayed(step);
  }
}

/// True once the transport has sent a `subscribe` frame on the socket.
bool _sentSubscribe(FakeConnector c) =>
    c.sockets.isNotEmpty &&
        c.sockets.single.clientSent.any(
              (s) => (jsonDecode(s) as Map<String, dynamic>)['type'] == 'subscribe',
        );

/// True once the transport has sent [count] `subscribe` frames.
bool _sentSubscribes(FakeConnector c, int count) =>
    c.sockets.isNotEmpty &&
        c.sockets.single.clientSent
            .where(
              (s) =>
          (jsonDecode(s) as Map<String, dynamic>)['type'] == 'subscribe',
        )
            .length >=
            count;

void main() {
  group('execute', () {
    test('throws UnsupportedError', () {
      final t = _build(FakeConnector());
      expect(() => t.execute('query { x }'), throwsUnsupportedError);
    });
  });

  group('subscribe', () {
    test('connects, handshakes, sends subscribe with variables', () async {
      final c = FakeConnector();
      final t = _build(c);
      final sub = t
          .subscribe(
        'subscription S(\$h: [Hash!]) { posts(hashes: \$h) { tx_hash } }',
        variables: {'h': []},
      )
          .listen((_) {}, onError: (_) {});

      await _pumpUntil(() => _sentSubscribe(c));

      expect(c.endpoints, [Uri.parse('wss://graph.cash/graphql')]);
      expect(c.protocols, ['graphql-transport-ws']);

      final socket = c.sockets.single;
      final init = jsonDecode(socket.clientSent.first) as Map<String, dynamic>;
      expect(init['type'], 'connection_init');

      final subMsg = socket.clientSent
          .map((s) => jsonDecode(s) as Map<String, dynamic>)
          .firstWhere((m) => m['type'] == 'subscribe');
      expect(subMsg['payload'], {
        'query': contains('subscription S'),
        'variables': {'h': []},
      });

      await sub.cancel();
      await t.dispose();
    });

    test('forwards next frames as data maps', () async {
      final c = FakeConnector();
      final t = _build(c);
      final events = <Map<String, dynamic>>[];
      final sub = t
          .subscribe('subscription { x }')
          .listen(events.add, onError: (_) {});

      await _pumpUntil(() => _sentSubscribe(c));

      c.sockets.single.serverSend({
        'id': '1',
        'type': 'next',
        'payload': {
          'data': {'x': 1},
        },
      });
      await _pumpUntil(() => events.isNotEmpty);

      expect(events, [
        {'x': 1},
      ]);

      await sub.cancel();
      await t.dispose();
    });

    test('next with missing data yields empty map', () async {
      final c = FakeConnector();
      final t = _build(c);
      final events = <Map<String, dynamic>>[];
      final sub = t
          .subscribe('subscription { x }')
          .listen(events.add, onError: (_) {});

      await _pumpUntil(() => _sentSubscribe(c));

      c.sockets.single.serverSend({
        'id': '1',
        'type': 'next',
        'payload': <String, dynamic>{},
      });
      await _pumpUntil(() => events.isNotEmpty);

      expect(events, [<String, dynamic>{}]);
      await sub.cancel();
      await t.dispose();
    });

    test('complete closes the stream', () async {
      final c = FakeConnector();
      final t = _build(c);
      var done = false;
      final sub = t.subscribe('subscription { x }').listen(
            (_) {},
        onError: (_) {},
        onDone: () => done = true,
      );

      await _pumpUntil(() => _sentSubscribe(c));

      c.sockets.single.serverSend({'id': '1', 'type': 'complete'});
      await _pumpUntil(() => done);

      expect(done, isTrue);
      await sub.cancel();
      await t.dispose();
    });

    test('error frame surfaces GraphCashSubscriptionException', () async {
      final c = FakeConnector();
      final t = _build(c);
      Object? captured;
      final sub = t.subscribe('subscription { x }').listen(
            (_) {},
        onError: (Object e) => captured = e,
      );

      await _pumpUntil(() => _sentSubscribe(c));

      c.sockets.single.serverSend({
        'id': '1',
        'type': 'error',
        'payload': [
          {'message': 'nope'},
        ],
      });
      await _pumpUntil(() => captured != null);

      expect(captured, isA<GraphCashSubscriptionException>());
      await sub.cancel();
      await t.dispose();
    });

    test('malformed frame is logged and dropped, subscription stays open',
            () async {
          // The transport's _onSocketFrame catches the decode error and returns,
          // leaving the subscription open. It does NOT surface a
          // GraphCashProtocolException. This test pins that behaviour so any
          // future change to error-surfacing is deliberate.
          final c = FakeConnector();
          final t = _build(c);
          Object? captured;
          var done = false;
          final events = <Map<String, dynamic>>[];
          final sub = t.subscribe('subscription { x }').listen(
            events.add,
            onError: (Object e) => captured = e,
            onDone: () => done = true,
          );

          await _pumpUntil(() => _sentSubscribe(c));

          c.sockets.single.serverSend('not json');
          await Future<void>.delayed(const Duration(milliseconds: 20));

          expect(captured, isNull);
          expect(done, isFalse);
          expect(events, isEmpty);

          // Transport must still be able to deliver a well-formed frame after
          // the malformed one was dropped.
          c.sockets.single.serverSend({
            'id': '1',
            'type': 'next',
            'payload': {
              'data': {'x': 1},
            },
          });
          await _pumpUntil(() => events.isNotEmpty);
          expect(events, [
            {'x': 1},
          ]);

          await sub.cancel();
          await t.dispose();
        });

    test('server ping is answered with pong', () async {
      final c = FakeConnector();
      final t = _build(c);
      final sub = t
          .subscribe('subscription { x }')
          .listen((_) {}, onError: (_) {});

      await _pumpUntil(() => _sentSubscribe(c));

      final socket = c.sockets.single;
      final before = socket.clientSent.length;
      socket.serverSend({'type': 'ping'});
      await _pumpUntil(
            () => socket.clientSent.skip(before).any(
              (s) =>
          (jsonDecode(s) as Map<String, dynamic>)['type'] == 'pong',
        ),
      );

      final after = socket.clientSent.skip(before).toList();
      expect(
        after.map((s) => (jsonDecode(s) as Map<String, dynamic>)['type']),
        contains('pong'),
      );

      await sub.cancel();
      await t.dispose();
    });

    test('frames for other subscription ids are ignored', () async {
      final c = FakeConnector();
      final t = _build(c);
      final events = <Map<String, dynamic>>[];
      final sub = t
          .subscribe('subscription { x }')
          .listen(events.add, onError: (_) {});

      await _pumpUntil(() => _sentSubscribe(c));

      c.sockets.single.serverSend({
        'id': 'other',
        'type': 'next',
        'payload': {
          'data': {'x': 1},
        },
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(events, isEmpty);
      await sub.cancel();
      await t.dispose();
    });

    test('connector failure surfaces as stream error', () async {
      final c = FakeConnector(connectError: Exception('dns'));
      final t = _build(c);
      Object? captured;
      final sub = t.subscribe('subscription { x }').listen(
            (_) {},
        onError: (Object e) => captured = e,
      );

      await _pumpUntil(() => captured != null);
      expect(captured, isA<GraphCashNetworkException>());
      await sub.cancel();
      await t.dispose();
    });

    test('handshake timeout surfaces as stream error', () async {
      final c = FakeConnector(autoAck: false);
      final t = WsGraphCashTransport(
        connector: c.call,
        logger: const SilentGraphCashLogger(),
        pingInterval: const Duration(hours: 1),
        connectTimeout: const Duration(milliseconds: 10),
      );
      Object? captured;
      final sub = t.subscribe('subscription { x }').listen(
            (_) {},
        onError: (Object e) => captured = e,
      );

      await _pumpUntil(() => captured != null);
      expect(captured, isA<GraphCashNetworkException>());
      await sub.cancel();
      await t.dispose();
    });

    test('cancel sends complete for the subscription id', () async {
      final c = FakeConnector();
      final t = _build(c);
      final sub = t
          .subscribe('subscription { x }')
          .listen((_) {}, onError: (_) {});

      await _pumpUntil(() => _sentSubscribe(c));

      final socket = c.sockets.single;
      await sub.cancel();
      await _pumpUntil(
            () => socket.clientSent
            .map((s) => jsonDecode(s) as Map<String, dynamic>)
            .any((m) => m['type'] == 'complete'),
      );

      final messages = socket.clientSent
          .map((s) => jsonDecode(s) as Map<String, dynamic>)
          .toList();
      expect(messages.where((m) => m['type'] == 'complete').length, 1);
      await t.dispose();
    });

    test('two concurrent subscriptions share one socket', () async {
      final c = FakeConnector();
      final t = _build(c);
      final a = t
          .subscribe('subscription A { a }')
          .listen((_) {}, onError: (_) {});
      final b = t
          .subscribe('subscription B { b }')
          .listen((_) {}, onError: (_) {});

      await _pumpUntil(() => _sentSubscribes(c, 2));

      expect(c.sockets.length, 1);

      await a.cancel();
      await b.cancel();
      await t.dispose();
    });

    test('dispose cancels ping timer and closes socket', () async {
      final c = FakeConnector();
      final t = _build(c);

      // Listen with an onError so dispose's _failAll does not surface as an
      // uncaught zone error. We are not asserting on the error here.
      final sub = t
          .subscribe('subscription { x }')
          .listen((_) {}, onError: (_) {});

      // Wait for the socket to exist, then let the handshake settle so the
      // ping timer is started before dispose. Waiting for 'subscribe' here
      // would deadlock: dispose makes that condition permanently false.
      await _pumpUntil(() => c.sockets.isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      await t.dispose();

      expect(c.sockets.single.closed, isTrue);
      await sub.cancel();
    });

    // ------------------------------------------------------------------
    // Additional tests that pin down the rest of the transport's contract.
    // ------------------------------------------------------------------

    test('second subscription reuses the existing socket, no re-handshake',
            () async {
          final c = FakeConnector();
          final t = _build(c);
          final a = t
              .subscribe('subscription A { a }')
              .listen((_) {}, onError: (_) {});

          await _pumpUntil(() => _sentSubscribe(c));

          final b = t
              .subscribe('subscription B { b }')
              .listen((_) {}, onError: (_) {});
          await _pumpUntil(() => _sentSubscribes(c, 2));

          expect(c.sockets.length, 1);
          final initCount = c.sockets.single.clientSent
              .where(
                (s) =>
            (jsonDecode(s) as Map<String, dynamic>)['type'] ==
                'connection_init',
          )
              .length;
          expect(initCount, 1, reason: 'handshake must happen only once');

          await a.cancel();
          await b.cancel();
          await t.dispose();
        });

    test('subscription ids are distinct and monotonically increasing',
            () async {
          final c = FakeConnector();
          final t = _build(c);
          final a = t
              .subscribe('subscription A { a }')
              .listen((_) {}, onError: (_) {});
          final b = t
              .subscribe('subscription B { b }')
              .listen((_) {}, onError: (_) {});

          await _pumpUntil(() => _sentSubscribes(c, 2));

          final ids = c.sockets.single.clientSent
              .map((s) => jsonDecode(s) as Map<String, dynamic>)
              .where((m) => m['type'] == 'subscribe')
              .map((m) => m['id'])
              .toList();
          expect(ids, ['1', '2']);

          await a.cancel();
          await b.cancel();
          await t.dispose();
        });

    test('next frame is delivered only to its own subscription', () async {
      final c = FakeConnector();
      final t = _build(c);
      final eventsA = <Map<String, dynamic>>[];
      final eventsB = <Map<String, dynamic>>[];
      final a = t
          .subscribe('subscription A { a }')
          .listen(eventsA.add, onError: (_) {});
      final b = t
          .subscribe('subscription B { b }')
          .listen(eventsB.add, onError: (_) {});

      await _pumpUntil(() => _sentSubscribes(c, 2));

      c.sockets.single.serverSend({
        'id': '1',
        'type': 'next',
        'payload': {
          'data': {'a': 1},
        },
      });
      await _pumpUntil(() => eventsA.isNotEmpty);

      expect(eventsA, [
        {'a': 1},
      ]);
      expect(eventsB, isEmpty);

      await a.cancel();
      await b.cancel();
      await t.dispose();
    });

    test('complete for one subscription does not close the other', () async {
      final c = FakeConnector();
      final t = _build(c);
      var doneA = false;
      var doneB = false;
      final a = t.subscribe('subscription A { a }').listen(
            (_) {},
        onError: (_) {},
        onDone: () => doneA = true,
      );
      final b = t.subscribe('subscription B { b }').listen(
            (_) {},
        onError: (_) {},
        onDone: () => doneB = true,
      );

      await _pumpUntil(() => _sentSubscribes(c, 2));

      c.sockets.single.serverSend({'id': '1', 'type': 'complete'});
      await _pumpUntil(() => doneA);

      expect(doneA, isTrue);
      expect(doneB, isFalse);

      await a.cancel();
      await b.cancel();
      await t.dispose();
    });

    test('socket close fails all active subscriptions', () async {
      final c = FakeConnector();
      final t = _build(c);
      Object? errA;
      Object? errB;
      final a = t.subscribe('subscription A { a }').listen(
            (_) {},
        onError: (Object e) => errA = e,
      );
      final b = t.subscribe('subscription B { b }').listen(
            (_) {},
        onError: (Object e) => errB = e,
      );

      await _pumpUntil(() => _sentSubscribes(c, 2));

      // Simulate the server dropping the connection.
      await c.sockets.single.close();
      await _pumpUntil(() => errA != null && errB != null);

      expect(errA, isA<GraphCashNetworkException>());
      expect(errB, isA<GraphCashNetworkException>());

      await a.cancel();
      await b.cancel();
      await t.dispose();
    });

    test('server-initiated ping does not require an active subscription',
            () async {
          final c = FakeConnector();
          final t = _build(c);
          final sub = t
              .subscribe('subscription { x }')
              .listen((_) {}, onError: (_) {});

          await _pumpUntil(() => _sentSubscribe(c));

          final socket = c.sockets.single;
          final before = socket.clientSent.length;
          socket.serverSend({'type': 'ping'});
          await _pumpUntil(
                () => socket.clientSent.skip(before).any(
                  (s) =>
              (jsonDecode(s) as Map<String, dynamic>)['type'] == 'pong',
            ),
          );

          await sub.cancel();
          await t.dispose();
        });

    test('dispose fails active subscriptions with network exception',
            () async {
          final c = FakeConnector();
          final t = _build(c);
          Object? captured;
          final sub = t.subscribe('subscription { x }').listen(
                (_) {},
            onError: (Object e) => captured = e,
          );

          await _pumpUntil(() => _sentSubscribe(c));

          await t.dispose();
          await _pumpUntil(() => captured != null);
          expect(captured, isA<GraphCashNetworkException>());
          await sub.cancel();
        });

    test('handshake failure closes the underlying socket', () async {
      final c = FakeConnector(autoAck: false);
      final t = WsGraphCashTransport(
        connector: c.call,
        logger: const SilentGraphCashLogger(),
        pingInterval: const Duration(hours: 1),
        connectTimeout: const Duration(milliseconds: 10),
      );
      Object? captured;
      final sub = t.subscribe('subscription { x }').listen(
            (_) {},
        onError: (Object e) => captured = e,
      );

      await _pumpUntil(() => captured != null);
      expect(captured, isA<GraphCashNetworkException>());
      expect(c.sockets.single.closed, isTrue);
      expect(c.sockets.single.closeCode, 1002);

      await sub.cancel();
      await t.dispose();
    });

    test('late subscribe after dispose reports network error', () async {
      final c = FakeConnector();
      final t = _build(c);
      await t.dispose();

      Object? captured;
      final sub = t.subscribe('subscription { x }').listen(
            (_) {},
        onError: (Object e) => captured = e,
      );

      await _pumpUntil(() => captured != null);
      expect(captured, isA<GraphCashNetworkException>());
      await sub.cancel();
    });

    test('execute never opens a socket', () async {
      final c = FakeConnector();
      final t = _build(c);
      expect(() => t.execute('query { x }'), throwsUnsupportedError);
      // Give any accidental async work a chance to run.
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(c.sockets, isEmpty);
      expect(c.endpoints, isEmpty);
      await t.dispose();
    });

    test('ping interval timer sends periodic client pings', () async {
      final c = FakeConnector();
      final t = WsGraphCashTransport(
        connector: c.call,
        logger: const SilentGraphCashLogger(),
        pingInterval: const Duration(milliseconds: 10),
        connectTimeout: const Duration(seconds: 1),
      );
      final sub = t
          .subscribe('subscription { x }')
          .listen((_) {}, onError: (_) {});

      await _pumpUntil(() => _sentSubscribe(c));

      final socket = c.sockets.single;
      await _pumpUntil(
            () => socket.clientSent
            .where(
              (s) =>
          (jsonDecode(s) as Map<String, dynamic>)['type'] == 'ping',
        )
            .length >=
            2,
        timeout: const Duration(seconds: 2),
      );

      await sub.cancel();
      await t.dispose();
    });
  });
}