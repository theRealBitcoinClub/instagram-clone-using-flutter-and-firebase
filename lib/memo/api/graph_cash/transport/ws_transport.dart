import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../graph_cash_endpoint.dart';
import '../graph_cash_error.dart';
import '../graph_cash_logger.dart';
import 'graph_cash_transport.dart';

/// Minimal abstraction over `dart:io`'s [WebSocket] so tests can inject a fake.
abstract class WsSocket {
  Stream<dynamic> get stream;
  void add(String data);
  Future<void> close([int? code, String? reason]);
}

/// Production WebSocket backed by `dart:io`.
class IoWsSocket implements WsSocket {
  IoWsSocket(this._socket);
  final WebSocket _socket;

  static Future<IoWsSocket> connect(Uri uri, String protocol) async {
    final socket = await WebSocket.connect(
      uri.toString(),
      protocols: <String>[protocol],
    );
    return IoWsSocket(socket);
  }

  @override
  Stream<dynamic> get stream => _socket;

  @override
  void add(String data) => _socket.add(data);

  @override
  Future<void> close([int? code, String? reason]) =>
      _socket.close(code, reason);
}

typedef WsConnector = Future<WsSocket> Function(Uri uri, String protocol);

/// Subscriptions over graphql-transport-ws.
class WsGraphCashTransport implements GraphCashTransport {
  WsGraphCashTransport({
    Uri? endpoint,
    String? protocol,
    Duration? pingInterval,
    Duration? connectTimeout,
    WsConnector? connector,
    GraphCashLogger logger = const DevGraphCashLogger(),
  })  : _endpoint = endpoint ?? Uri.parse(GraphCashEndpoint.ws),
        _protocol = protocol ?? GraphCashEndpoint.wsProtocol,
        _pingInterval = pingInterval ?? GraphCashEndpoint.wsPingInterval,
        _connectTimeout = connectTimeout ?? GraphCashEndpoint.httpTimeout,
        _connector = connector ?? IoWsSocket.connect,
        _logger = logger;

  final Uri _endpoint;
  final String _protocol;
  final Duration _pingInterval;
  final Duration _connectTimeout;
  final WsConnector _connector;
  final GraphCashLogger _logger;

  WsSocket? _socket;
  Future<WsSocket>? _connecting;
  int _nextId = 0;
  Timer? _pingTimer;
  bool _disposed = false;

  /// Per-subscription controllers, keyed by GraphQL operation id.
  ///
  /// The single shared socket's frame stream is routed to these controllers
  /// by [_onSocketFrame]. This map is what allows one socket to serve many
  /// concurrent subscriptions without re-listening to the socket stream
  /// (which would throw "Stream has already been listened to", since
  /// `dart:io`'s WebSocket stream is single-subscription).
  final Map<String, StreamController<Map<String, dynamic>>> _controllers = {};

  /// The one and only persistent listener on `_socket.stream`.
  ///
  /// It is established in [_connect] and cancelled ONLY in [dispose].
  /// It is never cancelled during normal operation — the socket stays
  /// listened to for the entire app lifetime, as intended.
  StreamSubscription<dynamic>? _socketSub;

  /// Completes when the server replies `connection_ack` to our
  /// `connection_init`. Completed by [_onSocketFrame] — there is no
  /// separate handshake listener.
  Completer<void>? _handshakeAck;

  @override
  Future<Map<String, dynamic>> execute(
      String query, {
        Map<String, dynamic>? variables,
        String? operationName,
      }) {
    throw UnsupportedError('WS transport does not support one-shot queries');
  }

  @override
  Stream<Map<String, dynamic>> subscribe(
      String query, {
        Map<String, dynamic>? variables,
        String? operationName,
      }) {
    final id = (++_nextId).toString();
    late StreamController<Map<String, dynamic>> controller;

    controller = StreamController<Map<String, dynamic>>(
      onListen: () async {
        try {
          final socket = await _ensureSocket();
          if (controller.isClosed) return;

          // Register the controller BEFORE sending the subscribe frame so
          // that a fast server response cannot arrive before we have a
          // destination for it.
          _controllers[id] = controller;

          _send(socket, <String, dynamic>{
            'id': id,
            'type': 'subscribe',
            'payload': <String, dynamic>{
              'query': query,
              if (variables != null) 'variables': variables,
              if (operationName != null) 'operationName': operationName,
            },
          });
        } catch (e, s) {
          _logger.error('WS connect failed', e, s);
          if (!controller.isClosed) {
            controller.addError(
              e is GraphCashException
                  ? e
                  : GraphCashNetworkException('WebSocket connect failed', cause: e),
            );
            await controller.close();
          }
        }
      },
      onCancel: () async {
        _controllers.remove(id);
        final socket = _socket;
        if (socket != null && !_disposed) {
          _send(socket, <String, dynamic>{'id': id, 'type': 'complete'});
        }
      },
    );

    return controller.stream;
  }

  Future<WsSocket> _ensureSocket() {
    if (_disposed) {
      return Future.error(
        const GraphCashNetworkException('WebSocket transport disposed'),
      );
    }
    if (_socket != null) return Future.value(_socket!);
    if (_connecting != null) return _connecting!;
    _connecting = _connect();
    return _connecting!.whenComplete(() => _connecting = null);
  }

  Future<WsSocket> _connect() async {
    final socket = await _connector(_endpoint, _protocol).timeout(
      _connectTimeout,
      onTimeout: () => throw const GraphCashNetworkException(
        'WebSocket connect timed out',
      ),
    );

    _socket = socket;

    // The ONE AND ONLY `listen()` on this socket. It stays active for the
    // entire lifetime of the transport and is only cancelled in [dispose].
    // The handshake is handled inside [_onSocketFrame] — there is no
    // separate temporary listener, and therefore no re-listen and no
    // "Stream has already been listened to" error.
    _socketSub = socket.stream.listen(
      _onSocketFrame,
      onError: (Object e, StackTrace s) {
        _logger.error('WS socket error', e, s);
        _completeHandshakeError(
          GraphCashNetworkException('WebSocket error: $e', cause: e),
        );
        _failAll(
          GraphCashNetworkException('WebSocket error: $e', cause: e),
        );
      },
      onDone: () {
        _completeHandshakeError(
          const GraphCashNetworkException('WebSocket closed during handshake'),
        );
        _failAll(const GraphCashNetworkException('WebSocket closed'));
      },
    );

    // Start the handshake. The ack will be observed by [_onSocketFrame].
    _handshakeAck = Completer<void>();
    _send(socket, <String, dynamic>{'type': 'connection_init'});

    try {
      await _handshakeAck!.future.timeout(_connectTimeout);
    } catch (e) {
      // Handshake failed. Tear down the single listener and socket.
      await _socketSub?.cancel();
      _socketSub = null;
      _socket = null;
      _handshakeAck = null;
      try {
        await socket.close(1002, 'handshake failed');
      } catch (_) {}
      if (e is GraphCashException) rethrow;
      throw GraphCashNetworkException('WS handshake failed', cause: e);
    }
    _handshakeAck = null;

    _pingTimer = Timer.periodic(_pingInterval, (_) {
      try {
        socket.add(jsonEncode(<String, dynamic>{'type': 'ping'}));
      } catch (_) {
        // socket may be closing
      }
    });

    return socket;
  }

  /// Completes the pending handshake with an error, if any.
  void _completeHandshakeError(Object error) {
    final ack = _handshakeAck;
    if (ack != null && !ack.isCompleted) {
      ack.completeError(error);
    }
  }

  /// Routes a single frame from the shared socket to the matching controller.
  ///
  /// This is the multiplexing point: every subscription's `next`, `complete`
  /// and `error` frames arrive here and are dispatched by GraphQL operation
  /// id. Protocol-level `connection_ack` completes the handshake, and `ping`
  /// frames are answered centrally.
  void _onSocketFrame(dynamic raw) {
    Map<String, dynamic> msg;
    try {
      msg = jsonDecode(raw as String) as Map<String, dynamic>;
    } catch (e) {
      _logger.error('WS malformed frame: $raw', e);
      return;
    }

    final type = msg['type'];

    // Handshake ack — completes the completer awaited in [_connect].
    // Not routed to any subscription.
    if (type == 'connection_ack') {
      final ack = _handshakeAck;
      if (ack != null && !ack.isCompleted) ack.complete();
      return;
    }

    // Protocol-level ping: answer on the shared socket, no routing needed.
    if (type == 'ping') {
      final s = _socket;
      if (s != null) _send(s, <String, dynamic>{'type': 'pong'});
      return;
    }

    final id = msg['id'];
    if (id is! String) return;
    final controller = _controllers[id];
    if (controller == null || controller.isClosed) return;

    switch (type) {
      case 'next':
        final payload = msg['payload'];
        if (payload is Map<String, dynamic>) {
          final data = payload['data'];
          controller.add(
            data is Map<String, dynamic> ? data : const <String, dynamic>{},
          );
        } else {
          controller.add(const <String, dynamic>{});
        }
      case 'complete':
        controller.close();
        _controllers.remove(id);
      case 'error':
        final payload = msg['payload'];
        final list = payload is List ? payload : <dynamic>[payload];
        controller.addError(GraphCashSubscriptionException('$list'));
      default:
        _logger.warning('WS unexpected frame type: $type');
    }
  }

  /// Terminates every active subscription with [error] and clears the map.
  ///
  /// Used when the shared socket dies or the transport is disposed, so that
  /// listeners do not hang forever waiting for frames that will never arrive.
  void _failAll(Object error) {
    for (final c in _controllers.values) {
      if (!c.isClosed) {
        c.addError(error);
        c.close();
      }
    }
    _controllers.clear();
  }

  void _send(WsSocket socket, Map<String, dynamic> msg) {
    try {
      socket.add(jsonEncode(msg));
    } catch (e) {
      _logger.error('WS send failed', e);
    }
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _pingTimer?.cancel();
    _pingTimer = null;
    // The ONLY place the persistent listener is cancelled — app shutdown.
    await _socketSub?.cancel();
    _socketSub = null;
    _completeHandshakeError(
      const GraphCashNetworkException('WebSocket transport disposed'),
    );
    _handshakeAck = null;
    _failAll(const GraphCashNetworkException('WebSocket transport disposed'));
    final s = _socket;
    _socket = null;
    if (s != null) {
      try {
        await s.close(1000, 'client dispose');
      } catch (_) {
        // best effort
      }
    }
  }
}