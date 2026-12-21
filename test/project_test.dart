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

  group('dependsOnFlutter', () {
    test('is true for a dependency on the Flutter SDK', () {
      expect(
        Project.dependsOnFlutter('''
name: app
dependencies:
  flutter:
    sdk: flutter
'''),
        isTrue,
      );
    });

    test('is true for a dev dependency on flutter_test', () {
      expect(
        Project.dependsOnFlutter('''
name: app
dev_dependencies:
  flutter_test:
    sdk: flutter
'''),
        isTrue,
      );
    });

    test('is true for a dependency on the Flutter SDK written on one line', () {
      expect(
        Project.dependsOnFlutter('''
name: app
dev_dependencies:
  flutter_test: {sdk: flutter}
'''),
        isTrue,
      );
    });

    test('is true for a dependency on the Flutter SDK in quotes', () {
      expect(
        Project.dependsOnFlutter('''
name: app
dependencies:
  flutter:
    sdk: "flutter"
'''),
        isTrue,
      );
    });

    test('throws a StateError for a pubspec that is not valid YAML', () {
      expect(
        () => Project.dependsOnFlutter('name: app\ndependencies: [\n'),
        throwsStateError,
      );
    });

    test('is false for a package that depends on package:test only', () {
      expect(
        Project.dependsOnFlutter('''
name: tool
description: Mentions flutter, but does not depend on it.
dev_dependencies:
  test: ^1.25.0
'''),
        isFalse,
      );
    });
  });
}
