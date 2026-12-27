import 'dart:async';

import 'package:mahakka/memo/api/graph_cash/graph_cash_client.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_error.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_logger.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_subscriptions.dart';
import 'package:mahakka/memo/api/graph_cash/models/graph_post.dart';
import 'package:mahakka/memo/ingest/ingest_result.dart';
import 'package:mahakka/memo/ingest/post_ingest_service.dart';

/// Owns the WebSocket subscription to Graph.cash's posts(hashes: []) stream
/// and feeds each incoming GraphPost into PostIngestService.
///
/// start() opens the subscription (idempotent). stop() cancels (idempotent).
/// On stream error or close, restarts after restartDelay, up to maxRestarts
/// times. If maxRestarts is exceeded, the manager stops itself.
class SubscriptionManager {
  SubscriptionManager({
    required GraphCashSubscriptions subscriptions,
    required PostIngestService ingest,
    GraphCashLogger logger = const DevGraphCashLogger(),
    Duration restartDelay = const Duration(seconds: 5),
    int maxRestarts = 5,
  })  : _subscriptions = subscriptions,
        _ingest = ingest,
        _logger = logger,
        _restartDelay = restartDelay,
        _maxRestarts = maxRestarts;

  final GraphCashSubscriptions _subscriptions;
  final PostIngestService _ingest;
  final GraphCashLogger _logger;
  final Duration _restartDelay;
  final int _maxRestarts;

  StreamSubscription<Post>? _sub;
  Timer? _restartTimer;
  int _restartCount = 0;
  bool _running = false;

  bool get isRunning => _running;

  void start() {
    if (_running) return;
    _running = true;
    _open();
  }

  void stop() {
    _running = false;
    _restartTimer?.cancel();
    _restartTimer = null;
    _sub?.cancel();
    _sub = null;
    _restartCount = 0;
  }

  void _open() {
    if (!_running) return;
    _logger.info('Subscription: opening posts(hashes: [])');
    try {
      _sub = _subscriptions.subscribePosts(hashes: const []).listen(
        _handlePost,
        onError: _handleError,
        onDone: _handleDone,
        cancelOnError: false,
      );
    } catch (e, s) {
      _logger.error('Subscription: failed to open', e, s);
      _scheduleRestart();
    }
  }

  Future<void> _handlePost(Post post) async {
    final IngestResult r = await _ingest.ingest(post);
    if (r.isWritten) {
      _logger.info('Subscription: ingested ${r.txHash}');
    } else if (r.isSkipped) {
      _logger.info('Subscription: skipped ${r.txHash}');
    } else {
      _logger.warning('Subscription: failed to ingest ${r.txHash}: ${r.error}');
    }
  }

  void _handleError(Object error, StackTrace stack) {
    if (error is GraphCashSubscriptionException) {
      _logger.warning('Subscription: server-side error frame: ${error.message}');
    } else if (error is GraphCashNetworkException) {
      _logger.warning('Subscription: network error: ${error.message}');
    } else {
      _logger.error('Subscription: unexpected error', error, stack);
    }
    _scheduleRestart();
  }

  void _handleDone() {
    if (!_running) return;
    _logger.warning('Subscription: stream closed by server; will restart');
    _scheduleRestart();
  }

  void _scheduleRestart() {
    if (!_running) return;
    if (_restartCount >= _maxRestarts) {
      _logger.error('Subscription: reached maxRestarts=$_maxRestarts; giving up');
      _running = false;
      return;
    }
    _restartCount++;
    _sub?.cancel();
    _sub = null;
    _restartTimer?.cancel();
    _restartTimer = Timer(_restartDelay, () {
      if (_running) _open();
    });
  }
}
