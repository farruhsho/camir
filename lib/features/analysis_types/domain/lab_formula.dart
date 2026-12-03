/// Формула вычисляемого показателя панели (`value_type: calculated`), например
/// непрямой билирубин `TBIL - DBIL` (docs/ibn_sina/PLAN.md §4.2, строка 5).
///
/// ЗАЧЕМ СВОЙ РАЗБОР, А НЕ «eval». Формулу пишет сотрудник лаборатории в
/// справочнике, и опечатка в коде показателя («TBlL») превращалась бы в
/// молчаливый `null` у каждого результата — или, хуже, в ноль. Поэтому
/// формула проверяется ДО записи шаблона ([validateLabFormula]): каждый код
/// должен быть показателем этой же панели, а сама формула — разбираться
/// целиком. При вычислении ([evaluateLabFormula]) недостающее значение даёт
/// `null` («не посчитано»), а не ноль: «отсутствие данных — не ноль».
///
/// Грамматика: числа (точка или запятая), коды показателей
/// (`[A-Za-z][A-Za-z0-9_]*`), `+ - * /`, скобки, унарный минус.
library;

/// Код показателя в формуле: буква, затем буквы, цифры и `_`.
final RegExp kLabCodePattern = RegExp(r'^[A-Za-z][A-Za-z0-9_]*$');

/// Коды показателей, на которые ссылается формула (в порядке появления, без
/// повторов). Пусто — формула не разбирается или кодов в ней нет.
List<String> labFormulaCodes(String formula) {
  final tokens = _tokenize(formula);
  if (tokens == null) return const <String>[];
  final out = <String>[];
  for (final t in tokens) {
    if (t.kind == _Kind.code && !out.contains(t.text)) out.add(t.text);
  }
  return out;
}

/// Ошибка формулы словами или `null`, если формула годится.
///
/// [codes] — коды ДРУГИХ показателей этой панели; [selfCode] — код самого
/// вычисляемого показателя (ссылка на себя запрещена: значение не из чего
/// посчитать).
String? validateLabFormula(
  String formula, {
  required Set<String> codes,
  String? selfCode,
  int maxLength = 200,
}) {
  final f = formula.trim();
  if (f.isEmpty) return 'Укажите формулу';
  if (f.length > maxLength) return 'Формула длиннее $maxLength знаков';
  final tokens = _tokenize(f);
  if (tokens == null) {
    return 'В формуле допустимы коды показателей, числа, + − × / и скобки';
  }
  final parser = _Parser(tokens);
  if (!parser.parses()) {
    return 'Формула не разбирается: проверьте скобки и знаки';
  }
  final used = labFormulaCodes(f);
  if (used.isEmpty) return 'В формуле нет ни одного показателя';
  if (selfCode != null && used.contains(selfCode)) {
    return 'Формула ссылается на сам показатель $selfCode';
  }
  final unknown = used.where((c) => !codes.contains(c)).toList();
  if (unknown.isNotEmpty) {
    return 'Нет показателя с кодом ${unknown.join(', ')} в этой панели';
  }
  return null;
}

/// Значение формулы по значениям показателей [values] (код → число).
///
/// `null`, если формула не разбирается, какого-то значения нет (`null` или
/// кода нет в [values]) или делим на ноль: такое значение не посчитано, и
/// показывать его нулём нельзя.
num? evaluateLabFormula(String formula, Map<String, num?> values) {
  final tokens = _tokenize(formula);
  if (tokens == null) return null;
  final parser = _Parser(tokens, values: values);
  return parser.evaluate();
}

enum _Kind { number, code, op, open, close }

class _Token {
  const _Token(this.kind, this.text, [this.number]);
  final _Kind kind;
  final String text;
  final num? number;
}

/// Разбивает формулу на лексемы; `null` — недопустимый символ.
List<_Token>? _tokenize(String src) {
  final out = <_Token>[];
  var i = 0;
  while (i < src.length) {
    final ch = src[i];
    if (ch.trim().isEmpty) {
      i++;
      continue;
    }
    if ('+-*/'.contains(ch)) {
      out.add(_Token(_Kind.op, ch));
      i++;
      continue;
    }
    // «−» (минус из типографики) и «×» — частые при вставке из документа.
    if (ch == '−') {
      out.add(const _Token(_Kind.op, '-'));
      i++;
      continue;
    }
    if (ch == '×') {
      out.add(const _Token(_Kind.op, '*'));
      i++;
      continue;
    }
    if (ch == '(') {
      out.add(const _Token(_Kind.open, '('));
      i++;
      continue;
    }
    if (ch == ')') {
      out.add(const _Token(_Kind.close, ')'));
      i++;
      continue;
    }
    final digit = RegExp(r'[0-9]');
    if (digit.hasMatch(ch)) {
      final m = RegExp(r'[0-9]+(?:[.,][0-9]+)?').matchAsPrefix(src, i)!;
      final text = m.group(0)!;
      out.add(_Token(_Kind.number, text, num.parse(text.replaceAll(',', '.'))));
      i = m.end;
      continue;
    }
    final m = RegExp(r'[A-Za-z][A-Za-z0-9_]*').matchAsPrefix(src, i);
    if (m != null) {
      out.add(_Token(_Kind.code, m.group(0)!));
      i = m.end;
      continue;
    }
    return null;
  }
  return out;
}

/// Рекурсивный спуск: expr := term (('+'|'-') term)*;
/// term := factor (('*'|'/') factor)*; factor := '-' factor | число | код |
/// '(' expr ')'.
class _Parser {
  _Parser(this._t, {Map<String, num?>? values}) : _values = values;

  final List<_Token> _t;
  final Map<String, num?>? _values;
  var _i = 0;
  var _ok = true;
  var _missing = false;

  /// Разбирается ли формула целиком (без вычисления).
  bool parses() {
    _i = 0;
    _ok = true;
    _expr();
    return _ok && _i == _t.length && _t.isNotEmpty;
  }

  num? evaluate() {
    _i = 0;
    _ok = true;
    _missing = false;
    final v = _expr();
    if (!_ok || _i != _t.length || _t.isEmpty || _missing) return null;
    return v;
  }

  _Token? get _peek => _i < _t.length ? _t[_i] : null;

  num? _expr() {
    var v = _term();
    while (_ok && _peek?.kind == _Kind.op && '+-'.contains(_peek!.text)) {
      final op = _t[_i++].text;
      final r = _term();
      v = (v == null || r == null) ? null : (op == '+' ? v + r : v - r);
    }
    return v;
  }

  num? _term() {
    var v = _factor();
    while (_ok && _peek?.kind == _Kind.op && '*/'.contains(_peek!.text)) {
      final op = _t[_i++].text;
      final r = _factor();
      if (v == null || r == null) {
        v = null;
      } else if (op == '*') {
        v = v * r;
      } else if (r == 0) {
        _missing = true;
        v = null;
      } else {
        v = v / r;
      }
    }
    return v;
  }

  num? _factor() {
    final t = _peek;
    if (t == null) {
      _ok = false;
      return null;
    }
    if (t.kind == _Kind.op && t.text == '-') {
      _i++;
      final v = _factor();
      return v == null ? null : -v;
    }
    if (t.kind == _Kind.number) {
      _i++;
      return t.number;
    }
    if (t.kind == _Kind.code) {
      _i++;
      final values = _values;
      if (values == null) return 0; // только разбор — значение не важно
      final v = values[t.text];
      if (v == null) _missing = true;
      return v;
    }
    if (t.kind == _Kind.open) {
      _i++;
      final v = _expr();
      if (_peek?.kind != _Kind.close) {
        _ok = false;
        return null;
      }
      _i++;
      return v;
    }
    _ok = false;
    return null;
  }
}
