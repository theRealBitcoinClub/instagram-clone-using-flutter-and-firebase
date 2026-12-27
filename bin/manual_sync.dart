// Manual reconcile CLI.
//
// Run from the repo root on the machine you want to do the backfill from:
//
//   dart run bin/manual_sync.dart --firebase-options tool/firebase_options.json
//   dart run bin/manual_sync.dart --firebase-options tool/firebase_options.json \
//        --page-size 50 --max-pages 10
//   dart run bin/manual_sync.dart --firebase-options tool/firebase_options.json \
//        --checkpoint tool/.sync_checkpoint.json
//   dart run bin/manual_sync.dart --firebase-options tool/firebase_options.json \
//        --reset-checkpoint
//
// This entry point is NOT part of the Flutter app; it uses the pure-Dart parts
// of the package (GraphCashClient, PostIngestService, ReconcileJob) plus
// cloud_firestore + firebase_core. Firebase must be initialized before the
// first Firestore write; we do that explicitly here.
//
// The app does NOT run this job. The app only runs SubscriptionManager.
// See MIGRATION.md for the full operational story.

import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_client.dart';
import 'package:mahakka/memo/api/graph_cash/graph_cash_logger.dart';
import 'package:mahakka/memo/api/graph_cash/transport/http_transport.dart';
import 'package:mahakka/memo/ingest/post_firestore_writer.dart';
import 'package:mahakka/memo/ingest/post_ingest_service.dart';
import 'package:mahakka/memo/sync/reconcile_checkpoint.dart';
import 'package:mahakka/memo/sync/reconcile_job.dart';

Future<void> main(List<String> args) async {
  final opts = _parse(args);
  if (opts.help) {
    stdout.writeln(_usage);
    return;
  }

  if (opts.firebaseOptionsPath == null) {
    stderr.writeln('ERROR: --firebase-options <path> is required.');
    stderr.writeln('See MIGRATION.md "Manual sync" for how to produce it.');
    exitCode = 2;
    return;
  }

  final raw = await File(opts.firebaseOptionsPath!).readAsString();
  final decoded = jsonDecode(raw);
  if (decoded is! Map<String, dynamic>) {
    stderr.writeln('ERROR: firebase options file is not a JSON object.');
    exitCode = 2;
    return;
  }

  await Firebase.initializeApp(
    options: FirebaseOptions(
      apiKey: decoded['apiKey'] as String? ?? '',
      appId: decoded['appId'] as String? ?? '',
      messagingSenderId: decoded['messagingSenderId'] as String? ?? '',
      projectId: decoded['projectId'] as String? ?? '',
      databaseURL: decoded['databaseURL'] as String?,
      storageBucket: decoded['storageBucket'] as String?,
    ),
  );

  final firestore = FirebaseFirestore.instance;

  final checkpoint = ReconcileCheckpoint(File(opts.checkpointPath));
  if (opts.resetCheckpoint && await checkpoint.file.exists()) {
    await checkpoint.file.delete();
    stdout.writeln('Checkpoint reset: ${checkpoint.file.path}');
  }

  const logger = DevGraphCashLogger();

  final client = GraphCashClient(
    transport: HttpGraphCashTransport(logger: logger),
    logger: logger,
  );

  final ingest = PostIngestService(
    writer: PostFirestoreWriter(firestore: firestore, maxAttempts: 3),
  );

  final job = ReconcileJob(
    client: client,
    ingest: ingest,
    checkpoint: checkpoint,
    logger: logger,
    pageSize: opts.pageSize,
    maxPages: opts.maxPages,
  );

  stdout.writeln(
    'Starting reconcile (pageSize=${opts.pageSize}, '
    'maxPages=${opts.maxPages ?? "unbounded"}, '
    'checkpoint=${opts.checkpointPath})',
  );
  final summary = await job.run();
  stdout.writeln(summary.toString());
  if (summary.failedHashes.isNotEmpty) {
    stdout.writeln('FAILED tx_hashes (re-ingest manually):');
    for (final h in summary.failedHashes) {
      stdout.writeln('  $h');
    }
  }
  await client.dispose();
  exitCode = summary.aborted ? 1 : 0;
}

// -----------------------------------------------------------------------------
// tiny arg parser — no external dep so the script stays portable
// -----------------------------------------------------------------------------

class _Opts {
  bool help = false;
  bool verbose = false;
  bool resetCheckpoint = false;
  int pageSize = 100;
  int? maxPages;
  String checkpointPath = 'tool/.sync_checkpoint.json';
  String? firebaseOptionsPath;
}

_Opts _parse(List<String> args) {
  final o = _Opts();
  var i = 0;
  while (i < args.length) {
    final a = args[i];
    switch (a) {
      case '-h':
      case '--help':
        o.help = true;
        return o;
      case '-v':
      case '--verbose':
        o.verbose = true;
        i++;
        break;
      case '--reset-checkpoint':
        o.resetCheckpoint = true;
        i++;
        break;
      case '--page-size':
        o.pageSize = int.parse(args[++i]);
        i++;
        break;
      case '--max-pages':
        o.maxPages = int.parse(args[++i]);
        i++;
        break;
      case '--checkpoint':
        o.checkpointPath = args[++i];
        i++;
        break;
      case '--firebase-options':
        o.firebaseOptionsPath = args[++i];
        i++;
        break;
      default:
        stderr.writeln('Unknown argument: $a');
        stderr.writeln(_usage);
        exit(2);
    }
  }
  return o;
}

const String _usage = r'''
Manual Graph.cash reconcile — walks posts_newest, upserts to Firestore.

Usage:
  dart run bin/manual_sync.dart --firebase-options <path> [options]

Required:
  --firebase-options <path>   JSON file with {apiKey, appId, messagingSenderId,
                              projectId, databaseURL?, storageBucket?}.
                              See MIGRATION.md "Manual sync" for how to produce it.

Options:
  --page-size <n>             posts_newest page size (default 100)
  --max-pages <n>             stop after n pages (default: run to completion)
  --checkpoint <path>         checkpoint file (default tool/.sync_checkpoint.json)
  --reset-checkpoint          delete the checkpoint before running
  -v, --verbose               verbose log output
  -h, --help                  show this help
''';
