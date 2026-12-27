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
