# Flutter 3.47.5 iOS log-stream backport

`flutter-3.47.5-ios-log-stream.patch` backports Flutter PR
https://github.com/flutter/flutter/pull/193142, merged as
`c3ed85ef987759ee54a6bce275490cde2a238dc1`, for
https://github.com/flutter/flutter/issues/181771.

The simulator must wait for its log stream before launching the app, so it
cannot lose the startup message containing the Dart VM Service URL.

The production changes follow upstream. Context lines are rebased onto
Flutter 3.47.5 (`6a19cca56475dbfba1478ee68d7bd0c2ef891da1`), and the new tests
omit the `cpuArch` constructor argument introduced after that version.
The upstream BSD license is retained in `FLUTTER_LICENSE`.

Only the disposable SDK in the iOS CI job is patched. The workflow checks
that the patch applies, rebuilds the Flutter tool snapshot, and runs the
simulator log-reader tests before running the mobile integration test.
A failed patch or test fails the job; no bypass or retry is added.

Remove this patch and its CI steps when the pinned Flutter SDK contains the
upstream fix, after verifying iOS integration and release builds. Do not apply
this patch to another Flutter version without checking it and its tests.
