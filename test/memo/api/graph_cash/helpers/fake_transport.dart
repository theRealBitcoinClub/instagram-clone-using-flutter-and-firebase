import 'dart:async';

import 'package:mahakka/memo/api/graph_cash/graph_cash_error.dart';
import 'package:mahakka/memo/api/graph_cash/transport/graph_cash_transport.dart';

class FakeTransport implements GraphCashTransport {
  FakeTransport();

  final List<Map<String, dynamic>> calls = [];
  final List<Map<String, dynamic>> subscribeCalls = [];
  final List<StreamController<Map<String, dynamic>>> _controllers = [];

  Map<String, dynamic>? nextResult;
  Object? nextError;
  Stream<Map<String, dynamic>>? subscriptionStream;

  int disposeCount = 0;

  @override
  Future<Map<String, dynamic>> execute(
    String query, {
    Map<String, dynamic>? variables,
    String? operationName,
  }) async {
    calls.add({
      'query': query,
      'variables': variables,
      'operationName': operationName,
    });
    if (nextError != null) {
      final e = nextError!;
      nextError = null;
      throw e;
    }
    return nextResult ?? <String, dynamic>{};
  }

  @override
  Stream<Map<String, dynamic>> subscribe(
    String query, {
    Map<String, dynamic>? variables,
    String? operationName,
  }) {
    subscribeCalls.add({
      'query': query,
      'variables': variables,
      'operationName': operationName,
    });
    if (subscriptionStream != null) return subscriptionStream!;
    final c = StreamController<Map<String, dynamic>>();
    _controllers.add(c);
    return c.stream;
  }

  void pushFrame(Map<String, dynamic> data) {
    if (_controllers.isEmpty) {
      throw StateError('No active subscription');
    }
    _controllers.last.add(data);
  }

  @override
  Future<void> dispose() async {
    disposeCount++;
    for (final c in _controllers) {
      if (!c.isClosed) await c.close();
    }
    _controllers.clear();
  }
}

class ThrowingTransport extends FakeTransport {
  ThrowingTransport(this.error);
  final Object error;

  @override
  Future<Map<String, dynamic>> execute(
    String query, {
    Map<String, dynamic>? variables,
    String? operationName,
  }) async {
    throw error;
  }
}

typedef TransportException = GraphCashException;

// --- Extensions for subscription tests -------------------------------------

extension FakeTransportSubscriptions on FakeTransport {
  /// Fails the current subscription stream with [error].
  void failWith(Object error) {
    if (_controllers.isEmpty) {
      throw StateError('No active subscription');
    }
    _controllers.last.addError(error);
  }

  /// Completes the current subscription stream.
  void completeStream() {
    if (_controllers.isEmpty) {
      throw StateError('No active subscription');
    }
    final c = _controllers.removeLast();
    if (!c.isClosed) c.close();
  }
}
