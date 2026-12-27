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
