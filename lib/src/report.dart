/// Short human-readable summary of a JSON report. The JSON report is the
/// tool's real output; anything richer belongs in your own tooling.
library;

String renderSummary(Map<String, Object?> r) {
  final b = StringBuffer();
  final sum = r['summary'] as Map;
  final mutants = (r['mutants'] as List).cast<Map>();
  final secs = ((r['durationMs'] as int? ?? 0) / 1000).toStringAsFixed(0);
  b.writeln(
    'Mutation score: ${sum['score'] ?? '–'}% '
    '(killed ${sum['killed']}, timeout ${sum['timeout']}, '
    'survived ${sum['survived']}, no coverage ${sum['noCoverage']}, '
    'no tests ${sum['noTests']}) in ${secs}s',
  );
  final survivors = mutants
      .where((m) => m['status'] == 'survived' || m['status'] == 'noCoverage')
      .toList();
  if (survivors.isEmpty) {
    b.writeln('No surviving mutants.');
  } else {
    b.writeln('Surviving mutants:');
    for (final m in survivors) {
      b.writeln(
        '  ${m['file']}:${m['line']}  ${m['description']}'
        '${m['status'] == 'noCoverage' ? '  (not covered)' : ''}  [${m['key']}]',
      );
    }
  }
  for (final w in (r['warnings'] as List)) {
    b.writeln('Warning: $w');
  }
  return b.toString();
}
