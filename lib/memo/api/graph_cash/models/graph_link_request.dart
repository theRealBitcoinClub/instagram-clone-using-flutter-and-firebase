class GraphLinkRequest {
  const GraphLinkRequest({this.address});

  final String? address;

  factory GraphLinkRequest.fromJson(Map<String, dynamic> json) =>
      GraphLinkRequest(
        address: json['address'] as String?,
      );

  static const String queryFields = '''
    address
  ''';
}