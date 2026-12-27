import 'package:flutter_test/flutter_test.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_block.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_like.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_lock.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_post.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_profile.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_room.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_set_values.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_tx.dart';

void main() {
  group('SetName / SetProfile / SetPic', () {
    test('fromJson', () {
      expect(SetName.fromJson({'name': 'n'}).name, 'n');
      expect(SetName.fromJson({'name': null}).name, isNull);
      expect(SetProfile.fromJson({'text': 't'}).text, 't');
      expect(SetPic.fromJson({'pic': 'p'}).pic, 'p');
    });
  });

  group('GraphLike', () {
    test('fromJson', () {
      final l = GraphLike.fromJson({'address': 'a', 'tip': 5});
      expect(l.address, 'a');
      expect(l.tip, 5);
    });
    test('fromJson nulls', () {
      final l = GraphLike.fromJson({});
      expect(l.address, isNull);
      expect(l.tip, isNull);
    });
  });

  group('GraphTxInput', () {
    test('fromJson', () {
      final i = GraphTxInput.fromJson({'hash': 'h', 'index': 2});
      expect(i.hash, 'h');
      expect(i.index, 2);
    });
  });

  group('GraphTxOutput', () {
    test('fromJson flattens lock.address', () {
      final o = GraphTxOutput.fromJson({
        'amount': 100,
        'lock': {'address': 'a'},
      });
      expect(o.amount, 100);
      expect(o.address, 'a');
    });
    test('fromJson null lock', () {
      final o = GraphTxOutput.fromJson({'amount': 1, 'lock': null});
      expect(o.address, isNull);
    });
  });

  group('GraphTxBlock', () {
    test('fromJson parses timestamp', () {
      final b = GraphTxBlock.fromJson({
        'hash': 'h',
        'height': 1,
        'timestamp': '2026-12-27T02:01:21-08:00',
      });
      expect(b.hash, 'h');
      expect(b.height, 1);
      expect(b.timestamp, isNotNull);
    });
    test('fromJson nulls', () {
      final b = GraphTxBlock.fromJson({});
      expect(b.timestamp, isNull);
    });
  });

  group('GraphTx', () {
    test('fromJson parses lists and seen', () {
      final tx = GraphTx.fromJson({
        'hash': 'h',
        'raw': 'r',
        'inputs': [
          {'hash': 'a', 'index': 0},
        ],
        'outputs': [
          {'amount': 1, 'lock': {'address': 'x'}},
        ],
        'blocks': [
          {'hash': 'b', 'height': 2},
        ],
        'seen': '2026-12-27T02:01:21-08:00',
        'version': 2,
        'locktime': 0,
      });
      expect(tx.hash, 'h');
      expect(tx.raw, 'r');
      expect(tx.inputs!.length, 1);
      expect(tx.outputs!.single.address, 'x');
      expect(tx.blocks!.single.height, 2);
      expect(tx.seen, isNotNull);
      expect(tx.version, 2);
      expect(tx.locktime, 0);
    });

    test('fromJson tolerates null and bad elements', () {
      final tx = GraphTx.fromJson({
        'inputs': [null, 'bad', {'hash': 'a'}],
        'outputs': [42],
        'blocks': [true],
        'seen': 'not-a-date',
      });
      expect(tx.inputs!.length, 1);
      expect(tx.outputs, isEmpty);
      expect(tx.blocks, isEmpty);
      expect(tx.seen, isNull);
    });
  });

  group('GraphPost', () {
    test('fromJson full', () {
      final p = GraphPost.fromJson({
        'tx_hash': 'p1',
        'address': 'a1',
        'text': 'hi',
        'tx': {'seen': '2026-12-27T02:01:21-08:00'},
        'lock': {
          'profile': {
            'name': {'name': 'Alice'},
          },
        },
        'likes': [
          {'address': 'l', 'tip': 1},
        ],
        'parent': {'tx_hash': 'parent'},
        'replies': [
          {'tx_hash': 'r', 'text': 'x', 'address': 'a'},
        ],
        'room': {'name': 'lobby'},
      });
      expect(p.txHash, 'p1');
      expect(p.seen, isNotNull);
      expect(p.profileName, 'Alice');
      expect(p.likes!.length, 1);
      expect(p.parentTxHash, 'parent');
      expect(p.replies!.single.txHash, 'r');
      expect(p.roomName, 'lobby');
    });

    test('fromJson minimal (all nulls)', () {
      final p = GraphPost.fromJson({'tx_hash': 'p1'});
      expect(p.txHash, 'p1');
      expect(p.address, isNull);
      expect(p.seen, isNull);
      expect(p.profileName, isNull);
      expect(p.likes, isNull);
      expect(p.parentTxHash, isNull);
      expect(p.replies, isNull);
      expect(p.roomName, isNull);
    });

    test('fromJson tolerates bad nested shapes', () {
      final p = GraphPost.fromJson({
        'tx_hash': 'p1',
        'tx': 'not-a-map',
        'lock': 'nope',
        'likes': ['bad'],
        'replies': [42],
        'room': [],
        'parent': 1,
      });
      expect(p.txHash, 'p1');
      expect(p.seen, isNull);
      expect(p.profileName, isNull);
      expect(p.likes, isEmpty);
      expect(p.replies, isEmpty);
      expect(p.roomName, isNull);
      expect(p.parentTxHash, isNull);
    });
  });

  group('GraphProfile', () {
    test('fromJson', () {
      final p = GraphProfile.fromJson({
        'address': 'a',
        'name': {'name': 'n'},
        'profile': {'text': 't'},
        'pic': {'pic': 'p'},
        'posts': [
          {'tx_hash': 'x'},
        ],
      });
      expect(p.address, 'a');
      expect(p.name, 'n');
      expect(p.profileText, 't');
      expect(p.pic, 'p');
      expect(p.posts!.single.txHash, 'x');
    });

    test('fromJson nulls', () {
      final p = GraphProfile.fromJson({});
      expect(p.address, isNull);
      expect(p.name, isNull);
      expect(p.profileText, isNull);
      expect(p.pic, isNull);
      expect(p.posts, isNull);
    });
  });

  group('GraphBlock', () {
    test('fromJson', () {
      final b = GraphBlock.fromJson({
        'hash': 'h',
        'height': 1,
        'timestamp': '2026-12-27T02:01:21-08:00',
      });
      expect(b.hash, 'h');
      expect(b.height, 1);
      expect(b.timestamp, isNotNull);
    });
    test('fromJson nulls', () {
      final b = GraphBlock.fromJson({});
      expect(b.timestamp, isNull);
    });
  });

  group('GraphLock', () {
    test('fromJson with profile', () {
      final l = GraphLock.fromJson({
        'address': 'a',
        'profile': {
          'address': 'a',
          'name': {'name': 'n'},
        },
      });
      expect(l.address, 'a');
      expect(l.profile!.name, 'n');
    });
    test('fromJson null profile', () {
      final l = GraphLock.fromJson({'address': 'a', 'profile': null});
      expect(l.profile, isNull);
    });
  });

  group('GraphRoom', () {
    test('fromJson', () {
      final r = GraphRoom.fromJson({
        'name': 'lobby',
        'posts': [
          {'tx_hash': 'p'},
        ],
      });
      expect(r.name, 'lobby');
      expect(r.posts!.single.txHash, 'p');
    });
  });
}
