import 'package:mutant/src/github.dart';
import 'package:mutant/src/report.dart';
import 'package:mutant/src/runner.dart';
import 'package:test/test.dart';

Map<String, Object?> report({num? score}) => {
  'durationMs': 12000,
  'project': {'name': 'demo'},
  'scope': {'mode': 'diff', 'base': 'origin/main'},
  'summary': {
    'total': 4,
    'killed': 2,
    'timeout': 0,
    'survived': 1,
    'noCoverage': 1,
    'noTests': 0,
    'invalid': 0,
    'score': score,
    'scoreCovered': score,
  },
  'warnings': <String>[],
  'mutants': [
    {
      'key': 'aaa',
      'file': 'lib/a.dart',
      'line': 3,
      'column': 7,
      'operator': 'relational',
      'description': '> → >=',
      'status': 'survived',
    },
    {
      'key': 'bbb',
      'file': 'lib/b.dart',
      'line': 9,
      'column': 1,
      'operator': 'void-call',
      'description': 'remove call x(), y();',
      'status': 'noCoverage',
    },
    {
      'key': 'ccc',
      'file': 'lib/a.dart',
      'line': 5,
      'column': 1,
      'operator': 'bool-literal',
      'description': 'true → false',
      'status': 'killed',
    },
  ],
};

void main() {
  group('annotations', () {
    test('one warning per gap, survivors first, repo-relative paths', () {
      final lines = annotations(
        report(score: 50),
        repoRelative: (f) => 'pkg/$f',
      );

      expect(lines, hasLength(2));
      expect(
        lines.first,
        startsWith('::warning file=pkg/lib/a.dart,line=3,col=7,'),
      );
      expect(lines.first, contains('title=Surviving mutant (relational)'));
      expect(lines.first, endsWith('[aaa]'));
      expect(lines.last, contains('Untested code'));
    });

    test('escapes workflow command characters', () {
      final lines = annotations(report(score: 50), repoRelative: (f) => f);

      // The comma in the description is data, not a property separator.
      expect(lines.last, contains('remove call x(), y();'));
      expect(escapeProperty('a,b:c'), 'a%2Cb%3Ac');
      expect(escapeData('50%\nx'), '50%25%0Ax');
    });

    test('respects the maximum', () {
      expect(
        annotations(report(score: 50), repoRelative: (f) => f, max: 1),
        hasLength(1),
      );
    });
  });

  group('threshold', () {
    test('passes at or above, fails below', () {
      expect(passesThreshold(report(score: 80), 80), isTrue);
      expect(passesThreshold(report(score: 79.9), 80), isFalse);
    });

    test('nothing to score passes', () {
      expect(passesThreshold(report(score: null), 80), isTrue);
    });
  });

  test('step summary lists the gaps and the verdict', () {
    final md = stepSummary(report(score: 50), threshold: 80);

    expect(md, contains('**Score: 50%**'));
    expect(md, contains('**failed**'));
    expect(md, contains('`lib/a.dart:3`'));
    expect(md, contains('not covered'));
    expect(
      md,
      isNot(contains('lib/a.dart:5')),
      reason: 'killed mutants are not listed',
    );
  });

  test('short summary for the terminal', () {
    final text = renderSummary(report(score: 50));

    expect(text, contains('Mutation score: 50%'));
    expect(text, contains('lib/a.dart:3  > → >=  [aaa]'));
    expect(text, contains('(not covered)'));
  });

  test('etimeSeconds parses ps elapsed times', () {
    expect(etimeSeconds('05'), 5);
    expect(etimeSeconds('01:05'), 65);
    expect(etimeSeconds('02:01:05'), 7265);
    expect(etimeSeconds('1-00:00:01'), 86401);
  });
}
