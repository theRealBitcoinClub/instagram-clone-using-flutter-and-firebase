// import 'package:flutter_test/flutter_test.dart';
// import 'package:mahakka/memo/api/graph_cash/graph_cash_client.dart';
// import 'package:mahakka/memo/api/graph_cash/graph_cash_error.dart';
// import 'package:mahakka/memo/api/graph_cash/graph_cash_logger.dart';
// import 'package:mahakka/memo/model/memo_model_creator.dart';
// import 'package:mahakka/memo/scraper/memo_creator_scraper.dart';
//
// import '../helpers/fake_transport.dart';
//
// MemoCreatorScraper _scraper(FakeTransport t) {
//   final client = GraphCashClient(
//     transport: t,
//     logger: const SilentGraphCashLogger(),
//   );
//   return MemoCreatorScraper(
//     graphClient: client,
//     logger: const SilentGraphCashLogger(),
//   );
// }
//
// void main() {
//   group('fetchCreatorDetails', () {
//     test('populates name, profileText, pic from Graph.cash', () async {
//       final t = FakeTransport()
//         ..nextResult = {
//           'profiles': [
//             {
//               'address': 'addr1',
//               'name': {'name': 'Alice'},
//               'profile': {'text': 'bio'},
//               'pic': {'pic': 'https://i/x.png'},
//             },
//           ],
//         };
//       final scraper = _scraper(t);
//       final creator = MemoModelCreator(id: 'addr1', name: 'placeholder');
//
//       final out = await scraper.fetchCreatorDetails(creator);
//
//       expect(out.name, 'Alice');
//       expect(out.profileText, 'bio');
//       expect(out.profileImgurUrl, 'https://i/x.png');
//     });
//
//     test('returns unchanged when profile list is empty', () async {
//       final t = FakeTransport()..nextResult = {'profiles': []};
//       final scraper = _scraper(t);
//       final creator = MemoModelCreator(id: 'addr1', name: 'placeholder');
//
//       final out = await scraper.fetchCreatorDetails(creator);
//       expect(out.name, 'placeholder');
//     });
//
//     test('returns unchanged on Graph.cash error', () async {
//       final t = ThrowingTransport(
//         const GraphQLErrorException([
//           {'message': 'boom'},
//         ]),
//       );
//       final scraper = _scraper(t);
//       final creator = MemoModelCreator(id: 'addr1', name: 'placeholder');
//
//       final out = await scraper.fetchCreatorDetails(creator);
//       expect(out.name, 'placeholder');
//     });
//
//     test('returns unchanged when id is empty', () async {
//       final t = FakeTransport();
//       final scraper = _scraper(t);
//       final creator = MemoModelCreator(id: '', name: 'placeholder');
//
//       final out = await scraper.fetchCreatorDetails(creator);
//       expect(out.name, 'placeholder');
//       expect(t.calls, isEmpty);
//     });
//   });
// }
