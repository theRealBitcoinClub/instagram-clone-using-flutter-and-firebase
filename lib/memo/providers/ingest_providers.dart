import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mahakka/memo/ingest/post_filter.dart';
import 'package:mahakka/memo/ingest/post_firestore_writer.dart';
import 'package:mahakka/memo/ingest/post_ingest_service.dart';
import 'package:mahakka/memo/ingest/topic_resolver.dart';
import 'package:mahakka/memo/providers/graph_cash_providers.dart';
import 'package:mahakka/memo/subscriptions/subscription_manager.dart';

/// The FirebaseFirestore.instance singleton. Tests override this with a
/// FakeFirebaseFirestore.
final firebaseFirestoreProvider = Provider<FirebaseFirestore>((ref) {
  return FirebaseFirestore.instance;
});

final postFilterProvider =
    Provider<PostFilter>((ref) => const PostFilter());

final topicResolverProvider =
    Provider<TopicResolver>((ref) => const TopicResolver());

final postFirestoreWriterProvider = Provider<PostFirestoreWriter>((ref) {
  return PostFirestoreWriter(firestore: ref.watch(firebaseFirestoreProvider));
});

final postIngestServiceProvider = Provider<PostIngestService>((ref) {
  return PostIngestService(
    writer: ref.watch(postFirestoreWriterProvider),
    filter: ref.watch(postFilterProvider),
    topicResolver: ref.watch(topicResolverProvider),
  );
});

final subscriptionManagerProvider = Provider<SubscriptionManager>((ref) {
  final m = SubscriptionManager(
    subscriptions: ref.watch(graphCashSubscriptionsProvider),
    ingest: ref.watch(postIngestServiceProvider),
    logger: ref.watch(graphCashLoggerProvider),
  );
  ref.onDispose(m.stop);
  return m;
});
