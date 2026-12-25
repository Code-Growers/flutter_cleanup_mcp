import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:path/path.dart' as p;

class AnalyzeService {
  AnalyzeService({
    this.allowAnalyzerPlugins = false,
    this.dartExecutable = 'dart',
    this.timeout = const Duration(minutes: 10),
    this.maxOutputBytes = 64 * 1024 * 1024,
  });

  /// Whether to analyze with plugins on Dart SDKs that cannot turn them off.
  final bool allowAnalyzerPlugins;

  final String dartExecutable;

  /// How long one `dart analyze` process may run before it is stopped.
  final Duration timeout;

  /// How much output one `dart analyze` process may write before it is stopped.
  final int maxOutputBytes;

  Future<void> _lastAnalysis = Future.value();

  static const _unusedCodes = {
    'unused_element',
    'unused_field',
    'unused_import',
    'unused_local_variable',
    'dead_code',
  };

  static const _usageExitCode = 64;

  Future<List<Map<String, dynamic>>> getAllUnused({String? rootDir}) async {
    return _runAnalyze(rootDir, _unusedCodes);
  }

  Future<List<Map<String, dynamic>>> getUnusedImports({String? rootDir}) async {
    return _runAnalyze(rootDir, {'unused_import'});
  }

  Future<List<Map<String, dynamic>>> getUnusedFields({String? rootDir}) async {
    return _runAnalyze(rootDir, {'unused_field'});
  }

  Future<List<Map<String, dynamic>>> getUnusedLocalVariables(
      {String? rootDir}) async {
    return _runAnalyze(rootDir, {'unused_local_variable'});
  }

  Future<List<Map<String, dynamic>>> getUnusedElements(
      {String? rootDir}) async {
    return _runAnalyze(rootDir, {'unused_element'});
  }

  /// Runs one analysis at a time, in the order of the calls.
  Future<List<Map<String, dynamic>>> _runAnalyze(
      String? rootDir, Set<String> targetCodes) {
    final result = _lastAnalysis.then((_) => _analyze(rootDir, targetCodes));
    _lastAnalysis = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<List<Map<String, dynamic>>> _analyze(
      String? rootDir, Set<String> targetCodes) async {
    final directory = rootDir != null ? Directory(rootDir) : Directory.current;

    if (!directory.existsSync()) {
      throw Exception('Directory not found: ${directory.path}');
    }

    try {
      // Plugins are code from the analyzed project, and no tool needs them.
      var result = await _runDart(
          ['analyze', '--no-plugins', '--format=json'], directory.path);

      // SDKs before Dart 3.12 reject the option and analyze nothing.
      if (result.exitCode == _usageExitCode &&
          result.stderr.toString().contains('no-plugins')) {
        if (!allowAnalyzerPlugins) {
          throw Exception(
              'This Dart SDK cannot turn off analyzer plugins, which run code '
              'from the analyzed project. Upgrade to Dart 3.12 or later, or '
              'start the server with --allow-analyzer-plugins if you trust '
              'every project you analyze.');
        }
        result = await _runDart(['analyze', '--format=json'], directory.path);
      }

      final output = result.stdout.toString();
      final jsonStart = output.indexOf('{');
      final jsonEnd = output.lastIndexOf('}');

      if (jsonStart == -1 || jsonEnd == -1) {
        if (result.exitCode != 0 && result.stderr.toString().isNotEmpty) {
          throw Exception('Dart analyze failed: ${result.stderr}');
        }
        return [];
      }

      final jsonString = output.substring(jsonStart, jsonEnd + 1);
      final Map<String, dynamic> data = jsonDecode(jsonString);

      final List<dynamic> diagnostics = data['diagnostics'] ?? [];

      return diagnostics
          .where((d) => targetCodes.contains(d['code']))
          .map((d) => {
                'code': d['code'],
                'severity': d['severity'],
                'type': d['type'],
                'location': {
                  'file': p.normalize(
                      p.absolute(directory.path, d['location']['file'])),
                  'range': d['location']['range'],
                },
                'problemMessage': d['problemMessage'],
              })
          .toList();
    } catch (e) {
      throw Exception('Failed to run dart analyze: $e');
    }
  }

  /// Like [Process.run], but stops the process and its children at [timeout] or
  /// when it writes more than [maxOutputBytes].
  Future<ProcessResult> _runDart(
      List<String> arguments, String workingDirectory) async {
    final process = await Process.start(dartExecutable, arguments,
        workingDirectory: workingDirectory);
    final stopped = Completer<Never>();
    var outputBytes = 0;

    void stop(String reason) {
      if (stopped.isCompleted) return;
      _killTree(process.pid);
      stopped.completeError(Exception(reason));
    }

    Future<String> collect(Stream<List<int>> stream) async {
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in stream) {
        outputBytes += chunk.length;
        if (outputBytes > maxOutputBytes) {
          stop('Stopped after more than $maxOutputBytes bytes of output');
          break;
        }
        bytes.add(chunk);
      }
      return systemEncoding.decode(bytes.takeBytes());
    }

    final timer = Timer(
        timeout, () => stop('Stopped after ${timeout.inSeconds} seconds'));
    try {
      final (exitCode, out, err) = await Future.any([
        (process.exitCode, collect(process.stdout), collect(process.stderr))
            .wait,
        stopped.future,
      ]);
      return ProcessResult(process.pid, exitCode, out, err);
    } finally {
      timer.cancel();
    }
  }

  /// Kills [pid] and all its descendants. `dart analyze` does its work in a
  /// child process, which can outlive it.
  static void _killTree(int pid) {
    if (Platform.isWindows) {
      // Windows looks up a bare name in the current directory first, which can
      // be the analyzed project.
      final taskkill = p.join(
          Platform.environment['SystemRoot'] ?? r'C:\Windows',
          'System32',
          'taskkill.exe');
      try {
        final result = Process.runSync(taskkill, ['/PID', '$pid', '/T', '/F']);
        if (result.exitCode == 0) return;
      } on ProcessException {
        // Kill at least the process itself.
      }
      Process.killPid(pid);
      return;
    }

    // A paused process cannot start more children or lose track of them.
    Process.killPid(pid, ProcessSignal.sigstop);
    _childrenOf(pid).forEach(_killTree);
    Process.killPid(pid, ProcessSignal.sigkill);
  }

  static List<int> _childrenOf(int pid) {
    // Minimal Linux systems have no `ps`.
    final processes = Platform.isLinux ? _readProc() : _readPs();
    return [
      for (final [child, parent] in processes)
        if (parent == pid) child,
    ];
  }

  /// The process and parent IDs of all processes.
  static List<List<int>> _readProc() {
    final processes = <List<int>>[];
    for (final entry in Directory('/proc').listSync(followLinks: false)) {
      final pid = int.tryParse(p.basename(entry.path));
      if (pid == null) continue;
      try {
        // `pid (name) state parent ...`, where the name can be any bytes.
        final stat = latin1.decode(File('/proc/$pid/stat').readAsBytesSync());
        final fields = stat.substring(stat.lastIndexOf(')') + 2).split(' ');
        processes.add([pid, int.parse(fields[1])]);
      } on FileSystemException {
        // The process has ended.
      }
    }
    return processes;
  }

  /// The process and parent IDs of all processes.
  static List<List<int>> _readPs() {
    try {
      final result = Process.runSync('ps', ['-A', '-o', 'pid=,ppid=']);
      return [
        for (final line in LineSplitter.split(result.stdout as String))
          line.trim().split(RegExp(r'\s+')).map(int.parse).toList(),
      ];
    } on ProcessException {
      return [];
    }
  }
}
