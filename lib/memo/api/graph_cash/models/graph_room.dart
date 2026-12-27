import 'graph_post.dart';

class GraphRoom {
  const GraphRoom({this.name, this.posts});
  final String? name;
  final List<GraphPost>? posts;

  factory GraphRoom.fromJson(Map<String, dynamic> json) => GraphRoom(
        name: json['name'] as String?,
        posts: (json['posts'] as List?)
            ?.whereType<Map<String, dynamic>>()
            .map(GraphPost.fromJson)
            .toList(),
      );

  static String get queryFields => '''
    name
    posts { ${GraphPost.queryFieldsMinimal} }
  ''';
}
