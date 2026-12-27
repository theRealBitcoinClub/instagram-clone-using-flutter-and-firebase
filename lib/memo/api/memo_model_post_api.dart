// import 'package:mahakka/memo/api/graph_cash/models/graph_post.dart';
// import 'package:mahakka/memo/api/mappers/graph_post_to_memo_model_post.dart';
// import 'package:mahakka/memo/model/memo_model_post.dart';
//
// @Deprecated(
//   'Use GraphCashClient.getPosts/getNewestPosts + '
//   'GraphPostToMemoModelPost.map. Will be removed in a future release.',
// )
// class MemoModelPostAPI {
//   const MemoModelPostAPI({
//     required this.txHash,
//     required this.name,
//     required this.message,
//     required this.date,
//     required this.likes,
//     required this.replies,
//   });
//
//   final String txHash;
//   final String name;
//   final String message;
//   final String date;
//   final int likes;
//   final int replies;
//
//   factory MemoModelPostAPI.fromGraphPost(GraphPost post) => MemoModelPostAPI(
//         txHash: post.txHash ?? '',
//         name: post.profileName ?? '',
//         message: post.text ?? '',
//         date: post.seen?.toIso8601String() ?? '',
//         likes: post.likes?.length ?? 0,
//         replies: post.replies?.length ?? 0,
//       );
//
//   MemoModelPost toMemoModelPost() {
//     return const GraphPostToMemoModelPost().map(
//       GraphPost(
//         txHash: txHash,
//         text: message,
//         seen: DateTime.tryParse(date),
//         profileName: name,
//       ),
//     );
//   }
// }
