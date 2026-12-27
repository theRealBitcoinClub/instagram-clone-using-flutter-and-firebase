import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mahakka/config.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_post.dart';
import 'package:mahakka/memo/ingest/post_firestore_writer.dart';
import 'package:mahakka/memo/ingest/post_ingest_service.dart';
import 'package:mahakka/memo/model/memo_model_post.dart';

void main() {
  late FakeFirebaseFirestore firestore;
  late PostIngestService service;

  setUp(() {
    firestore = FakeFirebaseFirestore();
    service = PostIngestService(
      writer: PostFirestoreWriter(firestore: firestore, sleep: (_) async {}),
    );
  });

  test('writes a post that passes the filter', () async {
    final post = GraphPost(
      txHash: 'tx1',
      address: 'addr1',
      text: 'hello #bch',
      roomName: null,
    );
    final result = await service.ingest(post);
    expect(result.isWritten, isTrue);
    expect(result.txHash, 'tx1');

    final doc = await firestore
        .collection(FirestoreCollections.posts)
        .doc('tx1')
        .get();
    expect(doc.exists, isTrue);
    expect(doc.data()!['topicId'], '');
    expect(doc.data()!['tagIds'], ['#bch']);
  });

  test('skips a post that fails the filter', () async {
    final post = GraphPost(txHash: 'tx2', text: 'no tags here');
    final result = await service.ingest(post);
    expect(result.isSkipped, isTrue);

    final doc = await firestore
        .collection(FirestoreCollections.posts)
        .doc('tx2')
        .get();
    expect(doc.exists, isFalse);
  });

  test('room wins over @topic in the topicId', () async {
    final post = GraphPost(
      txHash: 'tx3',
      text: 'hi @alice #bch',
      roomName: 'bch',
    );
    await service.ingest(post);

    final doc = await firestore
        .collection(FirestoreCollections.posts)
        .doc('tx3')
        .get();
    expect(doc.data()!['topicId'], '@bch');
  });

  test('failed write returns failed status with error', () async {
    final post = GraphPost(txHash: 'tx4', text: 'hi #bch');
    final failing = _AlwaysFailWriter();
    final s = PostIngestService(writer: failing);

    final result = await s.ingest(post);
    expect(result.isFailed, isTrue);
    expect(result.error, isNotNull);
  });
}

class _AlwaysFailWriter extends PostFirestoreWriter {
  _AlwaysFailWriter()
      : super(
          firestore: FakeFirebaseFirestore(),
          maxAttempts: 1,
          sleep: (_) async {},
        );

  @override
  Future<void> write(MemoModelPost post) => Future.error(Exception('boom'));
}
