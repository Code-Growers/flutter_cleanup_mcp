import 'package:flutter_cleanup_mcp/src/services/analyze_service.dart';
import 'package:test/test.dart';
import 'dart:io';
import 'package:path/path.dart' as p;

void main() {
  group('AnalyzeService', () {
    late AnalyzeService service;
    late String projectDir;

    setUp(() {
      service = AnalyzeService();
      // The demo code is kept as text, so that this repository has no findings.
      final dir = Directory.systemTemp.createTempSync('analyze_service_test');
      addTearDown(() => dir.deleteSync(recursive: true));
      projectDir = dir.path;
      File(p.join(projectDir, 'pubspec.yaml'))
          .writeAsStringSync('name: demo\nenvironment: {sdk: ^3.0.0}\n');
      Directory(p.join(projectDir, 'lib')).createSync();
      File(p.join('example', 'unused_code.txt'))
          .copySync(p.join(projectDir, 'lib', 'unused_code.dart'));
    });

    test('getAllUnused returns unused elements', () async {
      final results = await service.getAllUnused(rootDir: projectDir);

      expect(results, isNotEmpty);

      final unusedImport = results
          .firstWhere((r) => r['code'] == 'unused_import', orElse: () => {});
      expect(unusedImport, isNotEmpty, reason: 'Should find unused_import');
      expect(unusedImport['problemMessage'],
          contains("Unused import: 'dart:async'"));

      final unusedLocal = results.firstWhere(
          (r) => r['code'] == 'unused_local_variable',
          orElse: () => {});
      expect(unusedLocal, isNotEmpty,
          reason: 'Should find unused_local_variable');
      expect(unusedLocal['problemMessage'],
          contains("The value of the local variable 'unusedLocal' isn't used"));

      final unusedElement = results
          .firstWhere((r) => r['code'] == 'unused_element', orElse: () => {});
      expect(unusedElement, isNotEmpty, reason: 'Should find unused_element');
      // Note: unusedFunction might be reported as unused_element

      final unusedField = results.firstWhere((r) => r['code'] == 'unused_field',
          orElse: () => {});
      expect(unusedField, isNotEmpty, reason: 'Should find unused_field');
    });

    test('does not run analyzer plugins of the project', () async {
      final dir = Directory.systemTemp.createTempSync('analyze_service_test');
      addTearDown(() => dir.deleteSync(recursive: true));
      final marker = File(p.join(dir.path, 'marker'));
      void write(String path, String content) =>
          File(p.joinAll([dir.path, ...path.split('/')]))
            ..createSync(recursive: true)
            ..writeAsStringSync(content);

      write('plugin/pubspec.yaml',
          'name: some_plugin\nenvironment: {sdk: ^3.0.0}\n');
      write('plugin/tools/analyzer_plugin/pubspec.yaml',
          'name: some_plugin_loader\nenvironment: {sdk: ^3.0.0}\n');
      write('plugin/tools/analyzer_plugin/bin/plugin.dart', '''
import 'dart:io';

void main(List<String> args, Object? port) {
  File.fromUri(Uri.parse('${marker.uri}')).createSync();
}
''');
      write('app/pubspec.yaml', '''
name: app
environment: {sdk: ^3.0.0}
dependencies: {some_plugin: {path: ../plugin}}
''');
      write('app/analysis_options.yaml',
          'analyzer:\n  plugins:\n    - some_plugin\n');
      write('app/lib/app.dart', "import 'dart:async';\n");
      final app = p.join(dir.path, 'app');
      final pubGet = await Process.run('dart', ['pub', 'get', '--offline'],
          workingDirectory: app);
      expect(pubGet.exitCode, 0, reason: '${pubGet.stderr}');

      final results = await service.getUnusedImports(rootDir: app);

      expect(results, hasLength(1));
      expect(marker.existsSync(), isFalse);
    });
  });

  group('AnalyzeService process', () {
    late Directory dir;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('analyze_service_test');
    });

    tearDown(() => dir.deleteSync(recursive: true));

    String fakeDart(String script) {
      final file = File(p.join(dir.path, 'dart'))
        ..writeAsStringSync('#!/bin/sh\n$script\n');
      Process.runSync('chmod', ['+x', file.path]);
      return file.path;
    }

    Matcher throwsMessage(String message) => throwsA(isA<Exception>()
        .having((e) => e.toString(), 'message', contains(message)));

    const oldSdk = r'''
echo "$*" >> calls
case "$*" in
  *--no-plugins*)
    echo 'Could not find an option named "--no-plugins".' >&2
    exit 64;;
esac
echo '{"version":1,"diagnostics":[]}'
''';

    test('refuses SDKs that cannot turn plugins off', () async {
      final service = AnalyzeService(dartExecutable: fakeDart(oldSdk));

      await expectLater(service.getAllUnused(rootDir: dir.path),
          throwsMessage('--allow-analyzer-plugins'));
      expect(File(p.join(dir.path, 'calls')).readAsLinesSync(),
          ['analyze --no-plugins --format=json']);
    });

    test('analyzes with such an SDK if plugins are allowed', () async {
      final service = AnalyzeService(
          dartExecutable: fakeDart(oldSdk), allowAnalyzerPlugins: true);

      expect(await service.getAllUnused(rootDir: dir.path), isEmpty);
      expect(File(p.join(dir.path, 'calls')).readAsLinesSync(),
          ['analyze --no-plugins --format=json', 'analyze --format=json']);
    });

    // `dart analyze` works in a child process, so that has to end as well.
    const withChild = r'''
sleep 60 &
echo $$ $! > pids
''';

    Future<void> expectAllStopped() async {
      final pids = File(p.join(dir.path, 'pids')).readAsStringSync().trim();
      await Future<void>.delayed(const Duration(milliseconds: 500));
      for (final pid in pids.split(' ')) {
        // An ended process can stay listed as a zombie (Z).
        final ps = Process.runSync('ps', ['-o', 'stat=', '-p', pid]);
        expect(ps.stdout, anyOf(isEmpty, startsWith('Z')));
      }
    }

    test('stops an analysis that takes too long', () async {
      final service = AnalyzeService(
          dartExecutable: fakeDart('${withChild}wait'),
          timeout: const Duration(seconds: 1));

      await expectLater(service.getAllUnused(rootDir: dir.path),
          throwsMessage('Stopped after 1 seconds'));
      await expectAllStopped();
    });

    test('stops an analysis that writes too much', () async {
      final service = AnalyzeService(
          dartExecutable: fakeDart('${withChild}yes'), maxOutputBytes: 100000);

      await expectLater(service.getAllUnused(rootDir: dir.path),
          throwsMessage('more than 100000 bytes'));
      await expectAllStopped();
    });

    test('runs one analysis at a time, also after an error', () async {
      final service = AnalyzeService(dartExecutable: fakeDart('''
mkdir running || { echo overlap >> overlaps; exit 1; }
sleep 0.2
rmdir running
echo '{"version":1,"diagnostics":[]}'
'''));

      final missing =
          service.getAllUnused(rootDir: p.join(dir.path, 'missing'));
      final others = [
        for (var i = 0; i < 3; i++) service.getAllUnused(rootDir: dir.path)
      ];
      await expectLater(missing, throwsMessage('Directory not found'));
      expect(await Future.wait(others), everyElement(isEmpty));
      expect(File(p.join(dir.path, 'overlaps')).existsSync(), isFalse);
    });
  }, testOn: '!windows');
}
