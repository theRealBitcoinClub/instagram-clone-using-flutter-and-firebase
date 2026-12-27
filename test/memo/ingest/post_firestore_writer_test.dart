import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mahakka/config.dart';
import 'package:mahakka/memo/ingest/ingest_exceptions.dart';
import 'package:mahakka/memo/ingest/post_firestore_writer.dart';
import 'package:mahakka/memo/model/memo_model_post.dart';

void main() {
  late FakeFirebaseFirestore firestore;
  late PostFirestoreWriter writer;

  setUp(() {
    firestore = FakeFirebaseFirestore();
    writer = PostFirestoreWriter(
      firestore: firestore,
      sleep: (d) async {},
    );
  });

  test('writes doc with id = tx_hash and merge: true', () async {
    final post = MemoModelPost(
      id: 'tx1',
      text: 'hello',
      creatorId: 'addr',
      topicId: '@bch',
      tagIds: const ['#bch'],
    );

    await writer.write(post);

    final doc = await firestore
        .collection(FirestoreCollections.posts)
        .doc('tx1')
        .get();
    expect(doc.exists, isTrue);
    expect(doc.data()!['text'], 'hello');
    expect(doc.data()!['topicId'], '@bch');
  });

  test('upsert is idempotent (merge)', () async {
    final post = MemoModelPost(id: 'tx1', text: 'first', creatorId: 'a');
    await writer.write(post);

    final updated = MemoModelPost(id: 'tx1', text: 'second', creatorId: 'a');
    await writer.write(updated);

    final snapshot = await firestore
        .collection(FirestoreCollections.posts)
        .doc('tx1')
        .get();
    expect(snapshot.data()!['text'], 'second');
    expect(
      (await firestore.collection(FirestoreCollections.posts).get())
          .docs
          .length,
      1,
    );
  });

  test('rejects post with no id', () async {
    final post = MemoModelPost(id: null, text: 'x', creatorId: 'a');
    await expectLater(
      writer.write(post),
      throwsA(isA<GraphCashIngestException>()),
    );
  });

  test('rejects post with empty id', () async {
    final post = MemoModelPost(id: '', text: 'x', creatorId: 'a');
    await expectLater(
      writer.write(post),
      throwsA(isA<GraphCashIngestException>()),
    );
  });
}
