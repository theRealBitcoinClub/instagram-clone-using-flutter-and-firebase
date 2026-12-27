class GraphBlock {
  const GraphBlock({this.hash, this.height, this.timestamp});

  final String? hash;
  final int? height;
  final DateTime? timestamp;

  factory GraphBlock.fromJson(Map<String, dynamic> json) => GraphBlock(
        hash: json['hash'] as String?,
        height: (json['height'] as num?)?.toInt(),
        timestamp: json['timestamp'] != null
            ? DateTime.tryParse(json['timestamp'] as String)
            : null,
      );

  static String get queryFields => 'hash height timestamp';
}
