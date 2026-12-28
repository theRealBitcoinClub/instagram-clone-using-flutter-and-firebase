import 'package:flutter_test/flutter_test.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_like.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_post.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_profile.dart';
import 'package:mahakka/memo/api/mappers/graph_post_to_memo_model_post.dart';
import 'package:mahakka/memo/api/mappers/graph_profile_to_memo_model_creator.dart';
import 'package:mahakka/memo/model/memo_model_creator.dart';

void main() {
  group('GraphPostToMemoModelPost', () {
    const mapper = GraphPostToMemoModelPost();

    test('maps a plain post with no media', () {
      final post = GraphPost(
        txHash: 'tx1',
        address: 'addr1',
        text: 'hello world',
        seen: DateTime.utc(2026, 1, 1),
        likes: const [],
        replies: const [],
      );
      final out = mapper.map(post);
      expect(out.id, 'tx1');
      expect(out.text, 'hello world');
      expect(out.creatorId, 'addr1');
      expect(out.imgurUrl, isNull);
      expect(out.youtubeId, isNull);
      expect(out.imageUrl, isNull);
      expect(out.videoUrl, isNull);
      expect(out.ipfsCid, isNull);
      expect(out.likeCounter, 0);
      expect(out.replyCounter, 0);
      expect(out.createdDateTime, DateTime.utc(2026, 1, 1));
      expect(out.created, '2026-01-01T00:00:00.000Z');
    });

    test('extracts imgur url', () {
      final post = GraphPost(
        txHash: 'tx',
        text: 'look https://i.imgur.com/abc.png',
        seen: DateTime.utc(2026),
      );
      final out = mapper.map(post);
      expect(out.imgurUrl, contains('imgur'));
      expect(out.imageUrl, contains('imgur'));
      expect(out.text, 'look');
    });

    group('youtubeId extraction', () {
      const validId = 'dQw4w9WgXcQ'; // exactly 11 chars

      test('extracts youtube id from youtu.be with 11-char id', () {
        final post = GraphPost(
          txHash: 'tx',
          text: 'watch https://youtu.be/$validId',
          seen: DateTime.utc(2026),
        );
        expect(mapper.map(post).youtubeId, validId);
      });

      test('extracts youtube id from watch?v= with 11-char id', () {
        final post = GraphPost(
          txHash: 'tx',
          text: 'watch https://www.youtube.com/watch?v=$validId',
          seen: DateTime.utc(2026),
        );
        expect(mapper.map(post).youtubeId, validId);
      });

      test('rejects youtube id that is one character too short (10 chars)', () {
        final post = GraphPost(
          txHash: 'tx',
          text: 'watch https://youtu.be/dQw4w9WgXc', // 10 chars
          seen: DateTime.utc(2026),
        );
        expect(mapper.map(post).youtubeId, isNull);
      });

      test('rejects youtube id that is one character too long (12 chars)', () {
        final post = GraphPost(
          txHash: 'tx',
          text: 'watch https://youtu.be/dQw4w9WgXcQQ', // 12 chars
          seen: DateTime.utc(2026),
        );
        expect(mapper.map(post).youtubeId, isNull);
      });

      test('rejects short synthetic id from youtu.be (abc123)', () {
        final post = GraphPost(
          txHash: 'tx',
          text: 'watch https://youtu.be/abc123',
          seen: DateTime.utc(2026),
        );
        expect(mapper.map(post).youtubeId, isNull);
      });

      test('rejects short synthetic id from watch?v= (xyz)', () {
        final post = GraphPost(
          txHash: 'tx',
          text: 'watch https://www.youtube.com/watch?v=xyz',
          seen: DateTime.utc(2026),
        );
        expect(mapper.map(post).youtubeId, isNull);
      });
    });

    test('extracts odysee url', () {
      final post = GraphPost(
        txHash: 'tx',
        text: 'video https://odysee.com/@chan:9/foo:1',
        seen: DateTime.utc(2026),
      );
      expect(mapper.map(post).videoUrl, contains('odysee'));
    });

    test('extracts ipfs cid', () {
      final post = GraphPost(
        txHash: 'tx',
        text: 'cid bafybeigh2vft3jm2x4vyf2z6nxy4vyf2z6nxy4vyf2z6nxy4vyf2z6nxy4',
        seen: DateTime.utc(2026),
      );
      expect(mapper.map(post).ipfsCid, isNotNull);
    });

    test('extracts tags and topic', () {
      final post = GraphPost(
        txHash: 'tx',
        text: 'hi @alice #bch #memo',
        seen: DateTime.utc(2026),
      );
      final out = mapper.map(post);
      expect(out.tagIds, containsAll(['#bch', '#memo']));
      expect(out.topicId, '@alice');
      expect(out.text, 'hi');
    });

    test('handles null text and seen', () {
      final post = GraphPost(txHash: 'tx', address: 'a');
      final out = mapper.map(post);
      expect(out.text, '');
      expect(out.created, isNull);
      expect(out.createdDateTime, isNull);
      expect(out.creatorId, 'a');
    });

    test('like and reply counters come from list lengths', () {
      final post = GraphPost(
        txHash: 'tx',
        likes: const [GraphLike(), GraphLike(), GraphLike()],
        replies: const [GraphPost()],
      );
      final out = mapper.map(post);
      expect(out.likeCounter, 3);
      expect(out.replyCounter, 1);
    });
  });

  group('GraphProfileToMemoModelCreator', () {
    const mapper = GraphProfileToMemoModelCreator();

    test('creates new creator from profile', () {
      final p = const GraphProfile(
        address: 'a',
        name: 'Alice',
        profileText: 'hi',
        pic: 'https://i/x.png',
      );
      final c = mapper.map(p);
      expect(c.id, 'a');
      expect(c.name, 'Alice');
      expect(c.profileText, 'hi');
      expect(c.profileImgurUrl, 'https://i/x.png');
    });

    test('preserves existing fields when profile is empty', () {
      final existing = MemoModelCreator(
        id: 'a',
        name: 'Old',
        profileText: 'old text',
        profileImgurUrl: 'old.png',
      );
      final c = mapper.map(const GraphProfile(address: 'a'), existing: existing);
      expect(identical(c, existing), isTrue);
      expect(c.name, 'Old');
      expect(c.profileText, 'old text');
      expect(c.profileImgurUrl, 'old.png');
    });

    test('overwrites existing fields when profile provides new values', () {
      final existing = MemoModelCreator(id: 'a', name: 'Old');
      final c = mapper.map(
        const GraphProfile(address: 'a', name: 'New'),
        existing: existing,
      );
      expect(c.name, 'New');
    });

    test('treats "null" pic as absent', () {
      final c = mapper.map(const GraphProfile(address: 'a', pic: 'null'));
      expect(c.profileImgurUrl, isNull);
    });

    test('trims whitespace on name/text/pic', () {
      final c = mapper.map(
        const GraphProfile(
          address: 'a',
          name: '  Alice  ',
          profileText: '  hi  ',
          pic: '  http://x  ',
        ),
      );
      expect(c.name, 'Alice');
      expect(c.profileText, 'hi');
      expect(c.profileImgurUrl, 'http://x');
    });

    test('missing address produces empty id', () {
      final c = mapper.map(const GraphProfile());
      expect(c.id, '');
    });
  });
}
