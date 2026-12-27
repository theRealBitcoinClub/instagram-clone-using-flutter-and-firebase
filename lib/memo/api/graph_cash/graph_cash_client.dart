import 'graph_cash_logger.dart';
import 'models/graph_block.dart';
import 'models/graph_lock.dart';
import 'models/graph_post.dart';
import 'models/graph_profile.dart';
import 'models/graph_room.dart';
import 'models/graph_tx.dart';
import 'operations/queries.dart';
import 'transport/graph_cash_transport.dart';

/// Typed facade over a [GraphCashTransport].
class GraphCashClient {
  GraphCashClient({
    required GraphCashTransport transport,
    GraphCashLogger logger = const DevGraphCashLogger(),
  })  : _transport = transport,
        _logger = logger;

  final GraphCashTransport _transport;
  final GraphCashLogger _logger;

  Future<Tx?> getTx(String hash) async {
    final data = await _transport.execute(
      GraphCashQueries.tx,
      variables: <String, dynamic>{'hash': hash},
    );
    return _one(data['tx'], Tx.fromJson);
  }

  Future<List<Tx>> getTxs(List<String> hashes) async {
    final data = await _transport.execute(
      GraphCashQueries.txs,
      variables: <String, dynamic>{'hashes': hashes},
    );
    return _list(data['txs'], Tx.fromJson);
  }

  Future<Lock?> getAddress(String address) async {
    final data = await _transport.execute(
      GraphCashQueries.address,
      variables: <String, dynamic>{'address': address},
    );
    return _one(data['address'], Lock.fromJson);
  }

  Future<List<Lock>> getAddresses(List<String> addresses) async {
    final data = await _transport.execute(
      GraphCashQueries.addresses,
      variables: <String, dynamic>{'addresses': addresses},
    );
    return _list(data['addresses'], Lock.fromJson);
  }

  Future<Block?> getBlock(String hash) async {
    final data = await _transport.execute(
      GraphCashQueries.block,
      variables: <String, dynamic>{'hash': hash},
    );
    return _one(data['block'], Block.fromJson);
  }

  Future<Block?> getBlockByHeight(int height) async {
    final data = await _transport.execute(
      GraphCashQueries.blockByHeight,
      variables: <String, dynamic>{'height': height},
    );
    return _one(data['block_by_height'], Block.fromJson);
  }

  Future<Block?> getNewestBlock() async {
    final data = await _transport.execute(GraphCashQueries.blockNewest);
    return _one(data['block_newest'], Block.fromJson);
  }

  Future<List<Block>> getBlocks({bool? newest, int? start}) async {
    final data = await _transport.execute(
      GraphCashQueries.blocks,
      variables: <String, dynamic>{
        if (newest != null) 'newest': newest,
        if (start != null) 'start': start,
      },
    );
    return _list(data['blocks'], Block.fromJson);
  }

  Future<List<Profile>> getProfiles(List<String> addresses) async {
    final data = await _transport.execute(
      GraphCashQueries.profiles,
      variables: <String, dynamic>{'addresses': addresses},
    );
    return _list(data['profiles'], Profile.fromJson);
  }

  Future<List<Profile>> getProfilesWithPosts(List<String> addresses) async {
    final data = await _transport.execute(
      GraphCashQueries.profilesWithPosts,
      variables: <String, dynamic>{'addresses': addresses},
    );
    return _list(data['profiles'], Profile.fromJson);
  }

  Future<List<Post>> getPosts(List<String> txHashes) async {
    final data = await _transport.execute(
      GraphCashQueries.posts,
      variables: <String, dynamic>{'txHashes': txHashes},
    );
    return _list(data['posts'], Post.fromJson);
  }

  Future<List<Post>> getNewestPosts({
    DateTime? start,
    String? tx,
    int? limit,
  }) async {
    final data = await _transport.execute(
      GraphCashQueries.postsNewest,
      variables: <String, dynamic>{
        if (start != null) 'start': start.toUtc().toIso8601String(),
        if (tx != null) 'tx': tx,
        if (limit != null) 'limit': limit,
      },
    );
    return _list(data['posts_newest'], Post.fromJson);
  }

  Future<Room?> getRoom(String name) async {
    final data = await _transport.execute(
      GraphCashQueries.room,
      variables: <String, dynamic>{'name': name},
    );
    return _one(data['room'], Room.fromJson);
  }

  Future<void> dispose() => _transport.dispose();

  static T? _one<T>(
    dynamic raw,
    T Function(Map<String, dynamic>) fromJson,
  ) {
    if (raw is! Map<String, dynamic>) return null;
    return fromJson(raw);
  }

  static List<T> _list<T>(
    dynamic raw,
    T Function(Map<String, dynamic>) fromJson,
  ) {
    if (raw is! List) return <T>[];
    return raw.whereType<Map<String, dynamic>>().map(fromJson).toList();
  }
}

typedef Tx = GraphTx;
typedef Block = GraphBlock;
typedef Lock = GraphLock;
typedef Profile = GraphProfile;
typedef Post = GraphPost;
typedef Room = GraphRoom;
