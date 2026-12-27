import 'graph_profile.dart';

class GraphLock {
  const GraphLock({this.address, this.profile});
  final String? address;
  final GraphProfile? profile;

  factory GraphLock.fromJson(Map<String, dynamic> json) => GraphLock(
        address: json['address'] as String?,
        profile: json['profile'] is Map<String, dynamic>
            ? GraphProfile.fromJson(json['profile'] as Map<String, dynamic>)
            : null,
      );

  static String get queryFields => '''
    address
    profile { ${GraphProfile.queryFieldsBase} }
  ''';
}
