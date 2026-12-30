/// Orchestrates a mutation testing run.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'analysis.dart';
import 'backup.dart';
import 'discovery.dart';
import 'model.dart';
import 'project.dart';
import 'runner.dart';
import 'schemata.dart';

const toolVersion = '0.1.0';

class EngineOptions {
  EngineOptions({
    this.diffBase,
    this.files,
    this.ui = 'auto',
    this.operators,
    this.excludes = const [],
    this.concurrency,
    this.maxDirect = 30,
    this.hangTimeout,
    this.only,
    this.dryRun = false,
    this.coverage = true,
    this.goldenRebaseline = true,
    this.testTimeout,
    this.testPackages = const [],
    this.resume = const [],
  });

  final String? diffBase;
  final List<String>? files;

  /// auto | all | none
  final String ui;
  final Set<String>? operators;
  final List<RegExp> excludes;
  final int? concurrency;
  final int maxDirect;
  final Duration? hangTimeout;
  final Set<String>? only;
  final bool dryRun;
  final bool coverage;

  /// Regenerate goldens locally (on clean code) when they fail only because
  /// of pixel diffs on this machine; originals are restored afterwards.
  final bool goldenRebaseline;

  /// Per-test timeout passed to `flutter test --timeout`.
  final Duration? testTimeout;

  /// Other packages (relative paths) whose tests exercise this one.
  final List<String> testPackages;

  /// The `mutants` of an earlier report: a mutant with the same key takes
  /// over its result instead of running again.
  final List<Map<String, Object?>> resume;
}

class Engine {
  Engine(this.project, this.opts, {required this.log, this.saveReport})
    : backup = Backup(project),
      runner = TestRunner(project, concurrency: opts.concurrency, log: log);

  final Project project;
  final EngineOptions opts;
  final void Function(String) log;

  /// Writes the report with the results so far and returns its path. Called
  /// as results come in, so that a run that is stopped keeps them.
  final String Function()? saveReport;
  final Backup backup;
  final TestRunner runner;

  final DateTime startedAt = DateTime.now();
  DateTime? finishedAt;
  final Map<String, int> timings = {};
  final List<String> warnings = [];
  ImportGraph? _graph;
  ImportGraph get graph => _graph!;
  final List<Mutant> mutants = [];
  final Map<String, String> originals = {};
  final Map<Mutant, String> _libraryOf = {};
  List<TargetFile> targets = [];
  String scopeMode = 'all';
  final Map<String, String> excludedTestFiles = {};
  final List<Map<String, Object?>> baselineFailures = [];
  List<String> baselineTestFiles = [];
  int baselineMs = 0;
  bool coverageUsed = false;
  List<String> goldensChanged = [];
  final List<String> goldensRebaselined = [];
  Duration? testTimeoutUsed;
  int failureArtifactsRemoved = 0;
  int rounds = 0;
  int flakyTimeouts = 0;
  int wrappersRun = 0;
  Duration? hangUsed;
  Set<String> goldenCoveredLib = {};

  Future<T> _phase<T>(String name, Future<T> Function() body) async {
    final sw = Stopwatch()..start();
    log('▶ $name');
    try {
      return await body();
    } finally {
      timings[name] = (timings[name] ?? 0) + sw.elapsedMilliseconds;
      log(
        '  $name took ${(sw.elapsedMilliseconds / 1000).toStringAsFixed(1)}s',
      );
    }
  }

  Future<void> run() async {
    if (Backup.hasStale(project)) {
      final r = Backup.restoreStale(project);
      warnings.add(
        'Restored files left over from an interrupted run: '
        '${r.changed.map(project.rel).join(', ')}',
      );
    }
    for (final t in opts.testPackages) {
      project.addTestPackage(t);
    }
    await project.ensurePubGet();
    await _phase('scope', _scope);
    await _phase('discovery', _discover);
    if (opts.resume.isNotEmpty) _resume();
    if (opts.dryRun || mutants.every((m) => m.status != MutantStatus.pending)) {
      finishedAt = DateTime.now();
      return;
    }
    final direct = await _phase('schemata', _validate);

    final sigs = <StreamSubscription<ProcessSignal>>[];
    var interrupted = false;
    Future<void> onSignal(ProcessSignal s) async {
      if (interrupted) return;
      interrupted = true;
      stderr.writeln('\n✋ $s — killing tests and restoring files…');
      await runner.killCurrent();
      _cleanup();
      final left = mutants.where((m) => m.status == MutantStatus.pending);
      warnings.add(
        'Interrupted: ${left.length} mutants did not finish. Pass this report '
        'to `mutant run --resume` with the same options to finish them.',
      );
      final path = saveReport?.call();
      if (path != null) stderr.writeln('Results so far: $path');
      exit(130);
    }

    sigs.add(ProcessSignal.sigint.watch().listen(onSignal));
    if (!Platform.isWindows) {
      sigs.add(ProcessSignal.sigterm.watch().listen(onSignal));
    }
    try {
      final testSnapshot = _testDirFiles();
      snapshotFailureDirs(project);
      _rememberGoldens();
      await _phase('apply', () async => _applySchemata());
      await _phase('baseline', _baseline);
      await _phase('mutants', _runRounds);
      await _phase('direct', () => _runDirect(direct));
      _cleanup(testSnapshot);
    } catch (e) {
      _cleanup();
      rethrow;
    } finally {
      for (final s in sigs) {
        await s.cancel();
      }
    }
    finishedAt = DateTime.now();
  }

  // ----------------------------------------------------------------- scope

  Future<void> _scope() async {
    if (opts.files != null) {
      scopeMode = 'files';
      targets = [
        for (final f in opts.files!)
          if (!project.isExcluded(
            p.normalize(p.absolute(project.root, f)),
            opts.excludes,
          ))
            TargetFile(p.normalize(p.absolute(project.root, f)), null),
      ];
    } else if (opts.diffBase != null) {
      scopeMode = 'diff';
      targets = await project.diffTargets(opts.diffBase!, opts.excludes);
    } else {
      scopeMode = 'all';
      targets = [
        for (final f in project.allLibFiles())
          if (!project.isExcluded(f, opts.excludes)) TargetFile(f, null),
      ];
    }
    _graph = ImportGraph(project);
    goldenCoveredLib = graph.goldenCoveredLibFiles();
    log(
      '  ${targets.length} target files, ${graph.testFiles.length} test files '
      '(${graph.goldenTestFiles.length} with goldens)',
    );
  }

  // ------------------------------------------------------------- discovery

  Future<void> _discover() async {
    final analyzer = Analyzer(project.root, project.dartSdkPath);
    try {
      for (final t in targets) {
        final r = await analyzer.resolve(t.path);
        originals[t.path] = r.content;
        final lib = r.isPart
            ? p.normalize(r.libraryElement.firstFragment.source.fullName)
            : t.path;
        originals[lib] ??= File(lib).readAsStringSync();
        final ui =
            opts.ui == 'all' ||
            (opts.ui == 'auto' && goldenCoveredLib.contains(t.path));
        final found = discover(
          r,
          t,
          DiscoveryOptions(uiOperators: ui, operators: opts.operators),
        );
        for (final m in found) {
          m.relPath = project.rel(m.file);
          _libraryOf[m] = lib;
        }
        mutants.addAll(found);
      }
    } finally {
      await analyzer.dispose();
    }
    mutants.sort((a, b) {
      final c = a.relPath.compareTo(b.relPath);
      if (c != 0) return c;
      if (a.start != b.start) return a.start.compareTo(b.start);
      if (a.end != b.end) return a.end.compareTo(b.end);
      final o = a.operator.compareTo(b.operator);
      return o != 0 ? o : a.replacement.compareTo(b.replacement);
    });
    for (var i = 0; i < mutants.length; i++) {
      final m = mutants[i];
      m.id = i + 1;
      m.key = sha1
          .convert(
            utf8.encode(
              '${m.relPath}|${m.start}|${m.end}|${m.operator}|${m.replacement}',
            ),
          )
          .toString()
          .substring(0, 10);
    }
    if (opts.only != null) {
      mutants.retainWhere(
        (m) => opts.only!.contains(m.key) || opts.only!.contains('${m.id}'),
      );
    }
    for (final m in mutants) {
      var tests = graph.testsFor(m.file);
      if (m.category == 'ui') {
        tests = [
          ...tests.where(graph.goldenTestFiles.contains),
          ...tests.where((t) => !graph.goldenTestFiles.contains(t)),
        ];
      }
      m.testFiles = tests.map(project.rel).toList();
      if (tests.isEmpty) {
        m.status = MutantStatus.noTests;
        m.reason =
            'no test file imports ${m.relPath} (directly or transitively)';
      }
    }
    log(
      '  ${mutants.length} mutants '
      '(${mutants.where((m) => m.status == MutantStatus.noTests).length} without tests)',
    );
  }

  // -------------------------------------------------------------- schemata

  List<LibraryGroup> _groups(Iterable<Mutant> ms) {
    final groups = <String, LibraryGroup>{};
    for (final m in ms) {
      final g = groups.putIfAbsent(
        _libraryOf[m]!,
        () => LibraryGroup(_libraryOf[m]!),
      );
      g.byFile.putIfAbsent(m.file, () => []).add(m);
    }
    return groups.values.toList();
  }

  Set<Mutant> _accepted = {};

  /// Returns mutants that only work in direct mode.
  Future<List<Mutant>> _validate() async {
    final runnable = mutants
        .where((m) => m.status == MutantStatus.pending)
        .toList();
    final analyzer = Analyzer(project.root, project.dartSdkPath);
    final direct = <Mutant>[];
    try {
      final v = await validate(
        analyzer: analyzer,
        groups: _groups(runnable),
        originals: originals,
        importUri: project.switchImport,
        switchPath: project.switchFile,
        log: log,
      );
      _accepted = v.accepted;
      for (final m in v.rejected) {
        if (await compilesDirectly(analyzer, m, originals)) {
          m.mode = 'direct';
          direct.add(m);
        } else {
          m.status = MutantStatus.invalid;
          m.reason =
              'does not compile (type error / breaks null-safety promotion)';
        }
      }
    } finally {
      await analyzer.dispose();
    }
    log(
      '  ${_accepted.length} via schemata, ${direct.length} need direct mode, '
      '${mutants.where((m) => m.status == MutantStatus.invalid).length} invalid',
    );
    return direct;
  }

  void _applySchemata() {
    backup.write(project.switchFile, switchFileContent());
    for (final g in _groups(_accepted)) {
      final rendered = g.render(originals, project.switchImport, _accepted);
      rendered.forEach(backup.write);
    }
  }

  void _writePristine(Iterable<String> files) {
    for (final f in files) {
      backup.write(f, originals[f]!);
    }
  }

  // -------------------------------------------------------------- baseline

  final Map<String, int> _maxTestMs = {};

  Future<void> _baseline() async {
    final sw = Stopwatch()..start();
    for (var attempt = 0; attempt < 4; attempt++) {
      final pending = mutants.where((m) => m.status == MutantStatus.pending);
      final files = {for (final m in pending) ...m.testFiles}.toList()..sort();
      baselineTestFiles = files;
      final covPath = p.join(project.workDir, 'baseline_lcov.info');
      final cov = File(covPath);
      if (cov.existsSync()) cov.deleteSync();
      log('  running ${files.length} test files with schemata (mutants off)');
      final res = await runner.run(
        files.map((f) => p.join(project.root, f)).toList(),
        hangTimeout: const Duration(minutes: 5),
        chunkSize: 100000,
      );
      final loadErrors = res.values.where((s) => s.loadError).toList();
      if (loadErrors.isNotEmpty && attempt < 3) {
        final dropped = _dropForCompileErrors(loadErrors);
        if (dropped > 0) {
          log(
            '  schemata did not compile — dropped $dropped mutants, retrying',
          );
          _writePristine(
            _groups(_accepted.union(mutants.toSet())).expand((g) => g.files),
          );
          _applySchemata();
          continue;
        }
      }
      for (final s in loadErrors) {
        excludedTestFiles[project.rel(s.path)] =
            'does not compile: ${_firstLine(s.loadMessage)}';
      }
      var failing = res.values
          .where((s) => !s.loadError && (s.failed > 0 || s.timedOut))
          .toList();
      if (failing.isNotEmpty) {
        // Check whether they fail without schemata too.
        final groupFiles = _groups(_accepted).expand((g) => g.files).toSet();
        _writePristine(groupFiles);
        final pristine = await runner.run(
          failing.map((s) => s.path).toList(),
          hangTimeout: const Duration(minutes: 5),
        );
        final rebaselined = <String>{};
        if (opts.goldenRebaseline) {
          final goldenOnly = failing
              .where((s) {
                final pr = pristine[s.path];
                return pr != null &&
                    !pr.loadError &&
                    !pr.timedOut &&
                    pr.failures.isNotEmpty &&
                    pr.failures.every((f) => f.golden);
              })
              .map((s) => s.path)
              .toList();
          if (goldenOnly.isNotEmpty) {
            log(
              '  ${goldenOnly.length} golden test files fail on clean code '
              '(pixel diffs) — re-baselining their goldens locally for this run',
            );
            await runner.run(
              goldenOnly,
              hangTimeout: const Duration(minutes: 5),
              updateGoldens: true,
            );
            final again = await runner.run(
              goldenOnly,
              hangTimeout: const Duration(minutes: 5),
            );
            for (final f in goldenOnly) {
              final s = again[f];
              if (s != null && s.failed == 0 && !s.loadError && !s.timedOut) {
                rebaselined.add(f);
              }
            }
          }
        }
        _applySchemata();
        if (rebaselined.isNotEmpty) {
          final check = await runner.run(
            rebaselined.toList(),
            hangTimeout: const Duration(minutes: 5),
          );
          for (final f in rebaselined) {
            final s = check[f];
            if (s != null && s.failed == 0 && !s.loadError && !s.timedOut) {
              goldensRebaselined.add(project.rel(f));
              final max = s.testDurations.values.fold<int>(
                0,
                (a, b) => a > b ? a : b,
              );
              _maxTestMs[project.rel(f)] = max;
            }
          }
          failing = failing
              .where((s) => !goldensRebaselined.contains(project.rel(s.path)))
              .toList();
        }
        for (final s in failing) {
          final pr = pristine[s.path];
          final preExisting =
              pr != null && (pr.failed > 0 || pr.loadError || pr.timedOut);
          final rel = project.rel(s.path);
          excludedTestFiles[rel] = preExisting
              ? (s.failures.any((f) => f.golden)
                    ? 'golden test fails on baseline (platform/font mismatch?)'
                    : 'fails on baseline (pre-existing failure)')
              : 'fails only with schemata applied (tool limitation)';
          final seen = <String>{};
          for (final f in s.failures) {
            if (!seen.add(f.name)) continue;
            baselineFailures.add({
              'testFile': rel,
              'test': f.name,
              'golden': f.golden,
              'preExisting': preExisting,
              'message': _firstLine(f.message),
            });
          }
        }
      }
      for (final s in res.values.where(
        (s) => !_maxTestMs.containsKey(project.rel(s.path)),
      )) {
        final max = s.testDurations.values.fold<int>(
          0,
          (a, b) => a > b ? a : b,
        );
        _maxTestMs[project.rel(s.path)] = max;
      }
      break;
    }
    final usable = baselineTestFiles
        .where((t) => !excludedTestFiles.containsKey(t))
        .toList();
    if (opts.coverage && usable.isNotEmpty) await _reachPass(usable);
    baselineMs = sw.elapsedMilliseconds;

    for (final m in mutants.where((m) => m.status == MutantStatus.pending)) {
      m.testFiles = m.testFiles
          .where((t) => !excludedTestFiles.containsKey(t))
          .toList();
      if (m.testFiles.isEmpty) {
        m.status = MutantStatus.noTests;
        m.reason = 'all covering test files are excluded (fail on baseline)';
        continue;
      }
      if (coverageUsed && _accepted.contains(m)) {
        m.testFiles = m.testFiles
            .where((t) => _reach[t] == null || _reach[t]!.contains(m.id))
            .toList();
        if (m.testFiles.isEmpty) {
          m.status = MutantStatus.noCoverage;
          m.reason = 'no test executes this code';
        }
      }
    }
  }

  /// test file (rel) -> mutant ids its tests execute; null = unknown.
  final Map<String, Set<int>?> _reach = {};

  /// Runs every usable test file once more with the switch in recording
  /// mode, so each mutant is only run against test files that execute it.
  Future<void> _reachPass(List<String> testRels) async {
    final dir = Directory(p.join(project.workDir, 'reach'));
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    dir.createSync(recursive: true);
    final wrappers = <String, String>{};
    final outs = <String, String>{};
    var i = 0;
    for (final t in testRels) {
      final out = p.join(dir.path, '${i++}.txt');
      final path = p.join(
        project.root,
        '${p.withoutExtension(t)}.mutant0_test.dart',
      );
      backup.write(path, _reachWrapper(t, out));
      wrappers[path] = t;
      outs[t] = out;
    }
    log(
      '  recording which tests execute which mutants (${testRels.length} files)',
    );
    await runner.run(
      wrappers.keys.toList(),
      hangTimeout: const Duration(minutes: 5),
    );
    for (final w in wrappers.keys) {
      backup.restoreOne(w);
    }
    var unknown = 0;
    for (final t in testRels) {
      final f = File(outs[t]!);
      if (!f.existsSync()) {
        _reach[t] = null;
        unknown++;
        continue;
      }
      final txt = f.readAsStringSync().trim();
      _reach[t] = txt.isEmpty ? <int>{} : txt.split(',').map(int.parse).toSet();
    }
    coverageUsed = unknown < testRels.length;
    if (unknown > 0) {
      warnings.add(
        '$unknown test files did not report which code they execute; '
        'they are run against every mutant they import.',
      );
    }
  }

  String _reachWrapper(String testRel, String out) {
    final orig = File(p.join(project.root, testRel)).readAsStringSync();
    final noArgs = RegExp(r'\bmain\s*\(\s*\)').hasMatch(orig);
    final testLib = orig.contains('package:flutter_test/')
        ? 'package:flutter_test/flutter_test.dart'
        : 'package:test/test.dart';
    return '''
// GENERATED by mutant — removed automatically after the run.
// ignore_for_file: type=lint
import 'dart:io' as __io;
import '$testLib' as __t;
import '${project.switchImport}' as __mutant;
import '${p.basename(testRel)}' as __orig;

Future<void> main() async {
  __mutant.active = 0;
  __mutant.record = true;
  __t.tearDownAll(() {
    __io.File(r'$out').writeAsStringSync(__mutant.reached.join(','));
  });
  final dynamic r = (__orig.main as dynamic)(${noArgs ? '' : '<String>[]'});
  if (r is Future) await r;
}
''';
  }

  int _dropForCompileErrors(List<SuiteResult> loadErrors) {
    final re = RegExp(r'(\S+\.dart):(\d+):\d+: Error');
    var dropped = 0;
    for (final s in loadErrors) {
      for (final match in re.allMatches(s.loadMessage ?? '')) {
        var path = match.group(1)!;
        if (path.startsWith('package:${project.name}/')) {
          path = p.join(
            project.libDir,
            path.substring('package:${project.name}/'.length),
          );
        } else if (path.startsWith('file://')) {
          path = Uri.parse(path).toFilePath();
        } else if (!p.isAbsolute(path)) {
          path = p.join(project.root, path);
        }
        path = p.normalize(path);
        final line = int.parse(match.group(2)!);
        var victims = _accepted
            .where((m) => m.file == path && m.line == line)
            .toList();
        if (victims.isEmpty) {
          // Error in a file we did not mutate (or not on a mutant line):
          // drop all mutants of mutated files it depends on.
          final deps = {path, ...graph.depsOf(path)};
          victims = _accepted.where((m) => deps.contains(m.file)).toList();
        }
        for (final m in victims) {
          _accepted.remove(m);
          m.status = MutantStatus.invalid;
          m.reason = 'schemata compile error at ${project.rel(path)}:$line';
          dropped++;
        }
      }
    }
    return dropped;
  }

  // ---------------------------------------------------------------- rounds

  /// Per-test timeout for mutant runs: async hangs (awaiting a future that a
  /// mutant prevents from completing) fail fast instead of after 30s.
  Duration _testTimeout() {
    if (opts.testTimeout != null) return opts.testTimeout!;
    final slowest = _maxTestMs.values.fold<int>(0, (a, b) => a > b ? a : b);
    final s = ((slowest * 10) / 1000).ceil().clamp(5, 60);
    return Duration(seconds: s);
  }

  /// Watchdog limit for synchronous hangs (infinite loops) that the test
  /// timeout cannot interrupt.
  Duration _hang() =>
      opts.hangTimeout ?? testTimeoutUsed! * 2 + const Duration(seconds: 10);

  String _wrapperPath(Mutant m, String testRel) => p.join(
    project.root,
    '${p.withoutExtension(testRel)}.mutant${m.id}_test.dart',
  );

  String _wrapperContent(Mutant m, String testRel) {
    final orig = File(p.join(project.root, testRel)).readAsStringSync();
    final noArgs = RegExp(r'\bmain\s*\(\s*\)').hasMatch(orig);
    return '''
// GENERATED by mutant — removed automatically after the run.
// ignore_for_file: type=lint
import '${project.switchImport}' as __mutant;
import '${p.basename(testRel)}' as __orig;

Future<void> main() async {
  __mutant.active = ${m.id};
  final dynamic r = (__orig.main as dynamic)(${noArgs ? '' : '<String>[]'});
  if (r is Future) await r;
}
''';
  }

  /// Gives the pending mutants that [EngineOptions.resume] has a result for
  /// that result.
  void _resume() {
    final byKey = {for (final m in opts.resume) m['key']: m};
    var n = 0;
    for (final m in mutants.where((m) => m.status == MutantStatus.pending)) {
      if (byKey[m.key] case final json? when m.resumeFrom(json)) n++;
    }
    log('  resumed $n of ${mutants.length} mutants from the earlier report');
  }

  Future<void> _runRounds() async {
    testTimeoutUsed = _testTimeout();
    hangUsed = _hang();
    final runnable = mutants
        .where((m) => m.status == MutantStatus.pending && _accepted.contains(m))
        .toList();
    log(
      '  ${runnable.length} mutants to run, test timeout '
      '${testTimeoutUsed!.inSeconds}s, hang watchdog ${hangUsed!.inSeconds}s',
    );
    // Round 1: closest test file. Round 2: all remaining test files, the
    // second file of every survivor first, then the third, and so on, so that
    // a mutant one file kills or hangs on runs no further files after that
    // file's chunk.
    final round1 = [for (final m in runnable) (m, m.testFiles.first)];
    await _runPairs(round1, 'round 1');
    final survivors = runnable
        .where((m) => m.status == MutantStatus.pending)
        .toList();
    final round2 = [
      for (var i = 1; survivors.any((m) => i < m.testFiles.length); i++)
        for (final m in survivors)
          if (i < m.testFiles.length) (m, m.testFiles[i]),
    ];
    if (round2.isNotEmpty) {
      await _runPairs(round2, 'round 2', skipDecided: true);
    }
    await _confirmTimeouts(runnable);
    for (final m in runnable.where((m) => m.status == MutantStatus.pending)) {
      m.status = MutantStatus.survived;
    }
  }

  static bool _timeoutLike(String s) =>
      s.contains('TimeoutException') ||
      s.contains('timed out') ||
      s.contains('hung longer');

  /// Timeouts under a loaded machine can be flaky: re-run each timed-out
  /// (mutant, test file) pair alone with a generous timeout. If it passes,
  /// the "kill" was noise: the mutant goes back to pending and is run against
  /// its remaining test files, including those whose result was ignored.
  Future<void> _confirmTimeouts(List<Mutant> runnable) async {
    final suspects = runnable
        .where(
          (m) =>
              m.status == MutantStatus.timeout ||
              (m.status == MutantStatus.killed &&
                  _timeoutLike(m.killedBy?.message ?? '')),
        )
        .toList();
    if (suspects.isEmpty) return;
    final saved = (testTimeoutUsed, hangUsed);
    testTimeoutUsed = testTimeoutUsed! * 3;
    hangUsed = testTimeoutUsed! * 2 + const Duration(seconds: 10);
    final pairs = [for (final m in suspects) (m, m.killedBy!.testFile)];
    final previous = {for (final m in suspects) m: (m.status, m.killedBy)};
    for (final m in suspects) {
      m.status = MutantStatus.pending;
      m.killedBy = null;
    }
    // One invocation per pair so --fail-fast stops at the first failing test
    // instead of waiting out every timeout in the file.
    log('  confirming ${pairs.length} timeouts one by one');
    for (final pr in pairs) {
      await _runPairs([pr], '', concurrency: 1, failFast: true);
    }
    var flaky = 0;
    final rest = <(Mutant, String)>[];
    for (final m in suspects) {
      if (m.status == MutantStatus.pending) {
        flaky++;
        m.reason = 'a timeout seen under load did not reproduce when run alone';
        for (final t in m.testFiles) {
          if (!m.testsRun.contains(t) || _ignored.contains((m, t))) {
            rest.add((m, t));
          }
        }
      }
    }
    flakyTimeouts += flaky;
    log(
      '  $flaky of ${suspects.length} timeouts did not reproduce in isolation',
    );
    if (rest.isNotEmpty) await _runPairs(rest, 'after confirm', concurrency: 1);
    testTimeoutUsed = saved.$1;
    hangUsed = saved.$2;
    // Keep the kill info of confirmed ones if the re-run lost it.
    previous.forEach((m, prev) {
      if (m.status != MutantStatus.pending && m.killedBy == null) {
        m.killedBy = prev.$2;
      }
    });
  }

  Future<void> _runPairs(
    List<(Mutant, String)> pairs,
    String label, {
    int? concurrency,
    bool failFast = false,
    bool skipDecided = false,
  }) async {
    if (pairs.isEmpty) return;
    rounds++;
    final byPath = <String, (Mutant, String)>{};
    for (final pr in pairs) {
      final path = _wrapperPath(pr.$1, pr.$2);
      backup.write(path, _wrapperContent(pr.$1, pr.$2));
      byPath[path] = pr;
    }
    if (label.isNotEmpty) {
      log('  $label: ${pairs.length} (mutant × test file) suites');
    }
    await runner.run(
      byPath.keys.toList(),
      hangTimeout: hangUsed!,
      testTimeout: testTimeoutUsed,
      concurrencyOverride: concurrency,
      failFast: failFast,
      label: label,
      skip: skipDecided
          ? (path) => byPath[path]!.$1.status != MutantStatus.pending
          : null,
      onResults: (res) {
        res.forEach((path, s) {
          final (m, testRel) = byPath[path]!;
          _apply(m, testRel, s);
        });
        saveReport?.call();
      },
    );
    wrappersRun += pairs.length;
    for (final path in byPath.keys) {
      backup.restoreOne(path);
    }
  }

  /// Pairs that ran when the mutant was already decided: their result was ignored.
  final Set<(Mutant, String)> _ignored = {};

  void _apply(Mutant m, String testRel, SuiteResult s) {
    m.testsRun.add(testRel);
    m.durationMs += s.durationMs;
    if (m.status != MutantStatus.pending) {
      _ignored.add((m, testRel));
      return;
    }
    if (s.loadError) {
      m.status = MutantStatus.invalid;
      m.reason = 'test wrapper failed to load: ${_firstLine(s.loadMessage)}';
    } else if (s.timedOut) {
      m.status = MutantStatus.timeout;
      m.killedBy = KillInfo(
        testFile: testRel,
        test: s.hungTest ?? '?',
        golden: false,
        message: 'hung longer than ${hangUsed?.inSeconds}s',
      );
    } else if (s.failed > 0 || s.failures.isNotEmpty) {
      m.status = MutantStatus.killed;
      final f = s.failures.firstWhere(
        (f) => f.golden,
        orElse: () => s.failures.isNotEmpty
            ? s.failures.first
            : TestFailure('?', 'test failed', false),
      );
      m.killedBy = KillInfo(
        testFile: testRel,
        test: f.name,
        golden: f.golden,
        message: f.message,
      );
    }
  }

  // ---------------------------------------------------------------- direct

  Future<void> _runDirect(List<Mutant> direct) async {
    final todo = direct.where((m) {
      m.testFiles = m.testFiles
          .where((t) => !excludedTestFiles.containsKey(t))
          .toList();
      if (m.testFiles.isEmpty) {
        m.status = MutantStatus.noTests;
        m.reason = 'all covering test files are excluded';
        return false;
      }
      return true;
    }).toList();
    if (todo.isEmpty) return;
    testTimeoutUsed ??= _testTimeout();
    hangUsed ??= _hang();
    final capped = todo.take(opts.maxDirect).toList();
    for (final m in todo.skip(opts.maxDirect)) {
      m.status = MutantStatus.skipped;
      m.reason = 'direct-mode cap (--max-direct ${opts.maxDirect}) reached';
    }
    _writePristine(_groups(_accepted).expand((g) => g.files));
    var i = 0;
    for (final m in capped) {
      i++;
      log('  direct $i/${capped.length}: ${m.relPath}:${m.line} ${m.operator}');
      backup.write(m.file, renderDirect(originals[m.file]!, m));
      final res = await runner.run(
        m.testFiles.map((t) => p.join(project.root, t)).toList(),
        hangTimeout: hangUsed!,
        testTimeout: testTimeoutUsed,
      );
      backup.write(m.file, originals[m.file]!);
      for (final t in m.testFiles) {
        final s = res[p.join(project.root, t)];
        if (s != null) _apply(m, t, s);
      }
      if (m.status == MutantStatus.pending) m.status = MutantStatus.survived;
      saveReport?.call();
    }
  }

  // --------------------------------------------------------------- cleanup

  Iterable<FileSystemEntity> _inTestDirs() sync* {
    for (final dir in project.allTestDirs) {
      final d = Directory(dir);
      if (d.existsSync()) yield* d.listSync(recursive: true);
    }
  }

  Set<String> _testDirFiles() =>
      _inTestDirs().map((e) => p.normalize(e.path)).toSet();

  void _rememberGoldens() {
    for (final f in _inTestDirs().whereType<File>()) {
      if (f.path.endsWith('.png') &&
          !f.path.contains('${p.separator}failures${p.separator}')) {
        backup.remember(p.normalize(f.path));
      }
    }
  }

  bool _cleaned = false;

  void _cleanup([Set<String>? testSnapshot]) {
    if (_cleaned) return;
    _cleaned = true;
    failureArtifactsRemoved += cleanFailureDirs(project);
    final r = backup.restoreAll();
    goldensChanged = r.changed
        .where((f) => f.endsWith('.png'))
        .map(project.rel)
        .where(
          (f) => !goldensRebaselined.any((t) => p.isWithin(p.dirname(t), f)),
        )
        .toList();
    if (goldensChanged.isNotEmpty) {
      warnings.add(
        'Golden files were modified during the run and have been restored: '
        '${goldensChanged.join(', ')}',
      );
    }
    if (r.mismatched.isNotEmpty) {
      warnings.add(
        'RESTORE MISMATCH — check these files manually (backup in '
        '.dart_tool/mutant/backup): ${r.mismatched.map(project.rel).join(', ')}',
      );
    }
    if (testSnapshot != null) {
      final now = _testDirFiles();
      final created = now.difference(testSnapshot).toList()
        ..sort((a, b) => b.length.compareTo(a.length)); // children first
      for (final f in created) {
        if (!f.contains('${p.separator}failures') && !f.endsWith('.png')) {
          continue;
        }
        final e = FileSystemEntity.typeSync(f);
        if (e == FileSystemEntityType.file) {
          File(f).deleteSync();
          failureArtifactsRemoved++;
        } else if (e == FileSystemEntityType.directory &&
            Directory(f).listSync().isEmpty) {
          Directory(f).deleteSync();
        }
      }
    }
  }

  static String _firstLine(String? s) {
    if (s == null) return '';
    final l = s
        .split('\n')
        .firstWhere((x) => x.trim().isNotEmpty, orElse: () => '');
    return l.length > 200 ? '${l.substring(0, 200)}…' : l;
  }

  // ---------------------------------------------------------------- report

  Map<String, Object?> toJson() {
    int count(MutantStatus s) => mutants.where((m) => m.status == s).length;
    final killed = count(MutantStatus.killed);
    final timeout = count(MutantStatus.timeout);
    final survived = count(MutantStatus.survived);
    final noCov = count(MutantStatus.noCoverage);
    final denom = killed + timeout + survived + noCov;
    final byOperator = <String, Map<String, int>>{};
    for (final m in mutants) {
      final o = byOperator.putIfAbsent(m.operator, () => {});
      o[m.status.name] = (o[m.status.name] ?? 0) + 1;
    }
    final byFile = <String, Map<String, int>>{};
    for (final m in mutants) {
      final o = byFile.putIfAbsent(m.relPath, () => {});
      o[m.status.name] = (o[m.status.name] ?? 0) + 1;
    }
    return {
      'tool': 'mutant',
      'version': toolVersion,
      'startedAt': startedAt.toIso8601String(),
      'finishedAt': (finishedAt ?? DateTime.now()).toIso8601String(),
      'durationMs': (finishedAt ?? DateTime.now())
          .difference(startedAt)
          .inMilliseconds,
      'dryRun': opts.dryRun,
      'project': {
        'root': project.root,
        'name': project.name,
        'flutter': project.flutterVersion,
        'dart': project.dartVersion,
        'flutterCommand': project.flutterCmd.join(' '),
      },
      'scope': {
        'mode': scopeMode,
        if (opts.diffBase != null) 'base': opts.diffBase,
        'files': [
          for (final t in targets)
            {'file': project.rel(t.path), 'lines': t.lines?.length},
        ],
        'goldenTestFiles':
            (_graph?.goldenTestFiles ?? const <String>{})
                .map(project.rel)
                .toList()
              ..sort(),
        'uiOperators': opts.ui,
      },
      'phasesMs': timings,
      'baseline': {
        'testFiles': baselineTestFiles,
        'durationMs': baselineMs,
        'excludedTestFiles': excludedTestFiles,
        'failures': baselineFailures,
        'reachUsed': coverageUsed,
      },
      'execution': {
        'rounds': rounds,
        'suitesRun': wrappersRun,
        'flakyTimeoutsDiscarded': flakyTimeouts,
        'testTimeoutS': testTimeoutUsed?.inSeconds,
        'hangTimeoutS': hangUsed?.inSeconds,
        'concurrency': opts.concurrency,
      },
      'summary': {
        'total': mutants.length,
        'killed': killed,
        'killedByGolden': mutants
            .where((m) => m.killedBy?.golden == true)
            .length,
        'timeout': timeout,
        'survived': survived,
        'noCoverage': noCov,
        'noTests': count(MutantStatus.noTests),
        'invalid': count(MutantStatus.invalid),
        'skipped': count(MutantStatus.skipped),
        'pending': count(MutantStatus.pending),
        'score': denom == 0
            ? null
            : double.parse(
                ((killed + timeout) * 100 / denom).toStringAsFixed(1),
              ),
        'scoreCovered': (killed + timeout + survived) == 0
            ? null
            : double.parse(
                ((killed + timeout) * 100 / (killed + timeout + survived))
                    .toStringAsFixed(1),
              ),
      },
      'byOperator': byOperator,
      'byFile': byFile,
      'hygiene': {
        'goldensRebaselined': goldensRebaselined,
        'goldensChanged': goldensChanged,
        'failureArtifactsRemoved': failureArtifactsRemoved,
      },
      'warnings': warnings,
      'mutants': [for (final m in mutants) m.toJson()],
    };
  }
}
