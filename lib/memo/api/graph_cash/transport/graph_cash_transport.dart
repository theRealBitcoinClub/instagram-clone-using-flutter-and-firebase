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
