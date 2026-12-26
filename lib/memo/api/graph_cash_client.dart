// lib/memo/api/graph_cash_client.dart
//
// Minimal client for the Graph.cash GraphQL API.
// Docs: https://graph.cash/graphql  (POST for queries/mutations,
// WebSocket for subscriptions using the graphql-transport-ws protocol).
//
// Requires in pubspec.yaml:
//   dependencies:
//     http: ^1.1.0

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

const String _logPrefix = "GraphCashClient ";

void _logInfo(String message) => print('$_logPrefix INFO: $message');
void _logWarning(String message) => print('$_logPrefix WARNING: $message');
void _logError(String message, [dynamic error, StackTrace? stackTrace]) {
  print('$_logPrefix ERROR: $message');
  if (error != null) print('$_logPrefix   Error: $error');
  if (stackTrace != null) print('$_logPrefix   StackTrace: $stackTrace');
}

/// Thrown when the Graph.cash API responds with a GraphQL `errors` array.
class GraphQLErrorException implements Exception {
  final dynamic errors;
  GraphQLErrorException(this.errors);

  @override
  String toString() => "GraphQLErrorException: $errors";
}

/// Parsed representation of the Graph.cash `Profile` type (subset we need).
class GraphProfile {
  final String? address;
  final String? name;
  final String? profileText;
  final String? pic;

  const GraphProfile({
    this.address,
    this.name,
    this.profileText,
    this.pic,
  });

  factory GraphProfile.fromJson(Map<String, dynamic> json) {
    String? readField(String? key, String? subKey) {
      if (key == null) return null;
      final dynamic node = json[key];
      if (node is Map<String, dynamic>) return node[subKey]?.toString();
      return null;
    }

    return GraphProfile(
      address: json["address"]?.toString(),
      name: readField("name", "name"),
      profileText: readField("profile", "text"),
      pic: readField("pic", "pic"),
    );
  }

  @override
  String toString() =>
      "GraphProfile(address: $address, name: $name, profileText: $profileText, pic: $pic)";
}

/// Client for the Graph.cash GraphQL API.
class GraphCashClient {
  /// Endpoint that accepts POST requests with JSON body: {query, variables}.
  static const String httpEndpoint = "https://graph.cash/graphql";

  /// WebSocket endpoint (for future subscription support).
  static const String wsEndpoint = "wss://graph.cash/graphql";

  final http.Client _client;
  final Duration timeout;

  GraphCashClient({
    http.Client? client,
    this.timeout = const Duration(seconds: 30),
  }) : _client = client ?? http.Client();

  /// Executes an arbitrary GraphQL query and returns the raw `data` map.
  ///
  /// Mirrors the JavaScript example from the docs:
  ///   - POST JSON {query, variables}
  ///   - log/throw on `errors`
  ///   - return `data`
  Future<Map<String, dynamic>> query(
      String query, {
        Map<String, dynamic>? variables,
      }) async {
    final http.Response response;
    try {
      response = await _client
          .post(
        Uri.parse(httpEndpoint),
        headers: const {"Content-Type": "application/json"},
        body: jsonEncode({"query": query, "variables": variables ?? {}}),
      )
          .timeout(timeout);
    } on SocketException catch (e, s) {
      _logError("Graph.cash network error", e, s);
      rethrow;
    } on TimeoutException catch (e, s) {
      _logError("Graph.cash request timed out after ${timeout.inSeconds}s", e, s);
      rethrow;
    } on HttpException catch (e, s) {
      _logError("Graph.cash HTTP error", e, s);
      rethrow;
    }

    if (response.statusCode != 200) {
      _logError("Graph.cash returned HTTP ${response.statusCode}: ${response.body}");
      throw HttpException(
        "Graph.cash request failed with status ${response.statusCode}",
        uri: Uri.parse(httpEndpoint),
      );
    }

    final dynamic decoded = jsonDecode(response.body);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException(
        "Unexpected Graph.cash response: expected a JSON object",
      );
    }

    final Map<String, dynamic> json = decoded;

    if (json["errors"] != null) {
      final dynamic errors = json["errors"];
      _logError("Graph.cash returned GraphQL errors: $errors");
      throw GraphQLErrorException(errors);
    }

    final dynamic data = json["data"];
    if (data is! Map<String, dynamic>) return <String, dynamic>{};
    return data;
  }

  /// Fetches profile data (name, profile text, pic) for a list of addresses.
  ///
  /// Uses the `profiles(addresses: [...])` query from the Graph docs.
  Future<List<GraphProfile>> getProfiles(List<String> addresses) async {
    const String gql = r"""
      query Profiles($addresses: [Address!]) {
        profiles(addresses: $addresses) {
          address
          name { name }
          profile { text }
          pic { pic }
        }
      }
    """;

    final Map<String, dynamic> data = await query(
      gql,
      variables: {"addresses": addresses},
    );

    final dynamic rawProfiles = data["profiles"];
    if (rawProfiles is! List) return const <GraphProfile>[];

    return rawProfiles
        .whereType<Map<String, dynamic>>()
        .map(GraphProfile.fromJson)
        .toList();
  }

  void dispose() {
    _client.close();
  }
}