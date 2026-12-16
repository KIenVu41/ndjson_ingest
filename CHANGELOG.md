## 0.7.0

- Add immutable `UpsertOptions` for explicit conflict and update destination
  columns, including composite keys and nested/default value mappings.
- Insert new rows or update only selected columns, preserving source order and
  counting committed source records in progress snapshots.
- Include UPSERT settings in the mapping digest while preserving existing
  checkpoints when UPSERT is omitted.
- Abort and roll back a batch on other constraint failures, retaining safe
  error codes and source positions without SQL or payload details.
- Extend tests, the resume example and mobile checks for UPSERT and rollback.
- Keep dependencies, Dart SDK minimum and checkpoint schema unchanged.

## 0.6.0

- Add `columnDefaults` for missing object keys in top-level and nested mappings.
- Preserve explicit nulls and reject invalid containers, array bounds and
  unsupported mapped values even when a default exists.
- Validate and snapshot scalar defaults before starting the worker. Include
  defaults in the mapping digest while preserving existing jobs with no defaults.
- Extend regression tests, the resume example and mobile checks for defaults.
- Split iOS CI into simulator boot, app preparation, integration test and release
  build with individual time limits and short-lived failure diagnostics.
- Backport Flutter's upstream iOS simulator log-stream readiness fix in CI only,
  with upstream regression tests, to avoid missing the startup VM Service URL.
- Keep runtime dependencies, Dart SDK minimum and checkpoint schema unchanged.

## 0.5.0

- Add columnPaths to import nested object fields and array elements into SQLite.
- Preserve checkpoints for existing top-level mappings.

## 0.4.0

- Add a single-use `ImportCancellationToken` for cooperative stopping.
- Report `NdjsonImportCancelled` with a verified committed checkpoint, or null
  when stopped before verification without changing the database.
- Check cancellation between hash/read chunks and around batch transactions.
- Finish or roll back a running transaction before acknowledging a stop; retain
  detected worker errors and return success if EOF was already committed.
- Keep progress draining and resource cleanup guarantees during cancellation.
- Extend tests, the mobile fixture and the example with cancellation and resume.
- Keep runtime dependencies, SDK minimum, result type and checkpoint format.

## 0.3.0

- Add optional `onProgress` snapshots in the calling isolate after verification,
  during committed batches and at completion or import failure.
- Throttle intermediate notifications to one per 100 ms without dropping the
  final committed snapshot, including paused, empty and completed jobs.
- Drain notifications before completing the returned future.
- Finish and clean up the worker before rethrowing a synchronous callback error;
  worker failures take precedence. Callback errors do not cancel imports.
- Add progress, rollback, resume and callback isolation/error regression tests.
- Extend the mobile integration fixture and runnable example with progress.
- Keep runtime dependencies, SDK minimum and checkpoint format unchanged.

## 0.2.0

- Declare Flutter Android and iOS support using the existing import API.
- Add mobile integration tests for native SQLite, Unicode input, pause/resume,
  repeat imports, rollback and sanitized error positions.
- Check Android emulator execution/release APKs and iOS simulator/device release builds.
- Add Android and iOS CI jobs on Flutter 3.47.5.
- Document sandbox paths, persistent source storage and foreground lifecycle limits.
- Clean up generated Flutter test projects and test applications after checks.
- Keep runtime dependencies, Dart SDK minimum and checkpoint format unchanged.

## 0.1.0

- First stable release for Dart VM imports on Linux and macOS.
- Retain the import API and checkpoint format from 0.1.0-dev.2.
- Document installation, SDK requirements and verified platform scope.
- Include a complete table-creation, pause/resume and cleanup example.
- Add macOS CI alongside the existing Ubuntu SDK checks.
- Flutter applications, Windows and web are outside this release's support scope.

## 0.1.0-dev.2

- Configure transaction row count, source byte limit, and line byte limit.
- Allow changing batch limits while resuming an existing checkpoint.
- Expose sanitized NDJSON errors with stable codes, source line and byte offset.
- NDJSON validation now throws NdjsonImportException instead of FormatException.
- Reject a single record larger than the configured batch byte limit.
- Add boundary, rollback, resume and error redaction regression tests.
- Document byte accounting and the full-source hash cost on resume.
- Add a synthetic benchmark that cleans up temporary files.

## 0.1.0-dev.1

- Import local NDJSON into an existing SQLite table using a column mapping.
- Commit each batch and its resume checkpoint together in a worker isolate.
- Verify source content and mapping before resuming an import.
- Redact SQL, row values, and file paths from public SQLite and I/O errors.
- Include a CLI prototype and a runnable resume example.
