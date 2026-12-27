class GraphLike {
  const GraphLike({this.address, this.tip});

  final String? address;
  final int? tip;

  factory GraphLike.fromJson(Map<String, dynamic> json) => GraphLike(
        address: json['address'] as String?,
        tip: (json['tip'] as num?)?.toInt(),
      );

  static String get queryFields => 'address tip';
}
