import 'dart:convert';
import 'dart:io';

/// Persists the manual-sync progress as a tiny JSON file on disk.
///
/// Shape: { "lastTx": "<hash or null>", "lastRunAt": "<RFC 3339 UTC>" }
///
/// Missing file -> empty checkpoint. Corrupt file -> FormatException (so the
/// caller can decide to abort rather than silently restart from the
/// beginning).
class ReconcileCheckpoint {
  ReconcileCheckpoint(this.file);

  final File file;

  String? _lastTx;
  DateTime? _lastRunAt;

  String? get lastTx => _lastTx;
  DateTime? get lastRunAt => _lastRunAt;

  Future<void> load() async {
    if (!await file.exists()) {
      _lastTx = null;
      _lastRunAt = null;
      return;
    }
    final raw = await file.readAsString();
    if (raw.trim().isEmpty) {
      _lastTx = null;
      _lastRunAt = null;
      return;
    }
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Checkpoint is not a JSON object');
    }
    _lastTx = decoded['lastTx'] as String?;
    final ts = decoded['lastRunAt'] as String?;
    _lastRunAt = ts == null ? null : DateTime.parse(ts);
  }

  Future<void> save({required String? lastTx, required DateTime lastRunAt}) async {
    _lastTx = lastTx;
    _lastRunAt = lastRunAt;

    final parent = file.parent;
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }

    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(jsonEncode({
      'lastTx': lastTx,
      'lastRunAt': lastRunAt.toUtc().toIso8601String(),
    }));
    await tmp.rename(file.path);
  }
}
