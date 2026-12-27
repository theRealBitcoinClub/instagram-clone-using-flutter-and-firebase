// // test/integration/graph_cash_test.dart
// //
// // Integration tests for GraphCashClient and
// // MemoCreatorScraper.fetchCreatorDetails (live network calls).
// //
// // Run with:
// //   flutter test test/integration/graph_cash_test.dart
//
// import 'package:flutter_test/flutter_test.dart';
// import 'package:mahakka/memo/api/graph_cash_client.dart';
// import 'package:mahakka/memo/model/memo_model_creator.dart';
// import 'package:mahakka/memo/scraper/memo_creator_scraper.dart';
//
// void main() {
//   const String testAddress = "1DKeafRScaQNn5co8Aa9s43P4d59J5bk7J";
//   const String profileWithTextAddress = "1KfJVRuS3gBrz5cVMjsFxqsKoK5E7sLhLe";
//
//   test('GraphCashClient.getProfiles returns a profile', () async {
//     final client = GraphCashClient();
//     try {
//       final profiles = await client.getProfiles([testAddress]);
//       expect(profiles, isNotEmpty);
//       expect(profiles.first.address, testAddress);
//     } finally {
//       client.dispose();
//     }
//   });
//
//   test('fetchCreatorDetails populates name from Graph.cash', () async {
//     final scraper = MemoCreatorScraper();
//     final creator = MemoModelCreator(id: testAddress, name: "placeholder");
//     final updated = await scraper.fetchCreatorDetails(creator);
//     expect(updated.name, isNot("placeholder"));
//     expect(updated.name, isNotEmpty);
//   });
//
//   test('fetchCreatorDetails falls back gracefully on invalid address', () async {
//     final scraper = MemoCreatorScraper();
//     final bogus = MemoModelCreator(id: "not-a-valid-address", name: "placeholder");
//     final result = await scraper.fetchCreatorDetails(bogus);
//     expect(result.name, "placeholder"); // unchanged
//   });
//
//   test('raw posts_newest query returns data', () async {
//     final client = GraphCashClient();
//     try {
//       const gql = r"""
//         query Newest($limit: Uint32) {
//           posts_newest(limit: $limit) { tx_hash text address }
//         }
//       """;
//       final data = await client.query(gql, variables: {"limit": 1});
//       expect(data["posts_newest"], isA<List>());
//     } finally {
//       client.dispose();
//     }
//   });
//
//   // NEW: profile that has a SetProfile memo -> expect non-empty profileText
//   // test('fetchCreatorDetails populates profileText from Graph.cash', () async {
//   //   final scraper = MemoCreatorScraper();
//   //   final creator = MemoModelCreator(
//   //     id: profileWithTextAddress,
//   //     name: "placeholder",
//   //   );
//   //   final updated = await scraper.fetchCreatorDetails(creator);
//   //
//   //   expect(
//   //     updated.profileText,
//   //     isNotEmpty,
//   //     reason: "Expected $profileWithTextAddress to have a SetProfile memo",
//   //   );
//   // });
// }