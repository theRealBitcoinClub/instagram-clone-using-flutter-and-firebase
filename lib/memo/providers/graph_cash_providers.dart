import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_client.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_logger.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_subscriptions.dart';
import 'package:mahakka/memo/api/graph_cash/transport/graph_cash_transport.dart';
import 'package:mahakka/memo/api/graph_cash/transport/http_transport.dart';
import 'package:mahakka/memo/api/graph_cash/transport/ws_transport.dart';

/// App-wide Graph.cash providers.
///
/// Two transports are exposed separately because they serve different
/// purposes:
///   - httpGraphCashTransportProvider — one-shot queries. Used by the manual
///     reconcile job (which does not run inside the app) and by ad-hoc
///     lookups.
///   - wsGraphCashTransportProvider — subscriptions. Used by the app's
///     in-process SubscriptionManager.
///
/// Both are Provider singletons so the WS socket is shared across all
/// subscription consumers (WsGraphCashTransport shares one socket among
/// concurrent subscribers by design).
final graphCashLoggerProvider = Provider<GraphCashLogger>((ref) {
  return const DevGraphCashLogger();
});

final httpGraphCashTransportProvider = Provider<GraphCashTransport>((ref) {
  return HttpGraphCashTransport(logger: ref.watch(graphCashLoggerProvider));
});

final wsGraphCashTransportProvider = Provider<GraphCashTransport>((ref) {
  final t = WsGraphCashTransport(logger: ref.watch(graphCashLoggerProvider));
  ref.onDispose(t.dispose);
  return t;
});

final graphCashClientProvider = Provider<GraphCashClient>((ref) {
  final c = GraphCashClient(
    transport: ref.watch(httpGraphCashTransportProvider),
    logger: ref.watch(graphCashLoggerProvider),
  );
  ref.onDispose(c.dispose);
  return c;
});

final graphCashSubscriptionsProvider = Provider<GraphCashSubscriptions>((ref) {
  final s = GraphCashSubscriptions(
    transport: ref.watch(wsGraphCashTransportProvider),
    logger: ref.watch(graphCashLoggerProvider),
  );
  ref.onDispose(s.dispose);
  return s;
});
