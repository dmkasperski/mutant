import 'dart:io';

import 'package:mutant/src/analysis.dart';
import 'package:mutant/src/discovery.dart';
import 'package:mutant/src/model.dart';
import 'package:mutant/src/schemata.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// The SDK of the `dart` running these tests.
String get sdkPath => p.dirname(p.dirname(Platform.resolvedExecutable));

const source = '''
int clamp(int value, int max) {
  if (value > max) {
    return max;
  }
  return value + 0;
}

bool isEmpty(String? s) => s == null || s.isEmpty;

String label(bool plural) => plural ? 'items' : 'item';

class Counter {
  int count = 0;
  int last = 0;
  void increment() {
    count++;
    last = count;
    notify();
  }

  void notify() {}

  void reset() => notify();
}
''';

void main() {
  late Directory dir;
  late String file;
  late Analyzer analyzer;
  late List<Mutant> mutants;

  setUpAll(() async {
    dir = Directory.systemTemp.createTempSync('mutant_test');
    file = p.join(dir.path, 'lib', 'sample.dart');
    File(file)
      ..createSync(recursive: true)
      ..writeAsStringSync(source);
    analyzer = Analyzer(dir.path, sdkPath);
    final unit = await analyzer.resolve(file);
    mutants = discover(
      unit,
      TargetFile(file, null),
      DiscoveryOptions(uiOperators: false),
    );
    for (var i = 0; i < mutants.length; i++) {
      mutants[i].id = i + 1;
    }
  });

  tearDownAll(() async {
    await analyzer.dispose();
    dir.deleteSync(recursive: true);
  });

  test('finds type-aware mutants', () {
    final ops = mutants.map((m) => m.operator).toSet();

    expect(
      ops,
      containsAll([
        'relational',
        'arithmetic',
        'number-literal',
        'return-value',
        'incdec',
        'void-call',
        'remove-assignment',
      ]),
    );
    expect(
      mutants.where(
        (m) => m.operator == 'void-call' && m.original == 'notify()',
      ),
      isNotEmpty,
      reason: 'arrow-bodied void calls are mutated too',
    );
    // `s == null` guards the promotion of `s` in `s.isEmpty`: not mutated.
    expect(
      mutants.where((m) => m.operator == 'logical'),
      isEmpty,
      reason: 'swapping || would break null-safety promotion',
    );
  });

  test('schemata of every mutant at once still compiles', () async {
    final switchFile = p.join(dir.path, 'lib', '__mutant.dart');
    final rendered = renderSchemata(
      source,
      mutants,
      addImport: true,
    ).replaceFirst('%IMPORT%', '__mutant.dart');
    await analyzer.setOverlays({
      switchFile: switchFileContent(),
      file: rendered,
    });

    expect(await analyzer.errors(file), isEmpty);
    await analyzer.clearOverlays();
  });

  test('schemata keeps line numbers', () {
    final rendered = renderSchemata(source, mutants, addImport: true);

    expect('\n'.allMatches(rendered).length, '\n'.allMatches(source).length);
  });

  test('a direct mutant replaces only its range', () {
    final m = mutants.firstWhere((m) => m.operator == 'relational');
    final out = renderDirect(source, m);

    expect(out, contains('if ((value >= max))'));
    expect(
      out.length,
      source.length + m.replacement.length - (m.end - m.start) + 2,
    );
  });

  test('importOffset goes after a library directive', () {
    const src = '// comment\nlibrary foo;\n\nimport "x.dart";\n';

    expect(
      importOffset(src),
      src.indexOf('library foo;') + 'library foo;'.length,
    );
    expect(importOffset('void main() {}'), 0);
  });
}
