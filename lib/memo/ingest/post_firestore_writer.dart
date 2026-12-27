import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:mahakka/config.dart';
import 'package:mahakka/memo/ingest/ingest_exceptions.dart';
import 'package:mahakka/memo/model/memo_model_post.dart';

/// Persists a [MemoModelPost] to Firestore with upsert semantics.
///
/// Document ID = post.id (the tx_hash). Writes use set(..., merge: true) so
/// re-ingesting the same post is idempotent.
///
/// Retries: up to maxAttempts attempts on any Firestore exception, with an
/// exponential backoff starting at initialBackoff. After the last failure the
/// last exception is wrapped in GraphCashIngestException and thrown.
class PostFirestoreWriter {
  PostFirestoreWriter({
    required FirebaseFirestore firestore,
    String collectionName = FirestoreCollections.posts,
    int maxAttempts = 3,
    Duration initialBackoff = const Duration(milliseconds: 200),
    Future<void> Function(Duration)? sleep,
  })  : _firestore = firestore,
        _collectionName = collectionName,
        _maxAttempts = maxAttempts,
        _initialBackoff = initialBackoff,
        _sleep = sleep ?? Future<void>.delayed;

  final FirebaseFirestore _firestore;
  final String _collectionName;
  final int _maxAttempts;
  final Duration _initialBackoff;
  final Future<void> Function(Duration) _sleep;

  Future<void> write(MemoModelPost post) async {
    final id = post.id;
    if (id == null || id.isEmpty) {
      throw const GraphCashIngestException(
        'Post has no id; cannot write to Firestore',
      );
    }

    final docRef = _firestore.collection(_collectionName).doc(id);
    final data = post.toJson();

    Object? lastError;
    var delay = _initialBackoff;

    for (var attempt = 1; attempt <= _maxAttempts; attempt++) {
      try {
        await docRef.set(data, SetOptions(merge: true));
        return;
      } catch (e) {
        lastError = e;
        if (attempt < _maxAttempts) {
          await _sleep(delay);
          delay = delay * 2;
        }
      }
    }

    throw GraphCashIngestException(
      'Failed to write post $id after $_maxAttempts attempts',
      cause: lastError,
    );
  }
}
