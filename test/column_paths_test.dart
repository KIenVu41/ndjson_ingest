import 'dart:io';

import 'package:ndjson_ingest/ndjson_ingest.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late Directory temp;
  late File source;
  late Database db;
  late String target;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('ndjson-paths-');
    addTearDown(() => temp.deleteSync(recursive: true));
    source = File('${temp.path}/source.ndjson');
    target = '${temp.path}/target.sqlite';
    db = sqlite3.open(target);
    addTearDown(db.close);
    db.execute(
      'CREATE TABLE products (id INTEGER PRIMARY KEY, price INTEGER, note TEXT)',
    );
  });

  Future<ImportProgress> run(
    Map<String, List<Object>> paths, {
    Map<String, String> columns = const {},
    int? maxBatches,
  }) => importNdjson(
    sourcePath: source.path,
    databasePath: target,
    jobId: 'catalog',
    table: 'products',
    columns: columns,
    columnPaths: paths,
    batchRows: 1,
    maxBatches: maxBatches,
  );

  test(
    'mixed mappings preserve literal keys and resume in a different order',
    () async {
      source.writeAsStringSync(
        '{"id":1,"a.b":null,"prices":[{"amount":65000}]}\n'
        '{"id":2,"a.b":"note","prices":[{"amount":70000}]}\n',
      );
      final pricePath = <Object>['prices', 0, 'amount'];
      final first = run(
        {
          'price': pricePath,
          'note': ['a.b'],
        },
        columns: {'id': 'id'},
        maxBatches: 1,
      );
      pricePath[1] = 1;
      expect((await first).rows, 1);
      await expectLater(
        run(
          {
            'price': pricePath,
            'note': ['a.b'],
          },
          columns: {'id': 'id'},
        ),
        throwsStateError,
      );
      final result = await run(
        {
          'note': ['a.b'],
          'price': ['prices', 0, 'amount'],
        },
        columns: {'id': 'id'},
      );
      expect(result.rows, 2);
      expect(result.complete, isTrue);
      expect(db.select('SELECT * FROM products ORDER BY id'), [
        {'id': 1, 'price': 65000, 'note': null},
        {'id': 2, 'price': 70000, 'note': 'note'},
      ]);
    },
  );

  for (final (payload, code) in [
    ('{"item":{"id":2},"prices":[]}', NdjsonImportErrorCode.missingMappedKey),
    ('{"item":{"id":2},"prices":null}', NdjsonImportErrorCode.missingMappedKey),
    ('{"item":{"id":2}}', NdjsonImportErrorCode.missingMappedKey),
    ('{"item":{"id":2},"prices":[{}]}', NdjsonImportErrorCode.unsupportedValue),
  ]) {
    test('path-only mapping reports position for $payload', () async {
      const first = '{"item":{"id":1},"prices":[42]}\n';
      source.writeAsStringSync('$first$payload\n');
      await expectLater(
        run({
          'id': ['item', 'id'],
          'price': ['prices', 0],
        }),
        throwsA(
          isA<NdjsonImportException>()
              .having((e) => e.code, 'code', code)
              .having((e) => e.line, 'line', 2)
              .having((e) => e.byteOffset, 'offset', first.length),
        ),
      );
      expect(db.select('SELECT id, price FROM products'), [
        {'id': 1, 'price': 42},
      ]);
    });
  }

  test('rejects invalid paths and duplicate destination names before I/O', () {
    for (final path in <List<Object>>[
      [],
      [-1],
      [true],
    ]) {
      expect(() => run({'price': path}), throwsArgumentError);
    }
    expect(
      () => run(
        {
          'ID': ['item', 'id'],
        },
        columns: {'id': 'id'},
      ),
      throwsArgumentError,
    );
  });
}
