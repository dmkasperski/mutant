/// Core data model shared by discovery, schemata, runner and report.
library;

enum MutantStatus {
  /// Not run yet.
  pending,

  /// At least one test failed with the mutant active.
  killed,

  /// A test hung (infinite loop etc.) with the mutant active. Counts as killed.
  timeout,

  /// All selected tests passed with the mutant active: a gap in the tests.
  survived,

  /// Line is never executed by any selected test (from baseline coverage).
  noCoverage,

  /// No test file (transitively) imports the mutated file.
  noTests,

  /// Mutant does not compile (e.g. breaks type promotion). Not counted.
  invalid,

  /// Mutant compiles only without schemata and direct mode was capped/disabled.
  skipped,
}

/// How the mutant is spliced into the source when using mutation schemata.
enum SchemaForm {
  /// `(__mutant.hit(id) ? (replacement) : (original))`
  expression,

  /// `if (!__mutant.hit(id)) { original }` — statement removal.
  statement,

  /// `if (!__mutant.hit(id)) original` — collection element removal.
  element,
}

class Mutant {
  Mutant({
    required this.file,
    required this.start,
    required this.end,
    required this.form,
    required this.replacement,
    required this.operator,
    required this.category,
    required this.line,
    required this.column,
    required this.original,
    required this.description,
    required this.inUi,
    required this.constRemovals,
  });

  /// Numeric id used in the schemata switch. Assigned after discovery.
  int id = 0;

  /// Absolute path of the mutated file.
  final String file;

  /// Replaced source range [start, end).
  final int start;
  final int end;
  final SchemaForm form;

  /// Replacement source text for the range (only for [SchemaForm.expression]).
  final String replacement;

  /// Operator name, e.g. `relational`, `void-call`, `ui-remove-child`.
  final String operator;

  /// `logic` or `ui`.
  final String category;
  final int line;
  final int column;

  /// Original source text of the range (trimmed for display).
  final String original;

  /// Human readable change, e.g. `a < b  →  a <= b`.
  final String description;

  /// True when the mutant sits in widget-building code.
  final bool inUi;

  /// Offsets of explicit `const` keywords that must be removed so the mutant
  /// can live outside a constant context: list of [start, end) pairs.
  final List<List<int>> constRemovals;

  MutantStatus status = MutantStatus.pending;

  /// `schemata` or `direct`.
  String mode = 'schemata';

  /// Why invalid/skipped/etc.
  String? reason;

  /// Test files selected for this mutant (relative paths), closest first.
  List<String> testFiles = [];

  /// Test files actually executed against this mutant.
  final List<String> testsRun = [];

  KillInfo? killedBy;
  int durationMs = 0;

  /// Lib-relative display path. Set by the engine.
  String relPath = '';

  /// Stable-ish key: hash of file + offsets + operator + replacement.
  String key = '';

  Map<String, Object?> toJson() => {
    'id': id,
    'key': key,
    'file': relPath,
    'line': line,
    'column': column,
    'operator': operator,
    'category': category,
    'inUi': inUi,
    'original': original,
    'description': description,
    'status': status.name,
    'mode': mode,
    if (reason != null) 'reason': reason,
    'testFiles': testFiles,
    'testsRun': testsRun,
    if (killedBy != null) 'killedBy': killedBy!.toJson(),
    'durationMs': durationMs,
  };

  /// Statuses that a later run can take over from an earlier report: the
  /// ones that running the mutant decided.
  static const resumable = {
    MutantStatus.killed,
    MutantStatus.timeout,
    MutantStatus.survived,
    MutantStatus.noCoverage,
    MutantStatus.invalid,
  };

  /// Takes over the result of this mutant from [json], an entry of an
  /// earlier report's `mutants`. Returns false and changes nothing when
  /// the entry's status is not in [resumable].
  bool resumeFrom(Map<String, Object?> json) {
    final status = MutantStatus.values.asNameMap()[json['status']];
    if (!resumable.contains(status)) return false;
    this.status = status!;
    reason = json['reason'] as String?;
    testsRun.addAll((json['testsRun'] as List? ?? const []).cast<String>());
    durationMs = json['durationMs'] as int? ?? 0;
    killedBy = switch (json['killedBy']) {
      final Map<String, Object?> k => KillInfo.fromJson(k),
      _ => null,
    };
    return true;
  }
}

class KillInfo {
  KillInfo({
    required this.testFile,
    required this.test,
    required this.golden,
    required this.message,
  });

  KillInfo.fromJson(Map<String, Object?> json)
    : testFile = json['testFile'] as String,
      test = json['test'] as String,
      golden = json['golden'] as bool,
      message = json['message'] as String;

  final String testFile;
  final String test;
  final bool golden;
  final String message;

  Map<String, Object?> toJson() => {
    'testFile': testFile,
    'test': test,
    'golden': golden,
    'message': message,
  };
}

/// Target file with the set of lines eligible for mutation (null = all lines).
class TargetFile {
  TargetFile(this.path, this.lines);
  final String path;
  final Set<int>? lines;
}
