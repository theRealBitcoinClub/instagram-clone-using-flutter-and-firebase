// import 'dart:async';
//
// import 'package:mahakka/dart_web_scraper/common/enums.dart';
// import 'package:mahakka/dart_web_scraper/common/models/parser_model.dart';
// import 'package:mahakka/dart_web_scraper/common/models/scraper_config_model.dart';
// import 'package:mahakka/memo/api/graph_cash/graph_cash_client.dart';
// import 'package:mahakka/memo/api/graph_cash/graph_cash_error.dart';
// import 'package:mahakka/memo/api/graph_cash/graph_cash_logger.dart';
// import 'package:mahakka/memo/api/mappers/graph_profile_to_memo_model_creator.dart';
// import 'package:mahakka/memo/model/memo_model_creator.dart';
// import 'package:mahakka/memo/scraper/memo_scraper_utils.dart';
//
// class MemoCreatorScraper {
//   MemoCreatorScraper({
//     required GraphCashClient graphClient,
//     GraphCashLogger logger = const DevGraphCashLogger(),
//   })  : _graphClient = graphClient,
//         _logger = logger;
//
//   static const String _profileIdPrefix = 'profile/';
//   static const String _rootParserParent = '_root';
//
//   final GraphCashClient _graphClient;
//   final GraphCashLogger _logger;
//
//   ScraperConfig _buildCreatorsListConfig() => ScraperConfig(
//         parsers: [
//           Parser(
//             id: 'users',
//             parents: [_rootParserParent],
//             type: ParserType.element,
//             selectors: ['tr'],
//             multiple: true,
//           ),
//           Parser(
//             id: 'id',
//             parents: ['users'],
//             type: ParserType.attribute,
//             selectors: ['a::href'],
//           ),
//           Parser(
//             id: 'stats',
//             parents: ['users'],
//             type: ParserType.text,
//             selectors: ['td'],
//             multiple: true,
//           ),
//         ],
//       );
//
//   Future<List<MemoModelCreator>> fetchAndProcessCreators(
//     List<String> orderByCriteria,
//   ) async {
//     final all = <MemoModelCreator>[];
//     for (final order in orderByCriteria) {
//       _logger.info('Scraping creators ordered by: $order');
//       try {
//         final initial = await _fetchCreatorList(order);
//         if (initial.isEmpty) {
//           _logger.warning('No creators for order: $order');
//           continue;
//         }
//         final detailed = await Future.wait(
//           initial.map((c) => _safeFetchDetails(c)),
//         );
//         all.addAll(detailed.whereType<MemoModelCreator>());
//       } catch (e, s) {
//         _logger.error('Failed to process order: $order', e, s);
//       }
//     }
//     return all;
//   }
//
//   Future<MemoModelCreator?> _safeFetchDetails(MemoModelCreator c) async {
//     try {
//       return await fetchCreatorDetails(c);
//     } catch (e, s) {
//       _logger.error('Failed to load details for ${c.id}', e, s);
//       return null;
//     }
//   }
//
//   Future<List<MemoModelCreator>> _fetchCreatorList(String sortedBy) async {
//     final data = await MemoScraperUtil.createScraper(
//       'profiles$sortedBy',
//       _buildCreatorsListConfig(),
//     );
//     if (data.values.isEmpty) return [];
//     final rawItems = data.values.first;
//     if (rawItems is! List) return [];
//     final result = <MemoModelCreator>[];
//     for (final item in rawItems.whereType<Map<String, Object?>>()) {
//       final idRaw = item['id']?.toString();
//       if (idRaw == null || !idRaw.startsWith(_profileIdPrefix)) continue;
//       final id = idRaw.substring(_profileIdPrefix.length);
//       final statsRaw = item['stats'];
//       if (statsRaw is! List || statsRaw.any((s) => s is! String)) continue;
//       final stats = statsRaw.cast<String>();
//       if (stats.length < 5) continue;
//       int? parse(String v) => int.tryParse(v.replaceAll(',', ''));
//       result.add(MemoModelCreator(
//         id: id,
//         name: 'be fetched later',
//         followerCount: parse(stats[2]) ?? 0,
//         actions: parse(stats[1]) ?? 0,
//         created: stats[3],
//         lastActionDate: stats[4],
//       ));
//     }
//     return result;
//   }
//
//   Future<MemoModelCreator> fetchCreatorDetails(MemoModelCreator creator) async {
//     if (creator.id.isEmpty) return creator;
//
//     final List<Profile> profiles;
//     try {
//       profiles = await _graphClient.getProfiles([creator.id]);
//     } on GraphCashException catch (e, s) {
//       _logger.error('Graph.cash profile fetch failed for ${creator.id}', e, s);
//       return creator;
//     }
//
//     if (profiles.isEmpty) return creator;
//
//     return const GraphProfileToMemoModelCreator().map(
//       profiles.first,
//       existing: creator,
//     );
//   }
// }
