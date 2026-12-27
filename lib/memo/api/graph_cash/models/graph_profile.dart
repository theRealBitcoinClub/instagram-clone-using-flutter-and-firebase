import 'graph_post.dart';
import 'graph_set_values.dart';

class GraphProfile {
  const GraphProfile({
    this.address,
    this.name,
    this.profileText,
    this.pic,
    this.posts,
  });

  final String? address;
  final String? name;
  final String? profileText;
  final String? pic;
  final List<GraphPost>? posts;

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
      );

  static final String queryFieldsBase = '''
    address
    name { ${SetName.queryFields} }
    profile { ${SetProfile.queryFields} }
    pic { ${SetPic.queryFields} }
  ''';

  static String get queryFieldsWithPosts => '''
    $queryFieldsBase
    posts(newest: true) {
      ${GraphPost.queryFieldsMinimal}
    }
  ''';
}
