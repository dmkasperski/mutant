/// Mutant discovery: walks the resolved AST and proposes type-preserving
/// mutations that can live behind a runtime switch (mutation schemata).
library;

import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/token.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/nullability_suffix.dart';
import 'package:analyzer/dart/element/type.dart';

import 'model.dart';

class DiscoveryOptions {
  DiscoveryOptions({required this.uiOperators, this.operators});

  /// Enables `ui-*` operators (only meaningful when golden tests cover the file).
  final bool uiOperators;

  /// Optional whitelist of operator names.
  final Set<String>? operators;
}

List<Mutant> discover(
  ResolvedUnitResult unit,
  TargetFile target,
  DiscoveryOptions options,
) {
  final v = _Visitor(unit, target, options);
  unit.unit.accept(v);
  // Dedupe identical edits.
  final seen = <String>{};
  return v.mutants
      .where((m) => seen.add('${m.start}:${m.end}:${m.form}:${m.replacement}'))
      .toList();
}

const _skipMethods = {
  'toString',
  'stringify',
  'hashCode',
  'props',
  'debugFillProperties',
  'dispose',
  'noSuchMethod',
  'main',
};

const _skipCalls = {'print', 'debugPrint', 'debugPrintStack', 'log'};

const _skipCallTargets = {'log', 'logger', '_log', '_logger', 'Logger'};

/// Named arguments that only feed debugging output.
const _debugArguments = {'debugLabel', 'debugName', 'debugOwner'};

class _Visitor extends RecursiveAstVisitor<void> {
  _Visitor(this.result, this.target, this.options)
    : src = result.content,
      lines = result.content.split('\n');

  final ResolvedUnitResult result;
  final TargetFile target;
  final DiscoveryOptions options;
  final String src;
  final List<String> lines;
  final List<Mutant> mutants = [];

  // ------------------------------------------------------------ scoping

  @override
  void visitAssertStatement(AssertStatement node) {}

  @override
  void visitAssertInitializer(AssertInitializer node) {}

  @override
  void visitAnnotation(Annotation node) {}

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    if (_skipMethods.contains(node.name.lexeme) ||
        node.isOperator && node.name.lexeme == '==') {
      if (node.name.lexeme != '==') return;
    }
    super.visitMethodDeclaration(node);
  }

  @override
  void visitFunctionDeclaration(FunctionDeclaration node) {
    if (_skipMethods.contains(node.name.lexeme) &&
        node.parent is CompilationUnit) {
      return;
    }
    super.visitFunctionDeclaration(node);
  }

  // ---------------------------------------------------------- operators

  @override
  void visitBinaryExpression(BinaryExpression node) {
    final op = node.operator.type;
    final l = node.leftOperand;
    final r = node.rightOperand;
    final lt = l.staticType;
    final rt = r.staticType;

    String? swap(String lexeme) => '${_text(l)} $lexeme ${_text(r)}';

    if (op == TokenType.AMPERSAND_AMPERSAND || op == TokenType.BAR_BAR) {
      if (!_hasPromotionGuard(l)) {
        final other = op == TokenType.AMPERSAND_AMPERSAND ? '||' : '&&';
        _expr(
          node,
          'logical',
          swap(other)!,
          '${node.operator.lexeme} → $other',
          anchor: node.operator.offset,
        );
      }
    } else if (op == TokenType.EQ_EQ || op == TokenType.BANG_EQ) {
      final nullCheckOnLocal =
          (l is NullLiteral && _isPromotable(r)) ||
          (r is NullLiteral && _isPromotable(l));
      if (!nullCheckOnLocal) {
        final other = op == TokenType.EQ_EQ ? '!=' : '==';
        _expr(
          node,
          'equality',
          swap(other)!,
          '${node.operator.lexeme} → $other',
          anchor: node.operator.offset,
        );
      }
    } else if (_isNum(lt) && _isNum(rt)) {
      const relational = {
        TokenType.LT: '<=',
        TokenType.LT_EQ: '<',
        TokenType.GT: '>=',
        TokenType.GT_EQ: '>',
      };
      if (relational.containsKey(op)) {
        final other = relational[op]!;
        _expr(
          node,
          'relational',
          swap(other)!,
          '${node.operator.lexeme} → $other',
          anchor: node.operator.offset,
        );
      } else {
        final anyDouble = _isDouble(lt) || _isDouble(rt);
        final allInt = _isInt(lt) && _isInt(rt);
        String? other;
        switch (op) {
          case TokenType.PLUS:
            other = '-';
          case TokenType.MINUS:
            other = '+';
          case TokenType.STAR:
            other = anyDouble ? '/' : (allInt ? '~/' : null);
          case TokenType.SLASH:
            other = anyDouble ? '*' : null;
          case TokenType.PERCENT:
            other = allInt ? '*' : null;
          case TokenType.TILDE_SLASH:
            other = allInt ? '*' : null;
          default:
            other = null;
        }
        if (other != null) {
          _expr(
            node,
            'arithmetic',
            swap(other)!,
            '${node.operator.lexeme} → $other',
            anchor: node.operator.offset,
          );
        }
      }
      // Boundary: bump integer literal operands.
      for (final operand in [l, r]) {
        if (operand is IntegerLiteral && operand.value != null) {
          final v = operand.value!;
          _expr(operand, 'number-literal', '${v + 1}', '$v → ${v + 1}');
        }
      }
    } else if (op == TokenType.QUESTION_QUESTION) {
      _expr(
        node,
        'null-coalesce',
        _text(r),
        '${_text(l)} ?? … → fallback only',
        anchor: node.operator.offset,
      );
    }
    super.visitBinaryExpression(node);
  }

  @override
  void visitPrefixExpression(PrefixExpression node) {
    final op = node.operator.type;
    final operand = node.operand;
    if (op == TokenType.BANG) {
      _expr(node, 'remove-not', '(${_text(operand)})', '!x → x');
    } else if (op == TokenType.MINUS && _isNum(operand.staticType)) {
      _expr(node, 'unary-minus', '(${_text(operand)})', '-x → x');
    } else if (op == TokenType.PLUS_PLUS || op == TokenType.MINUS_MINUS) {
      final other = op == TokenType.PLUS_PLUS ? '--' : '++';
      _expr(
        node,
        'incdec',
        '$other${_text(operand)}',
        '${node.operator.lexeme} → $other',
      );
    }
    super.visitPrefixExpression(node);
  }

  @override
  void visitPostfixExpression(PostfixExpression node) {
    final op = node.operator.type;
    if (op == TokenType.PLUS_PLUS || op == TokenType.MINUS_MINUS) {
      final other = op == TokenType.PLUS_PLUS ? '--' : '++';
      _expr(
        node,
        'incdec',
        '${_text(node.operand)}$other',
        '${node.operator.lexeme} → $other',
      );
    }
    super.visitPostfixExpression(node);
  }

  @override
  void visitBooleanLiteral(BooleanLiteral node) {
    _expr(
      node,
      'bool-literal',
      '${!node.value}',
      '${node.value} → ${!node.value}',
    );
  }

  @override
  void visitIfStatement(IfStatement node) {
    if (node.caseClause == null) _negateCondition(node.expression);
    super.visitIfStatement(node);
  }

  @override
  void visitIfElement(IfElement node) {
    if (node.caseClause == null) _negateCondition(node.expression);
    super.visitIfElement(node);
  }

  @override
  void visitWhileStatement(WhileStatement node) {
    _negateCondition(node.condition);
    super.visitWhileStatement(node);
  }

  @override
  void visitConditionalExpression(ConditionalExpression node) {
    _negateCondition(node.condition);
    super.visitConditionalExpression(node);
  }

  void _negateCondition(Expression cond) {
    final c = cond.unParenthesized;
    if (c is BinaryExpression &&
        const {
          TokenType.LT,
          TokenType.LT_EQ,
          TokenType.GT,
          TokenType.GT_EQ,
          TokenType.EQ_EQ,
          TokenType.BANG_EQ,
          TokenType.AMPERSAND_AMPERSAND,
          TokenType.BAR_BAR,
        }.contains(c.operator.type)) {
      return; // covered by operator mutants
    }
    if (c is PrefixExpression && c.operator.type == TokenType.BANG) return;
    if (c is BooleanLiteral) return;
    if (_hasPromotionGuard(c)) return;
    _expr(cond, 'negate-condition', '!(${_text(cond)})', 'cond → !cond');
  }

  @override
  void visitReturnStatement(ReturnStatement node) {
    final e = node.expression;
    if (e != null) _returnValue(e);
    super.visitReturnStatement(node);
  }

  @override
  void visitExpressionFunctionBody(ExpressionFunctionBody node) {
    _returnValue(node.expression);
    _voidArrowCall(node);
    super.visitExpressionFunctionBody(node);
  }

  /// `void clear() => _items.clear();` — the arrow form of a void call.
  void _voidArrowCall(ExpressionFunctionBody node) {
    if (node.isAsynchronous || node.isGenerator) return;
    final e = node.expression;
    if (e.staticType is! VoidType) return;
    if (e is MethodInvocation) {
      final t = e.target;
      if (_skipCalls.contains(e.methodName.name) ||
          t is SuperExpression ||
          (t is SimpleIdentifier && _skipCallTargets.contains(t.name))) {
        return;
      }
    } else if (e is! FunctionExpressionInvocation) {
      return;
    }
    _expr(e, 'void-call', 'null', 'remove call ${_short(_text(e))}');
  }

  void _returnValue(Expression e) {
    final body = e.thisOrAncestorOfType<FunctionBody>();
    if (body == null || body.isGenerator) return;
    final t = e.staticType;
    if (t == null || t is DynamicType || t is VoidType) return;
    if (t.isDartAsyncFuture || t.isDartAsyncFutureOr) return;
    final inner = e.unParenthesized;
    String? repl;
    if (t.nullabilitySuffix == NullabilitySuffix.question) {
      if (inner is! NullLiteral) repl = 'null';
    } else if (t.isDartCoreBool) {
      if (inner is! BooleanLiteral &&
          !(inner is PrefixExpression &&
              inner.operator.type == TokenType.BANG)) {
        repl = '!(${_text(e)})';
      }
    } else if (t.isDartCoreInt || t.isDartCoreNum) {
      repl = (inner is IntegerLiteral && inner.value == 0) ? '1' : '0';
    } else if (t.isDartCoreDouble) {
      repl = (inner is DoubleLiteral && inner.value == 0) ? '1.0' : '0.0';
    } else if (t.isDartCoreString) {
      if (!(inner is SimpleStringLiteral && inner.value.isEmpty)) repl = "''";
    }
    if (repl != null) {
      _expr(
        e,
        'return-value',
        repl,
        'return ${_short(_text(e))} → return $repl',
      );
    }
  }

  @override
  void visitExpressionStatement(ExpressionStatement node) {
    final parent = node.parent;
    if (parent is Block || parent is SwitchMember) {
      var e = node.expression;
      if (e is AwaitExpression) e = e.expression;
      if (e is MethodInvocation) {
        final name = e.methodName.name;
        final t = e.target;
        final skip =
            _skipCalls.contains(name) ||
            t is SuperExpression ||
            (t is SimpleIdentifier && _skipCallTargets.contains(t.name));
        if (!skip) {
          _stmt(node, 'void-call', 'remove call ${_short(_text(node))}');
        }
      } else if (e is FunctionExpressionInvocation) {
        _stmt(node, 'void-call', 'remove call ${_short(_text(node))}');
      } else if (e is AssignmentExpression) {
        final w = e.writeElement;
        final local = w is LocalVariableElement || w is FormalParameterElement;
        if (!local) {
          _stmt(
            node,
            'remove-assignment',
            'remove assignment ${_short(_text(node))}',
          );
        }
      }
    }
    super.visitExpressionStatement(node);
  }

  // ------------------------------------------------------- UI operators

  @override
  void visitListLiteral(ListLiteral node) {
    if (options.uiOperators && _inUi(node)) {
      final t = node.staticType;
      if (t is InterfaceType &&
          t.typeArguments.isNotEmpty &&
          _isWidget(t.typeArguments.first) &&
          node.elements.length > 1) {
        for (final el in node.elements) {
          _element(el, 'ui-remove-child', 'remove child ${_short(_text(el))}');
        }
      }
    }
    super.visitListLiteral(node);
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    if (options.uiOperators && _inUi(node)) {
      final typeName = node.constructorName.type.name.lexeme;
      final args = node.argumentList.arguments;
      if ((typeName == 'Text' || typeName == 'SelectableText') &&
          args.isNotEmpty &&
          args.first is! NamedArgument) {
        final s = args.first.argumentExpression;
        if (s is StringLiteral &&
            !(s is SimpleStringLiteral && s.value.isEmpty)) {
          _expr(s, 'ui-text', "''", 'Text(${_short(_text(s))}) → Text(\'\')');
        }
      }
      for (final a in args) {
        final e = a.argumentExpression;
        if ((e is IntegerLiteral && (e.value ?? 0) != 0) ||
            (e is DoubleLiteral && e.value != 0)) {
          final label = a is NamedArgument ? '${a.name.lexeme}: ' : '';
          _expr(
            e,
            'ui-number',
            e is DoubleLiteral ? '0.0' : '0',
            '$typeName($label${_text(e)}) → $label 0',
          );
        }
      }
    }
    super.visitInstanceCreationExpression(node);
  }

  // ------------------------------------------------------------ helpers

  bool _enabled(String operator) =>
      options.operators == null || options.operators!.contains(operator);

  void _expr(
    Expression node,
    String operator,
    String replacement,
    String desc, {
    int? anchor,
  }) {
    _add(node, SchemaForm.expression, operator, replacement, desc, anchor);
  }

  void _stmt(Statement node, String operator, String desc) {
    _add(node, SchemaForm.statement, operator, '', desc, null);
  }

  void _element(CollectionElement node, String operator, String desc) {
    _add(node, SchemaForm.element, operator, '', desc, null);
  }

  void _add(
    AstNode node,
    SchemaForm form,
    String operator,
    String replacement,
    String desc,
    int? anchor,
  ) {
    if (!_enabled(operator)) return;
    if (replacement.contains('\n')) {
      // Keep line numbers stable: collapse multi-line replacements, unless
      // that could change meaning (comments, multi-line strings).
      if (replacement.contains('//') ||
          replacement.contains('/*') ||
          replacement.contains("'''") ||
          replacement.contains('"""')) {
        return;
      }
      replacement = replacement.replaceAll(RegExp(r'\s*\n\s*'), ' ');
    }
    final at = anchor ?? node.offset;
    final loc = result.lineInfo.getLocation(at);
    final line = loc.lineNumber;
    if (target.lines != null && !target.lines!.contains(line)) return;
    if (_ignored(line)) return;
    if (_inDebugArgument(node)) return;
    final removals = _constPlan(node);
    if (removals == null) return; // in a required-const context
    final ui = _inUi(node);
    mutants.add(
      Mutant(
        file: result.path,
        start: node.offset,
        end: node.end,
        form: form,
        replacement: replacement,
        operator: operator,
        category: operator.startsWith('ui-') ? 'ui' : 'logic',
        line: line,
        column: loc.columnNumber,
        original: _short(_text(node), 120),
        description: desc,
        inUi: ui,
        constRemovals: removals,
      ),
    );
  }

  bool _inDebugArgument(AstNode node) {
    for (AstNode? cur = node; cur != null; cur = cur.parent) {
      if (cur is NamedArgument) {
        if (_debugArguments.contains(cur.name.lexeme)) return true;
      }
      if (cur is Statement || cur is FunctionBody) return false;
    }
    return false;
  }

  bool _ignored(int line) {
    bool has(int l) =>
        l >= 1 && l <= lines.length && lines[l - 1].contains('mutant:ignore');
    return has(line) ||
        (has(line - 1) && lines[line - 2].trim().startsWith('//'));
  }

  /// Explicit `const` keywords to drop so [node] is no longer in a constant
  /// context; null if a constant is syntactically required (const variable,
  /// default value, annotation, case pattern, enum args).
  List<List<int>>? _constPlan(AstNode node) {
    final inConst = switch (node) {
      Expression e => e.inConstantContext,
      _ => _parentConst(node),
    };
    if (!inConst) return const [];
    final removals = <List<int>>[];
    AstNode? cur = node;
    while (cur != null) {
      if (cur is InstanceCreationExpression &&
          cur.keyword?.keyword == Keyword.CONST) {
        removals.add([cur.keyword!.offset, cur.keyword!.end]);
      } else if (cur is TypedLiteral && cur.constKeyword != null) {
        removals.add([cur.constKeyword!.offset, cur.constKeyword!.end]);
      } else if (cur is RecordLiteral && cur.constKeyword != null) {
        removals.add([cur.constKeyword!.offset, cur.constKeyword!.end]);
      } else if (cur is VariableDeclarationList && cur.isConst) {
        return null;
      } else if (cur is Annotation ||
          cur is ConstantPattern ||
          cur is SwitchCase ||
          cur is FormalParameterDefaultClause ||
          cur is FormalParameter ||
          cur is EnumConstantArguments) {
        return null;
      }
      if (cur is Statement ||
          cur is FunctionBody ||
          cur is ClassMember ||
          cur is CompilationUnitMember) {
        break;
      }
      cur = cur.parent;
    }
    return removals;
  }

  bool _parentConst(AstNode node) {
    final p = node.parent;
    return p is Expression && p.inConstantContext;
  }

  bool _inUi(AstNode node) {
    for (AstNode? cur = node; cur != null; cur = cur.parent) {
      if (cur is MethodDeclaration) {
        return cur.name.lexeme == 'build' || _isWidget(cur.returnType?.type);
      }
      if (cur is FunctionDeclaration) {
        return _isWidget(cur.returnType?.type);
      }
    }
    return false;
  }

  bool _isWidget(DartType? t) {
    if (t is! InterfaceType) return false;
    bool isW(InterfaceType x) =>
        x.element.name == 'Widget' &&
        x.element.library.uri.toString().startsWith('package:flutter/');
    return isW(t) || t.allSupertypes.any(isW);
  }

  bool _isPromotable(Expression e) {
    final u = e.unParenthesized;
    if (u is! SimpleIdentifier) return false;
    final el = u.element;
    return el is LocalVariableElement || el is FormalParameterElement;
  }

  /// True when [e] contains a null check or `is` test whose promotion the
  /// surrounding code probably relies on.
  bool _hasPromotionGuard(Expression e) {
    var found = false;
    e.accept(_GuardFinder((_) => found = true));
    return found;
  }

  bool _isNum(DartType? t) =>
      t != null &&
      t.nullabilitySuffix == NullabilitySuffix.none &&
      (t.isDartCoreInt || t.isDartCoreDouble || t.isDartCoreNum);
  bool _isInt(DartType? t) => t != null && t.isDartCoreInt;
  bool _isDouble(DartType? t) => t != null && t.isDartCoreDouble;

  String _text(AstNode n) => src.substring(n.offset, n.end);

  static String _short(String s, [int max = 60]) {
    final one = s.replaceAll(RegExp(r'\s+'), ' ');
    return one.length <= max ? one : '${one.substring(0, max - 1)}…';
  }
}

class _GuardFinder extends RecursiveAstVisitor<void> {
  _GuardFinder(this.onFound);
  final void Function(AstNode) onFound;

  @override
  void visitIsExpression(IsExpression node) => onFound(node);

  @override
  void visitBinaryExpression(BinaryExpression node) {
    if ((node.operator.type == TokenType.EQ_EQ ||
            node.operator.type == TokenType.BANG_EQ) &&
        (node.leftOperand is NullLiteral || node.rightOperand is NullLiteral)) {
      onFound(node);
    }
    super.visitBinaryExpression(node);
  }

  @override
  void visitFunctionExpression(FunctionExpression node) {}
}
