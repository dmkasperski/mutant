/// Runs `flutter test --machine` over many files, parses the JSON event
/// stream into per-suite results and kills runs that hang.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'project.dart';

class TestFailure {
  TestFailure(this.name, this.message, this.golden);
  final String name;
  String message;
  bool golden;
}

class SuiteResult {
  SuiteResult(this.path);
  final String path;
  bool loadError = false;
  String? loadMessage;
  int passed = 0;
  int failed = 0;
  int skipped = 0;
  int? expected;
  bool timedOut = false;
  String? hungTest;
  int? firstMs;
  int? lastMs;
  final List<TestFailure> failures = [];

  /// test name -> duration ms
  final Map<String, int> testDurations = {};

  bool get completed =>
      loadError ||
      timedOut ||
      (expected != null && passed + failed + skipped >= expected!);
  int get durationMs =>
      firstMs == null || lastMs == null ? 0 : lastMs! - firstMs!;
}

final _goldenRe = RegExp(
  r'golden|pixels? (were|was) different|Pixel test failed|% diff',
  caseSensitive: false,
);

class TestRunner {
  TestRunner(this.project, {this.concurrency, this.log});

  final Project project;
  final int? concurrency;
  final void Function(String)? log;
  Process? _current;

  /// Kills the running flutter process tree, if any.
  Future<void> killCurrent() async {
    final proc = _current;
    if (proc != null) await _killTree(proc.pid);
  }

  Future<Map<String, SuiteResult>> run(
    List<String> files, {
    required Duration hangTimeout,
    String? coveragePath,
    Duration? testTimeout,
    bool updateGoldens = false,
    int? concurrencyOverride,
    bool failFast = false,
    int chunkSize = 200,
    String label = '',
    void Function(Map<String, SuiteResult> results)? onResults,
    bool Function(String file)? skip,
  }) async {
    // `flutter test` runs per package: tests of an extra test package (e.g.
    // example/) run from that package's root.
    final byRoot = <String, List<String>>{};
    for (final f in files) {
      byRoot.putIfAbsent(project.packageRootFor(f), () => []).add(f);
    }
    final results = <String, SuiteResult>{};
    var skipped = 0;
    for (final entry in byRoot.entries) {
      results.addAll(
        await _runIn(
          entry.key,
          entry.value,
          total: files.length,
          done: () => results.length + skipped,
          hangTimeout: hangTimeout,
          coveragePath: coveragePath,
          testTimeout: testTimeout,
          updateGoldens: updateGoldens,
          concurrencyOverride: concurrencyOverride,
          failFast: failFast,
          chunkSize: chunkSize,
          label: label,
          onResults: onResults,
          skip: skip,
          onSkipped: (n) => skipped += n,
        ),
      );
    }
    return results;
  }

  Future<Map<String, SuiteResult>> _runIn(
    String cwd,
    List<String> files, {
    required int total,
    required int Function() done,
    required Duration hangTimeout,
    required String? coveragePath,
    required Duration? testTimeout,
    required bool updateGoldens,
    required int? concurrencyOverride,
    required bool failFast,
    required int chunkSize,
    required String label,
    required void Function(Map<String, SuiteResult> results)? onResults,
    required bool Function(String file)? skip,
    required void Function(int count) onSkipped,
  }) async {
    final results = <String, SuiteResult>{};
    var remaining = [...files];
    var attempts = 0;
    while (true) {
      // A file whose answer an earlier chunk already settled is not run.
      if (skip != null) {
        final before = remaining.length;
        remaining = remaining.where((f) => !skip(f)).toList();
        onSkipped(before - remaining.length);
      }
      if (remaining.isEmpty) break;
      final chunk = remaining.take(chunkSize).toList();
      final r = await _invoke(
        cwd,
        chunk,
        hangTimeout,
        coveragePath,
        testTimeout,
        updateGoldens,
        concurrencyOverride ?? concurrency,
        failFast,
      );
      final completed = {
        for (final e in r.entries)
          if (e.value.completed) e.key: e.value,
      };
      results.addAll(completed);
      if (completed.isNotEmpty) onResults?.call(completed);
      final notDone = chunk.where((f) => !(r[f]?.completed ?? false)).toList();
      final progressed = notDone.length < chunk.length;
      if (notDone.isNotEmpty && (!progressed || ++attempts > 50)) {
        // No progress: record what we have as errors so we do not loop.
        final marked = <String, SuiteResult>{};
        for (final f in notDone) {
          final s = r[f] ?? SuiteResult(f);
          if (s.firstMs != null) {
            // Tests had started: the suite hung rather than failed to load.
            s.timedOut = true;
            s.hungTest ??= '(suite did not finish)';
          } else {
            s.loadError = true;
            s.loadMessage ??=
                'Suite did not complete (runner made no progress)';
          }
          marked[f] = s;
        }
        results.addAll(marked);
        onResults?.call(marked);
        remaining = remaining.skip(chunk.length).toList();
        continue;
      }
      remaining = [...notDone, ...remaining.skip(chunk.length)];
      if (label.isNotEmpty) {
        log?.call('  $label: ${done() + results.length}/$total suites done');
      }
    }
    return results;
  }

  Future<Map<String, SuiteResult>> _invoke(
    String cwd,
    List<String> files,
    Duration hangTimeout,
    String? coveragePath,
    Duration? testTimeout,
    bool updateGoldens,
    int? concurrency,
    bool failFast,
  ) async {
    final args = [
      ...project.flutterCmd.skip(1),
      'test',
      '--machine',
      '--no-pub',
      if (concurrency != null) '--concurrency=$concurrency',
      if (coveragePath != null) ...[
        '--coverage',
        '--coverage-path',
        coveragePath,
      ],
      if (testTimeout != null) '--timeout=${testTimeout.inSeconds}s',
      if (updateGoldens) '--update-goldens',
      if (failFast) '--fail-fast',
      ...files.map((f) => p.relative(f, from: cwd)),
    ];
    final proc = await Process.start(
      project.flutterCmd.first,
      args,
      workingDirectory: cwd,
    );
    _current = proc;
    final suitesById = <int, SuiteResult>{};
    final byPath = <String, SuiteResult>{};
    final tests = <int, ({String name, int suite, int start, bool loading})>{};
    final running = <int>{};
    final prints = <int, StringBuffer>{};
    final sw = Stopwatch()..start();
    var lastEvent = 0;
    var killed = false;
    final stderrBuf = StringBuffer();
    proc.stderr.transform(utf8.decoder).listen(stderrBuf.write);

    SuiteResult suiteFor(String path) {
      final abs = p.normalize(p.isAbsolute(path) ? path : p.join(cwd, path));
      return byPath.putIfAbsent(abs, () => SuiteResult(abs));
    }

    final handled = <int>{};
    final handledStuck = <int>{};
    var busy = false;
    final watchdog = Timer.periodic(const Duration(milliseconds: 500), (
      _,
    ) async {
      if (killed || busy) return;
      busy = true;
      try {
        final now = sw.elapsedMilliseconds;
        final overdue = <int, String>{}; // suite id -> test name
        for (final id in running.toList()) {
          final t = tests[id]!;
          if (t.loading || handled.contains(id)) continue;
          if (now - t.start > hangTimeout.inMilliseconds) {
            overdue[t.suite] = t.name;
            handled.add(id);
          }
        }
        if (overdue.isNotEmpty) {
          // A synchronous infinite loop pins a CPU and cannot be stopped by
          // package:test's timeout: kill just that flutter_tester process so
          // the rest of the run continues. Async waits are left to the
          // per-test timeout.
          final killedTesters = await _killHotTesters(proc.pid, hangTimeout);
          if (killedTesters > 0) {
            overdue.forEach((suite, name) {
              final s = suitesById[suite];
              if (s != null) {
                s.timedOut = true;
                s.hungTest = name;
              }
            });
            log?.call('  killed $killedTesters hung test process(es)');
          }
        }
        // Second tier: a test overdue 3x the limit that is not burning CPU
        // (e.g. timers rescheduling forever). Kill testers at least as old
        // as that test; healthy ones caught too are simply re-run.
        // A snapshot: test events keep arriving while we await the kill.
        for (final id in running.toList()) {
          final t = tests[id]!;
          if (t.loading || handledStuck.contains(id)) continue;
          final age = now - t.start;
          if (age > hangTimeout.inMilliseconds * 3) {
            handledStuck.add(id);
            final n = await _killOldTesters(proc.pid, age ~/ 1000 - 2);
            final s = suitesById[t.suite];
            if (n > 0 && s != null) {
              s.timedOut = true;
              s.hungTest = t.name;
              log?.call('  killed $n stuck test process(es)');
            }
          }
        }
        final inactivity = hangTimeout * 4 > const Duration(minutes: 5)
            ? hangTimeout * 4
            : const Duration(minutes: 5);
        if (now - lastEvent > inactivity.inMilliseconds) {
          killed = true;
          await _killTree(proc.pid);
        }
      } catch (e) {
        // The watchdog must never take the run down: worst case, a hang is
        // left to the inactivity limit.
        log?.call('  watchdog error (ignored): $e');
      } finally {
        busy = false;
      }
    });

    await proc.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .forEach((line) {
          if (!line.startsWith('{')) return;
          Map<String, Object?> e;
          try {
            e = jsonDecode(line) as Map<String, Object?>;
          } on FormatException {
            return;
          }
          lastEvent = sw.elapsedMilliseconds;
          switch (e['type']) {
            case 'suite':
              final s = e['suite'] as Map<String, Object?>;
              final path = s['path'] as String?;
              if (path != null) suitesById[s['id'] as int] = suiteFor(path);
            case 'group':
              final g = e['group'] as Map<String, Object?>;
              if (g['parentID'] == null) {
                suitesById[g['suiteID'] as int]?.expected =
                    g['testCount'] as int?;
              }
            case 'testStart':
              final t = e['test'] as Map<String, Object?>;
              final name = t['name'] as String? ?? '';
              final suite = t['suiteID'] as int;
              final loading =
                  name.startsWith('loading ') &&
                  (t['groupIDs'] as List?)?.isEmpty != false;
              tests[t['id'] as int] = (
                name: name,
                suite: suite,
                start: lastEvent,
                loading: loading,
              );
              running.add(t['id'] as int);
              final s = suitesById[suite];
              if (s != null && !loading) s.firstMs ??= lastEvent;
            case 'error':
              final id = e['testID'] as int;
              final t = tests[id];
              if (t == null) break;
              final s = suitesById[t.suite];
              if (s == null) break;
              final msg = (e['error'] ?? '').toString();
              if (t.loading) {
                s.loadError = true;
                s.loadMessage = msg;
              } else {
                s.failures.add(
                  TestFailure(t.name, _trim(msg), _goldenRe.hasMatch(msg)),
                );
              }
            case 'print':
              final id = e['testID'] as int?;
              if (id == null) break;
              final buf = prints.putIfAbsent(id, StringBuffer.new);
              if (buf.length < 20000) buf.writeln(e['message']);
            case 'testDone':
              final id = e['testID'] as int;
              running.remove(id);
              final t = tests[id];
              if (t == null || t.loading) break;
              final s = suitesById[t.suite];
              if (s == null) break;
              final printed = prints.remove(id)?.toString() ?? '';
              if (e['result'] != 'success' && printed.isNotEmpty) {
                final golden = _goldenLine(printed);
                final exception = _exceptionLine(printed);
                for (final f in s.failures.where((f) => f.name == t.name)) {
                  if (golden != null) {
                    f.golden = true;
                    f.message = golden;
                  } else if (exception != null &&
                      f.message.startsWith('Test failed. See exception logs')) {
                    f.message = exception;
                  }
                }
              }
              s.lastMs = lastEvent;
              s.testDurations[t.name] = lastEvent - t.start;
              if (e['hidden'] == true && e['result'] == 'success') break;
              if (e['skipped'] == true) {
                s.skipped++;
              } else if (e['result'] == 'success') {
                s.passed++;
              } else {
                s.failed++;
              }
          }
        });
    await proc.exitCode;
    watchdog.cancel();
    _current = null;
    if (!killed && byPath.isEmpty && files.isNotEmpty) {
      throw StateError('flutter test produced no results.\n$stderrBuf');
    }
    // Suites that were never reported (e.g. killed before start).
    final out = <String, SuiteResult>{};
    for (final f in files) {
      final s = byPath[p.normalize(f)];
      if (s != null) out[f] = s;
    }
    // A suite that ran to the end of the process without a kill is complete
    // even if testCount bookkeeping is off (e.g. no tests).
    if (!killed) {
      for (final f in files) {
        final s = out[f] ??= SuiteResult(f);
        if (!s.completed) s.expected = s.passed + s.failed + s.skipped;
      }
    }
    return out;
  }

  static String? _goldenLine(String printed) {
    final m = RegExp(
      r'Golden "[^"]*": Pixel test failed[^\n]*(\n[^\n]*detected\.)?',
    ).firstMatch(printed);
    if (m != null) return m.group(0)!.replaceAll('\n', ' ');
    final l = printed
        .split('\n')
        .firstWhere(
          (l) => _goldenRe.hasMatch(l) && !l.contains('Failure feedback'),
          orElse: () => '',
        );
    return l.isEmpty ? null : l.trim();
  }

  static String? _exceptionLine(String printed) {
    final lines = printed.split('\n');
    final i = lines.indexWhere((l) => l.contains('The following'));
    if (i < 0) return null;
    return lines
        .skip(i)
        .take(4)
        .where((l) => l.trim().isNotEmpty)
        .join(' ')
        .trim();
  }

  static String _trim(String s) {
    final lines = s.split('\n').where((l) => l.trim().isNotEmpty).take(8);
    final joined = lines.join('\n');
    return joined.length > 600 ? '${joined.substring(0, 600)}…' : joined;
  }

  /// Kills flutter_tester descendants of [pid] that have run longer than
  /// [limit] while burning CPU. Returns how many were killed.
  static Future<int> _killHotTesters(int pid, Duration limit) async {
    final pids = await _descendants(pid);
    if (pids.isEmpty) return 0;
    final r = await Process.run('ps', [
      '-o',
      'pid=,etime=,%cpu=,comm=',
      '-p',
      pids.join(','),
    ]);
    var n = 0;
    for (final line in r.stdout.toString().split('\n')) {
      final parts = line.trim().split(RegExp(r'\s+'));
      if (parts.length < 4) continue;
      final comm = parts.sublist(3).join(' ');
      if (!comm.contains('flutter_tester')) continue;
      final age = etimeSeconds(parts[1]);
      final cpu = double.tryParse(parts[2]) ?? 0;
      if (age > limit.inSeconds && cpu > 50) {
        Process.killPid(int.parse(parts[0]), ProcessSignal.sigkill);
        n++;
      }
    }
    return n;
  }

  /// Kills flutter_tester descendants older than [minAgeS] seconds.
  static Future<int> _killOldTesters(int pid, int minAgeS) async {
    final pids = await _descendants(pid);
    if (pids.isEmpty) return 0;
    final r = await Process.run('ps', [
      '-o',
      'pid=,etime=,comm=',
      '-p',
      pids.join(','),
    ]);
    var n = 0;
    for (final line in r.stdout.toString().split('\n')) {
      final parts = line.trim().split(RegExp(r'\s+'));
      if (parts.length < 3) continue;
      if (!parts.sublist(2).join(' ').contains('flutter_tester')) continue;
      if (etimeSeconds(parts[1]) >= minAgeS) {
        Process.killPid(int.parse(parts[0]), ProcessSignal.sigkill);
        n++;
      }
    }
    return n;
  }

  static Future<List<int>> _descendants(int pid) async {
    final all = <int>[];
    Future<void> collect(int p) async {
      final r = await Process.run('pgrep', ['-P', '$p']);
      for (final c in r.stdout.toString().split('\n')) {
        final id = int.tryParse(c.trim());
        if (id != null) {
          all.add(id);
          await collect(id);
        }
      }
    }

    await collect(pid);
    return all;
  }

  static Future<void> _killTree(int pid) async {
    final all = <int>[];
    Future<void> collect(int p) async {
      final r = await Process.run('pgrep', ['-P', '$p']);
      for (final c in r.stdout.toString().split('\n')) {
        final id = int.tryParse(c.trim());
        if (id != null) {
          await collect(id);
          all.add(id);
        }
      }
    }

    await collect(pid);
    for (final id in all) {
      Process.killPid(id, ProcessSignal.sigkill);
    }
    Process.killPid(pid, ProcessSignal.sigkill);
  }
}

/// Parses an lcov file into file -> line -> hits.
Map<String, Map<int, int>> parseLcov(String path, String root) {
  final out = <String, Map<int, int>>{};
  final f = File(path);
  if (!f.existsSync()) return out;
  Map<int, int>? cur;
  for (final line in f.readAsLinesSync()) {
    if (line.startsWith('SF:')) {
      final sf = line.substring(3).trim();
      final abs = p.normalize(p.isAbsolute(sf) ? sf : p.join(root, sf));
      cur = out.putIfAbsent(abs, () => {});
    } else if (line.startsWith('DA:') && cur != null) {
      final parts = line.substring(3).split(',');
      final l = int.parse(parts[0]);
      cur[l] = (cur[l] ?? 0) + int.parse(parts[1]);
    }
  }
  return out;
}

/// Parses `ps -o etime` output (`[[dd-]hh:]mm:ss`) into seconds.
int etimeSeconds(String etime) {
  // [[dd-]hh:]mm:ss
  var days = 0;
  var rest = etime;
  if (rest.contains('-')) {
    days = int.tryParse(rest.split('-').first) ?? 0;
    rest = rest.split('-').last;
  }
  final f = rest.split(':').map((x) => int.tryParse(x) ?? 0).toList();
  var s = 0;
  for (final v in f) {
    s = s * 60 + v;
  }
  return days * 86400 + s;
}
