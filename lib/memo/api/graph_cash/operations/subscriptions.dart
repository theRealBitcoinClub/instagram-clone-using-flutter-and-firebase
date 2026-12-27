import '../models/graph_block.dart';
import '../models/graph_post.dart';
import '../models/graph_profile.dart';
import '../models/graph_tx.dart';

class GraphCashSubscriptionDocuments {
  GraphCashSubscriptionDocuments._();

  static final String posts = '''
    subscription Posts(\$hashes: [Hash!]) {
      posts(hashes: \$hashes) {
        ${GraphPost.queryFieldsMinimal}
        likes { address tip }
        parent { tx_hash }
      }
    }
  '''.trim();

  static final String blocks = '''
    subscription Blocks {
      blocks {
        ${GraphBlock.queryFields}
      }
    }
  '''.trim();

  static final String address = '''
    subscription Address(\$address: Address!) {
      address(address: \$address) {
        hash
        seen
      }
    }
  '''.trim();

  static final String addresses = '''
    subscription Addresses(\$addresses: [Address!]) {
      addresses(addresses: \$addresses) {
        hash
        seen
      }
    }
  '''.trim();

  static final String profiles = '''
    subscription Profiles(\$addresses: [Address!]) {
      profiles(addresses: \$addresses) {
        ${GraphProfile.queryFieldsBase}
      }
    }
  '''.trim();

  static final String rooms = '''
    subscription Rooms(\$names: [String!]) {
      rooms(names: \$names) {
        ${GraphPost.queryFieldsMinimal}
      }
    }
  '''.trim();

  static final String tx = '''
    subscription Tx(\$hash: Hash!) {
      tx(hash: \$hash) {
        ${GraphTx.queryFields}
      }
    }
  '''.trim();
}
