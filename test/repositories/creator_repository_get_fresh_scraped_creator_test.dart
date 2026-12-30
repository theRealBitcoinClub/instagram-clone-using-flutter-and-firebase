@GenerateMocks([GraphCashClient])

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_client.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_link_request.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_profile.dart';
import 'package:mahakka/memo/model/memo_model_creator.dart';
import 'package:mahakka/repositories/creator_repository.dart';
import 'package:mockito/annotations.dart';
import 'package:mockito/mockito.dart';

// NOTE: generate with:
//   flutter pub run build_runner build --delete-conflicting-outputs
// Requires mockito + build_runner in dev_dependencies, and a
// `class MockGraphCashClient extends Mock implements GraphCashClient {}`
// in the generated file.
import 'creator_repository_get_fresh_scraped_creator_test.mocks.dart';

/// Helper to build a GraphProfile with only the fields we care about.
GraphProfile _profile({
  String? address,
  String? name,
  String? text,
  String? pic,
  List<String?>? linkAddresses,
}) {
  return GraphProfile(
    address: address,
    name: name,
    profileText: text,
    pic: pic,
    links: linkAddresses
        ?.map((a) => GraphLinkRequest(address: a))
        .toList(),
  );
}

void main() {
  late MockGraphCashClient mockClient;
  late ProviderContainer container;
  late CreatorRepository repo;

  setUp(() {
    mockClient = MockGraphCashClient();
    when(mockClient.dispose()).thenAnswer((_) async {});

    container = ProviderContainer(
      overrides: [
        creatorRepositoryProvider.overrideWith((ref) {
          return CreatorRepository(ref, clientFactory: () => mockClient);
        }),
      ],
    );

    // Read the repository from the container so it holds a real Ref.
    repo = container.read(creatorRepositoryProvider);
  });

  tearDown(() {
    container.dispose();
  });

  group('_getFreshScrapedCreator', () {
    test('returns null when baseCreator.id is empty', () async {
      final base = MemoModelCreator(id: '');
      final result = await repo.debugGetFreshScrapedCreator(base);
      expect(result, isNull);
      verifyNever(mockClient.getProfiles(any));
      verifyNever(mockClient.dispose());
    });

    test('returns null when primary profile list is empty', () async {
      final base = MemoModelCreator(id: 'id1');
      when(mockClient.getProfiles(['id1'])).thenAnswer((_) async => []);

      final result = await repo.debugGetFreshScrapedCreator(base);

      expect(result, isNull);
      verify(mockClient.getProfiles(['id1'])).called(1);
      verify(mockClient.dispose()).called(1);
    });

    test('maps a complete primary profile and exits early', () async {
      final base = MemoModelCreator(id: 'id1');
      when(mockClient.getProfiles(['id1'])).thenAnswer((_) async => [
        _profile(
          address: 'id1',
          name: 'Alice',
          text: 'hello',
          pic: 'https://img/a.jpg',
        ),
      ]);

      final result = await repo.debugGetFreshScrapedCreator(base);

      expect(result, isNotNull);
      expect(result!.id, 'id1');
      expect(result.name, 'Alice');
      expect(result.profileText, 'hello');
      expect(result.profileImgurUrl, 'https://img/a.jpg');
      // Early exit means only the primary was probed.
      verify(mockClient.getProfiles(['id1'])).called(1);
      verify(mockClient.dispose()).called(1);
    });

    test('merges sparse primary with linked address to fill missing fields', () async {
      final base = MemoModelCreator(id: 'id1');
      when(mockClient.getProfiles(['id1'])).thenAnswer((_) async => [
        _profile(address: 'id1', name: 'Alice', linkAddresses: ['id2']),
      ]);
      when(mockClient.getProfiles(['id2'])).thenAnswer((_) async => [
        _profile(address: 'id2', text: 'hello', pic: 'https://img/a.jpg'),
      ]);

      final result = await repo.debugGetFreshScrapedCreator(base);

      expect(result, isNotNull);
      expect(result!.id, 'id1'); // canonical id preserved
      expect(result.name, 'Alice');
      expect(result.profileText, 'hello');
      expect(result.profileImgurUrl, 'https://img/a.jpg');
      expect(result.linkAddresses, contains('id2'));
      verify(mockClient.getProfiles(['id1'])).called(1);
      verify(mockClient.getProfiles(['id2'])).called(1);
      verify(mockClient.dispose()).called(1);
    });

    test('skips null/empty fields so they do not overwrite good data', () async {
      final base = MemoModelCreator(id: 'id1');
      when(mockClient.getProfiles(['id1'])).thenAnswer((_) async => [
        _profile(
          address: 'id1',
          name: 'Alice',
          text: 'hello',
          pic: 'https://img/a.jpg',
          linkAddresses: ['id2'],
        ),
      ]);
      // id2 returns empty/null fields — must not clobber id1's data.
      when(mockClient.getProfiles(['id2'])).thenAnswer((_) async => [
        _profile(address: 'id2'),
      ]);

      final result = await repo.debugGetFreshScrapedCreator(base);

      expect(result, isNotNull);
      expect(result!.name, 'Alice');
      expect(result.profileText, 'hello');
      expect(result.profileImgurUrl, 'https://img/a.jpg');
    });

    test('discovers new link addresses while probing and follows them', () async {
      final base = MemoModelCreator(id: 'id1');
      when(mockClient.getProfiles(['id1'])).thenAnswer((_) async => [
        _profile(address: 'id1', name: 'Alice', linkAddresses: ['id2']),
      ]);
      when(mockClient.getProfiles(['id2'])).thenAnswer((_) async => [
        _profile(address: 'id2', text: 'hello', linkAddresses: ['id3']),
      ]);
      when(mockClient.getProfiles(['id3'])).thenAnswer((_) async => [
        _profile(address: 'id3', pic: 'https://img/a.jpg'),
      ]);

      final result = await repo.debugGetFreshScrapedCreator(base);

      expect(result, isNotNull);
      expect(result!.name, 'Alice');
      expect(result.profileText, 'hello');
      expect(result.profileImgurUrl, 'https://img/a.jpg');
      expect(result.linkAddresses, containsAll(['id2', 'id3']));
      verify(mockClient.getProfiles(['id1'])).called(1);
      verify(mockClient.getProfiles(['id2'])).called(1);
      verify(mockClient.getProfiles(['id3'])).called(1);
    });

    test('dedupes link addresses and does not re-probe the primary id', () async {
      final base = MemoModelCreator(id: 'id1', linkAddresses: ['id2', 'id2']);
      when(mockClient.getProfiles(['id1'])).thenAnswer((_) async => [
        _profile(address: 'id1', name: 'Alice', linkAddresses: ['id1', 'id2']),
      ]);
      when(mockClient.getProfiles(['id2'])).thenAnswer((_) async => [
        _profile(address: 'id2', text: 'hello', pic: 'https://img/a.jpg'),
      ]);

      final result = await repo.debugGetFreshScrapedCreator(base);

      expect(result, isNotNull);
      // Exactly one probe each for id1 and id2 — if id1 had been re-probed
      // (because it appears in its own links), called(1) would fail.
      verify(mockClient.getProfiles(['id1'])).called(1);
      verify(mockClient.getProfiles(['id2'])).called(1);
    });

    test('returns partial merge when no probe yields a complete profile', () async {
      final base = MemoModelCreator(id: 'id1');
      when(mockClient.getProfiles(['id1'])).thenAnswer((_) async => [
        _profile(address: 'id1', name: 'Alice', linkAddresses: ['id2']),
      ]);
      when(mockClient.getProfiles(['id2'])).thenAnswer((_) async => [
        _profile(address: 'id2', text: 'hello'),
      ]);

      final result = await repo.debugGetFreshScrapedCreator(base);

      expect(result, isNotNull);
      expect(result!.name, 'Alice');
      expect(result.profileText, 'hello');
      expect(result.profileImgurUrl, isNull);
    });

    test('swallows exceptions and returns null', () async {
      final base = MemoModelCreator(id: 'id1');
      when(mockClient.getProfiles(['id1'])).thenThrow(Exception('boom'));

      final result = await repo.debugGetFreshScrapedCreator(base);

      expect(result, isNull);
      verify(mockClient.dispose()).called(1);
    });

    test('disposes client even when getProfiles throws', () async {
      final base = MemoModelCreator(id: 'id1');
      when(mockClient.getProfiles(['id1'])).thenThrow(Exception('boom'));

      await repo.debugGetFreshScrapedCreator(base);

      verify(mockClient.dispose()).called(1);
    });

    test('seeds candidate list from baseCreator.linkAddresses', () async {
      final base = MemoModelCreator(id: 'id1', linkAddresses: ['id2']);
      when(mockClient.getProfiles(['id1'])).thenAnswer((_) async => [
        _profile(address: 'id1', name: 'Alice'),
      ]);
      when(mockClient.getProfiles(['id2'])).thenAnswer((_) async => [
        _profile(address: 'id2', text: 'hello', pic: 'https://img/a.jpg'),
      ]);

      final result = await repo.debugGetFreshScrapedCreator(base);

      expect(result, isNotNull);
      expect(result!.profileText, 'hello');
      verify(mockClient.getProfiles(['id2'])).called(1);
    });

    test('returns a creator with all-null fields when every probe is sparse', () async {
      final base = MemoModelCreator(id: 'id1');
      when(mockClient.getProfiles(['id1'])).thenAnswer((_) async => [
        _profile(address: 'id1'), // name/text/pic all null
      ]);

      final result = await repo.debugGetFreshScrapedCreator(base);

      // A creator is still returned (not null) — just with empty fields.
      expect(result, isNotNull);
      expect(result!.id, 'id1');
      expect(result.name, isEmpty);
      expect(result.profileText, isEmpty);
      expect(result.profileImgurUrl, isNull);
      verify(mockClient.getProfiles(['id1'])).called(1);
      verify(mockClient.dispose()).called(1);
    });

    test('does not treat null link addresses as candidates', () async {
      final base = MemoModelCreator(id: 'id1');
      when(mockClient.getProfiles(['id1'])).thenAnswer((_) async => [
        _profile(
          address: 'id1',
          name: 'Alice',
          // GraphLinkRequest with a null address — must be ignored.
          linkAddresses: [null],
        ),
      ]);

      final result = await repo.debugGetFreshScrapedCreator(base);

      expect(result, isNotNull);
      expect(result!.name, 'Alice');
      // Only the primary was probed; the null link produced no extra call.
      verify(mockClient.getProfiles(['id1'])).called(1);
      verify(mockClient.dispose()).called(1);
    });

    test('preserves canonical id even when the primary profile address is null', () async {
      final base = MemoModelCreator(id: 'id1');
      when(mockClient.getProfiles(['id1'])).thenAnswer((_) async => [
        _profile(
          address: null, // graph returned no address
          name: 'Alice',
          text: 'hello',
          pic: 'https://img/a.jpg',
        ),
      ]);

      final result = await repo.debugGetFreshScrapedCreator(base);

      expect(result, isNotNull);
      expect(result!.id, 'id1'); // restored from baseCreator.id
      expect(result.name, 'Alice');
    });
  });
}