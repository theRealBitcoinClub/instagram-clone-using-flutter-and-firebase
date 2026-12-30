import 'graph_link_request.dart';
import 'graph_post.dart';
import 'graph_set_values.dart';

class GraphProfile {
  const GraphProfile({
    this.address,
    this.name,
    this.profileText,
    this.pic,
    this.posts,
    this.links,
  });

  final String? address;
  final String? name;
  final String? profileText;
  final String? pic;
  final List<GraphPost>? posts;
  final List<GraphLinkRequest>? links;

  /// Unique link addresses (deduped, preserves order, excludes empties).
  List<String> get dedupedLinkAddresses {
    if (links == null) return const [];
    final seen = <String>{};
    final out = <String>[];
    for (final l in links!) {
      final a = l.address;
      if (a != null && a.isNotEmpty && seen.add(a)) {
        out.add(a);
      }
    }
    return out;
  }

  factory GraphProfile.fromJson(Map<String, dynamic> json) => GraphProfile(
    address: json['address'] as String?,
    name: (json['name'] as Map<String, dynamic>?)?['name'] as String?,
    profileText:
    (json['profile'] as Map<String, dynamic>?)?['text'] as String?,
    pic: (json['pic'] as Map<String, dynamic>?)?['pic'] as String?,
    posts: (json['posts'] as List?)
        ?.whereType<Map<String, dynamic>>()
        .map(GraphPost.fromJson)
        .toList(),
    links: (json['links'] as List?)
        ?.whereType<Map<String, dynamic>>()
        .map(GraphLinkRequest.fromJson)
        .toList(),
  );

  static final String queryFieldsBase = '''
    address
    name { ${SetName.queryFields} }
    profile { ${SetProfile.queryFields} }
    pic { ${SetPic.queryFields} }
    links { address }
  ''';

  static String get queryFieldsWithPosts => '''
    $queryFieldsBase
    posts(newest: true) {
      ${GraphPost.queryFieldsMinimal}
    }
  ''';
}