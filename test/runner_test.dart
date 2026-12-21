import 'dart:io';

import 'package:mutant/src/project.dart';
import 'package:mutant/src/runner.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// Runs `dart test` on a package without Flutter, through [TestRunner].
void main() {
  late Directory dir;

  setUpAll(() async {
    dir = Directory.systemTemp.createTempSync('mutant_runner');
    File(p.join(dir.path, 'pubspec.yaml')).writeAsStringSync('''
name: sample
environment:
  sdk: ^3.0.0
dev_dependencies:
  test: any
''');
    Directory(p.join(dir.path, 'test')).createSync();
    File(p.join(dir.path, 'test', 'passes_test.dart')).writeAsStringSync('''
import 'package:test/test.dart';

void main() {
  test('adds', () => expect(1 + 1, 2));
}
''');
    File(p.join(dir.path, 'test', 'spins_test.dart')).writeAsStringSync('''
import 'package:test/test.dart';

void main() {
  test('spins', () {
    while (true) {}
  });
}
''');
    final r = await Process.run('dart', [
      'pub',
      'get',
      '--offline',
    ], workingDirectory: dir.path);
    if (r.exitCode != 0) fail('dart pub get failed: ${r.stderr}');
  });

  tearDownAll(() => dir.deleteSync(recursive: true));

  test('runs a package without Flutter with `dart test`', () async {
    final project = await Project.open(dir.path);

    expect(project.usesFlutter, isFalse);
    expect(project.sdkCmd.last, 'dart');
    expect(File(p.join(project.dartSdkPath, 'version')).existsSync(), isTrue);
  });

  test(
    'marks a suite that loops forever as hung and finishes the others',
    () async {
      final project = await Project.open(dir.path);
      final passes = p.join(dir.path, 'test', 'passes_test.dart');
      final spins = p.join(dir.path, 'test', 'spins_test.dart');
      final sw = Stopwatch()..start();

      final results = await TestRunner(project).run(
        [spins, passes],
        hangTimeout: const Duration(seconds: 5),
        testTimeout: const Duration(seconds: 2),
      );

      expect(results[spins]?.timedOut, isTrue);
      expect(results[spins]?.hungTest, 'spins');
      expect(results[passes]?.passed, 1);
      // Without the kill, the run waits out the 5-minute inactivity limit.
      expect(sw.elapsed, lessThan(const Duration(minutes: 2)));
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );
}
