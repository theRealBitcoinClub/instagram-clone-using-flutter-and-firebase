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
