import 'package:mahakka/memo/api/graph_cash/graph_cash_client.dart';

import 'graph_cash_logger.dart';
import 'operations/subscriptions.dart';
import 'transport/graph_cash_transport.dart';

class GraphCashSubscriptions {
  GraphCashSubscriptions({
    required GraphCashTransport transport,
    GraphCashLogger logger = const DevGraphCashLogger(),
  })  : _transport = transport,
        _logger = logger;

  final GraphCashTransport _transport;
  final GraphCashLogger _logger;

  Stream<Post> subscribePosts({required List<String> hashes}) => _map(
    GraphCashSubscriptionDocuments.posts,
        variables: <String, dynamic>{'hashes': hashes},
        field: 'posts',
        fromJson: Post.fromJson,
      );

  Stream<Block> subscribeBlocks() => _map(
    GraphCashSubscriptionDocuments.blocks,
        field: 'blocks',
        fromJson: Block.fromJson,
      );

  Stream<Tx> subscribeAddress(String address) => _map(
    GraphCashSubscriptionDocuments.address,
        variables: <String, dynamic>{'address': address},
        field: 'address',
        fromJson: Tx.fromJson,
      );

  Stream<Tx> subscribeAddresses(List<String> addresses) => _map(
    GraphCashSubscriptionDocuments.addresses,
        variables: <String, dynamic>{'addresses': addresses},
        field: 'addresses',
        fromJson: Tx.fromJson,
      );

  Stream<Profile> subscribeProfiles(List<String> addresses) => _map(
    GraphCashSubscriptionDocuments.profiles,
        variables: <String, dynamic>{'addresses': addresses},
        field: 'profiles',
        fromJson: Profile.fromJson,
      );

  Stream<Post> subscribeRooms(List<String> names) => _map(
    GraphCashSubscriptionDocuments.rooms,
        variables: <String, dynamic>{'names': names},
        field: 'rooms',
        fromJson: Post.fromJson,
      );

  Stream<Tx> subscribeTx(String hash) => _map(
    GraphCashSubscriptionDocuments.tx,
        variables: <String, dynamic>{'hash': hash},
        field: 'tx',
        fromJson: Tx.fromJson,
      );

  Stream<T> _map<T>(
    String query, {
    Map<String, dynamic>? variables,
    required String field,
    required T Function(Map<String, dynamic>) fromJson,
  }) {
    return _transport
        .subscribe(query, variables: variables)
        .map((data) {
          final raw = data[field];
          if (raw is! Map<String, dynamic>) {
            _logger.warning(
              'Subscription frame for "$field" had non-object payload; dropping',
            );
            return null;
          }
          return fromJson(raw);
        })
        .where((event) => event != null)
        .cast<T>();
  }

  Future<void> dispose() => _transport.dispose();
}
