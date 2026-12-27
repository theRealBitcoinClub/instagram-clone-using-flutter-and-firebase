import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mahakka/memo/sync/reconcile_checkpoint.dart';

void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('reconcile_ckpt_');
  });

  tearDown(() async {
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  test('missing file yields empty checkpoint', () async {
    final c = ReconcileCheckpoint(File('${tmp.path}/missing.json'));
    await c.load();
    expect(c.lastTx, isNull);
    expect(c.lastRunAt, isNull);
  });

  test('empty file yields empty checkpoint', () async {
    final f = File('${tmp.path}/empty.json');
    await f.writeAsString('');
    final c = ReconcileCheckpoint(f);
    await c.load();
    expect(c.lastTx, isNull);
    expect(c.lastRunAt, isNull);
  });

  test('save then load round-trips', () async {
    final f = File('${tmp.path}/nested/dir/ckpt.json');
    final c = ReconcileCheckpoint(f);
    final ts = DateTime.utc(2026, 12, 26, 22, 57);
    await c.save(lastTx: 'abc123', lastRunAt: ts);

    final c2 = ReconcileCheckpoint(f);
    await c2.load();
    expect(c2.lastTx, 'abc123');
    expect(c2.lastRunAt, ts);
  });

  test('save with null lastTx round-trips', () async {
    final f = File('${tmp.path}/ckpt.json');
    final c = ReconcileCheckpoint(f);
    await c.save(lastTx: null, lastRunAt: DateTime.utc(2026));
    final c2 = ReconcileCheckpoint(f);
    await c2.load();
    expect(c2.lastTx, isNull);
  });

  test('corrupt JSON throws FormatException', () async {
    final f = File('${tmp.path}/bad.json');
    await f.writeAsString('not json');
    final c = ReconcileCheckpoint(f);
    await expectLater(c.load(), throwsA(isA<FormatException>()));
  });

  test('non-object JSON throws FormatException', () async {
    final f = File('${tmp.path}/list.json');
    await f.writeAsString('[1,2,3]');
    final c = ReconcileCheckpoint(f);
    await expectLater(c.load(), throwsA(isA<FormatException>()));
  });
}
