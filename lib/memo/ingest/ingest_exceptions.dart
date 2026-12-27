/// Thrown by [PostFirestoreWriter] when a Firestore write fails after retries.
class GraphCashIngestException implements Exception {
  const GraphCashIngestException(this.message, {this.cause});
  final String message;
  final Object? cause;

  @override
  String toString() => 'GraphCashIngestException: $message';
}
