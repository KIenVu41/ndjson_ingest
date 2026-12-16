import 'dart:convert';
import 'dart:io';

import 'package:ndjson_ingest/ndjson_ingest.dart';
import 'package:sqlite3/sqlite3.dart';

Future<void> main() async {
  final directory = await Directory.systemTemp.createTemp('ndjson-example-');
  try {
    final source = File('${directory.path}/inventory.ndjson');
    final databasePath = '${directory.path}/inventory.sqlite';
    final rows = List.generate(
      501,
      (index) => jsonEncode({
        'sku': 'SKU-$index',
        if (index.isEven) 'product': {'title': 'Item $index'},
      }),
    );
    await source.writeAsString('${rows.join('\n')}\n');

    final database = sqlite3.open(databasePath);
    try {
      database.execute('''
        CREATE TABLE inventory (
          item_id TEXT PRIMARY KEY NOT NULL,
          label TEXT NOT NULL
        )
      ''');
      database.execute('INSERT INTO inventory (item_id, label) VALUES (?, ?)', [
        'SKU-0',
        'Existing item',
      ]);
    } finally {
      database.close();
    }

    Future<ImportProgress> runImport({
      int? maxBatches,
      ImportCancellationToken? cancellationToken,
    }) => importNdjson(
      sourcePath: source.path,
      databasePath: databasePath,
      jobId: 'inventory-v2',
      table: 'inventory',
      columns: const {'sku': 'item_id'},
      columnPaths: const {
        'label': ['product', 'title'],
      },
      columnDefaults: const {'label': 'Unnamed item'},
      upsert: UpsertOptions(
        conflictColumns: ['item_id'],
        updateColumns: ['label'],
      ),
      maxBatches: maxBatches,
      cancellationToken: cancellationToken,
      onProgress: (progress) {
        print('Committed ${progress.rows} rows at byte ${progress.offset}.');
        if (cancellationToken != null && !progress.complete) {
          // Simulate a stop request after the saved checkpoint is displayed.
          cancellationToken.cancel();
        }
      },
    );

    final paused = await runImport(maxBatches: 1);
    print('Paused after ${paused.rows} committed rows.');

    final cancellation = ImportCancellationToken();
    try {
      await runImport(cancellationToken: cancellation);
    } on NdjsonImportCancelled catch (stopped) {
      final saved = stopped.progress;
      print(
        saved == null
            ? 'Stopped before checkpoint verification.'
            : 'Stopped after ${saved.rows} committed rows.',
      );
    }

    final resumed = await runImport();
    final verify = sqlite3.open(databasePath);
    try {
      final count = verify
          .select(
            "SELECT count(*) AS n FROM inventory WHERE label = 'Unnamed item'",
          )
          .single['n'];
      if (count != 250) throw StateError('Default values were not imported.');
      final total = verify
          .select('SELECT count(*) AS n FROM inventory')
          .single['n'];
      final label = verify.select(
        'SELECT label FROM inventory WHERE item_id = ?',
        ['SKU-0'],
      ).single['label'];
      if (total != 501 || label != 'Item 0') {
        throw StateError('UPSERT verification failed.');
      }
    } finally {
      verify.close();
    }
    print(
      'Finished with ${resumed.rows} rows (complete: ${resumed.complete}).',
    );
  } finally {
    await directory.delete(recursive: true);
  }
}
