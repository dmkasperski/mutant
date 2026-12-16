import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:mutant/src/backup.dart';
import 'package:mutant/src/engine.dart';
import 'package:mutant/src/github.dart';
import 'package:mutant/src/project.dart';
import 'package:mutant/src/report.dart';
import 'package:path/path.dart' as p;

const usage = '''
mutant — mutation testing for Flutter / Dart packages

Commands:
  run      Discover mutants, run tests against them, write a JSON report.
  restore  Undo an interrupted run (restores mutated sources, removes wrappers).
  report   Print the short summary of a JSON report: mutant report <file.json>

Run from the package root (where pubspec.yaml is) or pass --project.

Exit codes: 0 ok · 1 run aborted · 2 score below --threshold · 64 usage error.
''';

Future<void> main(List<String> argv) async {
  // Last line of defence: an unexpected async error must not leave mutants in
  // the user's sources. Restore them, then fail.
  await runZonedGuarded(() => _main(argv), (e, st) {
    stderr.writeln('mutant crashed: $e\n$st');
    for (final dir in [Directory.current.path, ..._projectDirs]) {
      try {
        final project = Project.forRestore(dir);
        if (project != null && Backup.hasStale(project)) {
          final r = Backup.restoreStale(project);
          cleanFailureDirs(project);
          stderr.writeln('Restored ${r.changed.length} files in $dir.');
        }
      } catch (_) {}
    }
    exit(1);
  });
}

/// Package roots of the current run, for the crash handler.
final _projectDirs = <String>[];

Future<void> _main(List<String> argv) async {
  final parser = ArgParser()
    ..addFlag('help', abbr: 'h', negatable: false)
    ..addFlag('version', negatable: false, help: 'Print the version.')
    ..addOption('project', defaultsTo: '.')
    ..addOption(
      'flutter',
      help: 'Flutter command, e.g. "fvm flutter". Auto-detected.',
    );
  final run = ArgParser()
    ..addOption(
      'diff',
      help: 'Mutate only lines changed vs this git ref (e.g. origin/main).',
    )
    ..addMultiOption('files', help: 'Mutate only these files (whole file).')
    ..addFlag(
      'all',
      negatable: false,
      help: 'Mutate all of lib/ (default when no --diff/--files).',
    )
    ..addOption(
      'ui',
      allowed: ['auto', 'all', 'none'],
      defaultsTo: 'auto',
      help:
          'UI operators (remove child, Text(\'\'), numeric widget args). '
          'auto = only in files reachable from golden tests.',
    )
    ..addMultiOption('operators', help: 'Whitelist of operators.')
    ..addMultiOption('exclude', help: 'Regex on lib-relative paths to skip.')
    ..addMultiOption(
      'test-package',
      help:
          'Another package whose tests exercise this one, relative to it '
          '(e.g. example). It must depend on this package.',
    )
    ..addOption('concurrency', abbr: 'j')
    ..addOption(
      'max-direct',
      defaultsTo: '30',
      help: 'Max mutants run in slow direct mode (those that cannot use schemata).',
    )
    ..addOption(
      'hang-timeout',
      help: 'Seconds before a test process is considered hung (sync infinite loop).',
    )
    ..addOption(
      'test-timeout',
      help: 'Per-test timeout in seconds for mutant runs (default: 10x slowest baseline test, 5..60).',
    )
    ..addFlag(
      'golden-rebaseline',
      defaultsTo: true,
      help:
          'If goldens fail on clean code only due to pixel diffs on this machine, '
          'regenerate them locally for the run (originals restored after).',
    )
    ..addMultiOption(
      'only',
      help: 'Only these mutant keys/ids (re-check after adding tests).',
    )
    ..addOption(
      'resume',
      help:
          'A report of an earlier run with the same options, e.g. one that was '
          'interrupted: its finished mutants are taken over, the rest are run.',
    )
    ..addFlag('dry-run', negatable: false, help: 'Only list mutants.')
    ..addFlag(
      'coverage',
      defaultsTo: true,
      help: 'Use baseline coverage to skip unexecuted mutants.',
    )
    ..addOption(
      'report-dir',
      help: 'Where to write reports (default .dart_tool/mutant/reports).',
    )
    ..addOption(
      'threshold',
      help: 'Fail (exit code 2) when the mutation score is below this percentage.',
    )
    ..addFlag(
      'github',
      negatable: false,
      help:
          'GitHub Actions output: warning annotations on surviving mutants, '
          'a job summary table and step outputs (score, survived, report).',
    )
    ..addFlag('quiet', abbr: 'q', negatable: false);
  parser
    ..addCommand('run', run)
    ..addCommand('restore')
    ..addCommand('report');

  ArgResults args;
  try {
    args = parser.parse(argv);
  } on FormatException catch (e) {
    stderr.writeln(
      '${e.message}\n\n$usage\n${parser.usage}\n\nrun options:\n${run.usage}',
    );
    exit(64);
  }
  final cmd = args.command;
  if (args['version'] == true) {
    stdout.writeln('mutant $toolVersion');
    return;
  }
  if (args['help'] == true || cmd == null) {
    stdout.writeln('$usage\n${parser.usage}\n\nrun options:\n${run.usage}');
    exit(cmd == null && args['help'] != true ? 64 : 0);
  }

  if (cmd.name == 'report') {
    final file = cmd.rest.isEmpty ? null : cmd.rest.first;
    if (file == null) {
      stderr.writeln('usage: mutant report <report.json>');
      exit(64);
    }
    final json =
        jsonDecode(File(file).readAsStringSync()) as Map<String, Object?>;
    stdout.write(renderSummary(json));
    return;
  }

  _projectDirs.add(p.absolute(args['project'] as String));
  final project = await Project.open(
    args['project'] as String,
    flutterBin: args['flutter'] as String?,
  );

  if (cmd.name == 'restore') {
    if (!Backup.hasStale(project)) {
      final dirs = cleanFailureDirs(project);
      stdout.writeln(
        dirs > 0
            ? 'Removed $dirs golden failure folders.'
            : 'Nothing to restore.',
      );
      return;
    }
    final r = Backup.restoreStale(project);
    final dirs = cleanFailureDirs(project);
    stdout.writeln(
      'Restored ${r.changed.length} files'
      '${dirs > 0 ? ', removed $dirs golden failure folders' : ''}.',
    );
    if (r.mismatched.isNotEmpty) {
      stderr.writeln('Could not verify: ${r.mismatched.join(', ')}');
      exit(1);
    }
    return;
  }

  if (cmd.rest.isNotEmpty) {
    stderr.writeln(
      'Unexpected arguments: ${cmd.rest.join(' ')}\n'
      '(pass each flag separately, e.g. --only k1 --only k2)',
    );
    exit(64);
  }
  final quiet = cmd['quiet'] == true;
  final thresholdArg = cmd['threshold'] as String?;
  final threshold = thresholdArg == null ? null : num.tryParse(thresholdArg);
  if (thresholdArg != null &&
      (threshold == null || threshold < 0 || threshold > 100)) {
    stderr.writeln('--threshold must be a number between 0 and 100.');
    exit(64);
  }
  final github = cmd['github'] == true;
  final sw = Stopwatch()..start();
  void log(String s) {
    if (quiet) return;
    final t = (sw.elapsedMilliseconds / 1000).toStringAsFixed(1).padLeft(6);
    stderr.writeln('[$t s] $s');
  }

  final resumePath = cmd['resume'] as String?;
  final resume = resumePath == null ? null : _readMutants(resumePath);
  final files = cmd['files'] as List<String>;
  final opts = EngineOptions(
    diffBase: cmd['diff'] as String?,
    files: files.isEmpty ? null : files,
    ui: cmd['ui'] as String,
    operators: (cmd['operators'] as List<String>).isEmpty
        ? null
        : (cmd['operators'] as List<String>).toSet(),
    excludes: (cmd['exclude'] as List<String>).map(RegExp.new).toList(),
    concurrency: cmd['concurrency'] == null
        ? null
        : int.parse(cmd['concurrency'] as String),
    maxDirect: int.parse(cmd['max-direct'] as String),
    hangTimeout: cmd['hang-timeout'] == null
        ? null
        : Duration(seconds: int.parse(cmd['hang-timeout'] as String)),
    only: (cmd['only'] as List<String>).isEmpty
        ? null
        : (cmd['only'] as List<String>).toSet(),
    dryRun: cmd['dry-run'] == true,
    coverage: cmd['coverage'] == true,
    goldenRebaseline: cmd['golden-rebaseline'] == true,
    testPackages: cmd['test-package'] as List<String>,
    testTimeout: cmd['test-timeout'] == null
        ? null
        : Duration(seconds: int.parse(cmd['test-timeout'] as String)),
    resume: resume ?? const [],
  );
  final reportDir =
      (cmd['report-dir'] as String?) ?? p.join(project.workDir, 'reports');
  late final Engine engine;
  late final String base;
  Map<String, Object?> writeReport() {
    final json = engine.toJson();
    Directory(reportDir).createSync(recursive: true);
    File('$base.json')
        .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(json));
    return json;
  }

  engine = Engine(
    project,
    opts,
    log: log,
    saveReport: () {
      writeReport();
      return '$base.json';
    },
  );
  final stamp = engine.startedAt
      .toIso8601String()
      .replaceAll(':', '-')
      .split('.')
      .first;
  base = p.join(reportDir, '${project.name}_$stamp');
  var failed = false;
  try {
    await engine.run();
  } catch (e, st) {
    failed = true;
    engine.warnings.add('Run aborted: $e');
    // Configuration problems get a message; anything else is a bug: show where.
    stderr.writeln(e is StateError ? 'ERROR: ${e.message}' : 'ERROR: $e\n$st');
  }

  final json = writeReport();
  final s = json['summary'] as Map;
  if (!quiet) stderr.write('\n${renderSummary(json)}');
  final belowThreshold =
      !failed && threshold != null && !passesThreshold(json, threshold);
  if (belowThreshold) {
    stderr.writeln(
      'Mutation score ${s['score']}% is below the threshold of $threshold%.',
    );
  }
  if (github) {
    final toRepo = await repoRelativeMapper(project.root);
    for (final line in annotations(json, repoRelative: toRepo)) {
      stdout.writeln(line);
    }
    if (belowThreshold) {
      stdout.writeln(
        '::error title=Mutation score below threshold::'
        '${escapeData('Score ${s['score']}% < $threshold%')}',
      );
    }
    writeStepSummary(stepSummary(json, threshold: threshold));
    writeOutputs({
      'score': s['score'],
      'score-covered': s['scoreCovered'],
      'survived': s['survived'],
      'no-coverage': s['noCoverage'],
      'killed': (s['killed'] as int) + (s['timeout'] as int),
      'total': s['total'],
      'report': '$base.json',
    });
  }
  stdout.writeln(
    jsonEncode({
      'report': '$base.json',
      'summary': s,
      'durationMs': json['durationMs'],
      'aborted': failed,
      'threshold': ?threshold,
      if (threshold != null) 'passed': !failed && !belowThreshold,
    }),
  );
  exit(failed ? 1 : (belowThreshold ? 2 : 0));
}

/// Returns the `mutants` of the report at [path], or exits with a usage error.
List<Map<String, Object?>> _readMutants(String path) {
  try {
    final json = jsonDecode(File(path).readAsStringSync());
    if (json case {'tool': 'mutant', 'mutants': final List<Object?> mutants}) {
      return mutants.cast<Map<String, Object?>>();
    }
  } on FileSystemException catch (e) {
    stderr.writeln('--resume: cannot read $path: ${e.message}');
    exit(64);
  } on FormatException catch (e) {
    stderr.writeln('--resume: $path is not JSON: ${e.message}');
    exit(64);
  }
  stderr.writeln('--resume: $path is not a mutant report.');
  exit(64);
}
