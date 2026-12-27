import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_error.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_logger.dart';
import 'package:mahakka/memo/api/graph_cash/transport/ws_transport.dart';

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
    final s = FakeWsSocket();
    sockets.add(s);
    if (autoAck) {
      s.stream.listen((dynamic raw) {
        final msg = jsonDecode(raw as String) as Map<String, dynamic>;
        if (msg['type'] == 'connection_init') {
          Future<void>.delayed(Duration.zero, () {
            s.serverSend({'type': 'connection_ack'});
          });
        }
      });
    }
    return s;
  }
}

WsGraphCashTransport _build(FakeConnector c) => WsGraphCashTransport(
      connector: c.call,
      logger: const SilentGraphCashLogger(),
      pingInterval: const Duration(hours: 1),
      connectTimeout: const Duration(seconds: 1),
    );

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
          .listen((_) {});

      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(c.endpoints, [Uri.parse('wss://graph.cash/graphql')]);
      expect(c.protocols, ['graphql-transport-ws']);

      final socket = c.sockets.single;
      final init =
          jsonDecode(socket.clientSent.first) as Map<String, dynamic>;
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
      final sub = t.subscribe('subscription { x }').listen(events.add);

      await Future<void>.delayed(const Duration(milliseconds: 10));
      c.sockets.single.serverSend({
        'id': '1',
        'type': 'next',
        'payload': {
          'data': {'x': 1},
        },
      });
      await Future<void>.delayed(Duration.zero);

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
      final sub = t.subscribe('subscription { x }').listen(events.add);

      await Future<void>.delayed(const Duration(milliseconds: 10));
      c.sockets.single
          .serverSend({'id': '1', 'type': 'next', 'payload': <String, dynamic>{}});
      await Future<void>.delayed(Duration.zero);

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
            onDone: () => done = true,
          );

      await Future<void>.delayed(const Duration(milliseconds: 10));
      c.sockets.single.serverSend({'id': '1', 'type': 'complete'});
      await Future<void>.delayed(Duration.zero);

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

      await Future<void>.delayed(const Duration(milliseconds: 10));
      c.sockets.single.serverSend({
        'id': '1',
        'type': 'error',
        'payload': [
          {'message': 'nope'},
        ],
      });
      await Future<void>.delayed(Duration.zero);

      expect(captured, isA<GraphCashSubscriptionException>());
      await sub.cancel();
      await t.dispose();
    });

    test('malformed frame surfaces GraphCashProtocolException', () async {
      final c = FakeConnector();
      final t = _build(c);
      Object? captured;
      final sub = t.subscribe('subscription { x }').listen(
            (_) {},
            onError: (Object e) => captured = e,
          );

      await Future<void>.delayed(const Duration(milliseconds: 10));
      c.sockets.single.serverSend('not json');
      await Future<void>.delayed(Duration.zero);

      expect(captured, isA<GraphCashProtocolException>());
      await sub.cancel();
      await t.dispose();
    });

    test('server ping is answered with pong', () async {
      final c = FakeConnector();
      final t = _build(c);
      final sub = t.subscribe('subscription { x }').listen((_) {});

      await Future<void>.delayed(const Duration(milliseconds: 10));
      final socket = c.sockets.single;
      final before = socket.clientSent.length;
      socket.serverSend({'type': 'ping'});
      await Future<void>.delayed(Duration.zero);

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
      final sub = t.subscribe('subscription { x }').listen(events.add);

      await Future<void>.delayed(const Duration(milliseconds: 10));
      c.sockets.single.serverSend({
        'id': 'other',
        'type': 'next',
        'payload': {
          'data': {'x': 1},
        },
      });
      await Future<void>.delayed(Duration.zero);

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

      await Future<void>.delayed(const Duration(milliseconds: 10));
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

      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(captured, isA<GraphCashNetworkException>());
      await sub.cancel();
      await t.dispose();
    });

    test('cancel sends complete for the subscription id', () async {
      final c = FakeConnector();
      final t = _build(c);
      final sub = t.subscribe('subscription { x }').listen((_) {});
      await Future<void>.delayed(const Duration(milliseconds: 10));
      final socket = c.sockets.single;
      await sub.cancel();
      final messages = socket.clientSent
          .map((s) => jsonDecode(s) as Map<String, dynamic>)
          .toList();
      expect(messages.where((m) => m['type'] == 'complete').length, 1);
      await t.dispose();
    });

    test('two concurrent subscriptions share one socket', () async {
      final c = FakeConnector();
      final t = _build(c);
      final a = t.subscribe('subscription A { a }').listen((_) {});
      final b = t.subscribe('subscription B { b }').listen((_) {});

      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(c.sockets.length, 1);

      await a.cancel();
      await b.cancel();
      await t.dispose();
    });

    test('dispose cancels ping timer and closes socket', () async {
      final c = FakeConnector();
      final t = _build(c);
      final sub = t.subscribe('subscription { x }').listen((_) {});
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await t.dispose();
      expect(c.sockets.single.closed, isTrue);
      await sub.cancel();
    });
  });
}
