/// GitHub Actions integration: workflow-command annotations on surviving
/// mutants, a Markdown table for the job summary, and step outputs.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

/// Statuses that mean "the tests did not notice this change".
const _gapStatuses = {'survived', 'noCoverage'};

/// Escapes a value for a workflow command message.
String escapeData(String s) =>
    s.replaceAll('%', '%25').replaceAll('\r', '%0D').replaceAll('\n', '%0A');

/// Escapes a value for a workflow command property (file=, title=...).
String escapeProperty(String s) =>
    escapeData(s).replaceAll(':', '%3A').replaceAll(',', '%2C');

/// One `::warning` line per surviving / uncovered mutant, at most [max].
///
/// [repoRelative] maps a package-relative path (as in the report) to a path
/// relative to the repository root, which is what GitHub resolves against.
List<String> annotations(
  Map<String, Object?> report, {
  required String Function(String) repoRelative,
  int max = 50,
}) {
  final mutants = (report['mutants'] as List).cast<Map>();
  final gaps = mutants.where((m) => _gapStatuses.contains(m['status'])).toList()
    ..sort((a, b) {
      // Survivors before uncovered: they are the more surprising gaps.
      final s = (a['status'] == 'survived' ? 0 : 1).compareTo(
        b['status'] == 'survived' ? 0 : 1,
      );
      if (s != 0) return s;
      final f = (a['file'] as String).compareTo(b['file'] as String);
      return f != 0 ? f : (a['line'] as int).compareTo(b['line'] as int);
    });
  return [
    for (final m in gaps.take(max))
      '::warning file=${escapeProperty(repoRelative(m['file'] as String))},'
          'line=${m['line']},col=${m['column']},'
          'title=${escapeProperty(m['status'] == 'survived' ? 'Surviving mutant (${m['operator']})' : 'Untested code (${m['operator']})')}'
          '::${escapeData('${m['description']} — '
          '${m['status'] == 'survived' ? 'no test failed with this change' : 'no test executes this code'}'
          ' [${m['key']}]')}',
  ];
}

/// A short Markdown summary: the score and a table of gaps.
String stepSummary(
  Map<String, Object?> report, {
  num? threshold,
  int max = 100,
}) {
  final sum = report['summary'] as Map;
  final project = report['project'] as Map;
  final scope = report['scope'] as Map;
  final mutants = (report['mutants'] as List).cast<Map>();
  final gaps = mutants
      .where((m) => _gapStatuses.contains(m['status']))
      .toList();
  final score = sum['score'];
  final secs = ((report['durationMs'] as int? ?? 0) / 1000).round();
  final b = StringBuffer()
    ..writeln('## Mutation testing — ${project['name']}')
    ..writeln()
    ..write('**Score: ${score ?? '–'}%**')
    ..write(
      threshold == null
          ? ''
          : ' (threshold $threshold% — ${passesThreshold(report, threshold) ? 'passed' : '**failed**'})',
    )
    ..writeln(
      ' · scope: ${scope['mode']}${scope['base'] != null ? ' vs `${scope['base']}`' : ''}'
      ' · ${secs}s',
    )
    ..writeln()
    ..writeln('| killed | survived | no coverage | no tests | invalid |')
    ..writeln('|---|---|---|---|---|')
    ..writeln(
      '| ${(sum['killed'] as int) + (sum['timeout'] as int)} | ${sum['survived']} | '
      '${sum['noCoverage']} | ${sum['noTests']} | ${sum['invalid']} |',
    )
    ..writeln();
  if (gaps.isEmpty) {
    b.writeln('No surviving mutants. 🎉');
    return b.toString();
  }
  b
    ..writeln(
      '<details open><summary>${gaps.length} change(s) the tests did not notice</summary>',
    )
    ..writeln()
    ..writeln('| Location | Change | Status | Key |')
    ..writeln('|---|---|---|---|');
  for (final m in gaps.take(max)) {
    b.writeln(
      '| `${m['file']}:${m['line']}` | ${_cell(m['description'])} | '
      '${m['status'] == 'survived' ? 'survived' : 'not covered'} | `${m['key']}` |',
    );
  }
  if (gaps.length > max) {
    b.writeln('\n…and ${gaps.length - max} more (see the JSON report).');
  }
  b
    ..writeln()
    ..writeln('</details>')
    ..writeln()
    ..writeln(
      'Re-check after adding tests: `mutant run <same scope> --only <key>`.',
    );
  return b.toString();
}

String _cell(Object? s) =>
    (s ?? '').toString().replaceAll('|', r'\|').replaceAll('\n', ' ');

/// Whether the report's score meets [threshold]. A report with nothing to
/// score (no mutants) passes.
bool passesThreshold(Map<String, Object?> report, num threshold) {
  final score = (report['summary'] as Map)['score'] as num?;
  return score == null || score >= threshold;
}

/// Writes `name=value` lines to the file in `$GITHUB_OUTPUT`, if set.
void writeOutputs(Map<String, Object?> values) {
  final path = Platform.environment['GITHUB_OUTPUT'];
  if (path == null || path.isEmpty) return;
  File(path).writeAsStringSync(
    values.entries.map((e) => '${e.key}=${e.value ?? ''}\n').join(),
    mode: FileMode.append,
  );
}

/// Appends Markdown to `$GITHUB_STEP_SUMMARY`, if set.
void writeStepSummary(String markdown) {
  final path = Platform.environment['GITHUB_STEP_SUMMARY'];
  if (path == null || path.isEmpty) return;
  File(path).writeAsStringSync('$markdown\n', mode: FileMode.append);
}

/// Maps package-relative paths to repository-relative ones.
Future<String Function(String)> repoRelativeMapper(String packageRoot) async {
  String? top;
  try {
    final r = await Process.run('git', [
      'rev-parse',
      '--show-toplevel',
    ], workingDirectory: packageRoot);
    if (r.exitCode == 0) top = r.stdout.toString().trim();
  } on ProcessException {
    top = null;
  }
  if (top == null || top.isEmpty) return (String f) => f;
  final from = top;
  // Resolve symlinks (e.g. /tmp vs /private/tmp on macOS) on both sides.
  final root = Directory(packageRoot).resolveSymbolicLinksSync();
  final topReal = Directory(from).resolveSymbolicLinksSync();
  return (String f) => p.relative(p.join(root, f), from: topReal);
}
