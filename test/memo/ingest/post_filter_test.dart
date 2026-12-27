import 'package:flutter_test/flutter_test.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_post.dart';
import 'package:mahakka/memo/ingest/post_filter.dart';

void main() {
  const filter = PostFilter();

  test('passes when text has a hashtag', () {
    final p = GraphPost(txHash: 't', text: 'hello #bch world');
    expect(filter.passes(p), isTrue);
  });

  test('passes when text has an @topic', () {
    final p = GraphPost(txHash: 't', text: 'hello @alice');
    expect(filter.passes(p), isTrue);
  });

  test('passes when room is set (no tag, no @topic)', () {
    final p = GraphPost(txHash: 't', text: 'plain text', roomName: 'bch');
    expect(filter.passes(p), isTrue);
  });

  test('fails on plain text with no tag, no topic, no room', () {
    final p = GraphPost(txHash: 't', text: 'just words');
    expect(filter.passes(p), isFalse);
  });

  test('fails on null text and null room', () {
    final p = GraphPost(txHash: 't');
    expect(filter.passes(p), isFalse);
  });

  test('fails on empty text and empty room', () {
    final p = GraphPost(txHash: 't', text: '', roomName: '');
    expect(filter.passes(p), isFalse);
  });

  test('passes on hashtag-only text', () {
    final p = GraphPost(txHash: 't', text: '#bch');
    expect(filter.passes(p), isTrue);
  });

  test('passes on topic-only text', () {
    final p = GraphPost(txHash: 't', text: '@alice');
    expect(filter.passes(p), isTrue);
  });
}
