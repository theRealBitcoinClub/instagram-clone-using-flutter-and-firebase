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
