/// Project discovery: flutter or dart command, SDK path, git diff targets, import graph.
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import 'model.dart';

class TestPackage {
  TestPackage(this.root, this.name);
  final String root;
  final String name;
}

class Project {
  Project._(this.root, this.name, this.sdkCmd, {required this.usesFlutter});

  final String root;
  final String name;

  /// Command prefix that runs `flutter` for a Flutter package and `dart`
  /// otherwise, e.g. `['flutter']`, `['fvm', 'flutter']` or `['dart']`.
  final List<String> sdkCmd;

  /// Whether tests run with `flutter test`. They run with `dart test` for a
  /// package that doesn't depend on the Flutter SDK, unless `--flutter` names
  /// the command to use.
  final bool usesFlutter;

  String? flutterRoot;
  String? flutterVersion;
  String? dartVersion;
  String? _dartSdkPath;

  String get libDir => p.join(root, 'lib');
  String get testDir => p.join(root, 'test');
  String get workDir => p.join(root, '.dart_tool', 'mutant');
  String get switchFile => p.join(libDir, '__mutant.dart');
  String get switchImport => 'package:$name/__mutant.dart';

  String rel(String abs) => p.relative(abs, from: root);

  /// Other packages whose tests exercise this one (e.g. an `example/` app
  /// that depends on it with `path: ..`).
  final List<TestPackage> testPackages = [];

  /// Every test directory: this package's and the extra test packages'.
  List<String> get allTestDirs => [
    testDir,
    for (final t in testPackages) p.join(t.root, 'test'),
  ];

  /// Adds the package at [relPath] (relative to this package) as a source of
  /// tests. It must depend on this package so its tests see the mutants.
  void addTestPackage(String relPath) {
    final dir = p.normalize(p.join(root, relPath));
    final pubspec = File(p.join(dir, 'pubspec.yaml'));
    if (!pubspec.existsSync()) {
      throw StateError('--test-package $relPath: no pubspec.yaml in $dir');
    }
    final src = pubspec.readAsStringSync();
    final name = RegExp(
      r'^name:\s*([A-Za-z0-9_]+)',
      multiLine: true,
    ).firstMatch(src)?.group(1);
    if (name == null) throw StateError('Cannot read the package name in $dir');
    if (!RegExp('^\\s+${this.name}:', multiLine: true).hasMatch(src)) {
      throw StateError(
        '--test-package $relPath does not depend on ${this.name}; its tests '
        'could not see the mutated code.',
      );
    }
    testPackages.add(TestPackage(dir, name));
  }

  /// The package root a test file belongs to (where `flutter test` or `dart test`
  /// must run).
  String packageRootFor(String file) {
    for (final t in testPackages) {
      if (p.isWithin(t.root, file)) return t.root;
    }
    return root;
  }

  /// A minimal project for restoring files, without running flutter.
  static Project? forRestore(String dir) {
    final root = p.normalize(p.absolute(dir));
    final pubspec = File(p.join(root, 'pubspec.yaml'));
    if (!pubspec.existsSync()) return null;
    final name = RegExp(
      r'^name:\s*([A-Za-z0-9_]+)',
      multiLine: true,
    ).firstMatch(pubspec.readAsStringSync())?.group(1);
    return name == null
        ? null
        : Project._(root, name, const ['flutter'], usesFlutter: true);
  }

  static Future<Project> open(String dir, {String? flutterBin}) async {
    final root = p.normalize(p.absolute(dir));
    final pubspec = File(p.join(root, 'pubspec.yaml'));
    if (!pubspec.existsSync()) {
      throw StateError('No pubspec.yaml in $root — run from a package root.');
    }
    final src = pubspec.readAsStringSync();
    final nameMatch = RegExp(
      r'^name:\s*([A-Za-z0-9_]+)',
      multiLine: true,
    ).firstMatch(src);
    if (nameMatch == null) throw StateError('Cannot read package name.');
    final usesFlutter = flutterBin != null || dependsOnFlutter(src);
    final tool = usesFlutter ? 'flutter' : 'dart';
    final List<String> cmd;
    if (flutterBin != null) {
      cmd = flutterBin.split(' ').where((s) => s.isNotEmpty).toList();
    } else if (usesFvm(root)) {
      cmd = ['fvm', tool];
    } else {
      cmd = [tool];
    }
    final project = Project._(
      root,
      nameMatch.group(1)!,
      cmd,
      usesFlutter: usesFlutter,
    );
    if (usesFlutter) {
      await project._readFlutterVersion();
    } else {
      await project._readDartVersion();
    }
    return project;
  }

  /// Whether the pubspec in [pubspec] has a dependency or a dev dependency on
  /// the Flutter SDK, such as `flutter_test: {sdk: flutter}`.
  static bool dependsOnFlutter(String pubspec) {
    final Object? yaml;
    try {
      yaml = loadYaml(pubspec);
    } on YamlException catch (e) {
      throw StateError('pubspec.yaml is not valid YAML: ${e.message}');
    }
    return switch (yaml) {
      final Map<Object?, Object?> fields =>
        ['dependencies', 'dev_dependencies'].any(
          (key) => switch (fields[key]) {
            final Map<Object?, Object?> dependencies => dependencies.values.any(
              (dependency) => switch (dependency) {
                {'sdk': 'flutter'} => true,
                _ => false,
              },
            ),
            _ => false,
          },
        ),
      _ => false,
    };
  }

  /// Whether [dir] or one of its ancestors has an fvm config. fvm itself
  /// looks up the tree, so a monorepo pins Flutter once at its root.
  static bool usesFvm(String dir) {
    for (var d = dir; ; d = p.dirname(d)) {
      if (File(p.join(d, '.fvmrc')).existsSync() ||
          File(p.join(d, '.fvm', 'fvm_config.json')).existsSync()) {
        return true;
      }
      if (p.dirname(d) == d) return false;
    }
  }

  /// Runs [sdkCmd] with [args] in the package root.
  Future<ProcessResult> sdk(List<String> args) => Process.run(sdkCmd.first, [
    ...sdkCmd.skip(1),
    ...args,
  ], workingDirectory: root);

  Future<void> _readFlutterVersion() async {
    final r = await sdk(['--version', '--machine']);
    final out = r.stdout.toString();
    final i = out.indexOf('{');
    if (r.exitCode != 0 || i < 0) {
      throw StateError(
        'Could not run `${sdkCmd.join(' ')} --version`: ${r.stderr}',
      );
    }
    final json = jsonDecode(
      out.substring(i, out.lastIndexOf('}') + 1),
    ) as Map<String, Object?>;
    flutterRoot = json['flutterRoot'] as String?;
    flutterVersion = json['frameworkVersion'] as String?;
    dartVersion = json['dartSdkVersion'] as String?;
  }

  /// Reads the version and the SDK path of [sdkCmd] from a script that it
  /// runs. Neither `dart --version` nor `dart info` prints the path, and
  /// `dart` may be a wrapper script, as it is in Flutter's `bin/`.
  Future<void> _readDartVersion() async {
    final dir = Directory.systemTemp.createTempSync('mutant_sdk');
    try {
      final script = File(p.join(dir.path, 'sdk.dart'))
        ..writeAsStringSync(r'''
import 'dart:io';

void main() {
  print(Platform.resolvedExecutable);
  print(Platform.version.split(' ').first);
}
''');
      // Runs in the package root: fvm picks the version from its config there.
      final r = await sdk([script.path]);
      final lines = r.stdout.toString().trim().split('\n');
      if (r.exitCode != 0 || lines.length < 2) {
        throw StateError('Could not run `${sdkCmd.join(' ')}`: ${r.stderr}');
      }
      _dartSdkPath = p.dirname(p.dirname(lines[0].trim()));
      dartVersion = lines[1].trim();
    } finally {
      dir.deleteSync(recursive: true);
    }
  }

  String get dartSdkPath =>
      _dartSdkPath ?? p.join(flutterRoot!, 'bin', 'cache', 'dart-sdk');

  Future<void> ensurePubGet() async {
    if (File(p.join(root, '.dart_tool', 'package_config.json')).existsSync()) {
      return;
    }
    final r = await sdk(['pub', 'get']);
    if (r.exitCode != 0) {
      throw StateError('${sdkCmd.last} pub get failed: ${r.stderr}');
    }
  }

  Future<String?> git(List<String> args) async {
    try {
      final r = await Process.run('git', args, workingDirectory: root);
      if (r.exitCode != 0) return null;
      return r.stdout.toString().trim();
    } on ProcessException {
      return null;
    }
  }

  // ---------------------------------------------------------------- targets

  static final _generated = RegExp(
    r'\.(g|freezed|gr|config|mocks|chopper|gen|pb|pbenum|pbjson|pbserver)\.dart$',
  );

  bool isExcluded(String abs, List<RegExp> extraExcludes) {
    final r = rel(abs);
    if (!r.startsWith('lib${p.separator}') || !r.endsWith('.dart')) return true;
    if (_generated.hasMatch(r)) return true;
    if (p.basename(r) == '__mutant.dart') return true;
    if (r.contains('${p.separator}l10n${p.separator}') &&
        p.basename(r).startsWith('app_localizations')) {
      return true;
    }
    if (extraExcludes.any((e) => e.hasMatch(r))) return true;
    final head = _head(abs);
    if (head.contains('GENERATED CODE') ||
        head.contains('Generated code') ||
        head.contains('mutant:ignore-file')) {
      return true;
    }
    return false;
  }

  String _head(String abs) {
    final f = File(abs);
    if (!f.existsSync()) return '';
    final s = f.readAsStringSync();
    return s.length > 600 ? s.substring(0, 600) : s;
  }

  List<String> allLibFiles() {
    final dir = Directory(libDir);
    if (!dir.existsSync()) return [];
    return dir
        .listSync(recursive: true)
        .whereType<File>()
        .map((f) => p.normalize(f.path))
        .where((f) => f.endsWith('.dart'))
        .toList()
      ..sort();
  }

  /// Files and changed lines relative to [base] (committed + staged +
  /// unstaged + untracked).
  Future<List<TargetFile>> diffTargets(
    String base,
    List<RegExp> excludes,
  ) async {
    final out = await git([
      'diff',
      '-U0',
      '--no-color',
      '--relative',
      base,
      '--',
      'lib',
    ]);
    if (out == null) {
      throw StateError(
        'git diff against "$base" failed — is it a git repo '
        'and does the ref exist?',
      );
    }
    final result = <String, Set<int>>{};
    String? current;
    for (final line in const LineSplitter().convert(out)) {
      if (line.startsWith('+++ ')) {
        final path = line.substring(4).trim();
        current = path == '/dev/null'
            ? null
            : p.normalize(p.join(root, path.replaceFirst(RegExp(r'^b/'), '')));
        continue;
      }
      final hunk = RegExp(r'^@@ -\S+ \+(\d+)(?:,(\d+))? @@').firstMatch(line);
      if (hunk != null && current != null) {
        final start = int.parse(hunk.group(1)!);
        final count = int.parse(hunk.group(2) ?? '1');
        final set = result.putIfAbsent(current, () => <int>{});
        for (var l = start; l < start + count; l++) {
          set.add(l);
        }
      }
    }
    final untracked = await git([
      'ls-files',
      '--others',
      '--exclude-standard',
      '--',
      'lib',
    ]);
    final targets = <TargetFile>[];
    for (final e in result.entries) {
      if (e.value.isEmpty || !File(e.key).existsSync()) continue;
      if (isExcluded(e.key, excludes)) continue;
      targets.add(TargetFile(e.key, e.value));
    }
    for (final u in const LineSplitter().convert(untracked ?? '')) {
      if (u.trim().isEmpty) continue;
      final abs = p.normalize(p.join(root, u.trim()));
      if (isExcluded(abs, excludes)) continue;
      targets.add(TargetFile(abs, null));
    }
    targets.sort((a, b) => a.path.compareTo(b.path));
    return targets;
  }
}

/// Static import graph of lib/ and test/ used to pick tests for a mutant.
class ImportGraph {
  ImportGraph(this.project) {
    _build();
  }

  final Project project;
  final Map<String, Set<String>> _edges = {};
  final Map<String, String> _content = {};

  /// Test entry points (`*_test.dart` under test/).
  final List<String> testFiles = [];

  /// Test files using golden APIs (directly or via test helpers).
  final Set<String> goldenTestFiles = {};

  static final _directive = RegExp(
    r'''^\s*(?:import|export|part)\s+['"]([^'"]+)['"]''',
    multiLine: true,
  );
  static final _goldenApi = RegExp(
    r'matchesGoldenFile|goldenTest\s*\(|screenMatchesGolden|multiScreenGolden|testGoldens\s*\(|GoldenBuilder|package:golden_test/|package:golden_toolkit/|package:alchemist/',
  );

  void _build() {
    final files = <String>[];
    for (final dir in [
      project.libDir,
      ...project.allTestDirs,
      for (final t in project.testPackages) p.join(t.root, 'lib'),
    ]) {
      final d = Directory(dir);
      if (!d.existsSync()) continue;
      files.addAll(
        d
            .listSync(recursive: true)
            .whereType<File>()
            .map((f) => p.normalize(f.path))
            .where((f) => f.endsWith('.dart')),
      );
    }
    for (final f in files) {
      final src = File(f).readAsStringSync();
      _content[f] = src;
      final deps = <String>{};
      for (final m in _directive.allMatches(src)) {
        final resolved = _resolve(f, m.group(1)!);
        if (resolved != null) deps.add(resolved);
      }
      _edges[f] = deps;
      if (project.allTestDirs.any((d) => p.isWithin(d, f)) &&
          f.endsWith('_test.dart') &&
          !RegExp(r'\.mutant\d+_test\.dart$').hasMatch(f)) {
        testFiles.add(f);
      }
    }
    testFiles.sort();
    for (final t in testFiles) {
      final testSide = closure(t).keys
          .where((f) => !p.isWithin(project.libDir, f));
      if (testSide.any((f) => _usesGoldens(_content[f] ?? ''))) {
        goldenTestFiles.add(t);
      }
    }
  }

  /// Golden API calls, or imports of golden packages other than the package
  /// under test (a golden testing library's own tests all import it).
  bool _usesGoldens(String src) => _goldenApi.allMatches(src).any((m) {
    final hit = m.group(0)!;
    return hit != 'package:${project.name}/';
  });

  String? _resolve(String from, String uri) {
    for (final t in project.testPackages) {
      if (uri.startsWith('package:${t.name}/')) {
        return p.normalize(
          p.join(t.root, 'lib', uri.substring('package:${t.name}/'.length)),
        );
      }
    }
    if (uri.startsWith('package:${project.name}/')) {
      return p.normalize(
        p.join(
          project.libDir,
          uri.substring('package:${project.name}/'.length),
        ),
      );
    }
    if (uri.contains(':')) return null;
    return p.normalize(p.join(p.dirname(from), uri));
  }

  final Map<String, Map<String, int>> _closureCache = {};

  /// All files reachable from [file] with their BFS distance.
  Map<String, int> closure(String file) {
    final cached = _closureCache[file];
    if (cached != null) return cached;
    final dist = <String, int>{file: 0};
    final queue = [file];
    while (queue.isNotEmpty) {
      final cur = queue.removeAt(0);
      for (final d in _edges[cur] ?? const <String>{}) {
        if (!dist.containsKey(d)) {
          dist[d] = dist[cur]! + 1;
          queue.add(d);
        }
      }
    }
    return _closureCache[file] = dist;
  }

  /// Test files that reach [libFile], closest first (mirror path wins).
  List<String> testsFor(String libFile) {
    final mirror = p.join(
      project.testDir,
      '${p.withoutExtension(p.relative(libFile, from: project.libDir))}_test.dart',
    );
    final hits = <String, int>{};
    for (final t in testFiles) {
      final d = closure(t)[libFile];
      if (d != null) hits[t] = d;
    }
    final list = hits.keys.toList()
      ..sort((a, b) {
        if (a == mirror) return -1;
        if (b == mirror) return 1;
        final c = hits[a]!.compareTo(hits[b]!);
        return c != 0 ? c : a.compareTo(b);
      });
    return list;
  }

  /// Lib files reachable from any golden test.
  Set<String> goldenCoveredLibFiles() {
    final out = <String>{};
    for (final t in goldenTestFiles) {
      out.addAll(closure(t).keys.where((f) => f.startsWith(project.libDir)));
    }
    return out;
  }

  /// Lib files that directly import/export/part [file].
  Iterable<String> importersOf(String file) =>
      _edges.entries.where((e) => e.value.contains(file)).map((e) => e.key);

  /// Direct deps of [file].
  Set<String> depsOf(String file) => _edges[file] ?? const {};
}
