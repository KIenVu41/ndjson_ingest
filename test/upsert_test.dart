import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ndjson_ingest/ndjson_ingest.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late Directory temp;
  late File source;
  late String target;
  late Database db;
  setUp(() {
    temp = Directory.systemTemp.createTempSync('ndjson-upsert-');
    addTearDown(() => temp.deleteSync(recursive: true));
    source = File('${temp.path}/source.ndjson');
    target = '${temp.path}/target.sqlite';
    db = sqlite3.open(target);
    addTearDown(db.close);
    db.execute('PRAGMA foreign_keys = ON');
    db.execute('''CREATE TABLE products (
      id INTEGER PRIMARY KEY, name TEXT NOT NULL,
      price INTEGER CHECK(price >= 0), local_note TEXT DEFAULT 'local'
    )''');
  });
  UpsertOptions options() =>
      UpsertOptions(conflictColumns: ['id'], updateColumns: ['name', 'price']);
  void write(List<Map<String, Object?>> rows) =>
      source.writeAsStringSync('${rows.map(jsonEncode).join('\n')}\n');
  Future<ImportProgress> run({
    UpsertOptions? upsert,
    Map<String, String> columns = const {
      'id': 'id',
      'name': 'name',
      'price': 'price',
    },
    Map<String, List<Object>> paths = const {},
    Map<String, Object?> defaults = const {},
    String table = 'products',
    String jobId = 'catalog',
    int batchRows = 2,
    int? maxBatches,
    void Function(ImportProgress)? onProgress,
    ImportCancellationToken? cancellationToken,
  }) => importNdjson(
    sourcePath: source.path,
    databasePath: target,
    jobId: jobId,
    table: table,
    columns: columns,
    columnPaths: paths,
    columnDefaults: defaults,
    upsert: upsert,
    batchRows: batchRows,
    maxBatches: maxBatches,
    onProgress: onProgress,
    cancellationToken: cancellationToken,
  );
  List<Map<String, Object?>> rows() => db
      .select('SELECT id, name, price, local_note FROM products ORDER BY id')
      .map((row) => Map<String, Object?>.from(row))
      .toList();

  test('inserts new rows and only updates explicitly selected columns', () async {
    db.execute(
      "INSERT INTO products VALUES (1, 'old', 10, 'private local note')",
    );
    db.execute(
      'CREATE TABLE child (id INTEGER REFERENCES products(id) ON DELETE CASCADE)',
    );
    db.execute('INSERT INTO child VALUES (1)');
    write([
      {'id': 1, 'name': 'incoming', 'price': 20},
      {'id': 2, 'name': 'new', 'price': 30},
    ]);
    final result = await run(
      upsert: UpsertOptions(conflictColumns: ['ID'], updateColumns: ['PRICE']),
    );
    expect(result, (rows: 2, offset: source.lengthSync(), complete: true));
    expect(rows(), [
      {'id': 1, 'name': 'old', 'price': 20, 'local_note': 'private local note'},
      {'id': 2, 'name': 'new', 'price': 30, 'local_note': 'local'},
    ]);
    expect(db.select('SELECT id FROM child'), [
      {'id': 1},
    ]);
  });

  test(
    'repeated keys across batches follow source order and count source rows',
    () async {
      write([
        for (var i = 1; i <= 3; i++) {'id': 1, 'name': 'name$i', 'price': i},
      ]);
      final result = await run(upsert: options(), batchRows: 1);
      expect(result.rows, 3);
      expect(rows(), [
        {'id': 1, 'name': 'name3', 'price': 3, 'local_note': 'local'},
      ]);
      expect(await run(upsert: options()), result);
      expect(rows(), hasLength(1));
    },
  );

  test(
    'nested paths and defaults overwrite selected columns, including null',
    () async {
      db.execute("INSERT INTO products VALUES (1, 'old', 10, 'keep')");
      write([
        {'id': 1},
        {
          'id': 2,
          'product': {'name': 'nested'},
          'amount': null,
        },
      ]);
      await run(
        upsert: options(),
        columns: {'id': 'id', 'amount': 'price'},
        paths: {
          'name': ['product', 'name'],
        },
        defaults: {'name': 'fallback', 'price': null},
      );
      expect(rows(), [
        {'id': 1, 'name': 'fallback', 'price': null, 'local_note': 'keep'},
        {'id': 2, 'name': 'nested', 'price': null, 'local_note': 'local'},
      ]);
    },
  );

  test('composite conflict targets and column ordering survive resume', () async {
    db.execute(
      'CREATE TABLE localized (sku TEXT NOT NULL, locale TEXT NOT NULL, name TEXT, price INTEGER, UNIQUE(sku, locale))',
    );
    write([
      {'sku': 'a', 'locale': 'en', 'name': 'one', 'price': 1},
      {'sku': 'a', 'locale': 'en', 'name': 'two', 'price': 2},
    ]);
    final keys = ['sku', 'locale'];
    final updates = ['price', 'name'];
    final opts = UpsertOptions(conflictColumns: keys, updateColumns: updates);
    keys.clear();
    updates.clear();
    expect(() => opts.conflictColumns.add('name'), throwsUnsupportedError);
    expect(() => opts.updateColumns.clear(), throwsUnsupportedError);
    final columns = {
      'sku': 'sku',
      'locale': 'locale',
      'name': 'name',
      'price': 'price',
    };
    final paused = await run(
      table: 'localized',
      columns: columns,
      upsert: opts,
      batchRows: 1,
      maxBatches: 1,
    );
    expect(paused.rows, 1);
    final result = await run(
      table: 'localized',
      columns: columns,
      upsert: UpsertOptions(
        conflictColumns: ['LOCALE', 'SKU'],
        updateColumns: ['NAME', 'PRICE'],
      ),
    );
    expect(result.rows, 2);
    expect(db.select('SELECT * FROM localized'), [
      {'sku': 'a', 'locale': 'en', 'name': 'two', 'price': 2},
    ]);
  });

  test('nullable UNIQUE keys retain SQLite null semantics', () async {
    db.execute(
      'CREATE TABLE nullable_keys (external_id TEXT UNIQUE, name TEXT)',
    );
    write([
      {'id': null, 'name': 'first'},
      {'id': null, 'name': 'second'},
    ]);
    final result = await run(
      table: 'nullable_keys',
      columns: {'id': 'external_id', 'name': 'name'},
      upsert: UpsertOptions(
        conflictColumns: ['external_id'],
        updateColumns: ['name'],
      ),
    );
    expect(result.rows, 2);
    expect(db.select('SELECT name FROM nullable_keys'), [
      {'name': 'first'},
      {'name': 'second'},
    ]);
  });

  for (final kind in ['check', 'not null', 'unique', 'foreign key']) {
    test(
      '$kind failure rolls back updates, inserts and checkpoint together',
      () async {
        db.execute("INSERT INTO products VALUES (1, 'old', 10, 'keep')");
        if (kind == 'unique') {
          db.execute('CREATE UNIQUE INDEX unique_name ON products(name)');
          db.execute(
            "INSERT INTO products VALUES (9, 'SYNTHETIC_SECRET', 9, 'keep')",
          );
        }
        if (kind == 'foreign key') {
          db.execute('CREATE TABLE parent (id INTEGER PRIMARY KEY)');
          db.execute('INSERT INTO parent VALUES (1)');
          db.execute(
            'ALTER TABLE products ADD COLUMN parent_id INTEGER REFERENCES parent(id)',
          );
        }
        final first = {
          'id': 1,
          'name': 'changed',
          'price': 20,
          if (kind == 'foreign key') 'parent_id': 1,
        };
        final second = <String, Object?>{
          'id': 2,
          'name': kind == 'not null' ? null : 'SYNTHETIC_SECRET',
          'price': kind == 'check' ? -1 : 30,
          if (kind == 'foreign key') 'parent_id': 99,
        };
        write([first, second]);
        final snapshots = <ImportProgress>[];
        await expectLater(
          run(
            upsert: options(),
            columns: {
              'id': 'id',
              'name': 'name',
              'price': 'price',
              if (kind == 'foreign key') 'parent_id': 'parent_id',
            },
            onProgress: snapshots.add,
          ),
          throwsA(
            isA<NdjsonImportException>()
                .having((e) => e.code, 'code', NdjsonImportErrorCode.sqlite)
                .having((e) => e.sqliteCode, 'SQLite code', isNotNull)
                .having((e) => e.line, 'line', 2)
                .having(
                  (e) => e.byteOffset,
                  'offset',
                  utf8.encode('${jsonEncode(first)}\n').length,
                )
                .having(
                  (e) => e.toString(),
                  'redacted',
                  allOf(
                    isNot(contains('SYNTHETIC_SECRET')),
                    isNot(contains('INSERT')),
                    isNot(contains(temp.path)),
                  ),
                ),
          ),
        );
        expect(rows().first, {
          'id': 1,
          'name': 'old',
          'price': 10,
          'local_note': 'keep',
        });
        expect(rows(), hasLength(kind == 'unique' ? 2 : 1));
        expect(snapshots.last, (rows: 0, offset: 0, complete: false));
        expect(
          db.select(
            'SELECT rows_committed, next_offset FROM ndjson_import_jobs',
          ),
          [
            {'rows_committed': 0, 'next_offset': 0},
          ],
        );
      },
    );
  }

  test(
    'a constraint failure during DO UPDATE rolls back the entire batch',
    () async {
      db.execute("INSERT INTO products VALUES (1, 'old', 10, 'keep')");
      db.execute(
        'ALTER TABLE products ADD COLUMN ceiling INTEGER NOT NULL DEFAULT 100 CHECK(price <= ceiling)',
      );
      db.execute('UPDATE products SET ceiling = 10 WHERE id = 1');
      write([
        {'id': 2, 'name': 'new', 'price': 20},
        {'id': 1, 'name': 'bad', 'price': 30},
      ]);
      await expectLater(
        run(upsert: options()),
        throwsA(isA<NdjsonImportException>().having((e) => e.line, 'line', 2)),
      );
      expect(rows(), [
        {'id': 1, 'name': 'old', 'price': 10, 'local_note': 'keep'},
      ]);
      expect(
        db
            .select('SELECT rows_committed FROM ndjson_import_jobs')
            .single['rows_committed'],
        0,
      );
    },
  );

  for (final policy in ['IGNORE', 'REPLACE']) {
    test(
      'UPSERT cannot inherit schema-level $policy on another unique key',
      () async {
        db.execute(
          'CREATE TABLE guarded (id INTEGER PRIMARY KEY, name TEXT UNIQUE ON CONFLICT $policy)',
        );
        db.execute("INSERT INTO guarded VALUES (1, 'existing')");
        write([
          {'id': 2, 'name': 'existing'},
        ]);
        await expectLater(
          run(
            table: 'guarded',
            columns: {'id': 'id', 'name': 'name'},
            upsert: UpsertOptions(
              conflictColumns: ['id'],
              updateColumns: ['name'],
            ),
          ),
          throwsA(isA<NdjsonImportException>()),
        );
        expect(db.select('SELECT * FROM guarded'), [
          {'id': 1, 'name': 'existing'},
        ]);
      },
    );
  }

  test(
    'later failure preserves prior committed updates and their checkpoint',
    () async {
      db.execute("INSERT INTO products VALUES (1, 'old', 10, 'keep')");
      write([
        {'id': 1, 'name': 'committed', 'price': 20},
        {'id': 2, 'name': 'committed new', 'price': 2},
        {'id': 1, 'name': 'pending', 'price': 30},
        {'id': 3, 'name': 'bad', 'price': -1},
      ]);
      final snapshots = <ImportProgress>[];
      await expectLater(
        run(upsert: options(), onProgress: snapshots.add),
        throwsA(isA<NdjsonImportException>().having((e) => e.line, 'line', 4)),
      );
      expect(rows(), [
        {'id': 1, 'name': 'committed', 'price': 20, 'local_note': 'keep'},
        {'id': 2, 'name': 'committed new', 'price': 2, 'local_note': 'local'},
      ]);
      expect(snapshots.last.rows, 2);
      expect(
        db.select('SELECT rows_committed, next_offset FROM ndjson_import_jobs'),
        [
          {'rows_committed': 2, 'next_offset': snapshots.last.offset},
        ],
      );
    },
  );

  test(
    'concurrent workers do not replay UPSERT side effects for one job',
    () async {
      db.execute('CREATE TABLE writes (n INTEGER)');
      db.execute(
        'CREATE TRIGGER count_insert AFTER INSERT ON products BEGIN INSERT INTO writes VALUES (1); END',
      );
      db.execute(
        'CREATE TRIGGER count_update AFTER UPDATE ON products BEGIN INSERT INTO writes VALUES (1); END',
      );
      write([
        for (var i = 0; i < 61; i++) {'id': 1, 'name': 'item', 'price': i},
      ]);
      await Future.wait(
        List.generate(2, (_) async {
          try {
            await run(upsert: options(), batchRows: 2);
          } on StateError catch (e) {
            expect(e.message, contains('Another worker changed'));
          }
        }),
      );
      expect((await run(upsert: options())).rows, 61);
      expect(db.select('SELECT count(*) AS n FROM writes').single['n'], 61);
      expect(rows().single['price'], 60);
    },
  );

  test(
    'missing conflict constraint fails safely before opening a job',
    () async {
      write([
        {'id': 1, 'name': 'SYNTHETIC_SECRET', 'price': 1},
      ]);
      await expectLater(
        run(
          upsert: UpsertOptions(
            conflictColumns: ['name'],
            updateColumns: ['price'],
          ),
        ),
        throwsA(
          isA<NdjsonImportException>()
              .having((e) => e.code, 'code', NdjsonImportErrorCode.sqlite)
              .having((e) => e.line, 'no row for prepare failure', isNull)
              .having(
                (e) => e.toString(),
                'redacted',
                isNot(contains('SYNTHETIC_SECRET')),
              ),
        ),
      );
      expect(
        db.select(
          "SELECT name FROM sqlite_master WHERE name = 'ndjson_import_jobs'",
        ),
        isEmpty,
      );
    },
  );

  test('invalid configuration is rejected before I/O', () {
    for (final (keys, updates) in <(List<String>, List<String>)>[
      ([], ['price']),
      (['id'], []),
      (['id', 'ID'], ['price']),
      (['id'], ['price', 'PRICE']),
      (['id'], ['ID']),
      ([''], ['price']),
      (['id'], ['bad\u0000name']),
    ]) {
      expect(
        () => UpsertOptions(conflictColumns: keys, updateColumns: updates),
        throwsArgumentError,
      );
    }
    for (final opts in [
      UpsertOptions(conflictColumns: ['unknown'], updateColumns: ['price']),
      UpsertOptions(conflictColumns: ['id'], updateColumns: ['unknown']),
    ]) {
      expect(() => run(upsert: opts), throwsArgumentError);
    }
    expect(
      db.select(
        "SELECT name FROM sqlite_master WHERE name = 'ndjson_import_jobs'",
      ),
      isEmpty,
    );
  });

  test(
    'resume rejects mode, conflict and update changes before reporting progress',
    () async {
      db.execute('CREATE UNIQUE INDEX unique_name ON products(name)');
      write([
        {'id': 1, 'name': 'a', 'price': 1},
        {'id': 2, 'name': 'b', 'price': 2},
      ]);
      final paused = await run(upsert: options(), batchRows: 1, maxBatches: 1);
      final snapshots = <ImportProgress>[];
      for (final opts in <UpsertOptions?>[
        null,
        UpsertOptions(conflictColumns: ['id'], updateColumns: ['price']),
        UpsertOptions(conflictColumns: ['name'], updateColumns: ['price']),
      ]) {
        await expectLater(
          run(upsert: opts, onProgress: snapshots.add),
          throwsStateError,
        );
      }
      expect(snapshots, isEmpty);
      expect(
        db.select('SELECT rows_committed, next_offset FROM ndjson_import_jobs'),
        [
          {'rows_committed': paused.rows, 'next_offset': paused.offset},
        ],
      );
      expect((await run(upsert: options())).rows, 2);
    },
  );

  test(
    'without UPSERT the 0.6 defaults digest and strict INSERT are preserved',
    () async {
      write([
        {'id': 1, 'price': 1},
        {'id': 2, 'price': 2},
      ]);
      String digest(Object value) =>
          sha256.convert(utf8.encode(jsonEncode(value))).toString();
      final expected = digest([
        digest([
          'products',
          '1',
          {'id': 'id', 'name': 'name', 'price': 'price'},
        ]),
        'columnDefaults',
        ['name', 'fallback'],
      ]);
      await run(defaults: {'name': 'fallback'}, batchRows: 1, maxBatches: 1);
      expect(
        db
            .select('SELECT mapping_sha256 FROM ndjson_import_jobs')
            .single['mapping_sha256'],
        expected,
      );
      await expectLater(
        run(defaults: {'name': 'fallback'}, upsert: options()),
        throwsStateError,
      );
      expect((await run(defaults: {'name': 'fallback'})).rows, 2);
      await expectLater(
        run(defaults: {'name': 'fallback'}, jobId: 'new-job'),
        throwsA(isA<NdjsonImportException>()),
      );
      expect(rows(), hasLength(2));
    },
  );

  test(
    'UPSERT progress, pause and cooperative cancellation resume exactly once',
    () async {
      write([
        {'id': 1, 'name': 'a', 'price': 1},
        {'id': 1, 'name': 'b', 'price': 2},
        {'id': 2, 'name': 'c', 'price': 3},
      ]);
      final paused = await run(upsert: options(), batchRows: 1, maxBatches: 1);
      final token = ImportCancellationToken();
      final snapshots = <ImportProgress>[];
      await expectLater(
        run(
          upsert: options(),
          cancellationToken: token,
          onProgress: (p) {
            snapshots.add(p);
            token.cancel();
          },
        ),
        throwsA(
          isA<NdjsonImportCancelled>().having(
            (e) => e.progress,
            'checkpoint',
            paused,
          ),
        ),
      );
      expect(snapshots, [paused]);
      final result = await run(upsert: options(), onProgress: snapshots.add);
      expect(result, (rows: 3, offset: source.lengthSync(), complete: true));
      expect(snapshots.last, result);
      expect(rows(), [
        {'id': 1, 'name': 'b', 'price': 2, 'local_note': 'local'},
        {'id': 2, 'name': 'c', 'price': 3, 'local_note': 'local'},
      ]);
      expect(await run(upsert: options()), result);
    },
  );

  test('quoted identifiers and SQL-like payloads are bound safely', () async {
    db.execute(
      'CREATE TABLE "odd table" ("key""id" INTEGER PRIMARY KEY, "value""name" TEXT)',
    );
    const payload = "x'); DROP TABLE products; --";
    write([
      {'id': 1, 'name': 'old'},
      {'id': 1, 'name': payload},
    ]);
    await run(
      table: 'odd table',
      columns: {'id': 'key"id', 'name': 'value"name'},
      upsert: UpsertOptions(
        conflictColumns: ['key"id'],
        updateColumns: ['value"name'],
      ),
    );
    expect(db.select('SELECT * FROM "odd table"'), [
      {'key"id': 1, 'value"name': payload},
    ]);
    expect(db.select('SELECT count(*) AS n FROM products').single['n'], 0);
  });
}
