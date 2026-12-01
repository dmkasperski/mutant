/// Crash-safe backup of every file the tool writes into the project.
///
/// A manifest is persisted *before* each write, so an interrupted run can be
/// undone with `mutant restore` (or automatically on the next run).
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'project.dart';

String sha(List<int> bytes) => sha1.convert(bytes).toString();

class Backup {
  Backup(this.project);

  final Project project;
  final Map<String, Map<String, Object?>> _entries = {};

  String get _dir => p.join(project.workDir, 'backup');
  File get _manifest => File(p.join(project.workDir, 'manifest.json'));

  static bool hasStale(Project project) =>
      File(p.join(project.workDir, 'manifest.json')).existsSync();

  /// Records [path] (copying its current content) if not recorded yet.
  void remember(String path) {
    if (_entries.containsKey(path)) return;
    final f = File(path);
    if (f.existsSync()) {
      final bytes = f.readAsBytesSync();
      final copy = File(p.join(_dir, project.rel(path)));
      copy.parent.createSync(recursive: true);
      copy.writeAsBytesSync(bytes, flush: true);
      _entries[path] = {'created': false, 'sha': sha(bytes)};
    } else {
      _entries[path] = {'created': true};
    }
    _persist();
  }

  void write(String path, String content) {
    remember(path);
    final f = File(path);
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(content, flush: true);
  }

  /// Puts back the original content of one file (keeps it tracked).
  void restoreOne(String path) {
    final e = _entries[path];
    if (e == null) return;
    if (e['created'] == true) {
      final f = File(path);
      if (f.existsSync()) f.deleteSync();
    } else {
      File(p.join(_dir, project.rel(path))).copySync(path);
    }
  }

  void _persist() {
    _manifest.parent.createSync(recursive: true);
    _manifest.writeAsStringSync(jsonEncode(_entries), flush: true);
  }

  /// Restores everything. Returns files whose content differed from the
  /// backup before restore (useful to detect touched goldens) and files whose
  /// content does not match after restore (should be empty).
  ({List<String> changed, List<String> mismatched}) restoreAll() =>
      _restore(project, _entries);

  static ({List<String> changed, List<String> mismatched}) restoreStale(
    Project project,
  ) {
    final m = File(p.join(project.workDir, 'manifest.json'));
    final entries = (jsonDecode(m.readAsStringSync()) as Map<String, Object?>)
        .map((k, v) => MapEntry(k, (v as Map).cast<String, Object?>()));
    return _restore(project, entries);
  }

  static ({List<String> changed, List<String> mismatched}) _restore(
    Project project,
    Map<String, Map<String, Object?>> entries,
  ) {
    final dir = p.join(project.workDir, 'backup');
    final changed = <String>[];
    final mismatched = <String>[];
    entries.forEach((path, e) {
      final f = File(path);
      if (e['created'] == true) {
        if (f.existsSync()) f.deleteSync();
        return;
      }
      final copy = File(p.join(dir, project.rel(path)));
      if (!copy.existsSync()) {
        mismatched.add(path);
        return;
      }
      if (!f.existsSync() || sha(f.readAsBytesSync()) != e['sha']) {
        changed.add(path);
        copy.copySync(path);
      }
      if (sha(f.readAsBytesSync()) != e['sha']) mismatched.add(path);
    });
    if (mismatched.isEmpty) {
      final d = Directory(dir);
      if (d.existsSync()) d.deleteSync(recursive: true);
      final m = File(p.join(project.workDir, 'manifest.json'));
      if (m.existsSync()) m.deleteSync();
    }
    entries.clear();
    return (changed: changed, mismatched: mismatched);
  }
}

/// Golden `failures/` directories that existed before the run, so a restore
/// after a crash removes only the ones the run created.
File _failuresSnapshot(Project project) =>
    File(p.join(project.workDir, 'failures_before.json'));

Iterable<String> _failureDirs(Project project) sync* {
  final root = Directory(project.root);
  if (!root.existsSync()) return;
  for (final e in root.listSync(recursive: true, followLinks: false)) {
    if (e is! Directory || p.basename(e.path) != 'failures') continue;
    final rel = p.relative(e.path, from: project.root);
    if (rel.startsWith('.dart_tool') || rel.startsWith('build')) continue;
    if (p.split(rel).contains('test')) yield p.normalize(e.path);
  }
}

void snapshotFailureDirs(Project project) {
  final f = _failuresSnapshot(project);
  f.parent.createSync(recursive: true);
  f.writeAsStringSync(jsonEncode(_failureDirs(project).toList()));
}

/// Deletes golden failure directories created since [snapshotFailureDirs].
int cleanFailureDirs(Project project) {
  final f = _failuresSnapshot(project);
  if (!f.existsSync()) return 0;
  final before = (jsonDecode(f.readAsStringSync()) as List)
      .cast<String>()
      .toSet();
  var removed = 0;
  for (final dir in _failureDirs(project).toList()) {
    if (before.contains(dir)) continue;
    Directory(dir).deleteSync(recursive: true);
    removed++;
  }
  f.deleteSync();
  return removed;
}
