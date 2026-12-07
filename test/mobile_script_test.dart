@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

void main() {
  late Directory temp;
  late File commands;
  late File flutter;
  setUp(() {
    temp = Directory.systemTemp.createTempSync('ndjson-script-');
    addTearDown(() => temp.deleteSync(recursive: true));
    commands = File('${temp.path}/commands');
    flutter = File('${temp.path}/flutter');
    flutter.writeAsStringSync(r'''#!/usr/bin/env bash
set -eu
printf '%s\n' "$*" >> "$MOBILE_COMMAND_LOG"
if [[ "$1" == create ]]; then
  for last; do :; done
  mkdir -p "$last"
fi
if [[ "${FAIL_COMMAND:-}" == "$1" ]]; then exit 17; fi
''');
    Process.runSync('chmod', ['+x', flutter.path]);
  });

  Future<ProcessResult> run(
    String platform, {
    String? phase,
    String? workspace,
    String? fail,
  }) => Process.run(
    'bash',
    ['tool/check_mobile.sh', platform, 'synthetic-device', ?phase],
    environment: {
      'FLUTTER_BIN': flutter.path,
      'MOBILE_COMMAND_LOG': commands.path,
      'TMPDIR': temp.path,
      'NDJSON_MOBILE_WORKSPACE': ?workspace,
      'FAIL_COMMAND': ?fail,
    },
  );

  List<String> log() =>
      const LineSplitter().convert(commands.readAsStringSync());

  for (final fail in <String?>[null, 'pub', 'test', 'build']) {
    test(
      'combined Android check cleans its workspace on ${fail ?? 'success'}',
      () async {
        final result = await run('android', fail: fail);
        expect(
          result.exitCode,
          fail == null ? 0 : 17,
          reason: '${result.stdout}\n${result.stderr}',
        );
        expect(temp.listSync().whereType<Directory>(), isEmpty);
        if (fail != 'pub') {
          expect(log().last, 'install --uninstall-only -d synthetic-device');
        }
        if (fail == null) {
          expect(
            log(),
            contains(
              'build apk --release --target=integration_test/import_test.dart',
            ),
          );
        }
      },
    );
  }

  test(
    'iOS phases retain failed app for diagnostics and clean it afterward',
    () async {
      final workspace = '${temp.path}/separate';
      var result = await run('ios', phase: 'prepare', workspace: workspace);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(
        File('$workspace/app/integration_test/import_test.dart').existsSync(),
        isTrue,
      );
      result = await run(
        'ios',
        phase: 'test',
        workspace: workspace,
        fail: 'test',
      );
      expect(result.exitCode, 17);
      expect(Directory(workspace).existsSync(), isTrue);
      expect(log().last, contains('--verbose'));
      result = await run('ios', phase: 'build', workspace: workspace);
      expect(result.exitCode, 0);
      expect(
        log().last,
        'build ios --release --no-codesign --target=integration_test/import_test.dart',
      );
      result = await run(
        'ios',
        phase: 'cleanup',
        workspace: workspace,
        fail: 'install',
      );
      expect(result.exitCode, 0);
      expect(Directory(workspace).existsSync(), isFalse);
      expect(log().last, 'install --uninstall-only -d synthetic-device');
    },
  );

  test('cleanup and preparation do not remove unrelated directories', () async {
    final workspace = '${temp.path}/unrelated';
    Directory(workspace).createSync();
    final data = File('$workspace/keep.txt')..writeAsStringSync('keep');
    for (final phase in ['cleanup', 'prepare']) {
      final result = await run('ios', phase: phase, workspace: workspace);
      expect(result.exitCode, 2);
      expect(data.readAsStringSync(), 'keep');
    }
    expect(commands.existsSync(), isFalse);
  });

  test('unknown phases fail before creating projects', () async {
    final result = await run('ios', phase: 'invalid');
    expect(result.exitCode, 2);
    expect(commands.existsSync(), isFalse);
    expect(temp.listSync().whereType<Directory>(), isEmpty);
  });
}
