import 'package:mutant/src/model.dart';
import 'package:test/test.dart';

Mutant _mutant() => Mutant(
  file: '/p/lib/cart.dart',
  start: 10,
  end: 11,
  form: SchemaForm.expression,
  replacement: '<=',
  operator: 'relational',
  category: 'logic',
  line: 3,
  column: 5,
  original: '<',
  description: 'a < b → a <= b',
  inUi: false,
  constRemovals: const [],
);

void main() {
  group('resumeFrom', () {
    test('takes over a killed mutant with the test that killed it', () {
      final m = _mutant();

      final resumed = m.resumeFrom({
        'status': 'killed',
        'testsRun': ['test/cart_test.dart'],
        'durationMs': 1200,
        'killedBy': {
          'testFile': 'test/cart_test.dart',
          'test': 'discount',
          'golden': false,
          'message': 'Expected: 90',
        },
      });

      expect(resumed, isTrue);
      expect(m.status, MutantStatus.killed);
      expect(m.testsRun, ['test/cart_test.dart']);
      expect(m.durationMs, 1200);
      expect(m.killedBy?.toJson(), {
        'testFile': 'test/cart_test.dart',
        'test': 'discount',
        'golden': false,
        'message': 'Expected: 90',
      });
    });

    test('takes over a survived mutant with its reason', () {
      final m = _mutant();

      m.resumeFrom({
        'status': 'survived',
        'reason': 'a timeout did not repeat',
      });

      expect(m.status, MutantStatus.survived);
      expect(m.reason, 'a timeout did not repeat');
      expect(m.killedBy, isNull);
    });

    for (final status in ['pending', 'skipped', 'noTests']) {
      test('leaves a mutant pending when the report says `$status`', () {
        final m = _mutant();

        final resumed = m.resumeFrom({'status': status, 'reason': 'x'});

        expect(resumed, isFalse);
        expect(m.status, MutantStatus.pending);
        expect(m.reason, isNull);
      });
    }
  });
}
