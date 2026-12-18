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

  group('hasPackageConfig', () {
    void pubspec(String content) =>
        File(p.join(package, 'pubspec.yaml')).writeAsStringSync(content);

    void packageConfig(String root) =>
        File(p.join(root, '.dart_tool', 'package_config.json'))
          ..createSync(recursive: true)
          ..writeAsStringSync('{}');

    test('finds the package config in the package root', () {
      pubspec('name: foo\n');
      packageConfig(package);

      expect(Project.hasPackageConfig(package), isTrue);
    });

    test('finds the workspace root package config for a workspace member', () {
      pubspec('name: foo\nresolution: workspace\n');
      packageConfig(dir.path);

      expect(Project.hasPackageConfig(package), isTrue);
    });

    test(
      'ignores a parent package config when the package is not a member',
      () {
        pubspec('name: foo\n');
        packageConfig(dir.path);

        expect(Project.hasPackageConfig(package), isFalse);
      },
    );

    test('is false when pub has not run in the workspace', () {
      pubspec('name: foo\nresolution: workspace\n');

      expect(Project.hasPackageConfig(package), isFalse);
    });
  });
}
