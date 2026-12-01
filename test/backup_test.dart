import 'dart:io';

import 'package:mutant/src/backup.dart';
import 'package:mutant/src/project.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory dir;
  late Project project;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('mutant_backup');
    File(p.join(dir.path, 'pubspec.yaml')).writeAsStringSync('name: demo\n');
    File(p.join(dir.path, 'lib', 'a.dart'))
      ..createSync(recursive: true)
      ..writeAsStringSync('int a = 1;\n');
    project = Project.forRestore(dir.path)!;
  });

  tearDown(() => dir.deleteSync(recursive: true));

  test('restores written files and removes created ones', () {
    final a = p.join(dir.path, 'lib', 'a.dart');
    final created = p.join(dir.path, 'test', 'a.mutant1_test.dart');

    Backup(project)
      ..write(a, 'int a = 2;\n')
      ..write(created, '// wrapper\n');
    // A crash here: only the manifest on disk is left.
    expect(Backup.hasStale(project), isTrue);

    final r = Backup.restoreStale(project);

    expect(File(a).readAsStringSync(), 'int a = 1;\n');
    expect(File(created).existsSync(), isFalse);
    expect(r.mismatched, isEmpty);
    expect(Backup.hasStale(project), isFalse);
  });

  test('removes only golden failure folders the run created', () {
    final old = Directory(p.join(dir.path, 'test', 'goldens', 'failures'))
      ..createSync(recursive: true);
    snapshotFailureDirs(project);
    final fresh = Directory(p.join(dir.path, 'test', 'x', 'failures'))
      ..createSync(recursive: true);
    final notATest = Directory(p.join(dir.path, 'lib', 'failures'))
      ..createSync(recursive: true);

    expect(cleanFailureDirs(project), 1);
    expect(old.existsSync(), isTrue);
    expect(fresh.existsSync(), isFalse);
    expect(notATest.existsSync(), isTrue);
  });
}
