import 'dart:io';

import 'package:mutant/src/engine.dart';
import 'package:mutant/src/model.dart';
import 'package:mutant/src/project.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// Stands in for `flutter`. With a mutant switched on, `flaky_test.dart` times
/// out unless it runs alone, and `strict_test.dart` always fails.
const _fakeFlutter = r'''
import 'dart:convert';
import 'dart:io';

void main(List<String> args) {
  if (args.contains('--version')) {
    final root = File.fromUri(Platform.script).parent.path;
    print(jsonEncode({'flutterRoot': root}));
    return;
  }
  final alone = args.contains('--fail-fast');
  final files = args.where((a) => a.endsWith('_test.dart')).toList();
  for (final (id, path) in files.indexed) {
    void event(Map<String, Object?> e) => print(jsonEncode(e));
    final error = switch (path) {
      _ when !path.contains('.mutant') => null,
      _ when path.contains('flaky') && !alone => 'TimeoutException after 5s',
      _ when path.contains('strict') => 'Expected: true',
      _ => null,
    };
    event({'type': 'suite', 'suite': {'id': id, 'path': path}});
    event({'type': 'group', 'group': {'suiteID': id, 'testCount': 1}});
    event({'type': 'testStart', 'test': {'id': id, 'name': 't', 'suiteID': id}});
    if (error != null) event({'type': 'error', 'testID': id, 'error': error});
    final result = error == null ? 'success' : 'failure';
    event({'type': 'testDone', 'testID': id, 'result': result});
  }
}
''';

void main() {
  late Directory dir;

  void write(String path, String content) => File(p.join(dir.path, path))
    ..createSync(recursive: true)
    ..writeAsStringSync(content);

  setUp(() {
    dir = Directory.systemTemp.createTempSync('mutant_engine');
    write('pubspec.yaml', 'name: demo\n');
    write('.dart_tool/package_config.json', '''
{"configVersion": 2, "packages": [
  {"name": "demo", "rootUri": "../", "packageUri": "lib/", "languageVersion": "3.5"}
]}
''');
    write('lib/cart.dart', 'bool isLarge(int n) => n > 10;\n');
    for (final name in ['cart', 'flaky', 'strict']) {
      write(
        'test/${name}_test.dart',
        "import 'package:demo/cart.dart';\nvoid main() {}\n",
      );
    }
    write('flutter/flutter.dart', _fakeFlutter);
    final sdk = p.dirname(p.dirname(Platform.resolvedExecutable));
    Link(p.join(dir.path, 'flutter', 'bin', 'cache', 'dart-sdk'))
        .createSync(sdk, recursive: true);
  });

  tearDown(() => dir.deleteSync(recursive: true));

  test('a mutant whose timeout is not confirmed is killed by a test file that '
      'failed in the same round', () async {
    final project = await Project.open(
      dir.path,
      flutterBin:
          '${Platform.resolvedExecutable} '
          '${p.join(dir.path, 'flutter', 'flutter.dart')}',
    );
    final engine = Engine(
      project,
      EngineOptions(operators: {'relational'}, coverage: false),
      log: (_) {},
    );

    await engine.run();

    expect(engine.flakyTimeouts, engine.mutants.length);
    expect(engine.mutants, isNotEmpty);
    for (final m in engine.mutants) {
      expect(m.status, MutantStatus.killed);
      expect(m.killedBy?.testFile, 'test/strict_test.dart');
    }
  });
}
