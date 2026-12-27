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

  test('subscribePosts emits a post then cancels cleanly', () async {
    final subs = GraphCashSubscriptions(
      transport: WsGraphCashTransport(
        logger: const SilentGraphCashLogger(),
      ),
      logger: const SilentGraphCashLogger(),
    );
    final completer = Completer<void>();
    final sub = subs.subscribePosts(hashes: []).listen(
          (post) {
            expect(post.txHash, isNotNull);
            if (!completer.isCompleted) completer.complete();
          },
          onError: (Object e) {
            if (!completer.isCompleted) completer.completeError(e);
          },
        );
    try {
      await completer.future.timeout(const Duration(seconds: 60));
    } on GraphCashException catch (e) {
      fail('Subscription failed: $e');
    } finally {
      await sub.cancel();
      await subs.dispose();
    }
  }, timeout: const Timeout(Duration(seconds: 90)));
}
