import 'graph_like.dart';

class GraphPost {
  const GraphPost({
    this.txHash,
    this.address,
    this.text,
    this.seen,
    this.profileName,
    this.likes,
    this.parentTxHash,
    this.replies,
    this.roomName,
  });

  final String? txHash;
  final String? address;
  final String? text;
  final DateTime? seen;
  final String? profileName;
  final List<GraphLike>? likes;
  final String? parentTxHash;
  final List<GraphPost>? replies;
  final String? roomName;

  factory GraphPost.fromJson(Map<String, dynamic> json) {
    final tx = json['tx'] as Map<String, dynamic>?;
    final lock = json['lock'] as Map<String, dynamic>?;
    final profile = lock?['profile'] as Map<String, dynamic>?;
    final name = profile?['name'] as Map<String, dynamic>?;
    final parent = json['parent'] as Map<String, dynamic>?;
    final room = json['room'] as Map<String, dynamic>?;

    return GraphPost(
      txHash: json['tx_hash'] as String?,
      address: json['address'] as String?,
      text: json['text'] as String?,
      seen: tx?['seen'] != null
          ? DateTime.tryParse(tx!['seen'] as String)
          : null,
      profileName: name?['name'] as String?,
      likes: (json['likes'] as List?)
          ?.whereType<Map<String, dynamic>>()
          .map(GraphLike.fromJson)
          .toList(),
      parentTxHash: parent?['tx_hash'] as String?,
      replies: (json['replies'] as List?)
          ?.whereType<Map<String, dynamic>>()
          .map(GraphPost.fromJson)
          .toList(),
      roomName: room?['name'] as String?,
    );
  }

  static String get queryFieldsMinimal => '''
    tx_hash
    text
    address
    tx { seen }
    lock { profile { name { name } } }
    room { name }
  ''';

  static String get queryFieldsFull => '''
    $queryFieldsMinimal
    likes { ${GraphLike.queryFields} }
    replies { tx_hash text address }
    parent { tx_hash }
  ''';
}
