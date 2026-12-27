import '../models/graph_block.dart';
import '../models/graph_lock.dart';
import '../models/graph_post.dart';
import '../models/graph_profile.dart';
import '../models/graph_room.dart';
import '../models/graph_tx.dart';

class GraphCashQueries {
  GraphCashQueries._();

  static final String tx = _q('''
    query Tx(\$hash: Hash!) {
      tx(hash: \$hash) {
        ${GraphTx.queryFields}
      }
    }
  ''');
  static final String txs = _q('''
    query Txs(\$hashes: [Hash!]) {
      txs(hashes: \$hashes) {
        ${GraphTx.queryFields}
      }
    }
  ''');
  static final String address = _q('''
    query Address(\$address: Address!) {
      address(address: \$address) {
        ${GraphLock.queryFields}
      }
    }
  ''');
  static final String addresses = _q('''
    query Addresses(\$addresses: [Address!]) {
      addresses(addresses: \$addresses) {
        ${GraphLock.queryFields}
      }
    }
  ''');
  static final String addressTxs = _q('''
    query AddressTxs(\$address: Address!, \$limit: Uint32) {
      address(address: \$address) {
        txs(limit: \$limit) {
          hash
          seen
          outputs { amount lock { address } }
        }
      }
    }
  ''');
  static final String block = _q('''
    query Block(\$hash: Hash!) {
      block(hash: \$hash) {
        ${GraphBlock.queryFields}
      }
    }
  ''');
  static final String blockByHeight = _q('''
    query BlockByHeight(\$height: Int!) {
      block_by_height(height: \$height) {
        ${GraphBlock.queryFields}
      }
    }
  ''');
  static final String blockNewest = _q('''
    query BlockNewest {
      block_newest {
        ${GraphBlock.queryFields}
      }
    }
  ''');
  static final String blocks = _q('''
    query Blocks(\$newest: Boolean, \$start: Uint32) {
      blocks(newest: \$newest, start: \$start) {
        ${GraphBlock.queryFields}
      }
    }
  ''');
  static final String profiles = _q('''
    query Profiles(\$addresses: [Address!]) {
      profiles(addresses: \$addresses) {
        ${GraphProfile.queryFieldsBase}
      }
    }
  ''');
  static final String profilesWithPosts = _q('''
    query ProfilesWithPosts(\$addresses: [Address!]) {
      profiles(addresses: \$addresses) {
        ${GraphProfile.queryFieldsWithPosts}
      }
    }
  ''');
  static final String posts = _q('''
    query Posts(\$txHashes: [Hash!]) {
      posts(txHashes: \$txHashes) {
        ${GraphPost.queryFieldsFull}
      }
    }
  ''');
  static final String postsNewest = _q('''
    query PostsNewest(\$start: Date, \$tx: Hash, \$limit: Uint32) {
      posts_newest(start: \$start, tx: \$tx, limit: \$limit) {
        ${GraphPost.queryFieldsMinimal}
      }
    }
  ''');
  static final String room = _q('''
    query Room(\$name: String!) {
      room(name: \$name) {
        ${GraphRoom.queryFields}
      }
    }
  ''');

  static String _q(String s) => s.trim();
}
