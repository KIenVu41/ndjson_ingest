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
    temp = Directory.systemTemp.createTempSync('ndjson-defaults-');
    addTearDown(() => temp.deleteSync(recursive: true));
    source = File('${temp.path}/source.ndjson');
    target = '${temp.path}/target.sqlite';
    db = sqlite3.open(target);
    addTearDown(db.close);
    db.execute('''
      CREATE TABLE products (
        id INTEGER PRIMARY KEY, name TEXT DEFAULT 'schema default',
        price REAL, active INTEGER
      )
    ''');
  });

  Future<ImportProgress> run({
    Map<String, String> columns = const {'id': 'id'},
    Map<String, List<Object>> paths = const {
      'name': ['product', 'name'],
    },
    Map<String, Object?> defaults = const {},
    int batchRows = 1,
    int? maxBatches,
    void Function(ImportProgress)? onProgress,
    ImportCancellationToken? cancellationToken,
  }) => importNdjson(
    sourcePath: source.path,
    databasePath: target,
    jobId: 'products',
    table: 'products',
    columns: columns,
    columnPaths: paths,
    columnDefaults: defaults,
    batchRows: batchRows,
    maxBatches: maxBatches,
    onProgress: onProgress,
    cancellationToken: cancellationToken,
  );

  test(
    'defaults cover missing keys and parents but preserve explicit values',
    () async {
      final rows = [
        {'id': 1},
        {'id': 2, 'product': <String, Object?>{}, 'active': false},
        {
          'id': 3,
          'product': {'name': null},
          'price': null,
          'active': null,
        },
        {
          'id': 4,
          'product': {'name': ''},
          'price': 0,
          'active': true,
        },
      ];
      source.writeAsStringSync('${rows.map(jsonEncode).join('\n')}\n');
      final result = await run(
        columns: {'id': 'id', 'price': 'price', 'active': 'active'},
        defaults: {'NAME': 'Unnamed', 'price': 2.5, 'active': true},
      );
      expect(result, (rows: 4, offset: source.lengthSync(), complete: true));
      expect(db.select('SELECT * FROM products ORDER BY id'), [
        {'id': 1, 'name': 'Unnamed', 'price': 2.5, 'active': 1},
        {'id': 2, 'name': 'Unnamed', 'price': 2.5, 'active': 0},
        {'id': 3, 'name': null, 'price': null, 'active': null},
        {'id': 4, 'name': '', 'price': 0.0, 'active': 1},
      ]);
    },
  );

  test('null default binds NULL instead of using the schema DEFAULT', () async {
    source.writeAsStringSync('{"id":1}\n');
    await run(
      columns: {'id': 'id', 'active': 'active'},
      defaults: {'name': null, 'active': false},
    );
    expect(db.select('SELECT name, active FROM products'), [
      {'name': null, 'active': 0},
    ]);
  });

  test(
    'missing object key inside an existing array uses its default',
    () async {
      source.writeAsStringSync('{"id":1,"items":[{}],"a.b":null}\n');
      await run(
        paths: {
          'price': ['items', 0, 'price'],
          'name': ['a.b'],
        },
        defaults: {'price': 12, 'name': 'fallback'},
      );
      expect(db.select('SELECT name, price FROM products'), [
        {'name': null, 'price': 12.0},
      ]);
    },
  );

  for (final (product, code) in <(Object?, NdjsonImportErrorCode)>[
    (null, NdjsonImportErrorCode.missingMappedKey),
    ('SYNTHETIC_PRIVATE_VALUE', NdjsonImportErrorCode.missingMappedKey),
    ([], NdjsonImportErrorCode.missingMappedKey),
    (
      {
        'name': ['SYNTHETIC_PRIVATE_VALUE'],
      },
      NdjsonImportErrorCode.unsupportedValue,
    ),
    (
      {
        'name': {'private': 'SYNTHETIC_PRIVATE_VALUE'},
      },
      NdjsonImportErrorCode.unsupportedValue,
    ),
  ]) {
    test('default cannot hide invalid container or value: $product', () async {
      const first = '{"id":1}\n';
      source.writeAsStringSync(
        '$first${jsonEncode({'id': 2, 'product': product})}\n',
      );
      await expectLater(
        run(defaults: {'name': 'SYNTHETIC_DEFAULT_VALUE'}),
        throwsA(
          isA<NdjsonImportException>()
              .having((e) => e.code, 'code', code)
              .having((e) => e.line, 'line', 2)
              .having((e) => e.byteOffset, 'offset', utf8.encode(first).length)
              .having(
                (e) => e.toString(),
                'redacted',
                allOf(
                  isNot(contains('SYNTHETIC_PRIVATE_VALUE')),
                  isNot(contains('SYNTHETIC_DEFAULT_VALUE')),
                  isNot(contains(temp.path)),
                ),
              ),
        ),
      );
      expect(db.select('SELECT id FROM products'), [
        {'id': 1},
      ]);
    });
  }

  test('array bounds still fail with a default', () async {
    source.writeAsStringSync('{"id":1,"items":[]}\n');
    await expectLater(
      run(
        paths: {
          'name': ['items', 0, 'name'],
        },
        defaults: {'name': 'fallback'},
      ),
      throwsA(
        isA<NdjsonImportException>().having(
          (e) => e.code,
          'code',
          NdjsonImportErrorCode.missingMappedKey,
        ),
      ),
    );
  });

  test('unconfigured missing keys retain the strict behavior', () async {
    source.writeAsStringSync('{"id":1}\n');
    await expectLater(
      run(),
      throwsA(
        isA<NdjsonImportException>().having(
          (e) => e.code,
          'code',
          NdjsonImportErrorCode.missingMappedKey,
        ),
      ),
    );
  });

  test('invalid defaults fail before I/O without echoing their values', () {
    for (final defaults in <Map<String, Object?>>[
      {'unknown': 'SYNTHETIC_PRIVATE_VALUE'},
      {'name': 'a', 'NAME': 'b'},
      {
        'name': ['SYNTHETIC_PRIVATE_VALUE'],
      },
      {
        'name': {'private': 'SYNTHETIC_PRIVATE_VALUE'},
      },
      {'name': double.nan},
      {'name': double.infinity},
      {'name': double.negativeInfinity},
      {'name': Object()},
    ]) {
      expect(
        () => run(defaults: defaults),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.toString(),
            'redacted',
            isNot(contains('SYNTHETIC_PRIVATE_VALUE')),
          ),
        ),
      );
    }
    expect(
      db.select(
        "SELECT name FROM sqlite_master WHERE name = 'ndjson_import_jobs'",
      ),
      isEmpty,
    );
  });

  test(
    'snapshots defaults and resumes with reordered case-insensitive keys',
    () async {
      source.writeAsStringSync('{"id":1}\n{"id":2}\n');
      final defaults = <String, Object?>{'name': 'fallback', 'price': 2};
      final paused = run(
        columns: {'id': 'id', 'price': 'price'},
        defaults: defaults,
        maxBatches: 1,
      );
      defaults['name'] = 'changed';
      defaults.clear();
      expect((await paused).rows, 1);
      final result = await run(
        columns: {'price': 'price', 'id': 'id'},
        defaults: {'PRICE': 2, 'NAME': 'fallback'},
      );
      expect(result.complete, isTrue);
      expect(db.select('SELECT name, price FROM products'), [
        {'name': 'fallback', 'price': 2.0},
        {'name': 'fallback', 'price': 2.0},
      ]);
    },
  );

  test(
    'changed or removed defaults cannot resume and leave checkpoint intact',
    () async {
      source.writeAsStringSync('{"id":1}\n{"id":2}\n');
      final paused = await run(defaults: {'name': 'fallback'}, maxBatches: 1);
      final snapshots = <ImportProgress>[];
      for (final defaults in <Map<String, Object?>>[
        {},
        {'name': 'different'},
        {'name': null},
      ]) {
        await expectLater(
          run(defaults: defaults, onProgress: snapshots.add),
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
      expect((await run(defaults: {'name': 'fallback'})).rows, 2);
    },
  );

  for (final paths in [false, true]) {
    test('empty defaults preserve the pre-0.6 digest (paths=$paths)', () async {
      const first = '{"id":1,"name":"a"}\n';
      source.writeAsStringSync('$first{"id":2,"name":"b"}\n');
      final config = paths
          ? <Object>[
              'products',
              '1',
              [
                'id',
                ['id'],
              ],
              [
                'name',
                ['name'],
              ],
            ]
          : <Object>[
              'products',
              '1',
              {'id': 'id', 'name': 'name'},
            ];
      final mapping = sha256
          .convert(utf8.encode(jsonEncode(config)))
          .toString();
      db.execute('''CREATE TABLE ndjson_import_jobs (
        job_id TEXT PRIMARY KEY, source_sha256 TEXT NOT NULL,
        mapping_sha256 TEXT NOT NULL, next_offset INTEGER NOT NULL,
        rows_committed INTEGER NOT NULL
      )''');
      db.execute('INSERT INTO products (id, name) VALUES (1, ?)', ['a']);
      db.execute('INSERT INTO ndjson_import_jobs VALUES (?, ?, ?, ?, ?)', [
        'products',
        sha256.convert(source.readAsBytesSync()).toString(),
        mapping,
        first.length,
        1,
      ]);
      final columns = paths ? <String, String>{} : {'id': 'id', 'name': 'name'};
      final columnPaths = paths
          ? <String, List<Object>>{
              'id': ['id'],
              'name': ['name'],
            }
          : <String, List<Object>>{};
      await expectLater(
        run(columns: columns, paths: columnPaths, defaults: {'name': 'new'}),
        throwsStateError,
      );
      final result = await run(columns: columns, paths: columnPaths);
      expect(result.rows, 2);
      expect(result.complete, isTrue);
      expect(db.select('SELECT id FROM products ORDER BY id'), [
        {'id': 1},
        {'id': 2},
      ]);
    });
  }

  test(
    'SQLite constraint failure rolls back default rows and checkpoint',
    () async {
      db.execute('CREATE UNIQUE INDEX unique_name ON products(name)');
      source.writeAsStringSync('{"id":1}\n{"id":2}\n');
      final snapshots = <ImportProgress>[];
      await expectLater(
        run(
          defaults: {'name': 'SYNTHETIC_DEFAULT_VALUE'},
          batchRows: 2,
          onProgress: snapshots.add,
        ),
        throwsA(
          isA<NdjsonImportException>()
              .having((e) => e.code, 'code', NdjsonImportErrorCode.sqlite)
              .having((e) => e.line, 'line', 2)
              .having((e) => e.byteOffset, 'offset', '{"id":1}\n'.length)
              .having(
                (e) => e.toString(),
                'redacted',
                allOf(
                  isNot(contains('SYNTHETIC_DEFAULT_VALUE')),
                  isNot(contains('INSERT')),
                ),
              ),
        ),
      );
      expect(db.select('SELECT * FROM products'), isEmpty);
      expect(snapshots.last, (rows: 0, offset: 0, complete: false));
      expect(
        db.select('SELECT rows_committed, next_offset FROM ndjson_import_jobs'),
        [
          {'rows_committed': 0, 'next_offset': 0},
        ],
      );
    },
  );

  test('progress and cancellation resume with the same defaults', () async {
    source.writeAsStringSync('{"id":1}\n{"id":2}\n{"id":3}\n');
    final paused = await run(defaults: {'name': 'fallback'}, maxBatches: 1);
    final token = ImportCancellationToken();
    final snapshots = <ImportProgress>[];
    await expectLater(
      run(
        defaults: {'name': 'fallback'},
        cancellationToken: token,
        onProgress: (p) {
          snapshots.add(p);
          if (p.rows > 0) token.cancel();
        },
      ),
      throwsA(
        isA<NdjsonImportCancelled>().having(
          (e) => e.progress,
          'committed checkpoint',
          paused,
        ),
      ),
    );
    expect(snapshots.last.rows, 1);
    final result = await run(
      defaults: {'name': 'fallback'},
      onProgress: snapshots.add,
    );
    expect(snapshots.last, result);
    expect(result.rows, 3);
    expect(
      db.select('SELECT name FROM products'),
      everyElement({'name': 'fallback'}),
    );
  });
}
