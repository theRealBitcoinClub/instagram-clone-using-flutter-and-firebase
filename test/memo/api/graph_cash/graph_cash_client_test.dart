import 'package:flutter_test/flutter_test.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_client.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_error.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_logger.dart';
import 'package:mahakka/memo/api/graph_cash/operations/queries.dart';

import 'helpers/fake_transport.dart';

GraphCashClient _client(FakeTransport t) => GraphCashClient(
      transport: t,
      logger: const SilentGraphCashLogger(),
    );

void main() {
  group('getTx', () {
    test('returns parsed Tx and passes hash variable', () async {
      final t = FakeTransport()
        ..nextResult = {
          'tx': {'hash': 'h1'},
        };
      final c = _client(t);

      final tx = await c.getTx('h1');
      expect(tx!.hash, 'h1');
      expect(t.calls.single['query'], GraphCashQueries.tx);
      expect(t.calls.single['variables'], {'hash': 'h1'});
    });

    test('returns null when data.tx is null', () async {
      final t = FakeTransport()..nextResult = {'tx': null};
      expect(await _client(t).getTx('h1'), isNull);
    });

    test('returns null when data.tx is not a map', () async {
      final t = FakeTransport()..nextResult = {'tx': 'oops'};
      expect(await _client(t).getTx('h1'), isNull);
    });

    test('propagates transport errors', () async {
      final t = ThrowingTransport(GraphQLErrorException(<dynamic>[]));
      await expectLater(
        _client(t).getTx('h1'),
        throwsA(isA<GraphQLErrorException>()),
      );
    });
  });

  group('getTxs', () {
    test('parses list', () async {
      final t = FakeTransport()
        ..nextResult = {
          'txs': [
            {'hash': 'a'},
            {'hash': 'b'},
          ],
        };
      final list = await _client(t).getTxs(['a', 'b']);
      expect(list.map((t) => t.hash), ['a', 'b']);
      expect(t.calls.single['variables'], {'hashes': ['a', 'b']});
    });

    test('returns empty list on null', () async {
      final t = FakeTransport()..nextResult = {'txs': null};
      expect(await _client(t).getTxs(['a']), isEmpty);
    });

    test('drops non-map elements', () async {
      final t = FakeTransport()
        ..nextResult = {
          'txs': [
            {'hash': 'a'},
            'bad',
            42,
          ],
        };
      expect((await _client(t).getTxs(['a'])).length, 1);
    });
  });

  group('getAddress / getAddresses', () {
    test('getAddress parses Lock', () async {
      final t = FakeTransport()
        ..nextResult = {
          'address': {'address': 'addr', 'profile': null},
        };
      final lock = await _client(t).getAddress('addr');
      expect(lock!.address, 'addr');
      expect(t.calls.single['variables'], {'address': 'addr'});
    });

    test('getAddress returns null for missing', () async {
      final t = FakeTransport()..nextResult = {'address': null};
      expect(await _client(t).getAddress('addr'), isNull);
    });

    test('getAddresses parses list', () async {
      final t = FakeTransport()
        ..nextResult = {
          'addresses': [
            {'address': 'a'},
            {'address': 'b'},
          ],
        };
      final list = await _client(t).getAddresses(['a', 'b']);
      expect(list.map((l) => l.address), ['a', 'b']);
    });
  });

  group('blocks', () {
    test('getBlock by hash', () async {
      final t = FakeTransport()
        ..nextResult = {
          'block': {'hash': 'bh', 'height': 1},
        };
      final b = await _client(t).getBlock('bh');
      expect(b!.hash, 'bh');
      expect(t.calls.single['variables'], {'hash': 'bh'});
    });

    test('getBlockByHeight', () async {
      final t = FakeTransport()
        ..nextResult = {
          'block_by_height': {'hash': 'bh', 'height': 7},
        };
      final b = await _client(t).getBlockByHeight(7);
      expect(b!.height, 7);
      expect(t.calls.single['variables'], {'height': 7});
    });

    test('getNewestBlock', () async {
      final t = FakeTransport()
        ..nextResult = {
          'block_newest': {'hash': 'n'},
        };
      final b = await _client(t).getNewestBlock();
      expect(b!.hash, 'n');
      expect(t.calls.single['query'], GraphCashQueries.blockNewest);
    });

    test('getBlocks passes optional args', () async {
      final t = FakeTransport()
        ..nextResult = {
          'blocks': [
            {'hash': 'x'},
          ],
        };
      await _client(t).getBlocks(newest: true, start: 10);
      expect(t.calls.single['variables'], {'newest': true, 'start': 10});
    });

    test('getBlocks omits null args', () async {
      final t = FakeTransport()..nextResult = {'blocks': []};
      await _client(t).getBlocks();
      expect(t.calls.single['variables'], isEmpty);
    });
  });

  group('profiles', () {
    test('getProfiles parses nested SetName/SetProfile/SetPic', () async {
      final t = FakeTransport()
        ..nextResult = {
          'profiles': [
            {
              'address': 'a',
              'name': {'name': 'Alice'},
              'profile': {'text': 'hi'},
              'pic': {'pic': 'https://i/x.png'},
            },
          ],
        };
      final profiles = await _client(t).getProfiles(['a']);
      expect(profiles.single.name, 'Alice');
      expect(profiles.single.profileText, 'hi');
      expect(profiles.single.pic, 'https://i/x.png');
    });

    test('getProfiles handles null name/profile/pic', () async {
      final t = FakeTransport()
        ..nextResult = {
          'profiles': [
            {
              'address': 'a',
              'name': null,
              'profile': null,
              'pic': null,
            },
          ],
        };
      final p = (await _client(t).getProfiles(['a'])).single;
      expect(p.name, isNull);
      expect(p.profileText, isNull);
      expect(p.pic, isNull);
    });

    test('getProfilesWithPosts uses the posts variant', () async {
      final t = FakeTransport()
        ..nextResult = {
          'profiles': [
            {
              'address': 'a',
              'posts': [
                {'tx_hash': 'p1', 'text': 't'},
              ],
            },
          ],
        };
      final p = (await _client(t).getProfilesWithPosts(['a'])).single;
      expect(p.posts!.single.txHash, 'p1');
      expect(t.calls.single['query'], GraphCashQueries.profilesWithPosts);
    });
  });

  group('posts', () {
    test('getPosts parses full fields', () async {
      final t = FakeTransport()
        ..nextResult = {
          'posts': [
            {
              'tx_hash': 'p1',
              'address': 'a1',
              'text': 'hello',
              'tx': {'seen': '2026-12-27T02:01:21.165990076-08:00'},
              'lock': {
                'profile': {
                  'name': {'name': 'Alice'},
                },
              },
              'likes': [
                {'address': 'l1', 'tip': 100},
              ],
              'parent': {'tx_hash': 'parent1'},
              'replies': [
                {'tx_hash': 'r1', 'text': 'reply', 'address': 'a2'},
              ],
              'room': {'name': 'lobby'},
            },
          ],
        };
      final p = (await _client(t).getPosts(['p1'])).single;
      expect(p.txHash, 'p1');
      expect(p.address, 'a1');
      expect(p.text, 'hello');
      expect(p.seen, isNotNull);
      expect(p.profileName, 'Alice');
      expect(p.likes!.single.tip, 100);
      expect(p.parentTxHash, 'parent1');
      expect(p.replies!.single.txHash, 'r1');
      expect(p.roomName, 'lobby');
    });

    test('getPosts handles all-null fields', () async {
      final t = FakeTransport()
        ..nextResult = {
          'posts': [
            {
              'tx_hash': 'p1',
              'text': null,
              'address': null,
              'tx': null,
              'lock': null,
              'likes': null,
              'parent': null,
              'replies': null,
              'room': null,
            },
          ],
        };
      final p = (await _client(t).getPosts(['p1'])).single;
      expect(p.txHash, 'p1');
      expect(p.seen, isNull);
      expect(p.profileName, isNull);
      expect(p.likes, isNull);
      expect(p.parentTxHash, isNull);
      expect(p.replies, isNull);
      expect(p.roomName, isNull);
    });

    test('getNewestPosts serializes start as UTC ISO-8601', () async {
      final t = FakeTransport()
        ..nextResult = {
          'posts_newest': [
            {'tx_hash': 'n1'},
          ],
        };
      final start = DateTime.utc(2026, 12, 26, 22, 57);
      await _client(t).getNewestPosts(
        start: start,
        tx: 'old',
        limit: 5,
      );
      expect(t.calls.single['variables'], {
        'start': start.toIso8601String(),
        'tx': 'old',
        'limit': 5,
      });
    });

    test('getNewestPosts omits null args', () async {
      final t = FakeTransport()..nextResult = {'posts_newest': []};
      await _client(t).getNewestPosts();
      expect(t.calls.single['variables'], isEmpty);
    });
  });

  group('getRoom', () {
    test('parses room with posts', () async {
      final t = FakeTransport()
        ..nextResult = {
          'room': {
            'name': 'lobby',
            'posts': [
              {'tx_hash': 'r1', 'text': 'hi'},
            ],
          },
        };
      final room = await _client(t).getRoom('lobby');
      expect(room!.name, 'lobby');
      expect(room.posts!.single.txHash, 'r1');
      expect(t.calls.single['variables'], {'name': 'lobby'});
    });

    test('returns null when room is null', () async {
      final t = FakeTransport()..nextResult = {'room': null};
      expect(await _client(t).getRoom('lobby'), isNull);
    });
  });

  group('dispose', () {
    test('delegates to transport', () async {
      final t = FakeTransport();
      await _client(t).dispose();
      expect(t.disposeCount, 1);
    });
  });
}
