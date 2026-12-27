#!/usr/bin/env bash
set -euo pipefail

# =============================================================================
# Graph.cash refactor — writes all files in correct folder structure
# Run from repo root:  ./apply_refactor.sh
# =============================================================================

mkdir -p lib/memo/api/graph_cash/transport
mkdir -p lib/memo/api/graph_cash/models
mkdir -p lib/memo/api/graph_cash/operations
mkdir -p lib/memo/api/mappers
mkdir -p lib/memo/scraper
mkdir -p test/memo/api/graph_cash/helpers
mkdir -p test/memo/api/graph_cash/models
mkdir -p test/memo/api/graph_cash/mappers
mkdir -p test/memo/api/graph_cash/scraper
mkdir -p test/memo/api/graph_cash/integration

# -----------------------------------------------------------------------------
# 1. Endpoint
# -----------------------------------------------------------------------------
cat > lib/memo/api/graph_cash/graph_cash_endpoint.dart <<'EOF'
/// Endpoint and timeout constants for the Graph.cash GraphQL API.
///
/// Docs: https://graph.cash/graphql
class GraphCashEndpoint {
  GraphCashEndpoint._();

  static const String http = 'https://graph.cash/graphql';
  static const String ws = 'wss://graph.cash/graphql';

  /// Sub-protocol required by the server (graphql-transport-ws).
  static const String wsProtocol = 'graphql-transport-ws';

  /// Server closes idle connections after 60s; ping well before that.
  static const Duration wsPingInterval = Duration(seconds: 25);

  static const Duration httpTimeout = Duration(seconds: 30);
}
EOF

# -----------------------------------------------------------------------------
# 2. Errors
# -----------------------------------------------------------------------------
cat > lib/memo/api/graph_cash/graph_cash_error.dart <<'EOF'
/// Base for all Graph.cash failures.
sealed class GraphCashException implements Exception {
  const GraphCashException(this.message);
  final String message;

  @override
  String toString() => 'GraphCashException($runtimeType): $message';
}

/// GraphQL `errors` array was returned with a 200 response.
class GraphQLErrorException extends GraphCashException {
  const GraphQLErrorException(this.errors) : super('GraphQL errors: $errors');

  final List<dynamic> errors;
}

/// Non-200 HTTP status. [body] is the raw response body for diagnostics.
class GraphCashHttpException extends GraphCashException {
  const GraphCashHttpException(this.statusCode, this.body)
      : super('HTTP $statusCode: $body');

  final int statusCode;
  final String body;
}

/// Network-layer failure (socket, DNS, TLS, timeout).
class GraphCashNetworkException extends GraphCashException {
  const GraphCashNetworkException(super.message, {this.cause});
  final Object? cause;
}

/// Protocol violation: malformed JSON, unexpected WebSocket frame,
/// handshake failure, or subscription rejected by the server.
class GraphCashProtocolException extends GraphCashException {
  const GraphCashProtocolException(super.message);
}

/// Subscription terminated by the server with a GraphQL `error` message.
class GraphCashSubscriptionException extends GraphCashException {
  const GraphCashSubscriptionException(super.message);
}
EOF

# -----------------------------------------------------------------------------
# 3. Logger
# -----------------------------------------------------------------------------
cat > lib/memo/api/graph_cash/graph_cash_logger.dart <<'EOF'
import 'dart:developer' as developer;

/// Injectable logger so tests can silence output.
abstract class GraphCashLogger {
  void info(String message);
  void warning(String message);
  void error(String message, [Object? error, StackTrace? stackTrace]);
}

/// Default logger. Writes to dart:developer log with name 'GraphCash'.
class DevGraphCashLogger implements GraphCashLogger {
  const DevGraphCashLogger();

  @override
  void info(String message) =>
      developer.log(message, name: 'GraphCash', level: 800);

  @override
  void warning(String message) =>
      developer.log(message, name: 'GraphCash', level: 900);

  @override
  void error(String message, [Object? error, StackTrace? stackTrace]) =>
      developer.log(
        message,
        name: 'GraphCash',
        level: 1000,
        error: error,
        stackTrace: stackTrace,
      );
}

/// No-op logger for tests.
class SilentGraphCashLogger implements GraphCashLogger {
  const SilentGraphCashLogger();
  @override
  void info(String message) {}
  @override
  void warning(String message) {}
  @override
  void error(String message, [Object? error, StackTrace? stackTrace]) {}
}
EOF

# -----------------------------------------------------------------------------
# 4. Transport interface
# -----------------------------------------------------------------------------
cat > lib/memo/api/graph_cash/transport/graph_cash_transport.dart <<'EOF'
/// Transport-agnostic contract used by [GraphCashClient] and
/// [GraphCashSubscriptions].
abstract class GraphCashTransport {
  /// Executes a single GraphQL operation and returns the `data` map.
  Future<Map<String, dynamic>> execute(
    String query, {
    Map<String, dynamic>? variables,
    String? operationName,
  });

  /// Opens a subscription and returns a stream of `data` maps.
  Stream<Map<String, dynamic>> subscribe(
    String query, {
    Map<String, dynamic>? variables,
    String? operationName,
  });

  /// Releases any resources held by the transport. Idempotent.
  Future<void> dispose();
}
EOF

# -----------------------------------------------------------------------------
# 5. HTTP transport
# -----------------------------------------------------------------------------
cat > lib/memo/api/graph_cash/transport/http_transport.dart <<'EOF'
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../graph_cash_endpoint.dart';
import '../graph_cash_error.dart';
import '../graph_cash_logger.dart';
import 'graph_cash_transport.dart';

/// One-shot GraphQL over HTTP POST.
class HttpGraphCashTransport implements GraphCashTransport {
  HttpGraphCashTransport({
    http.Client? client,
    Uri? endpoint,
    Duration? timeout,
    GraphCashLogger logger = const DevGraphCashLogger(),
  })  : _client = client ?? http.Client(),
        _endpoint = endpoint ?? Uri.parse(GraphCashEndpoint.http),
        _timeout = timeout ?? GraphCashEndpoint.httpTimeout,
        _logger = logger;

  final http.Client _client;
  final Uri _endpoint;
  final Duration _timeout;
  final GraphCashLogger _logger;

  @override
  Future<Map<String, dynamic>> execute(
    String query, {
    Map<String, dynamic>? variables,
    String? operationName,
  }) async {
    final body = jsonEncode(<String, dynamic>{
      'query': query,
      if (variables != null) 'variables': variables,
      if (operationName != null) 'operationName': operationName,
    });

    final http.Response response;
    try {
      response = await _client
          .post(
            _endpoint,
            headers: const {'Content-Type': 'application/json'},
            body: body,
          )
          .timeout(_timeout);
    } on TimeoutException catch (e) {
      _logger.error('HTTP timeout after ${_timeout.inSeconds}s', e);
      throw GraphCashNetworkException('Request timed out', cause: e);
    } on SocketException catch (e) {
      _logger.error('HTTP socket error', e);
      throw GraphCashNetworkException('Network error: ${e.message}', cause: e);
    } on HttpException catch (e) {
      _logger.error('HTTP client error', e);
      throw GraphCashNetworkException('HTTP client error: ${e.message}', cause: e);
    } on http.ClientException catch (e) {
      _logger.error('HTTP client exception', e);
      throw GraphCashNetworkException('Client error: ${e.message}', cause: e);
    }

    if (response.statusCode != 200) {
      _logger.error('HTTP ${response.statusCode}: ${response.body}');
      throw GraphCashHttpException(response.statusCode, response.body);
    }

    final dynamic decoded;
    try {
      decoded = jsonDecode(response.body);
    } on FormatException catch (e) {
      _logger.error('Malformed JSON', e);
      throw GraphCashProtocolException('Malformed JSON: ${e.message}');
    }

    if (decoded is! Map<String, dynamic>) {
      throw const GraphCashProtocolException(
        'Expected a JSON object at the top level',
      );
    }

    final dynamic errors = decoded['errors'];
    if (errors != null) {
      final list = errors is List ? errors : <dynamic>[errors];
      _logger.error('GraphQL errors: $list');
      throw GraphQLErrorException(list);
    }

    final dynamic data = decoded['data'];
    if (data is! Map<String, dynamic>) {
      return <String, dynamic>{};
    }
    return data;
  }

  @override
  Stream<Map<String, dynamic>> subscribe(
    String query, {
    Map<String, dynamic>? variables,
    String? operationName,
  }) {
    throw UnsupportedError('HTTP transport does not support subscriptions');
  }

  @override
  Future<void> dispose() async {
    _client.close();
  }
}
EOF

# -----------------------------------------------------------------------------
# 6. WS transport
# -----------------------------------------------------------------------------
cat > lib/memo/api/graph_cash/transport/ws_transport.dart <<'EOF'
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
    final socket = await WebSocket.connect(uri.toString());
    socket.protocol = protocol;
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
    StreamSubscription<dynamic>? socketSub;

    controller = StreamController<Map<String, dynamic>>(
      onListen: () async {
        try {
          final socket = await _ensureSocket();
          if (controller.isClosed) return;

          socketSub = socket.stream.listen(
            (dynamic raw) => _onFrame(controller, id, raw),
            onError: (Object e, StackTrace s) {
              _logger.error('WS socket error', e, s);
              if (!controller.isClosed) {
                controller.addError(
                  GraphCashNetworkException('WebSocket error: $e', cause: e),
                );
              }
            },
            onDone: () {
              if (!controller.isClosed) {
                controller.close();
              }
            },
          );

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
        await socketSub?.cancel();
        final socket = _socket;
        if (socket != null && !_disposed) {
          _send(socket, <String, dynamic>{'id': id, 'type': 'complete'});
        }
      },
    );

    return controller.stream;
  }

  Future<WsSocket> _ensureSocket() {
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

    final ack = Completer<void>();
    final handshakeSub = socket.stream.listen((dynamic raw) {
      try {
        final msg = jsonDecode(raw as String) as Map<String, dynamic>;
        if (msg['type'] == 'connection_ack') {
          if (!ack.isCompleted) ack.complete();
        } else if (msg['type'] == 'ping') {
          socket.add(jsonEncode(<String, dynamic>{'type': 'pong'}));
        }
      } catch (_) {
        // ignore non-JSON during handshake
      }
    });

    socket.add(jsonEncode(<String, dynamic>{'type': 'connection_init'}));

    try {
      await ack.future.timeout(_connectTimeout);
    } catch (e) {
      await handshakeSub.cancel();
      await socket.close(1002, 'handshake failed');
      if (e is GraphCashException) rethrow;
      throw GraphCashNetworkException('WS handshake failed', cause: e);
    }
    await handshakeSub.cancel();

    _socket = socket;
    _pingTimer = Timer.periodic(_pingInterval, (_) {
      try {
        socket.add(jsonEncode(<String, dynamic>{'type': 'ping'}));
      } catch (_) {
        // socket may be closing
      }
    });

    return socket;
  }

  void _onFrame(
    StreamController<Map<String, dynamic>> controller,
    String id,
    dynamic raw,
  ) {
    Map<String, dynamic> msg;
    try {
      msg = jsonDecode(raw as String) as Map<String, dynamic>;
    } catch (e) {
      _logger.error('WS malformed frame: $raw', e);
      if (!controller.isClosed) {
        controller.addError(
          const GraphCashProtocolException('Malformed WebSocket frame'),
        );
      }
      return;
    }

    final type = msg['type'];
    if (type == 'ping') {
      _send(_socket!, <String, dynamic>{'type': 'pong'});
      return;
    }
    if (msg['id'] != id) return;

    switch (type) {
      case 'next':
        final payload = msg['payload'];
        if (payload is Map<String, dynamic>) {
          final data = payload['data'];
          if (data is Map<String, dynamic>) {
            controller.add(data);
          } else {
            controller.add(const <String, dynamic>{});
          }
        } else {
          controller.add(const <String, dynamic>{});
        }
      case 'complete':
        if (!controller.isClosed) controller.close();
      case 'error':
        final payload = msg['payload'];
        final list = payload is List ? payload : <dynamic>[payload];
        if (!controller.isClosed) {
          controller.addError(GraphCashSubscriptionException('$list'));
        }
      default:
        _logger.warning('WS unexpected frame type: $type');
    }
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
EOF

# -----------------------------------------------------------------------------
# 7. Models
# -----------------------------------------------------------------------------
cat > lib/memo/api/graph_cash/models/graph_set_values.dart <<'EOF'
class SetName {
  const SetName(this.name);
  final String? name;

  factory SetName.fromJson(Map<String, dynamic> json) =>
      SetName(json['name'] as String?);

  static String get queryFields => 'name';
}

class SetProfile {
  const SetProfile(this.text);
  final String? text;

  factory SetProfile.fromJson(Map<String, dynamic> json) =>
      SetProfile(json['text'] as String?);

  static String get queryFields => 'text';
}

class SetPic {
  const SetPic(this.pic);
  final String? pic;

  factory SetPic.fromJson(Map<String, dynamic> json) =>
      SetPic(json['pic'] as String?);

  static String get queryFields => 'pic';
}
EOF

cat > lib/memo/api/graph_cash/models/graph_like.dart <<'EOF'
class GraphLike {
  const GraphLike({this.address, this.tip});

  final String? address;
  final int? tip;

  factory GraphLike.fromJson(Map<String, dynamic> json) => GraphLike(
        address: json['address'] as String?,
        tip: (json['tip'] as num?)?.toInt(),
      );

  static String get queryFields => 'address tip';
}
EOF

cat > lib/memo/api/graph_cash/models/graph_tx.dart <<'EOF'
class GraphTxInput {
  const GraphTxInput({this.hash, this.index});
  final String? hash;
  final int? index;

  factory GraphTxInput.fromJson(Map<String, dynamic> json) => GraphTxInput(
        hash: json['hash'] as String?,
        index: (json['index'] as num?)?.toInt(),
      );

  static String get queryFields => 'hash index';
}

class GraphTxOutput {
  const GraphTxOutput({this.amount, this.address});
  final int? amount;
  final String? address;

  factory GraphTxOutput.fromJson(Map<String, dynamic> json) => GraphTxOutput(
        amount: (json['amount'] as num?)?.toInt(),
        address: (json['lock'] as Map<String, dynamic>?)?['address'] as String?,
      );

  static String get queryFields => 'amount lock { address }';
}

class GraphTxBlock {
  const GraphTxBlock({this.hash, this.height, this.timestamp});
  final String? hash;
  final int? height;
  final DateTime? timestamp;

  factory GraphTxBlock.fromJson(Map<String, dynamic> json) => GraphTxBlock(
        hash: json['hash'] as String?,
        height: (json['height'] as num?)?.toInt(),
        timestamp: json['timestamp'] != null
            ? DateTime.tryParse(json['timestamp'] as String)
            : null,
      );

  static String get queryFields => 'hash height timestamp';
}

class GraphTx {
  const GraphTx({
    this.hash,
    this.raw,
    this.inputs,
    this.outputs,
    this.blocks,
    this.seen,
    this.version,
    this.locktime,
  });

  final String? hash;
  final String? raw;
  final List<GraphTxInput>? inputs;
  final List<GraphTxOutput>? outputs;
  final List<GraphTxBlock>? blocks;
  final DateTime? seen;
  final int? version;
  final int? locktime;

  factory GraphTx.fromJson(Map<String, dynamic> json) => GraphTx(
        hash: json['hash'] as String?,
        raw: json['raw'] as String?,
        inputs: (json['inputs'] as List?)
            ?.whereType<Map<String, dynamic>>()
            .map(GraphTxInput.fromJson)
            .toList(),
        outputs: (json['outputs'] as List?)
            ?.whereType<Map<String, dynamic>>()
            .map(GraphTxOutput.fromJson)
            .toList(),
        blocks: (json['blocks'] as List?)
            ?.whereType<Map<String, dynamic>>()
            .map(GraphTxBlock.fromJson)
            .toList(),
        seen: json['seen'] != null
            ? DateTime.tryParse(json['seen'] as String)
            : null,
        version: (json['version'] as num?)?.toInt(),
        locktime: (json['locktime'] as num?)?.toInt(),
      );

  static String get queryFields => '''
    hash
    raw
    inputs { ${GraphTxInput.queryFields} }
    outputs { ${GraphTxOutput.queryFields} }
    blocks { ${GraphTxBlock.queryFields} }
    seen
    version
    locktime
  ''';
}
EOF

cat > lib/memo/api/graph_cash/models/graph_post.dart <<'EOF'
import 'graph_like.dart';

class GraphPost {
  const GraphPost({
    this.txHash,
    this.address,
    this.text,
    this.seen,
    this.profileName,
    this.likes,
    this.parentTxHash,
    this.replies,
    this.roomName,
  });

  final String? txHash;
  final String? address;
  final String? text;
  final DateTime? seen;
  final String? profileName;
  final List<GraphLike>? likes;
  final String? parentTxHash;
  final List<GraphPost>? replies;
  final String? roomName;

  factory GraphPost.fromJson(Map<String, dynamic> json) {
    final tx = json['tx'] as Map<String, dynamic>?;
    final lock = json['lock'] as Map<String, dynamic>?;
    final profile = lock?['profile'] as Map<String, dynamic>?;
    final name = profile?['name'] as Map<String, dynamic>?;
    final parent = json['parent'] as Map<String, dynamic>?;
    final room = json['room'] as Map<String, dynamic>?;

    return GraphPost(
      txHash: json['tx_hash'] as String?,
      address: json['address'] as String?,
      text: json['text'] as String?,
      seen: tx?['seen'] != null
          ? DateTime.tryParse(tx!['seen'] as String)
          : null,
      profileName: name?['name'] as String?,
      likes: (json['likes'] as List?)
          ?.whereType<Map<String, dynamic>>()
          .map(GraphLike.fromJson)
          .toList(),
      parentTxHash: parent?['tx_hash'] as String?,
      replies: (json['replies'] as List?)
          ?.whereType<Map<String, dynamic>>()
          .map(GraphPost.fromJson)
          .toList(),
      roomName: room?['name'] as String?,
    );
  }

  static String get queryFieldsMinimal => '''
    tx_hash
    text
    address
    tx { seen }
    lock { profile { name { name } } }
    room { name }
  ''';

  static String get queryFieldsFull => '''
    $queryFieldsMinimal
    likes { ${GraphLike.queryFields} }
    replies { tx_hash text address }
    parent { tx_hash }
  ''';
}
EOF

cat > lib/memo/api/graph_cash/models/graph_profile.dart <<'EOF'
import 'graph_post.dart';
import 'graph_set_values.dart';

class GraphProfile {
  const GraphProfile({
    this.address,
    this.name,
    this.profileText,
    this.pic,
    this.posts,
  });

  final String? address;
  final String? name;
  final String? profileText;
  final String? pic;
  final List<GraphPost>? posts;

  factory GraphProfile.fromJson(Map<String, dynamic> json) => GraphProfile(
        address: json['address'] as String?,
        name: (json['name'] as Map<String, dynamic>?)?['name'] as String?,
        profileText:
            (json['profile'] as Map<String, dynamic>?)?['text'] as String?,
        pic: (json['pic'] as Map<String, dynamic>?)?['pic'] as String?,
        posts: (json['posts'] as List?)
            ?.whereType<Map<String, dynamic>>()
            .map(GraphPost.fromJson)
            .toList(),
      );

  static const String queryFieldsBase = '''
    address
    name { ${SetName.queryFields} }
    profile { ${SetProfile.queryFields} }
    pic { ${SetPic.queryFields} }
  ''';

  static String get queryFieldsWithPosts => '''
    $queryFieldsBase
    posts(newest: true) {
      ${GraphPost.queryFieldsMinimal}
    }
  ''';
}
EOF

cat > lib/memo/api/graph_cash/models/graph_block.dart <<'EOF'
class GraphBlock {
  const GraphBlock({this.hash, this.height, this.timestamp});

  final String? hash;
  final int? height;
  final DateTime? timestamp;

  factory GraphBlock.fromJson(Map<String, dynamic> json) => GraphBlock(
        hash: json['hash'] as String?,
        height: (json['height'] as num?)?.toInt(),
        timestamp: json['timestamp'] != null
            ? DateTime.tryParse(json['timestamp'] as String)
            : null,
      );

  static String get queryFields => 'hash height timestamp';
}
EOF

cat > lib/memo/api/graph_cash/models/graph_lock.dart <<'EOF'
import 'graph_profile.dart';

class GraphLock {
  const GraphLock({this.address, this.profile});
  final String? address;
  final GraphProfile? profile;

  factory GraphLock.fromJson(Map<String, dynamic> json) => GraphLock(
        address: json['address'] as String?,
        profile: json['profile'] is Map<String, dynamic>
            ? GraphProfile.fromJson(json['profile'] as Map<String, dynamic>)
            : null,
      );

  static String get queryFields => '''
    address
    profile { ${GraphProfile.queryFieldsBase} }
  ''';
}
EOF

cat > lib/memo/api/graph_cash/models/graph_room.dart <<'EOF'
import 'graph_post.dart';

class GraphRoom {
  const GraphRoom({this.name, this.posts});
  final String? name;
  final List<GraphPost>? posts;

  factory GraphRoom.fromJson(Map<String, dynamic> json) => GraphRoom(
        name: json['name'] as String?,
        posts: (json['posts'] as List?)
            ?.whereType<Map<String, dynamic>>()
            .map(GraphPost.fromJson)
            .toList(),
      );

  static String get queryFields => '''
    name
    posts { ${GraphPost.queryFieldsMinimal} }
  ''';
}
EOF

# -----------------------------------------------------------------------------
# 8. Operations
# -----------------------------------------------------------------------------
cat > lib/memo/api/graph_cash/operations/queries.dart <<'EOF'
import '../models/graph_block.dart';
import '../models/graph_lock.dart';
import '../models/graph_post.dart';
import '../models/graph_profile.dart';
import '../models/graph_room.dart';
import '../models/graph_tx.dart';

class GraphCashQueries {
  GraphCashQueries._();

  static final String tx = _q('''
    query Tx(\$hash: Hash!) {
      tx(hash: \$hash) {
        ${GraphTx.queryFields}
      }
    }
  ''');
  static final String txs = _q('''
    query Txs(\$hashes: [Hash!]) {
      txs(hashes: \$hashes) {
        ${GraphTx.queryFields}
      }
    }
  ''');
  static final String address = _q('''
    query Address(\$address: Address!) {
      address(address: \$address) {
        ${GraphLock.queryFields}
      }
    }
  ''');
  static final String addresses = _q('''
    query Addresses(\$addresses: [Address!]) {
      addresses(addresses: \$addresses) {
        ${GraphLock.queryFields}
      }
    }
  ''');
  static final String addressTxs = _q('''
    query AddressTxs(\$address: Address!, \$limit: Uint32) {
      address(address: \$address) {
        txs(limit: \$limit) {
          hash
          seen
          outputs { amount lock { address } }
        }
      }
    }
  ''');
  static final String block = _q('''
    query Block(\$hash: Hash!) {
      block(hash: \$hash) {
        ${GraphBlock.queryFields}
      }
    }
  ''');
  static final String blockByHeight = _q('''
    query BlockByHeight(\$height: Int!) {
      block_by_height(height: \$height) {
        ${GraphBlock.queryFields}
      }
    }
  ''');
  static final String blockNewest = _q('''
    query BlockNewest {
      block_newest {
        ${GraphBlock.queryFields}
      }
    }
  ''');
  static final String blocks = _q('''
    query Blocks(\$newest: Boolean, \$start: Uint32) {
      blocks(newest: \$newest, start: \$start) {
        ${GraphBlock.queryFields}
      }
    }
  ''');
  static final String profiles = _q('''
    query Profiles(\$addresses: [Address!]) {
      profiles(addresses: \$addresses) {
        ${GraphProfile.queryFieldsBase}
      }
    }
  ''');
  static final String profilesWithPosts = _q('''
    query ProfilesWithPosts(\$addresses: [Address!]) {
      profiles(addresses: \$addresses) {
        ${GraphProfile.queryFieldsWithPosts}
      }
    }
  ''');
  static final String posts = _q('''
    query Posts(\$txHashes: [Hash!]) {
      posts(txHashes: \$txHashes) {
        ${GraphPost.queryFieldsFull}
      }
    }
  ''');
  static final String postsNewest = _q('''
    query PostsNewest(\$start: Date, \$tx: Hash, \$limit: Uint32) {
      posts_newest(start: \$start, tx: \$tx, limit: \$limit) {
        ${GraphPost.queryFieldsMinimal}
      }
    }
  ''');
  static final String room = _q('''
    query Room(\$name: String!) {
      room(name: \$name) {
        ${GraphRoom.queryFields}
      }
    }
  ''');

  static String _q(String s) => s.trim();
}
EOF

cat > lib/memo/api/graph_cash/operations/subscriptions.dart <<'EOF'
import '../models/graph_block.dart';
import '../models/graph_post.dart';
import '../models/graph_profile.dart';
import '../models/graph_tx.dart';

class GraphCashSubscriptions {
  GraphCashSubscriptions._();

  static final String posts = '''
    subscription Posts(\$hashes: [Hash!]) {
      posts(hashes: \$hashes) {
        ${GraphPost.queryFieldsMinimal}
        likes { address tip }
        parent { tx_hash }
      }
    }
  '''.trim();

  static final String blocks = '''
    subscription Blocks {
      blocks {
        ${GraphBlock.queryFields}
      }
    }
  '''.trim();

  static final String address = '''
    subscription Address(\$address: Address!) {
      address(address: \$address) {
        hash
        seen
      }
    }
  '''.trim();

  static final String addresses = '''
    subscription Addresses(\$addresses: [Address!]) {
      addresses(addresses: \$addresses) {
        hash
        seen
      }
    }
  '''.trim();

  static final String profiles = '''
    subscription Profiles(\$addresses: [Address!]) {
      profiles(addresses: \$addresses) {
        ${GraphProfile.queryFieldsBase}
      }
    }
  '''.trim();

  static final String rooms = '''
    subscription Rooms(\$names: [String!]) {
      rooms(names: \$names) {
        ${GraphPost.queryFieldsMinimal}
      }
    }
  '''.trim();

  static final String tx = '''
    subscription Tx(\$hash: Hash!) {
      tx(hash: \$hash) {
        ${GraphTx.queryFields}
      }
    }
  '''.trim();
}
EOF

# -----------------------------------------------------------------------------
# 9. Client
# -----------------------------------------------------------------------------
cat > lib/memo/api/graph_cash/graph_cash_client.dart <<'EOF'
import 'graph_cash_logger.dart';
import 'models/graph_block.dart';
import 'models/graph_lock.dart';
import 'models/graph_post.dart';
import 'models/graph_profile.dart';
import 'models/graph_room.dart';
import 'models/graph_tx.dart';
import 'operations/queries.dart';
import 'transport/graph_cash_transport.dart';

/// Typed facade over a [GraphCashTransport].
class GraphCashClient {
  GraphCashClient({
    required GraphCashTransport transport,
    GraphCashLogger logger = const DevGraphCashLogger(),
  })  : _transport = transport,
        _logger = logger;

  final GraphCashTransport _transport;
  final GraphCashLogger _logger;

  Future<Tx?> getTx(String hash) async {
    final data = await _transport.execute(
      GraphCashQueries.tx,
      variables: <String, dynamic>{'hash': hash},
    );
    return _one(data['tx'], Tx.fromJson);
  }

  Future<List<Tx>> getTxs(List<String> hashes) async {
    final data = await _transport.execute(
      GraphCashQueries.txs,
      variables: <String, dynamic>{'hashes': hashes},
    );
    return _list(data['txs'], Tx.fromJson);
  }

  Future<Lock?> getAddress(String address) async {
    final data = await _transport.execute(
      GraphCashQueries.address,
      variables: <String, dynamic>{'address': address},
    );
    return _one(data['address'], Lock.fromJson);
  }

  Future<List<Lock>> getAddresses(List<String> addresses) async {
    final data = await _transport.execute(
      GraphCashQueries.addresses,
      variables: <String, dynamic>{'addresses': addresses},
    );
    return _list(data['addresses'], Lock.fromJson);
  }

  Future<Block?> getBlock(String hash) async {
    final data = await _transport.execute(
      GraphCashQueries.block,
      variables: <String, dynamic>{'hash': hash},
    );
    return _one(data['block'], Block.fromJson);
  }

  Future<Block?> getBlockByHeight(int height) async {
    final data = await _transport.execute(
      GraphCashQueries.blockByHeight,
      variables: <String, dynamic>{'height': height},
    );
    return _one(data['block_by_height'], Block.fromJson);
  }

  Future<Block?> getNewestBlock() async {
    final data = await _transport.execute(GraphCashQueries.blockNewest);
    return _one(data['block_newest'], Block.fromJson);
  }

  Future<List<Block>> getBlocks({bool? newest, int? start}) async {
    final data = await _transport.execute(
      GraphCashQueries.blocks,
      variables: <String, dynamic>{
        if (newest != null) 'newest': newest,
        if (start != null) 'start': start,
      },
    );
    return _list(data['blocks'], Block.fromJson);
  }

  Future<List<Profile>> getProfiles(List<String> addresses) async {
    final data = await _transport.execute(
      GraphCashQueries.profiles,
      variables: <String, dynamic>{'addresses': addresses},
    );
    return _list(data['profiles'], Profile.fromJson);
  }

  Future<List<Profile>> getProfilesWithPosts(List<String> addresses) async {
    final data = await _transport.execute(
      GraphCashQueries.profilesWithPosts,
      variables: <String, dynamic>{'addresses': addresses},
    );
    return _list(data['profiles'], Profile.fromJson);
  }

  Future<List<Post>> getPosts(List<String> txHashes) async {
    final data = await _transport.execute(
      GraphCashQueries.posts,
      variables: <String, dynamic>{'txHashes': txHashes},
    );
    return _list(data['posts'], Post.fromJson);
  }

  Future<List<Post>> getNewestPosts({
    DateTime? start,
    String? tx,
    int? limit,
  }) async {
    final data = await _transport.execute(
      GraphCashQueries.postsNewest,
      variables: <String, dynamic>{
        if (start != null) 'start': start.toUtc().toIso8601String(),
        if (tx != null) 'tx': tx,
        if (limit != null) 'limit': limit,
      },
    );
    return _list(data['posts_newest'], Post.fromJson);
  }

  Future<Room?> getRoom(String name) async {
    final data = await _transport.execute(
      GraphCashQueries.room,
      variables: <String, dynamic>{'name': name},
    );
    return _one(data['room'], Room.fromJson);
  }

  Future<void> dispose() => _transport.dispose();

  static T? _one<T>(
    dynamic raw,
    T Function(Map<String, dynamic>) fromJson,
  ) {
    if (raw is! Map<String, dynamic>) return null;
    return fromJson(raw);
  }

  static List<T> _list<T>(
    dynamic raw,
    T Function(Map<String, dynamic>) fromJson,
  ) {
    if (raw is! List) return <T>[];
    return raw.whereType<Map<String, dynamic>>().map(fromJson).toList();
  }
}

typedef Tx = GraphTx;
typedef Block = GraphBlock;
typedef Lock = GraphLock;
typedef Profile = GraphProfile;
typedef Post = GraphPost;
typedef Room = GraphRoom;
EOF

# -----------------------------------------------------------------------------
# 10. Subscriptions
# -----------------------------------------------------------------------------
cat > lib/memo/api/graph_cash/graph_cash_subscriptions.dart <<'EOF'
import 'graph_cash_logger.dart';
import 'models/graph_block.dart';
import 'models/graph_post.dart';
import 'models/graph_profile.dart';
import 'models/graph_tx.dart';
import 'operations/subscriptions.dart';
import 'transport/graph_cash_transport.dart';

class GraphCashSubscriptions {
  GraphCashSubscriptions({
    required GraphCashTransport transport,
    GraphCashLogger logger = const DevGraphCashLogger(),
  })  : _transport = transport,
        _logger = logger;

  final GraphCashTransport _transport;
  final GraphCashLogger _logger;

  Stream<Post> subscribePosts({required List<String> hashes}) => _map(
        GraphCashSubscriptions.posts,
        variables: <String, dynamic>{'hashes': hashes},
        field: 'posts',
        fromJson: Post.fromJson,
      );

  Stream<Block> subscribeBlocks() => _map(
        GraphCashSubscriptions.blocks,
        field: 'blocks',
        fromJson: Block.fromJson,
      );

  Stream<Tx> subscribeAddress(String address) => _map(
        GraphCashSubscriptions.address,
        variables: <String, dynamic>{'address': address},
        field: 'address',
        fromJson: Tx.fromJson,
      );

  Stream<Tx> subscribeAddresses(List<String> addresses) => _map(
        GraphCashSubscriptions.addresses,
        variables: <String, dynamic>{'addresses': addresses},
        field: 'addresses',
        fromJson: Tx.fromJson,
      );

  Stream<Profile> subscribeProfiles(List<String> addresses) => _map(
        GraphCashSubscriptions.profiles,
        variables: <String, dynamic>{'addresses': addresses},
        field: 'profiles',
        fromJson: Profile.fromJson,
      );

  Stream<Post> subscribeRooms(List<String> names) => _map(
        GraphCashSubscriptions.rooms,
        variables: <String, dynamic>{'names': names},
        field: 'rooms',
        fromJson: Post.fromJson,
      );

  Stream<Tx> subscribeTx(String hash) => _map(
        GraphCashSubscriptions.tx,
        variables: <String, dynamic>{'hash': hash},
        field: 'tx',
        fromJson: Tx.fromJson,
      );

  Stream<T> _map<T>(
    String query, {
    Map<String, dynamic>? variables,
    required String field,
    required T Function(Map<String, dynamic>) fromJson,
  }) {
    return _transport
        .subscribe(query, variables: variables)
        .map((data) {
          final raw = data[field];
          if (raw is! Map<String, dynamic>) {
            _logger.warning(
              'Subscription frame for "$field" had non-object payload; dropping',
            );
            return null;
          }
          return fromJson(raw);
        })
        .where((event) => event != null)
        .cast<T>();
  }

  Future<void> dispose() => _transport.dispose();
}
EOF

# -----------------------------------------------------------------------------
# 11. Mappers
# -----------------------------------------------------------------------------
cat > lib/memo/api/mappers/graph_post_to_memo_model_post.dart <<'EOF'
import 'package:mahakka/memo/api/graph_cash/models/graph_post.dart';
import 'package:mahakka/memo/memo_reg_exp.dart';
import 'package:mahakka/memo/model/memo_model_post.dart';

class GraphPostToMemoModelPost {
  const GraphPostToMemoModelPost();

  MemoModelPost map(GraphPost post) {
    final text = post.text ?? '';
    final memoRegExp = MemoRegExp(text);

    final allUrls = MemoRegExp.extractUrlsGenerously(text);
    final tags = MemoRegExp.extractHashtags(text);
    final topics = MemoRegExp.extractTopics(text);
    final mainTopic = topics.isNotEmpty ? topics.first : '';

    final imgurUrl = memoRegExp.extractValidImgurOrGiphyUrl();
    final odyseeUrl = memoRegExp.extractOdyseeUrl();
    final youtubeUrl = memoRegExp.extractYoutubeUrl();
    final ipfsCid = memoRegExp.extractIpfsCid();
    final firstImageUrl = memoRegExp.extractFirstWhitelistedImageUrl();
    final firstVideoUrl = memoRegExp.extractFirstWhitelistedVideoUrl();

    String? youtubeId;
    if (youtubeUrl.isNotEmpty) {
      final match = RegExp(
        r'(?:youtube\.com/watch\?v=|youtu\.be/)([a-zA-Z0-9_-]+)',
        caseSensitive: false,
      ).firstMatch(youtubeUrl);
      youtubeId = match?.group(1);
    }

    String cleanText = text;
    for (final url in allUrls) {
      cleanText = cleanText.replaceAll(url, '');
    }
    for (final tag in tags) {
      cleanText = cleanText.replaceAll(tag, '');
    }
    for (final topic in topics) {
      cleanText = cleanText.replaceAll(topic, '');
    }
    cleanText = cleanText.replaceAll(RegExp(r'\s+'), ' ').trim();

    final imageUrl = imgurUrl.isNotEmpty ? imgurUrl : firstImageUrl;
    final videoUrl = odyseeUrl.isNotEmpty ? odyseeUrl : firstVideoUrl;

    final seen = post.seen;
    final createdString = seen?.toIso8601String();

    return MemoModelPost(
      id: post.txHash,
      text: cleanText,
      imgurUrl: imgurUrl.isNotEmpty ? imgurUrl : null,
      youtubeId: youtubeId,
      imageUrl: imageUrl,
      videoUrl: videoUrl,
      ipfsCid: ipfsCid.isNotEmpty ? ipfsCid : null,
      createdDateTime: seen,
      popularityScore: 0,
      likeCounter: post.likes?.length ?? 0,
      replyCounter: post.replies?.length ?? 0,
      creatorId: post.address ?? '',
      topicId: mainTopic,
      tagIds: tags,
      urls: allUrls,
      created: createdString,
    );
  }
}
EOF

cat > lib/memo/api/mappers/graph_profile_to_memo_model_creator.dart <<'EOF'
import 'package:mahakka/memo/api/graph_cash/models/graph_profile.dart';
import 'package:mahakka/memo/model/memo_model_creator.dart';

class GraphProfileToMemoModelCreator {
  const GraphProfileToMemoModelCreator();

  MemoModelCreator map(
    GraphProfile profile, {
    MemoModelCreator? existing,
  }) {
    final base = existing ?? MemoModelCreator(id: profile.address ?? '');

    final name = profile.name?.trim();
    if (name != null && name.isNotEmpty) {
      base.name = name;
    }

    final text = profile.profileText?.trim();
    if (text != null && text.isNotEmpty) {
      base.profileText = text;
    }

    final pic = profile.pic?.trim();
    if (pic != null && pic.isNotEmpty && pic != 'null') {
      base.profileImgurUrl = pic;
    }

    return base;
  }
}
EOF

# -----------------------------------------------------------------------------
# 12. MemoModelPostAPI (deprecated shim)
# -----------------------------------------------------------------------------
cat > lib/memo/api/memo_model_post_api.dart <<'EOF'
import 'package:mahakka/memo/api/graph_cash/models/graph_post.dart';
import 'package:mahakka/memo/api/mappers/graph_post_to_memo_model_post.dart';
import 'package:mahakka/memo/model/memo_model_post.dart';

@Deprecated(
  'Use GraphCashClient.getPosts/getNewestPosts + '
  'GraphPostToMemoModelPost.map. Will be removed in a future release.',
)
class MemoModelPostAPI {
  const MemoModelPostAPI({
    required this.txHash,
    required this.name,
    required this.message,
    required this.date,
    required this.likes,
    required this.replies,
  });

  final String txHash;
  final String name;
  final String message;
  final String date;
  final int likes;
  final int replies;

  factory MemoModelPostAPI.fromGraphPost(GraphPost post) => MemoModelPostAPI(
        txHash: post.txHash ?? '',
        name: post.profileName ?? '',
        message: post.text ?? '',
        date: post.seen?.toIso8601String() ?? '',
        likes: post.likes?.length ?? 0,
        replies: post.replies?.length ?? 0,
      );

  MemoModelPost toMemoModelPost() {
    return const GraphPostToMemoModelPost().map(
      GraphPost(
        txHash: txHash,
        text: message,
        seen: DateTime.tryParse(date),
        profileName: name,
      ),
    );
  }
}
EOF

# -----------------------------------------------------------------------------
# 13. Scraper
# -----------------------------------------------------------------------------
cat > lib/memo/scraper/memo_creator_scraper.dart <<'EOF'
import 'dart:async';

import 'package:mahakka/dart_web_scraper/common/enums.dart';
import 'package:mahakka/dart_web_scraper/common/models/parser_model.dart';
import 'package:mahakka/dart_web_scraper/common/models/scraper_config_model.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_client.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_error.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_logger.dart';
import 'package:mahakka/memo/api/mappers/graph_profile_to_memo_model_creator.dart';
import 'package:mahakka/memo/model/memo_model_creator.dart';
import 'package:mahakka/memo/scraper/memo_scraper_utils.dart';

class MemoCreatorScraper {
  MemoCreatorScraper({
    required GraphCashClient graphClient,
    GraphCashLogger logger = const DevGraphCashLogger(),
  })  : _graphClient = graphClient,
        _logger = logger;

  static const String _profileIdPrefix = 'profile/';
  static const String _rootParserParent = '_root';

  final GraphCashClient _graphClient;
  final GraphCashLogger _logger;

  ScraperConfig _buildCreatorsListConfig() => ScraperConfig(
        parsers: [
          Parser(
            id: 'users',
            parents: [_rootParserParent],
            type: ParserType.element,
            selectors: ['tr'],
            multiple: true,
          ),
          Parser(
            id: 'id',
            parents: ['users'],
            type: ParserType.attribute,
            selectors: ['a::href'],
          ),
          Parser(
            id: 'stats',
            parents: ['users'],
            type: ParserType.text,
            selectors: ['td'],
            multiple: true,
          ),
        ],
      );

  Future<List<MemoModelCreator>> fetchAndProcessCreators(
    List<String> orderByCriteria,
  ) async {
    final all = <MemoModelCreator>[];
    for (final order in orderByCriteria) {
      _logger.info('Scraping creators ordered by: $order');
      try {
        final initial = await _fetchCreatorList(order);
        if (initial.isEmpty) {
          _logger.warning('No creators for order: $order');
          continue;
        }
        final detailed = await Future.wait(
          initial.map((c) => _safeFetchDetails(c)),
        );
        all.addAll(detailed.whereType<MemoModelCreator>());
      } catch (e, s) {
        _logger.error('Failed to process order: $order', e, s);
      }
    }
    return all;
  }

  Future<MemoModelCreator?> _safeFetchDetails(MemoModelCreator c) async {
    try {
      return await fetchCreatorDetails(c);
    } catch (e, s) {
      _logger.error('Failed to load details for ${c.id}', e, s);
      return null;
    }
  }

  Future<List<MemoModelCreator>> _fetchCreatorList(String sortedBy) async {
    final data = await MemoScraperUtil.createScraper(
      'profiles$sortedBy',
      _buildCreatorsListConfig(),
    );
    if (data.values.isEmpty) return [];
    final rawItems = data.values.first;
    if (rawItems is! List) return [];
    final result = <MemoModelCreator>[];
    for (final item in rawItems.whereType<Map<String, Object?>>()) {
      final idRaw = item['id']?.toString();
      if (idRaw == null || !idRaw.startsWith(_profileIdPrefix)) continue;
      final id = idRaw.substring(_profileIdPrefix.length);
      final statsRaw = item['stats'];
      if (statsRaw is! List || statsRaw.any((s) => s is! String)) continue;
      final stats = statsRaw.cast<String>();
      if (stats.length < 5) continue;
      int? parse(String v) => int.tryParse(v.replaceAll(',', ''));
      result.add(MemoModelCreator(
        id: id,
        name: 'be fetched later',
        followerCount: parse(stats[2]) ?? 0,
        actions: parse(stats[1]) ?? 0,
        created: stats[3],
        lastActionDate: stats[4],
      ));
    }
    return result;
  }

  Future<MemoModelCreator> fetchCreatorDetails(MemoModelCreator creator) async {
    if (creator.id.isEmpty) return creator;

    final List<Profile> profiles;
    try {
      profiles = await _graphClient.getProfiles([creator.id]);
    } on GraphCashException catch (e, s) {
      _logger.error('Graph.cash profile fetch failed for ${creator.id}', e, s);
      return creator;
    }

    if (profiles.isEmpty) return creator;

    return const GraphProfileToMemoModelCreator().map(
      profiles.first,
      existing: creator,
    );
  }
}
EOF

# -----------------------------------------------------------------------------
# 14. Test helper
# -----------------------------------------------------------------------------
cat > test/memo/api/graph_cash/helpers/fake_transport.dart <<'EOF'
import 'dart:async';

import 'package:mahakka/memo/api/graph_cash/graph_cash_error.dart';
import 'package:mahakka/memo/api/graph_cash/transport/graph_cash_transport.dart';

class FakeTransport implements GraphCashTransport {
  FakeTransport();

  final List<Map<String, dynamic>> calls = [];
  final List<Map<String, dynamic>> subscribeCalls = [];
  final List<StreamController<Map<String, dynamic>>> _controllers = [];

  Map<String, dynamic>? nextResult;
  Object? nextError;
  Stream<Map<String, dynamic>>? subscriptionStream;

  int disposeCount = 0;

  @override
  Future<Map<String, dynamic>> execute(
    String query, {
    Map<String, dynamic>? variables,
    String? operationName,
  }) async {
    calls.add({
      'query': query,
      'variables': variables,
      'operationName': operationName,
    });
    if (nextError != null) {
      final e = nextError!;
      nextError = null;
      throw e;
    }
    return nextResult ?? <String, dynamic>{};
  }

  @override
  Stream<Map<String, dynamic>> subscribe(
    String query, {
    Map<String, dynamic>? variables,
    String? operationName,
  }) {
    subscribeCalls.add({
      'query': query,
      'variables': variables,
      'operationName': operationName,
    });
    if (subscriptionStream != null) return subscriptionStream!;
    final c = StreamController<Map<String, dynamic>>();
    _controllers.add(c);
    return c.stream;
  }

  void pushFrame(Map<String, dynamic> data) {
    if (_controllers.isEmpty) {
      throw StateError('No active subscription');
    }
    _controllers.last.add(data);
  }

  @override
  Future<void> dispose() async {
    disposeCount++;
    for (final c in _controllers) {
      if (!c.isClosed) await c.close();
    }
    _controllers.clear();
  }
}

class ThrowingTransport extends FakeTransport {
  ThrowingTransport(this.error);
  final Object error;

  @override
  Future<Map<String, dynamic>> execute(
    String query, {
    Map<String, dynamic>? variables,
    String? operationName,
  }) async {
    throw error;
  }
}

typedef TransportException = GraphCashException;
EOF

# -----------------------------------------------------------------------------
# 15. Tests — HTTP transport
# -----------------------------------------------------------------------------
cat > test/memo/api/graph_cash/http_transport_test.dart <<'EOF'
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_error.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_logger.dart';
import 'package:mahakka/memo/api/graph_cash/transport/http_transport.dart';

HttpGraphCashTransport _transport(MockClient client, {Duration? timeout}) =>
    HttpGraphCashTransport(
      client: client,
      timeout: timeout,
      logger: const SilentGraphCashLogger(),
    );

http.Response _json(Object body, {int status = 200}) => http.Response(
      jsonEncode(body),
      status,
      headers: {'content-type': 'application/json'},
    );

void main() {
  group('HttpGraphCashTransport.execute', () {
    test('returns data on 200 with data only', () async {
      final t = _transport(MockClient((req) async {
        expect(req.url.toString(), 'https://graph.cash/graphql');
        expect(req.headers['Content-Type'], 'application/json');
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        expect(body['query'], 'query Q { x }');
        expect(body['variables'], {'a': 1});
        return _json({
          'data': {'x': 42},
        });
      }));

      final data = await t.execute('query Q { x }', variables: {'a': 1});
      expect(data, {'x': 42});
    });

    test('forwards operationName', () async {
      final t = _transport(MockClient((req) async {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        expect(body['operationName'], 'MyOp');
        return _json({'data': {}});
      }));
      await t.execute('query MyOp { x }', operationName: 'MyOp');
    });

    test('omits variables/operationName when null', () async {
      final t = _transport(MockClient((req) async {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        expect(body.containsKey('variables'), isFalse);
        expect(body.containsKey('operationName'), isFalse);
        return _json({'data': {}});
      }));
      await t.execute('query { x }');
    });

    test('throws GraphQLErrorException on errors array', () async {
      final t = _transport(MockClient((_) async {
        return _json({
          'errors': [
            {'message': 'boom'},
          ],
        });
      }));

      await expectLater(
        t.execute('query { x }'),
        throwsA(isA<GraphQLErrorException>()
            .having((e) => e.errors.length, 'errors.length', 1)),
      );
    });

    test('wraps non-list errors in a single-element list', () async {
      final t = _transport(MockClient((_) async {
        return _json({
          'errors': {'message': 'single'},
        });
      }));

      await expectLater(
        t.execute('query { x }'),
        throwsA(isA<GraphQLErrorException>()
            .having((e) => e.errors.length, 'errors.length', 1)),
      );
    });

    test('throws GraphCashHttpException on non-200', () async {
      final t = _transport(MockClient((_) async {
        return http.Response('bad gateway', 502);
      }));

      await expectLater(
        t.execute('query { x }'),
        throwsA(isA<GraphCashHttpException>()
            .having((e) => e.statusCode, 'statusCode', 502)
            .having((e) => e.body, 'body', 'bad gateway')),
      );
    });

    test('throws GraphCashProtocolException on malformed JSON', () async {
      final t = _transport(MockClient((_) async {
        return http.Response('not json', 200);
      }));

      await expectLater(
        t.execute('query { x }'),
        throwsA(isA<GraphCashProtocolException>()),
      );
    });

    test('throws GraphCashProtocolException on non-object JSON', () async {
      final t = _transport(MockClient((_) async => http.Response('[1,2]', 200)));

      await expectLater(
        t.execute('query { x }'),
        throwsA(isA<GraphCashProtocolException>()),
      );
    });

    test('returns empty map when data is absent but no errors', () async {
      final t = _transport(MockClient((_) async => _json({'data': null})));
      final data = await t.execute('query { x }');
      expect(data, isEmpty);
    });

    test('returns empty map when data is non-object', () async {
      final t = _transport(MockClient((_) async => _json({'data': 'oops'})));
      final data = await t.execute('query { x }');
      expect(data, isEmpty);
    });

    test('throws GraphCashNetworkException on SocketException', () async {
      final t = _transport(MockClient((_) async {
        throw const SocketException('no route');
      }));
      await expectLater(
        t.execute('query { x }'),
        throwsA(isA<GraphCashNetworkException>()),
      );
    });

    test('throws GraphCashNetworkException on HttpException', () async {
      final t = _transport(MockClient((_) async {
        throw const HttpException('closed');
      }));
      await expectLater(
        t.execute('query { x }'),
        throwsA(isA<GraphCashNetworkException>()),
      );
    });

    test('throws GraphCashNetworkException on http.ClientException', () async {
      final t = _transport(MockClient((_) async {
        throw http.ClientException('boom');
      }));
      await expectLater(
        t.execute('query { x }'),
        throwsA(isA<GraphCashNetworkException>()),
      );
    });

    test('throws GraphCashNetworkException on timeout', () async {
      final t = _transport(
        MockClient((_) async {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          return http.Response('{}', 200);
        }),
        timeout: const Duration(milliseconds: 10),
      );
      await expectLater(
        t.execute('query { x }'),
        throwsA(isA<GraphCashNetworkException>()),
      );
    });
  });

  group('HttpGraphCashTransport.subscribe', () {
    test('throws UnsupportedError', () {
      final t = _transport(MockClient((_) async => _json({'data': {}})));
      expect(() => t.subscribe('subscription { x }'), throwsUnsupportedError);
    });
  });

  group('HttpGraphCashTransport.dispose', () {
    test('is idempotent', () async {
      final client = MockClient((_) async => _json({'data': {}}));
      final t = HttpGraphCashTransport(
        client: client,
        logger: const SilentGraphCashLogger(),
      );
      await t.dispose();
      await t.dispose();
    });
  });
}
EOF

# -----------------------------------------------------------------------------
# 16. Tests — WS transport
# -----------------------------------------------------------------------------
cat > test/memo/api/graph_cash/ws_transport_test.dart <<'EOF'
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
EOF

# -----------------------------------------------------------------------------
# 17. Tests — client
# -----------------------------------------------------------------------------
cat > test/memo/api/graph_cash/graph_cash_client_test.dart <<'EOF'
import 'package:flutter_test/flutter_test.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_client.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_error.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_logger.dart';
import 'package:mahakka/memo/api/graph_cash/operations/queries.dart';

import 'helpers/fake_transport.dart';

GraphCashClient _client(FakeTransport t) => GraphCashClient(
      transport: t,
      logger: const SilentGraphCashLogger(),
    );

void main() {
  group('getTx', () {
    test('returns parsed Tx and passes hash variable', () async {
      final t = FakeTransport()
        ..nextResult = {
          'tx': {'hash': 'h1'},
        };
      final c = _client(t);

      final tx = await c.getTx('h1');
      expect(tx!.hash, 'h1');
      expect(t.calls.single['query'], GraphCashQueries.tx);
      expect(t.calls.single['variables'], {'hash': 'h1'});
    });

    test('returns null when data.tx is null', () async {
      final t = FakeTransport()..nextResult = {'tx': null};
      expect(await _client(t).getTx('h1'), isNull);
    });

    test('returns null when data.tx is not a map', () async {
      final t = FakeTransport()..nextResult = {'tx': 'oops'};
      expect(await _client(t).getTx('h1'), isNull);
    });

    test('propagates transport errors', () async {
      final t = ThrowingTransport(const GraphQLErrorException([]));
      await expectLater(
        _client(t).getTx('h1'),
        throwsA(isA<GraphQLErrorException>()),
      );
    });
  });

  group('getTxs', () {
    test('parses list', () async {
      final t = FakeTransport()
        ..nextResult = {
          'txs': [
            {'hash': 'a'},
            {'hash': 'b'},
          ],
        };
      final list = await _client(t).getTxs(['a', 'b']);
      expect(list.map((t) => t.hash), ['a', 'b']);
      expect(t.calls.single['variables'], {'hashes': ['a', 'b']});
    });

    test('returns empty list on null', () async {
      final t = FakeTransport()..nextResult = {'txs': null};
      expect(await _client(t).getTxs(['a']), isEmpty);
    });

    test('drops non-map elements', () async {
      final t = FakeTransport()
        ..nextResult = {
          'txs': [
            {'hash': 'a'},
            'bad',
            42,
          ],
        };
      expect((await _client(t).getTxs(['a'])).length, 1);
    });
  });

  group('getAddress / getAddresses', () {
    test('getAddress parses Lock', () async {
      final t = FakeTransport()
        ..nextResult = {
          'address': {'address': 'addr', 'profile': null},
        };
      final lock = await _client(t).getAddress('addr');
      expect(lock!.address, 'addr');
      expect(t.calls.single['variables'], {'address': 'addr'});
    });

    test('getAddress returns null for missing', () async {
      final t = FakeTransport()..nextResult = {'address': null};
      expect(await _client(t).getAddress('addr'), isNull);
    });

    test('getAddresses parses list', () async {
      final t = FakeTransport()
        ..nextResult = {
          'addresses': [
            {'address': 'a'},
            {'address': 'b'},
          ],
        };
      final list = await _client(t).getAddresses(['a', 'b']);
      expect(list.map((l) => l.address), ['a', 'b']);
    });
  });

  group('blocks', () {
    test('getBlock by hash', () async {
      final t = FakeTransport()
        ..nextResult = {
          'block': {'hash': 'bh', 'height': 1},
        };
      final b = await _client(t).getBlock('bh');
      expect(b!.hash, 'bh');
      expect(t.calls.single['variables'], {'hash': 'bh'});
    });

    test('getBlockByHeight', () async {
      final t = FakeTransport()
        ..nextResult = {
          'block_by_height': {'hash': 'bh', 'height': 7},
        };
      final b = await _client(t).getBlockByHeight(7);
      expect(b!.height, 7);
      expect(t.calls.single['variables'], {'height': 7});
    });

    test('getNewestBlock', () async {
      final t = FakeTransport()
        ..nextResult = {
          'block_newest': {'hash': 'n'},
        };
      final b = await _client(t).getNewestBlock();
      expect(b!.hash, 'n');
      expect(t.calls.single['query'], GraphCashQueries.blockNewest);
    });

    test('getBlocks passes optional args', () async {
      final t = FakeTransport()
        ..nextResult = {
          'blocks': [
            {'hash': 'x'},
          ],
        };
      await _client(t).getBlocks(newest: true, start: 10);
      expect(t.calls.single['variables'], {'newest': true, 'start': 10});
    });

    test('getBlocks omits null args', () async {
      final t = FakeTransport()..nextResult = {'blocks': []};
      await _client(t).getBlocks();
      expect(t.calls.single['variables'], isEmpty);
    });
  });

  group('profiles', () {
    test('getProfiles parses nested SetName/SetProfile/SetPic', () async {
      final t = FakeTransport()
        ..nextResult = {
          'profiles': [
            {
              'address': 'a',
              'name': {'name': 'Alice'},
              'profile': {'text': 'hi'},
              'pic': {'pic': 'https://i/x.png'},
            },
          ],
        };
      final profiles = await _client(t).getProfiles(['a']);
      expect(profiles.single.name, 'Alice');
      expect(profiles.single.profileText, 'hi');
      expect(profiles.single.pic, 'https://i/x.png');
    });

    test('getProfiles handles null name/profile/pic', () async {
      final t = FakeTransport()
        ..nextResult = {
          'profiles': [
            {
              'address': 'a',
              'name': null,
              'profile': null,
              'pic': null,
            },
          ],
        };
      final p = (await _client(t).getProfiles(['a'])).single;
      expect(p.name, isNull);
      expect(p.profileText, isNull);
      expect(p.pic, isNull);
    });

    test('getProfilesWithPosts uses the posts variant', () async {
      final t = FakeTransport()
        ..nextResult = {
          'profiles': [
            {
              'address': 'a',
              'posts': [
                {'tx_hash': 'p1', 'text': 't'},
              ],
            },
          ],
        };
      final p = (await _client(t).getProfilesWithPosts(['a'])).single;
      expect(p.posts!.single.txHash, 'p1');
      expect(t.calls.single['query'], GraphCashQueries.profilesWithPosts);
    });
  });

  group('posts', () {
    test('getPosts parses full fields', () async {
      final t = FakeTransport()
        ..nextResult = {
          'posts': [
            {
              'tx_hash': 'p1',
              'address': 'a1',
              'text': 'hello',
              'tx': {'seen': '2026-12-27T02:01:21.165990076-08:00'},
              'lock': {
                'profile': {
                  'name': {'name': 'Alice'},
                },
              },
              'likes': [
                {'address': 'l1', 'tip': 100},
              ],
              'parent': {'tx_hash': 'parent1'},
              'replies': [
                {'tx_hash': 'r1', 'text': 'reply', 'address': 'a2'},
              ],
              'room': {'name': 'lobby'},
            },
          ],
        };
      final p = (await _client(t).getPosts(['p1'])).single;
      expect(p.txHash, 'p1');
      expect(p.address, 'a1');
      expect(p.text, 'hello');
      expect(p.seen, isNotNull);
      expect(p.profileName, 'Alice');
      expect(p.likes!.single.tip, 100);
      expect(p.parentTxHash, 'parent1');
      expect(p.replies!.single.txHash, 'r1');
      expect(p.roomName, 'lobby');
    });

    test('getPosts handles all-null fields', () async {
      final t = FakeTransport()
        ..nextResult = {
          'posts': [
            {
              'tx_hash': 'p1',
              'text': null,
              'address': null,
              'tx': null,
              'lock': null,
              'likes': null,
              'parent': null,
              'replies': null,
              'room': null,
            },
          ],
        };
      final p = (await _client(t).getPosts(['p1'])).single;
      expect(p.txHash, 'p1');
      expect(p.seen, isNull);
      expect(p.profileName, isNull);
      expect(p.likes, isNull);
      expect(p.parentTxHash, isNull);
      expect(p.replies, isNull);
      expect(p.roomName, isNull);
    });

    test('getNewestPosts serializes start as UTC ISO-8601', () async {
      final t = FakeTransport()
        ..nextResult = {
          'posts_newest': [
            {'tx_hash': 'n1'},
          ],
        };
      final start = DateTime.utc(2026, 12, 26, 22, 57);
      await _client(t).getNewestPosts(
        start: start,
        tx: 'old',
        limit: 5,
      );
      expect(t.calls.single['variables'], {
        'start': start.toIso8601String(),
        'tx': 'old',
        'limit': 5,
      });
    });

    test('getNewestPosts omits null args', () async {
      final t = FakeTransport()..nextResult = {'posts_newest': []};
      await _client(t).getNewestPosts();
      expect(t.calls.single['variables'], isEmpty);
    });
  });

  group('getRoom', () {
    test('parses room with posts', () async {
      final t = FakeTransport()
        ..nextResult = {
          'room': {
            'name': 'lobby',
            'posts': [
              {'tx_hash': 'r1', 'text': 'hi'},
            ],
          },
        };
      final room = await _client(t).getRoom('lobby');
      expect(room!.name, 'lobby');
      expect(room.posts!.single.txHash, 'r1');
      expect(t.calls.single['variables'], {'name': 'lobby'});
    });

    test('returns null when room is null', () async {
      final t = FakeTransport()..nextResult = {'room': null};
      expect(await _client(t).getRoom('lobby'), isNull);
    });
  });

  group('dispose', () {
    test('delegates to transport', () async {
      final t = FakeTransport();
      await _client(t).dispose();
      expect(t.disposeCount, 1);
    });
  });
}
EOF

# -----------------------------------------------------------------------------
# 18. Tests — subscriptions
# -----------------------------------------------------------------------------
cat > test/memo/api/graph_cash/graph_cash_subscriptions_test.dart <<'EOF'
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

      expect(t.subscribeCalls.single['query'], GraphCashSubscriptions.posts);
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

      expect(t.subscribeCalls.single['query'], GraphCashSubscriptions.blocks);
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
EOF

# -----------------------------------------------------------------------------
# 19. Tests — models
# -----------------------------------------------------------------------------
cat > test/memo/api/graph_cash/models/models_test.dart <<'EOF'
import 'package:flutter_test/flutter_test.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_block.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_like.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_lock.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_post.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_profile.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_room.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_set_values.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_tx.dart';

void main() {
  group('SetName / SetProfile / SetPic', () {
    test('fromJson', () {
      expect(SetName.fromJson({'name': 'n'}).name, 'n');
      expect(SetName.fromJson({'name': null}).name, isNull);
      expect(SetProfile.fromJson({'text': 't'}).text, 't');
      expect(SetPic.fromJson({'pic': 'p'}).pic, 'p');
    });
  });

  group('GraphLike', () {
    test('fromJson', () {
      final l = GraphLike.fromJson({'address': 'a', 'tip': 5});
      expect(l.address, 'a');
      expect(l.tip, 5);
    });
    test('fromJson nulls', () {
      final l = GraphLike.fromJson({});
      expect(l.address, isNull);
      expect(l.tip, isNull);
    });
  });

  group('GraphTxInput', () {
    test('fromJson', () {
      final i = GraphTxInput.fromJson({'hash': 'h', 'index': 2});
      expect(i.hash, 'h');
      expect(i.index, 2);
    });
  });

  group('GraphTxOutput', () {
    test('fromJson flattens lock.address', () {
      final o = GraphTxOutput.fromJson({
        'amount': 100,
        'lock': {'address': 'a'},
      });
      expect(o.amount, 100);
      expect(o.address, 'a');
    });
    test('fromJson null lock', () {
      final o = GraphTxOutput.fromJson({'amount': 1, 'lock': null});
      expect(o.address, isNull);
    });
  });

  group('GraphTxBlock', () {
    test('fromJson parses timestamp', () {
      final b = GraphTxBlock.fromJson({
        'hash': 'h',
        'height': 1,
        'timestamp': '2026-12-27T02:01:21-08:00',
      });
      expect(b.hash, 'h');
      expect(b.height, 1);
      expect(b.timestamp, isNotNull);
    });
    test('fromJson nulls', () {
      final b = GraphTxBlock.fromJson({});
      expect(b.timestamp, isNull);
    });
  });

  group('GraphTx', () {
    test('fromJson parses lists and seen', () {
      final tx = GraphTx.fromJson({
        'hash': 'h',
        'raw': 'r',
        'inputs': [
          {'hash': 'a', 'index': 0},
        ],
        'outputs': [
          {'amount': 1, 'lock': {'address': 'x'}},
        ],
        'blocks': [
          {'hash': 'b', 'height': 2},
        ],
        'seen': '2026-12-27T02:01:21-08:00',
        'version': 2,
        'locktime': 0,
      });
      expect(tx.hash, 'h');
      expect(tx.raw, 'r');
      expect(tx.inputs!.length, 1);
      expect(tx.outputs!.single.address, 'x');
      expect(tx.blocks!.single.height, 2);
      expect(tx.seen, isNotNull);
      expect(tx.version, 2);
      expect(tx.locktime, 0);
    });

    test('fromJson tolerates null and bad elements', () {
      final tx = GraphTx.fromJson({
        'inputs': [null, 'bad', {'hash': 'a'}],
        'outputs': [42],
        'blocks': [true],
        'seen': 'not-a-date',
      });
      expect(tx.inputs!.length, 1);
      expect(tx.outputs, isEmpty);
      expect(tx.blocks, isEmpty);
      expect(tx.seen, isNull);
    });
  });

  group('GraphPost', () {
    test('fromJson full', () {
      final p = GraphPost.fromJson({
        'tx_hash': 'p1',
        'address': 'a1',
        'text': 'hi',
        'tx': {'seen': '2026-12-27T02:01:21-08:00'},
        'lock': {
          'profile': {
            'name': {'name': 'Alice'},
          },
        },
        'likes': [
          {'address': 'l', 'tip': 1},
        ],
        'parent': {'tx_hash': 'parent'},
        'replies': [
          {'tx_hash': 'r', 'text': 'x', 'address': 'a'},
        ],
        'room': {'name': 'lobby'},
      });
      expect(p.txHash, 'p1');
      expect(p.seen, isNotNull);
      expect(p.profileName, 'Alice');
      expect(p.likes!.length, 1);
      expect(p.parentTxHash, 'parent');
      expect(p.replies!.single.txHash, 'r');
      expect(p.roomName, 'lobby');
    });

    test('fromJson minimal (all nulls)', () {
      final p = GraphPost.fromJson({'tx_hash': 'p1'});
      expect(p.txHash, 'p1');
      expect(p.address, isNull);
      expect(p.seen, isNull);
      expect(p.profileName, isNull);
      expect(p.likes, isNull);
      expect(p.parentTxHash, isNull);
      expect(p.replies, isNull);
      expect(p.roomName, isNull);
    });

    test('fromJson tolerates bad nested shapes', () {
      final p = GraphPost.fromJson({
        'tx_hash': 'p1',
        'tx': 'not-a-map',
        'lock': 'nope',
        'likes': ['bad'],
        'replies': [42],
        'room': [],
        'parent': 1,
      });
      expect(p.txHash, 'p1');
      expect(p.seen, isNull);
      expect(p.profileName, isNull);
      expect(p.likes, isEmpty);
      expect(p.replies, isEmpty);
      expect(p.roomName, isNull);
      expect(p.parentTxHash, isNull);
    });
  });

  group('GraphProfile', () {
    test('fromJson', () {
      final p = GraphProfile.fromJson({
        'address': 'a',
        'name': {'name': 'n'},
        'profile': {'text': 't'},
        'pic': {'pic': 'p'},
        'posts': [
          {'tx_hash': 'x'},
        ],
      });
      expect(p.address, 'a');
      expect(p.name, 'n');
      expect(p.profileText, 't');
      expect(p.pic, 'p');
      expect(p.posts!.single.txHash, 'x');
    });

    test('fromJson nulls', () {
      final p = GraphProfile.fromJson({});
      expect(p.address, isNull);
      expect(p.name, isNull);
      expect(p.profileText, isNull);
      expect(p.pic, isNull);
      expect(p.posts, isNull);
    });
  });

  group('GraphBlock', () {
    test('fromJson', () {
      final b = GraphBlock.fromJson({
        'hash': 'h',
        'height': 1,
        'timestamp': '2026-12-27T02:01:21-08:00',
      });
      expect(b.hash, 'h');
      expect(b.height, 1);
      expect(b.timestamp, isNotNull);
    });
    test('fromJson nulls', () {
      final b = GraphBlock.fromJson({});
      expect(b.timestamp, isNull);
    });
  });

  group('GraphLock', () {
    test('fromJson with profile', () {
      final l = GraphLock.fromJson({
        'address': 'a',
        'profile': {
          'address': 'a',
          'name': {'name': 'n'},
        },
      });
      expect(l.address, 'a');
      expect(l.profile!.name, 'n');
    });
    test('fromJson null profile', () {
      final l = GraphLock.fromJson({'address': 'a', 'profile': null});
      expect(l.profile, isNull);
    });
  });

  group('GraphRoom', () {
    test('fromJson', () {
      final r = GraphRoom.fromJson({
        'name': 'lobby',
        'posts': [
          {'tx_hash': 'p'},
        ],
      });
      expect(r.name, 'lobby');
      expect(r.posts!.single.txHash, 'p');
    });
  });
}
EOF

# -----------------------------------------------------------------------------
# 20. Tests — mappers
# -----------------------------------------------------------------------------
cat > test/memo/api/graph_cash/mappers/mappers_test.dart <<'EOF'
import 'package:flutter_test/flutter_test.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_like.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_post.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_profile.dart';
import 'package:mahakka/memo/api/mappers/graph_post_to_memo_model_post.dart';
import 'package:mahakka/memo/api/mappers/graph_profile_to_memo_model_creator.dart';
import 'package:mahakka/memo/model/memo_model_creator.dart';

void main() {
  group('GraphPostToMemoModelPost', () {
    const mapper = GraphPostToMemoModelPost();

    test('maps a plain post with no media', () {
      final post = GraphPost(
        txHash: 'tx1',
        address: 'addr1',
        text: 'hello world',
        seen: DateTime.utc(2026, 1, 1),
        likes: const [],
        replies: const [],
      );
      final out = mapper.map(post);
      expect(out.id, 'tx1');
      expect(out.text, 'hello world');
      expect(out.creatorId, 'addr1');
      expect(out.imgurUrl, isNull);
      expect(out.youtubeId, isNull);
      expect(out.imageUrl, isNull);
      expect(out.videoUrl, isNull);
      expect(out.ipfsCid, isNull);
      expect(out.likeCounter, 0);
      expect(out.replyCounter, 0);
      expect(out.createdDateTime, DateTime.utc(2026, 1, 1));
      expect(out.created, '2026-01-01T00:00:00.000Z');
    });

    test('extracts imgur url', () {
      final post = GraphPost(
        txHash: 'tx',
        text: 'look https://i.imgur.com/abc.png',
        seen: DateTime.utc(2026),
      );
      final out = mapper.map(post);
      expect(out.imgurUrl, contains('imgur'));
      expect(out.imageUrl, contains('imgur'));
      expect(out.text, 'look');
    });

    test('extracts youtube id from youtu.be', () {
      final post = GraphPost(
        txHash: 'tx',
        text: 'watch https://youtu.be/abc123',
        seen: DateTime.utc(2026),
      );
      expect(mapper.map(post).youtubeId, 'abc123');
    });

    test('extracts youtube id from watch?v=', () {
      final post = GraphPost(
        txHash: 'tx',
        text: 'watch https://www.youtube.com/watch?v=xyz',
        seen: DateTime.utc(2026),
      );
      expect(mapper.map(post).youtubeId, 'xyz');
    });

    test('extracts odysee url', () {
      final post = GraphPost(
        txHash: 'tx',
        text: 'video https://odysee.com/@chan:9/foo:1',
        seen: DateTime.utc(2026),
      );
      expect(mapper.map(post).videoUrl, contains('odysee'));
    });

    test('extracts ipfs cid', () {
      final post = GraphPost(
        txHash: 'tx',
        text: 'cid bafybeigh2vft3jm2x4vyf2z6nxy4vyf2z6nxy4vyf2z6nxy4vyf2z6nxy4',
        seen: DateTime.utc(2026),
      );
      expect(mapper.map(post).ipfsCid, isNotNull);
    });

    test('extracts tags and topic', () {
      final post = GraphPost(
        txHash: 'tx',
        text: 'hi @alice #bch #memo',
        seen: DateTime.utc(2026),
      );
      final out = mapper.map(post);
      expect(out.tagIds, containsAll(['#bch', '#memo']));
      expect(out.topicId, '@alice');
      expect(out.text, 'hi');
    });

    test('handles null text and seen', () {
      final post = GraphPost(txHash: 'tx', address: 'a');
      final out = mapper.map(post);
      expect(out.text, '');
      expect(out.created, isNull);
      expect(out.createdDateTime, isNull);
      expect(out.creatorId, 'a');
    });

    test('like and reply counters come from list lengths', () {
      final post = GraphPost(
        txHash: 'tx',
        likes: const [GraphLike(), GraphLike(), GraphLike()],
        replies: const [GraphPost()],
      );
      final out = mapper.map(post);
      expect(out.likeCounter, 3);
      expect(out.replyCounter, 1);
    });
  });

  group('GraphProfileToMemoModelCreator', () {
    const mapper = GraphProfileToMemoModelCreator();

    test('creates new creator from profile', () {
      final p = const GraphProfile(
        address: 'a',
        name: 'Alice',
        profileText: 'hi',
        pic: 'https://i/x.png',
      );
      final c = mapper.map(p);
      expect(c.id, 'a');
      expect(c.name, 'Alice');
      expect(c.profileText, 'hi');
      expect(c.profileImgurUrl, 'https://i/x.png');
    });

    test('preserves existing fields when profile is empty', () {
      final existing = MemoModelCreator(
        id: 'a',
        name: 'Old',
        profileText: 'old text',
        profileImgurUrl: 'old.png',
      );
      final c = mapper.map(const GraphProfile(address: 'a'), existing: existing);
      expect(identical(c, existing), isTrue);
      expect(c.name, 'Old');
      expect(c.profileText, 'old text');
      expect(c.profileImgurUrl, 'old.png');
    });

    test('overwrites existing fields when profile provides new values', () {
      final existing = MemoModelCreator(id: 'a', name: 'Old');
      final c = mapper.map(
        const GraphProfile(address: 'a', name: 'New'),
        existing: existing,
      );
      expect(c.name, 'New');
    });

    test('treats "null" pic as absent', () {
      final c = mapper.map(const GraphProfile(address: 'a', pic: 'null'));
      expect(c.profileImgurUrl, isNull);
    });

    test('trims whitespace on name/text/pic', () {
      final c = mapper.map(
        const GraphProfile(
          address: 'a',
          name: '  Alice  ',
          profileText: '  hi  ',
          pic: '  http://x  ',
        ),
      );
      expect(c.name, 'Alice');
      expect(c.profileText, 'hi');
      expect(c.profileImgurUrl, 'http://x');
    });

    test('missing address produces empty id', () {
      final c = mapper.map(const GraphProfile());
      expect(c.id, '');
    });
  });
}
EOF

# -----------------------------------------------------------------------------
# 21. Tests — scraper
# -----------------------------------------------------------------------------
cat > test/memo/api/graph_cash/scraper/memo_creator_scraper_test.dart <<'EOF'
import 'package:flutter_test/flutter_test.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_client.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_error.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_logger.dart';
import 'package:mahakka/memo/model/memo_model_creator.dart';
import 'package:mahakka/memo/scraper/memo_creator_scraper.dart';

import '../helpers/fake_transport.dart';

MemoCreatorScraper _scraper(FakeTransport t) {
  final client = GraphCashClient(
    transport: t,
    logger: const SilentGraphCashLogger(),
  );
  return MemoCreatorScraper(
    graphClient: client,
    logger: const SilentGraphCashLogger(),
  );
}

void main() {
  group('fetchCreatorDetails', () {
    test('populates name, profileText, pic from Graph.cash', () async {
      final t = FakeTransport()
        ..nextResult = {
          'profiles': [
            {
              'address': 'addr1',
              'name': {'name': 'Alice'},
              'profile': {'text': 'bio'},
              'pic': {'pic': 'https://i/x.png'},
            },
          ],
        };
      final scraper = _scraper(t);
      final creator = MemoModelCreator(id: 'addr1', name: 'placeholder');

      final out = await scraper.fetchCreatorDetails(creator);

      expect(out.name, 'Alice');
      expect(out.profileText, 'bio');
      expect(out.profileImgurUrl, 'https://i/x.png');
    });

    test('returns unchanged when profile list is empty', () async {
      final t = FakeTransport()..nextResult = {'profiles': []};
      final scraper = _scraper(t);
      final creator = MemoModelCreator(id: 'addr1', name: 'placeholder');

      final out = await scraper.fetchCreatorDetails(creator);
      expect(out.name, 'placeholder');
    });

    test('returns unchanged on Graph.cash error', () async {
      final t = ThrowingTransport(
        const GraphQLErrorException([
          {'message': 'boom'},
        ]),
      );
      final scraper = _scraper(t);
      final creator = MemoModelCreator(id: 'addr1', name: 'placeholder');

      final out = await scraper.fetchCreatorDetails(creator);
      expect(out.name, 'placeholder');
    });

    test('returns unchanged when id is empty', () async {
      final t = FakeTransport();
      final scraper = _scraper(t);
      final creator = MemoModelCreator(id: '', name: 'placeholder');

      final out = await scraper.fetchCreatorDetails(creator);
      expect(out.name, 'placeholder');
      expect(t.calls, isEmpty);
    });
  });
}
EOF

# -----------------------------------------------------------------------------
# 22. Tests — integration
# -----------------------------------------------------------------------------
cat > test/memo/api/graph_cash/integration/live_endpoint_test.dart <<'EOF'
@Tags(['integration'])
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_client.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_error.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_logger.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_subscriptions.dart';
import 'package:mahakka/memo/api/graph_cash/transport/http_transport.dart';
import 'package:mahakka/memo/api/graph_cash/transport/ws_transport.dart';

void main() {
  const String testAddress = '1DKeafRScaQNn5co8Aa9s43P4d59J5bk7J';

  GraphCashClient client() => GraphCashClient(
        transport: HttpGraphCashTransport(
          logger: const SilentGraphCashLogger(),
        ),
        logger: const SilentGraphCashLogger(),
      );

  test('getProfiles returns a profile for a known address', () async {
    final c = client();
    try {
      final profiles = await c.getProfiles([testAddress]);
      expect(profiles, isNotEmpty);
      expect(profiles.first.address, testAddress);
    } finally {
      await c.dispose();
    }
  });

  test('getNewestPosts returns recent posts', () async {
    final c = client();
    try {
      final posts = await c.getNewestPosts(limit: 1);
      expect(posts, isA<List>());
    } finally {
      await c.dispose();
    }
  });

  test('getNewestBlock returns a block', () async {
    final c = client();
    try {
      final block = await c.getNewestBlock();
      expect(block, isNotNull);
    } finally {
      await c.dispose();
    }
  });

  test('subscribePosts emits a post then cancels cleanly', () async {
    final subs = GraphCashSubscriptions(
      transport: WsGraphCashTransport(
        logger: const SilentGraphCashLogger(),
      ),
      logger: const SilentGraphCashLogger(),
    );
    final completer = Completer<void>();
    final sub = subs.subscribePosts(hashes: []).listen(
          (post) {
            expect(post.txHash, isNotNull);
            if (!completer.isCompleted) completer.complete();
          },
          onError: (Object e) {
            if (!completer.isCompleted) completer.completeError(e);
          },
        );
    try {
      await completer.future.timeout(const Duration(seconds: 60));
    } on GraphCashException catch (e) {
      fail('Subscription failed: $e');
    } finally {
      await sub.cancel();
      await subs.dispose();
    }
  }, timeout: const Timeout(Duration(seconds: 90)));
}
EOF

# -----------------------------------------------------------------------------
# 23. Test tags config
# -----------------------------------------------------------------------------
cat > dart_test.yaml <<'EOF'
tags:
  integration:
    timeout: 90s
EOF

# -----------------------------------------------------------------------------
# 24. Assumptions doc
# -----------------------------------------------------------------------------
cat > ASSUMPTIONS.md <<'EOF'
# Refactor assumptions

Where the Graph.cash docs were silent, we made the following choices.
Adjust the `queryFields` getters if the live server rejects any projection.

## Confirmed by docs
- `Profile.name` -> `SetName { name }`; `Profile.profile` -> `SetProfile { text }`;
  `Profile.pic` -> `SetPic { pic }`.
- `Post.tx_hash`, `Post.address`, `Post.text`, `Post.tx { seen }`,
  `Post.lock { profile { name { name } } }`, `Post.likes { address tip }`,
  `Post.parent`, `Post.replies`, `Post.room { name }`.
- `Tx.hash raw inputs outputs blocks seen version locktime`;
  `TxOutput { amount lock { address } }`.
- `Block.hash height timestamp`.
- `Lock.address profile txs(...)`.
- `Room.name posts(start) followers(start)`.
- `posts_newest(start: Date, tx: Hash, limit: Uint32)`.
- `graphql-transport-ws` sub-protocol, 60 s idle close, ping/pong.

## Assumed (verify against live server)
- `TxBlock` fields = `hash height timestamp`. If the server rejects the
  `Tx.blocks` projection, narrow `GraphTxBlock.queryFields` to `hash`.
- `Follow` and `RoomFollow` shapes are not documented; we do NOT project
  them in any query.
- `Block.txs` shape is not documented; we do NOT project `txs` on `Block`.
- `posts_newest` `start` is serialized as UTC ISO-8601.
- `MemoModelPost.createdDateTime` is populated from `Post.tx.seen`.
EOF

echo ""
echo "Done. Files created."
echo ""
echo "Next steps:"
echo "  1. Delete legacy files:"
echo "       lib/memo/api/graph_client.dart"
echo "       lib/memo/api/graph_query_builder.dart"
echo "       lib/memo/api/graph_models.dart"
echo "       lib/memo/api/graph_service.dart"
echo "       lib/memo/api/graph_cash_client.dart   (old one)"
echo "  2. flutter pub get"
echo "  3. flutter test"
echo "  4. flutter test --tags integration   (live smoke tests)"