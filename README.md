# ndjson_ingest

Import local NDJSON files into SQLite in a worker isolate, with bounded
batches and atomic checkpoints for resuming after the process stops.
Import from Flutter Android/iOS applications or Dart VM applications on Linux
and macOS.

## Installation

Requires Dart **3.10.0 or later in the 3.x series**.

```sh
dart pub add ndjson_ingest
```

To use the SQLite table-creation code below, also add its direct dependency:

```sh
dart pub add sqlite3
```

The package uses `sqlite3` native build hooks to supply SQLite. The destination
file and table must exist before importing. The library does not create your
application schema.

## Supported environments

| Environment | Support in 0.7.0 | Verification |
| --- | --- | --- |
| Dart VM on Linux | Supported | Ubuntu CI on Dart 3.10.0 and 3.13.4 |
| Dart VM on macOS | Supported | Local macOS arm64 checks; macOS CI configured on Dart 3.13.4 |
| Dart VM on Windows | Not yet declared supported | Not verified |
| Flutter Android | Supported | Emulator integration test and release APK build; mobile CI configured |
| Flutter iOS | Supported | Simulator integration test and unsigned device release build; mobile CI configured |
| Flutter desktop | Not yet declared supported | Flutter application builds not verified |
| Web | Unsupported | Requires native file I/O, isolates and SQLite |

The mobile verification baseline is **Flutter 3.47.5 / Dart 3.13.4**. Older
Flutter toolchains have not been verified, even when their Dart SDK satisfies
the package constraint. Mobile checks exercise the SQLite native build hook,
worker isolate, Unicode input, resume, repeat imports and sanitized errors.
The existing Dart SDK minimum remains 3.10.0.

Local runtime checks passed on Android 16 / API 36, arm64 with 16 KiB pages,
and an arm64 iOS 18.4 simulator. Release packaging is checked with an Android
APK and an unsigned arm64 iOS application.

Physical-device coverage and supported OS versions still depend on your app's
Flutter toolchain and deployment target. Simulator/emulator tests do not cover
all device architectures or operating-system versions.

## Flutter mobile integration

Add the package and SQLite to the application. This example also uses
`path_provider` to resolve the application's persistent storage directory:

```sh
flutter pub add ndjson_ingest sqlite3 path_provider
```

Call after Flutter binding initialization, or from a running application:

```dart
import 'package:ndjson_ingest/ndjson_ingest.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

Future<ImportProgress> importCatalog(String localNdjsonPath) async {
  final directory = await getApplicationSupportDirectory();
  final databasePath = '${directory.path}/catalog.sqlite';
  final database = sqlite3.open(databasePath);
  try {
    database.execute(
      'CREATE TABLE IF NOT EXISTS products '
      '(id INTEGER PRIMARY KEY, name TEXT NOT NULL)',
    );
  } finally {
    database.close();
  }
  return importNdjson(
    sourcePath: localNdjsonPath,
    databasePath: databasePath,
    jobId: 'catalog-v1',
    table: 'products',
    columns: const {'id': 'id', 'name': 'name'},
  );
}
```

Resolve storage paths in the main isolate and pass file paths to the importer.
`localNdjsonPath` must name an immutable local file accessible inside the app's
sandbox. Copy selected documents, downloaded files or bundled assets into local
storage first. Android `content://` URIs and asset keys are not filesystem
paths. Keep the source in persistent storage while a job may need to resume.

The worker isolate performs import work away from the UI isolate. Imports are
foreground operations: mobile operating systems can suspend or terminate the
app. Resume with the same job and unchanged source after reopening. A completed
batch and its checkpoint are committed together; an uncommitted transaction is
rolled back. Background execution, automatic retry and lifecycle scheduling
remain the application's responsibility.

### Run the mobile checks

Boot a device first, then run from the repository:

```sh
FLUTTER_BIN=/path/to/flutter bash tool/check_mobile.sh android emulator-5554
FLUTTER_BIN=/path/to/flutter bash tool/check_mobile.sh ios <simulator-uuid>
```

The harness generates a Flutter app in a temporary directory, depends on this
checkout, runs the integration test, and checks release packaging. Android also
builds a release APK; iOS uses a simulator test and an unsigned device
release build. It uninstalls the test app and removes its project, build output
and synthetic databases on exit, including failures. It leaves shared Flutter,
Gradle and package caches intact. The `.dart.txt` fixture is copied into the
Flutter app so the Dart-only package does not need Flutter test dependencies.

The iOS CI job separates simulator boot, app preparation, integration execution
and unsigned release builds, with a time limit for each phase. Failed runs
upload `ios-diagnostics-<attempt>` (Flutter logs and filtered simulator logs)
for three days before automatic artifact expiry. Diagnostics are collected
before the temporary app/project is removed and the simulator is shut down.
This provides evidence for startup/debug-connection failures; it does not
retry failures or turn a failed iOS check into a passing check.

For Flutter 3.47.5, iOS CI also backports the simulator log-stream readiness fix
from [Flutter PR #193142](https://github.com/flutter/flutter/pull/193142).
The job checks patch applicability, rebuilds the Flutter tool and runs its
simulator tests before the app integration test. This changes only the CI
runner's disposable SDK; consumers and local SDK installations are unaffected.
The patch must be removed when the pinned Flutter SDK includes the fix.

## Development

The repository pins Flutter 3.47.5 through FVM to provide Dart 3.13.4 for
maintainers. This FVM version is not a requirement for package consumers.

```sh
fvm dart pub get
fvm dart analyze
fvm dart test
fvm dart run tool/check_sqlite.dart
```

The SQLite check opens an in-memory database using the native library supplied
by the SQLite build hook. It prints the engine version and verifies a bound
insert and read. GitHub Actions runs the test suite on Ubuntu for both SDKs
and has a separate macOS job. Ubuntu check names are unchanged for existing
branch protection rules. Android and iOS jobs use the same temporary-app
harness described below.

## CLI example in the repository

The CLI accepts UTF-8 NDJSON objects with an integer `id` and a string
`name`. It writes them to the `products` table of a dedicated SQLite
database. Use a separate source file and database file.

```sh
printf '%s\n' '{"id":1,"name":"Cà phê"}' > products.ndjson
fvm dart run tool/import_ndjson.dart products.ndjson products.sqlite catalog-v1
```

The optional fourth argument limits how many batches to commit in one run.
Run the command again with the same job ID and file to resume. The CLI prints
the cumulative committed row count, next byte offset, and whether the job
reached the end. Keep the source immutable during import. Each run streams a
SHA-256 hash of the entire source before it resumes. This uses bounded memory
but requires an O(file size) read even when the checkpoint is near the end.

Every line needs an LF or CRLF ending. The importer rejects blank lines and
limits a line to 256 KiB and a batch to 500 rows or 4 MiB of source bytes,
whichever comes first. A single worker isolate commits rows and the checkpoint
in one transaction. Duplicate IDs or an interrupted transaction roll back the
current batch. Earlier committed batches remain available.

## Import into your own table

This complete example creates a temporary source file and database, creates
the destination table with an existing product, imports one batch, then resumes
the remaining rows using UPSERT.
It also supplies defaults for missing product names and demonstrates cancelling
a resumed invocation at its saved checkpoint.
It deletes the temporary files in `finally`, including when an import fails.
For production, use persistent application paths and keep the source immutable.

```dart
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
```

The output reports 500 committed source rows, followed by 501 total source
rows. One existing product is updated and 500 products are inserted. The
[runnable example](example/ndjson_ingest_example.dart) contains the same code.
From a repository checkout, run it with
`fvm dart run example/ndjson_ingest_example.dart`.

Each mapped key must be present unless its column has a default. Supported
values are strings, numbers,
booleans and null. Booleans bind as SQLite integers, and the destination table
enforces its constraints. Committed batches are visible during the import.

Resume requires the same source content, target table, mapping, defaults, UPSERT
settings and `mappingVersion`. Change `mappingVersion` when a schema or interpretation
change alters what the same mapping means. An incompatible job requires a
new job ID. Existing rows remain in the destination. Without UPSERT, the
application must decide how to handle them before importing again.

The defaults are `batchRows: 500`, `maxBatchBytes: 4 * 1024 * 1024`, and
`maxLineBytes: 256 * 1024`. Pass these named arguments to `importNdjson` to
override them. `maxBatches: 1` pauses after one committed batch.

All three limits must be positive. `maxLineBytes` counts the UTF-8 bytes before
LF, including CR for CRLF. `maxBatchBytes` includes line endings and limits
source bytes, not decoded object memory or SQLite's total memory usage. A
single row larger than this limit fails with `rowExceedsBatchLimit`. You may
change these limits when resuming. An error discards the pending batch while
preserving previously committed batches and their checkpoint.

## Map nested values

For a row such as `{"id":42,"product":{"name":"Coffee"},"prices":[{"amount":65000}]}`,
combine top-level keys with paths. Create the destination table first.

```dart
await importNdjson(
  sourcePath: sourcePath,
  databasePath: databasePath,
  jobId: 'catalog-v2',
  table: 'products',
  columns: const {'id': 'id'},
  columnPaths: const {
    'name': ['product', 'name'],
    'price': ['prices', 0, 'amount'],
  },
);
```

`columnPaths` maps destination column names to paths. Strings are literal keys
(`['a.b']` is a single key) and nonnegative integers are zero-based indices.
Use `columns: const {}` for path-only mappings. Destination names must be
distinct across both maps, ignoring case. A final null binds SQL NULL.
Without a configured default, missing keys report `missingMappedKey`.
Wrong container types and out-of-range indices always report
`missingMappedKey` with the source line and byte offset. A final object or array
reports `unsupportedValue`. Each source line still produces one row.

Resume with the same mapping and source. Adding or changing paths for an
existing top-level job requires a new job ID. Existing top-level jobs can
resume with the same mapping after upgrading.

## Defaults for missing fields

Use `columnDefaults` to supply values for optional source fields. Keys are
mapped SQLite destination column names, case-insensitive, for both `columns`
and `columnPaths`:

```dart
await importNdjson(
  sourcePath: sourcePath,
  databasePath: databasePath,
  jobId: 'catalog-v3',
  table: 'products',
  columns: const {'id': 'id'},
  columnPaths: const {
    'name': ['product', 'name'],
    'price': ['product', 'price'],
  },
  columnDefaults: const {'name': 'Unnamed', 'price': null},
);
```

For `{"id":1}` or `{"id":1,"product":{}}`, this binds `Unnamed` and SQL
NULL. A missing object key anywhere along the path uses the configured default.
A present final `null` remains SQL NULL, and present values such as `0`, `false`
and an empty string are preserved. Defaults do not replace invalid data:

| Source condition | Behavior |
| --- | --- |
| Missing object key with a configured default | Bind the default |
| Missing object key without a default | `missingMappedKey` |
| Null or wrong type where a parent object/array is required | `missingMappedKey` |
| Array index outside the existing array | `missingMappedKey` |
| Object or array at the final value | `unsupportedValue` |

Default values must be strings, finite numbers, booleans or null. Booleans bind
as 0/1. Unknown destination names, duplicate default names ignoring case, and
invalid values are rejected before file/database I/O. The map is copied before
the worker starts; later caller changes cannot alter the import.

These are bound values, not SQLite schema DEFAULT clauses. An explicit null
default binds SQL NULL, even if the column declares a schema default. SQLite
constraints still apply and a failed batch rolls back with its checkpoint.

Resume with identical defaults as well as the same source and mapping. Map
entry order and default-name case do not matter. Adding, removing or changing
a default requires a new job ID, even if all rows have the source field. An
empty default map keeps the digest used by previous versions, so existing
jobs without defaults can resume after upgrading.

## Insert or update existing records

Set `upsert` to import a new dataset into a table that already contains records.
Use a new job ID for each new immutable source file:

```dart
await importNdjson(
  sourcePath: sourcePath,
  databasePath: databasePath,
  jobId: 'catalog-december',
  table: 'products',
  columns: const {'id': 'id', 'name': 'name', 'price': 'price'},
  upsert: UpsertOptions(
    conflictColumns: ['id'],
    updateColumns: ['name', 'price'],
  ),
);
```

Both lists name mapped SQLite destination columns, case-insensitive, rather
than JSON source keys. Each list must be nonempty and contain distinct names;
update columns cannot include conflict columns. The options snapshot the input
iterables and expose immutable lists. Unknown mapped names fail before I/O.

The conflict columns must match an existing PRIMARY KEY or UNIQUE constraint
or ordinary unique index. Composite keys are supported. Partial/expression
index targets and virtual tables are outside this API's scope. SQLite verifies
the target when preparing the statement; an invalid target produces a sanitized
`NdjsonImportException` with no source line because no row has been processed.

| Incoming record | Behavior |
| --- | --- |
| No matching conflict key | Insert the mapped values |
| Existing conflict key | Update only `updateColumns` |
| Mapped column not selected for update | Preserve its existing value on conflict |
| Final null or configured default in an update column | Overwrite with that value |
| Another constraint fails | Roll back the current batch and its checkpoint |

All mapped fields are still decoded and validated, including those outside
`updateColumns`. SQLite checks the proposed insert's constraints too; UPSERT
is not a partial-field patch operation. Columns absent from the mapping are
omitted from INSERT and keep their schema defaults for new rows.

The importer uses `INSERT OR ABORT ... ON CONFLICT (...) DO UPDATE`, with bound
values and quoted column identifiers. Other constraint violations remain errors
even if the schema declares IGNORE or REPLACE. This avoids implicit replacement
of existing rows. Application triggers still follow SQLite's trigger semantics.

Records run in source order. Repeated keys can update the same row more than
once; the last successfully committed incoming value wins for selected columns.
There is no timestamp comparison or automatic stale-data detection. Nullable
UNIQUE keys follow SQLite semantics: nulls do not match existing nulls. Declare
identity columns NOT NULL if null must not create additional records.

`ImportProgress.rows` counts committed source records, including updates and
records that write identical values. It is not the number of inserted rows,
distinct destination rows, or affected rows reported by SQLite.

Resume requires identical UPSERT settings. Column-list order and name case do
not matter. Enabling, disabling or changing UPSERT on an existing job requires
a new job ID. Without UPSERT, the previous INSERT behavior and mapping digest
are preserved, including jobs using paths and defaults. Batch limits may still
change on resume. Data changes and checkpoints commit together; cancellation
and error progress report the last committed source boundary.

UPSERT does not remove records absent from the source. Different job IDs have
independent checkpoints; coordinating multiple datasets or concurrent jobs
that update the same rows remains the application's responsibility.

## Progress notifications

Pass a synchronous `onProgress` callback to observe committed snapshots in the
calling isolate. Existing calls without the callback keep their behavior.
For Flutter, update UI state here after checking that the widget is mounted.

```dart
final totalBytes = await File(sourcePath).length();
final result = await importNdjson(
  sourcePath: sourcePath,
  databasePath: databasePath,
  jobId: 'catalog-v1',
  table: 'products',
  columns: const {'id': 'id', 'name': 'name'},
  onProgress: (progress) {
    final percent = totalBytes == 0 ? 100 : progress.offset * 100 / totalBytes;
    print('${progress.rows} committed rows, ${percent.toStringAsFixed(1)}%');
  },
);
```

The first snapshot is emitted after source hashing and checkpoint verification.
It contains the saved progress when resuming, or zero for a new job. Empty files
and already completed jobs emit one completed snapshot. Errors before checkpoint
verification emit no snapshots.

During import, notifications are limited to one per 100 ms. Initial and final
notifications bypass that limit, and identical snapshots are not repeated.
Not every batch produces a notification. Snapshots contain only committed row
counts, byte offsets and completion state; the live database may have advanced
by the time the callback receives one. On success, the final snapshot matches
the returned result, including a `maxBatches` pause with `complete: false`.
On an import failure, a final snapshot retains the last committed boundary.
There are no callbacks after the returned future completes.

The callback runs synchronously in the caller, so UI state and non-sendable
objects do not cross into the worker. Keep it short; returned futures are not
awaited. If it throws, further callbacks stop while the import continues to its
normal completion or failure and closes SQLite. The import future then rethrows
the first callback error unchanged, unless the worker also failed: a worker
error takes precedence. A callback error does not cancel or roll back committed
data. Check the checkpoint or resume the job before assuming that no rows were
written. Only import errors are sanitized; application callback errors are the
application's responsibility.

The percentage above measures committed source bytes, not elapsed time or hash
progress. Show an indeterminate state while the full-file hash is running.
Progress notifications alone do not provide background execution or cancellation.

## Cooperative cancellation

Create one `ImportCancellationToken` per import invocation and pass it through
`cancellationToken`. Create and cancel it in the isolate calling the API.
Call `cancel()` from a stop button or application lifecycle
handler. Repeated requests, including after completion, are harmless. A token
cannot be reused for another invocation, even after cancellation or failure.

```dart
final cancellation = ImportCancellationToken();
final importing = importNdjson(
  sourcePath: sourcePath,
  databasePath: databasePath,
  jobId: 'catalog-v1',
  table: 'products',
  columns: const {'id': 'id', 'name': 'name'},
  cancellationToken: cancellation,
);

// From your stop button: cancellation.cancel();
try {
  final result = await importing;
  print('Import complete: ${result.complete}');
} on NdjsonImportCancelled catch (stopped) {
  final saved = stopped.progress;
  print(saved == null
      ? 'Stopped before checkpoint verification.'
      : 'Stopped at ${saved.rows} committed rows.');
}
```

`cancel()` records a request; it does not wait for cleanup or interrupt native
SQLite code. Await the import future before deleting files or replacing a job.
Cancellation is checked before source I/O, between hash/read chunks, and around
batch transactions. A running transaction finishes or rolls back first. Its
outcome and checkpoint stay atomic. Pending rows not yet written are discarded.
SQLite lock waits and long transactions can delay acknowledgment.

An acknowledged stop throws `NdjsonImportCancelled` after resources are closed:

- `progress == null` means the checkpoint was not yet verified. It does not mean
  an existing job has zero committed rows. Hash-stage cancellation leaves the
  database unchanged.
- A non-null `progress` is the last verified, committed checkpoint. Its value
  matches the last progress notification when the supplied callback has not thrown.
- After EOF has been committed and verified, completion wins over a late stop
  request. The invocation returns `complete: true`.
- SQLite, I/O and validation errors already detected are preserved. Cancellation
  does not replace those errors with a success or stop result.

`maxBatches` remains a normal pause returning `complete: false` when no stop is
acknowledged. Resume by calling `importNdjson` again with the same source,
database, job and mapping, using a new token if needed. The source must remain
immutable. No checkpoint schema migration is required.

Progress callbacks still run in the calling isolate. They can explicitly call
`cancel()`, but throwing from a callback alone does not request cancellation.
A worker error or acknowledged cancellation takes precedence over a callback
error. Notifications are drained before the future completes, including on
cancellation. There are no background-execution or OS lifecycle guarantees;
the application controls when to request a stop and when to resume.

## Import errors

NDJSON, SQLite and file I/O failures surface as `NdjsonImportException`. The error
provides a SQLite result code or OS error code when available. A rejected row
also provides its source line and byte offset. The exception omits SQL, bound
values, file paths, and the original database or OS error message.

Run the recovery and concurrency tests with `fvm dart test`.

Use `error.code` to handle failures without parsing error messages. NDJSON
validation errors use `NdjsonImportException`.

```dart
try {
  // await importNdjson(...);
} on NdjsonImportException catch (error) {
  print('${error.code.name}: line ${error.line}, byte ${error.byteOffset}');
}
```

| Code | Meaning |
| --- | --- |
| `invalidJson` | Invalid UTF-8, JSON, blank line, or embedded raw CR |
| `expectedObject` | JSON root is not an object |
| `missingMappedKey` | A mapped key or path cannot be resolved |
| `unsupportedValue` | A mapped value is an object or array |
| `lineTooLong` | Bytes before LF exceed `maxLineBytes` |
| `missingLineEnding` | The final nonempty line lacks LF |
| `rowExceedsBatchLimit` | One record including LF exceeds `maxBatchBytes` |
| `sqlite` / `io` | Database or filesystem failure |

Positions refer to the start of the rejected source line. Not every database
or I/O failure can be associated with a row. Argument errors and source,
mapping, or concurrent checkpoint conflicts remain `ArgumentError` and
`StateError`. Keep the source immutable throughout hashing and import.

Run `fvm dart run tool/benchmark.dart` for a local synthetic benchmark. It
includes source hashing and database writes, prints process peak RSS, and
removes its temporary source and databases even on failure. Results depend
on storage, SQLite settings, data shape, and runtime warm-up.
