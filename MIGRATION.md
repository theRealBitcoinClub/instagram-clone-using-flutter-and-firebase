# Stage 2 migration — Graph.cash ingest, reconcile, subscriptions

This document describes what stage 2 adds on top of stage 1, what to delete,
how to run the manual reconcile, and what you still need to configure in
Firebase.

## What stage 2 adds

Ingest pipeline:

- `lib/memo/ingest/post_filter.dart` — pure filter. A post is persisted iff
  its text has a `#hashtag` OR an `@topic`, OR `Post.room.name != null`.
- `lib/memo/ingest/topic_resolver.dart` — pure topic/tag/text resolver. Room
  wins over first `@topic`; later `@topic` mentions stay in the text; tags
  keep the `#` and original case.
- `lib/memo/ingest/post_firestore_writer.dart` — upsert to Firestore by
  `tx_hash` with `merge: true`. Retries 3× with backoff on any Firestore
  exception; wraps the last failure in `GraphCashIngestException`.
- `lib/memo/ingest/post_ingest_service.dart` — the single pipeline for both
  HTTP and WS paths. Returns `IngestResult` (never throws for one post).

Sync (manual):

- `lib/memo/sync/reconcile_checkpoint.dart` — JSON file on disk
  (default `tool/.sync_checkpoint.json`). Atomic save via temp+rename.
- `lib/memo/sync/reconcile_job.dart` — walks `posts_newest` backward from
  the checkpoint. On transport error the checkpoint is NOT advanced. On
  per-post writer failure the checkpoint IS advanced (retrying the whole
  page for one poisoned post would stall the backfill forever); the failed
  tx_hashes are printed so you can re-ingest them.
- `bin/manual_sync.dart` — CLI entry point. Run with
  `dart run bin/manual_sync.dart --firebase-options <path>`.

Subscriptions (in-app):

- `lib/memo/subscriptions/subscription_manager.dart` — opens
  `posts(hashes: [])`, feeds each frame through `PostIngestService`,
  restarts after error/close with backoff, caps at `maxRestarts = 5`.

Providers:

- `lib/memo/providers/graph_cash_providers.dart` — the two transports
  (`httpGraphCashTransportProvider`, `wsGraphCashTransportProvider`) and the
  two facades (`graphCashClientProvider`, `graphCashSubscriptionsProvider`).
  Both are `Provider`s so the WS socket is shared across subscribers.
- `lib/memo/providers/ingest_providers.dart` — `firebaseFirestoreProvider`,
  `postFirestoreWriterProvider`, `postIngestServiceProvider`,
  `subscriptionManagerProvider`.

## Wire the SubscriptionManager into the app

In `lib/screens/home.dart`, `_HomeSceenState.initState` is the authenticated
shell — that's the right hook. Add near the existing `ref.read(...)` calls:

```dart
// after existing init, around the existing ref.read(backgroundScraperManagerProvider)
context.afterBuild(refreshUI: false, () {
  ref.read(subscriptionManagerProvider).start();
});
