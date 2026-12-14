import 'dart:io';

import 'package:mutant/src/project.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late Directory dir;
  late String package;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('mutant_project');
    package = p.join(dir.path, 'packages', 'foo');
    Directory(package).createSync(recursive: true);
  });

  tearDown(() => dir.deleteSync(recursive: true));

  group('usesFvm', () {
    test('finds .fvmrc in the package root', () {
      File(p.join(package, '.fvmrc')).writeAsStringSync('{}');

      expect(Project.usesFvm(package), isTrue);
    });

    test('finds .fvmrc in a parent directory', () {
      File(p.join(dir.path, '.fvmrc')).writeAsStringSync('{}');

      expect(Project.usesFvm(package), isTrue);
    });

    test('finds a legacy .fvm/fvm_config.json in a parent directory', () {
      File(p.join(dir.path, '.fvm', 'fvm_config.json'))
        ..createSync(recursive: true)
        ..writeAsStringSync('{}');

      expect(Project.usesFvm(package), isTrue);
    });

    test('is false when no directory up the tree has an fvm config', () {
      expect(Project.usesFvm(package), isFalse);
    });
  });
}
