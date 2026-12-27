import 'package:flutter_test/flutter_test.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_post.dart';
import 'package:mahakka/memo/ingest/topic_resolver.dart';

void main() {
  const resolver = TopicResolver();

  test('room wins over first @topic', () {
    final p = GraphPost(txHash: 't', text: 'hi @alice', roomName: 'bch');
    final r = resolver.resolve(p);
    expect(r.topicId, '@bch');
  });

  test('no room, single @topic', () {
    final p = GraphPost(txHash: 't', text: 'hi @alice');
    final r = resolver.resolve(p);
    expect(r.topicId, '@alice');
  });

  test('no room, multiple @topic: first wins, later stay in text', () {
    final p = GraphPost(txHash: 't', text: 'hi @alice and @bob');
    final r = resolver.resolve(p);
    expect(r.topicId, '@alice');
    expect(r.cleanText, contains('@bob'));
  });

  test('no room, no topic', () {
    final p = GraphPost(txHash: 't', text: 'hi #bch');
    final r = resolver.resolve(p);
    expect(r.topicId, '');
  });

  test('tagIds preserve # and case', () {
    final p = GraphPost(txHash: 't', text: 'hi #BCH #memo');
    final r = resolver.resolve(p);
    expect(r.tagIds, containsAll(['#BCH', '#memo']));
  });

  test('cleanText strips tags, topic, urls and collapses whitespace', () {
    final p = GraphPost(
      txHash: 't',
      text: 'see https://i.imgur.com/x.png @alice hello #bch   world',
    );
    final r = resolver.resolve(p);
    expect(r.cleanText, 'see hello world');
    expect(r.urls, contains('https://i.imgur.com/x.png'));
  });

  test('room absent from text does not corrupt text', () {
    final p = GraphPost(txHash: 't', text: 'hello world', roomName: 'bch');
    final r = resolver.resolve(p);
    expect(r.topicId, '@bch');
    expect(r.cleanText, 'hello world');
  });

  test('empty text yields empty pieces', () {
    final p = GraphPost(txHash: 't');
    final r = resolver.resolve(p);
    expect(r.topicId, '');
    expect(r.tagIds, isEmpty);
    expect(r.cleanText, '');
    expect(r.urls, isEmpty);
  });
}
