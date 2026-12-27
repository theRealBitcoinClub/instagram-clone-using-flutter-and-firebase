/// Outcome of an ingest attempt for one [GraphPost].
class IngestResult {
  const IngestResult._(this.status, {this.txHash, this.error});

  final IngestStatus status;
  final String? txHash;
  final Object? error;

  factory IngestResult.written(String txHash) =>
      IngestResult._(IngestStatus.written, txHash: txHash);

  factory IngestResult.skipped(String txHash) =>
      IngestResult._(IngestStatus.skipped, txHash: txHash);

  factory IngestResult.failed(String txHash, Object error) =>
      IngestResult._(IngestStatus.failed, txHash: txHash, error: error);

  bool get isWritten => status == IngestStatus.written;
  bool get isSkipped => status == IngestStatus.skipped;
  bool get isFailed => status == IngestStatus.failed;
}

enum IngestStatus { written, skipped, failed }
