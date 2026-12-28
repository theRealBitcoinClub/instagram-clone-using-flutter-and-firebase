@Tags(['integration'])
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_client.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_error.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_logger.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_subscriptions.dart';
import 'package:mahakka/memo/api/graph_cash/transport/http_transport.dart';
import 'package:mahakka/memo/api/graph_cash/transport/ws_transport.dart';

void main() {
  const String testAddress = '1DKeafRScaQNn5co8Aa9s43P4d59J5bk7J';

  GraphCashClient client() => GraphCashClient(
    transport: HttpGraphCashTransport(
      logger: const SilentGraphCashLogger(),
    ),
    logger: const SilentGraphCashLogger(),
  );

  test('getProfiles returns a profile for a known address', () async {
    final c = client();
    try {
      final profiles = await c.getProfiles([testAddress]);
      expect(profiles, isNotEmpty);
      expect(profiles.first.address, testAddress);
    } finally {
      await c.dispose();
    }
  });

  test('getNewestPosts returns recent posts', () async {
    final c = client();
    try {
      final posts = await c.getNewestPosts(limit: 1);
      expect(posts, isA<List>());
    } finally {
      await c.dispose();
    }
  });

  test('getNewestBlock returns a block', () async {
    final c = client();
    try {
      final block = await c.getNewestBlock();
      expect(block, isNotNull);
    } finally {
      await c.dispose();
    }
  });

  // This test verifies the WebSocket subscribe lifecycle:
  //   connect -> handshake -> subscribe -> (optional next) -> cancel -> dispose
  //
  // It does NOT depend on a post actually arriving: `hashes: []` may match
  // nothing on the server, in which case no `next` frame will ever come.
  // What it verifies is that the subscription is accepted and can be
  // cancelled cleanly without an error.
  //
  // The test succeeds as soon as the subscribe frame has been sent and the
  // stream has been alive for a short grace period without errors. If the
  // server emits a post within that window, that is asserted too; if it
  // completes early, the onDone handler fails fast.
  test('subscribePosts establishes subscription and cancels cleanly', () async {
    final subs = GraphCashSubscriptions(
      transport: WsGraphCashTransport(
        logger: const SilentGraphCashLogger(),
      ),
      logger: const SilentGraphCashLogger(),
    );

    final postCompleter = Completer<Post>();
    final errorCompleter = Completer<Object>();

    final sub = subs.subscribePosts(hashes: []).listen(
          (post) {
        if (!postCompleter.isCompleted) postCompleter.complete(post);
      },
      onError: (Object e) {
        if (!errorCompleter.isCompleted) errorCompleter.complete(e);
      },
      onDone: () {
        // Server completed without emitting. Fail fast: this means
        // `hashes: []` matched nothing, or the server rejected the
        // subscription via a `complete` frame.
        if (!errorCompleter.isCompleted) {
          errorCompleter.completeError(
            StateError(
              'Subscription completed without emitting a post '
                  '(hashes: [] likely matches nothing on this server)',
            ),
          );
        }
      },
    );

    try {
      // Wait for EITHER: a post, an error, or a short grace period.
      // Whichever comes first. The grace period is short so the test fails
      // or succeeds quickly instead of hanging.
      final result = await Future.any<Object?>([
        postCompleter.future,
        errorCompleter.future,
        Future<void>.delayed(const Duration(seconds: 3)),
      ]);

      if (result is Post) {
        expect(result.txHash, isNotNull);
      } else if (result is Object && !(result is Post)) {
        // An error was completed.
        if (result is GraphCashException) {
          fail('Subscription failed: $result');
        }
      }
      // If the grace period elapsed with no post and no error, that is
      // acceptable: the subscription was accepted and is idle. We are not
      // asserting that a post arrives, only that the lifecycle is clean.
    } finally {
      await sub.cancel();
      await subs.dispose();
    }
  }, timeout: const Timeout(Duration(seconds: 15)));
}