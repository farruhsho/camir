import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'chart_card.dart';
import 'chart_palette.dart';
import 'chart_text.dart';
import 'ranked_bars.dart' show RankedResidual;

/// Ряд расходящихся полос: подпись (для легенды и подсказки) и цвет метки.
@immutable
class DivergingSeries {
  const DivergingSeries(this.label, this.color);

  final String label;
  final Color color;
}

/// Цифра строки ТЕКСТОМ, не полосой: «Остаток наличных 12 400».
///
/// Для уровней («сколько лежит в кассе сейчас»): уровни разных строк не
/// складываются, и полоса рядом с суммами за период сравнивала бы
/// несравнимое — поэтому только приглушённый текст под подписью строки.
@immutable
class DivergingFigure {
  const DivergingFigure(
    this.label,
    this.value, {
    this.signed = false,
    this.partial = false,
  });

  final String label;

  /// `null` — не посчитано: «—», а не «0».
  final num? value;

  /// Со знаком: «+1 200», «−300».
  final bool signed;

  /// Нижняя граница: «не менее …».
  final bool partial;
}

/// Строка: части вправо от нуля (поступления), части влево (возвраты,
/// расходы) и точка на той же оси (результат).
///
/// `null` в части — значение НЕИЗВЕСТНО (раздел не загрузился): часть не
/// рисуется, на её месте серая штриховка и «—» (или «не менее …», если
/// другие части известны). Ноль — это ноль: ничего не рисуется.
@immutable
class DivergingRow {
  const DivergingRow({
    required this.label,
    this.right = const <num?>[],
    this.left = const <num?>[],
    this.marker,
    this.figures = const <DivergingFigure>[],
    this.bound,
    this.note,
    this.rightLabel,
    this.leftLabel,
  });

  final String label;

  /// Значение строки (со знаком: справа «+», слева «−») — граница: «не
  /// более 1 600» (вклад услуги, у которой часть затрат не учтена). Части
  /// рисуются штриховкой своего цвета с рамкой ([paintBoundHatch]), итог у
  /// конца — со словом и ПОЛНЫМ числом даже на телефоне: сокращение «2
  /// тыс» округлило бы границу, и «не более 2 тыс» при 2 300 было бы
  /// неправдой.
  final ChartBound? bound;

  /// Приглушённая пометка под подписью строки: почему граница, «убыточная».
  final String? note;

  /// Своя подпись у конца правой (левой) стороны вместо суммы частей:
  /// «0» у нулевого вклада (без неё строка без полосы и без числа читалась
  /// бы как «нет данных»).
  final String? rightLabel;
  final String? leftLabel;

  /// Величины ≥ 0 по рядам [DivergingBars.right], от нуля наружу.
  final List<num?> right;

  /// Величины ≥ 0 (положительные!) по рядам [DivergingBars.left], рисуются
  /// влево от нуля, от нуля наружу.
  final List<num?> left;

  /// Точка со знаком на ТОЙ ЖЕ оси; `null` — точки нет (не посчитано).
  final num? marker;

  /// Приглушённые цифры текстом (никогда не полосой).
  final List<DivergingFigure> figures;

  /// Справа всё неизвестно — заглушка вместо полосы.
  bool get rightUnknown => right.isNotEmpty && right.every((v) => v == null);

  /// Справа часть неизвестна — после известных частей заглушка.
  bool get rightPartial => right.contains(null);
  bool get leftUnknown => left.isNotEmpty && left.every((v) => v == null);
  bool get leftPartial => left.contains(null);

  /// Сумма известных частей справа и слева.
  num get rightKnown => _known(right);
  num get leftKnown => _known(left);

  static num _known(List<num?> l) =>
      l.fold<num>(0, (s, v) => s + (v != null && v > 0 ? v : 0));
}

/// Вид отрезка полосы.
enum DivergingMarkKind { solid, unknown }

/// Отрезок полосы строки [row] по горизонтали, в координатах области
/// рисования (`x0 < x1`).
@immutable
class DivergingMark {
  const DivergingMark({
    required this.row,
    required this.series,
    required this.left,
    required this.x0,
    required this.x1,
    required this.kind,
    this.roundEnd = false,
  });

  final int row;

  /// Ряд; −1 — заглушка «неизвестно».
  final int series;

  /// Левая сторона (влево от нуля).
  final bool left;
  final double x0;
  final double x1;
  final DivergingMarkKind kind;

  /// Скруглённый внешний конец (конец данных). У нуля углы прямые.
  final bool roundEnd;

  double get width => x1 - x0;
}

/// Геометрия расходящихся полос — чистое вычисление: по ней рисует painter
/// и по ней же тест проверяет, что `null` не нарисован нулём.
class DivergingGeometry {
  DivergingGeometry._(
    this.scale,
    this.width,
    this.padLeft,
    this.padRight,
    this.marks,
  );

  /// Ширина заглушки «неизвестно» — как у рейтинга.
  static const double stubWidth = 28;

  /// Зазор цвета фона между частями одной стопки.
  static const double gap = 2;

  /// Одна шкала на все строки — от самого левого известного до самого
  /// правого (части справа и слева и точки), с «красивым» шагом делений.
  ///
  /// Граница шкалы — по данным, а не по следующему делению: у столбцов
  /// верх округляется до деления, а здесь тот же приём оставлял справа
  /// пустую четверть ширины (612 400 на шкале до 800 тыс).
  static ChartScale scaleOf(List<DivergingRow> rows, {int ticks = 4}) {
    num hi = 0, lo = 0;
    for (final r in rows) {
      hi = math.max(hi, r.rightKnown);
      lo = math.min(lo, -r.leftKnown);
      if (r.marker != null) {
        hi = math.max(hi, r.marker!);
        lo = math.min(lo, r.marker!);
      }
    }
    final base = ChartScale.of(lo, hi, ticks: ticks);
    if (base.isEmpty) return base;
    // ChartScale берёт шаг от положительной стороны: клиника с приходом
    // 5 000 и расходами 140 000 получала шаг 2 000 — 72 линии сетки
    // «гребёнкой» под каждой строкой и сквозь подписи концов, а при
    // (−2 000 000; 500) — десять тысяч линий на строку. Делений больше, чем
    // просили, с запасом — шаг от всего размаха, как у столбцов
    // ([columnScale]).
    var step = base.step;
    if ((hi - lo) / step > ticks + 2) {
      step = chartNiceStep(hi - lo, ticks: ticks);
    }
    return ChartScale(lo.toDouble(), hi.toDouble(), step);
  }

  /// Геометрия с заданными полями [padLeft]/[padRight] слева и справа от
  /// шкалы.
  factory DivergingGeometry.compute({
    required List<DivergingRow> rows,
    required double width,
    double padLeft = 0,
    double padRight = 0,
    int ticks = 4,
  }) => DivergingGeometry._build(
    rows,
    scaleOf(rows, ticks: ticks),
    width,
    padLeft,
    padRight,
  );

  /// Геометрия, где у КАЖДОЙ строки помещается своё: за концом правой
  /// стороны — [rightExtra] px (заглушка и подпись итога), перед концом
  /// левой — [leftExtra] px, у точки — радиус. Шкала при этом занимает
  /// наибольшую возможную ширину.
  ///
  /// Раньше поля были общими — по самой широкой подписи плюс заглушка с
  /// каждой стороны, — и на телефоне 390 px полосам оставалось меньше трети
  /// ширины: подпись «не менее 51 800» у короткой полосы резервировала
  /// место и у самой длинной.
  factory DivergingGeometry.fit({
    required List<DivergingRow> rows,
    required double width,
    List<double> rightExtra = const <double>[],
    List<double> leftExtra = const <double>[],
    double markerRadius = 6,
    int ticks = 4,
  }) {
    final scale = scaleOf(rows, ticks: ticks);
    final span = scale.max - scale.min;
    double f(num v) => span <= 0 ? 0 : (v - scale.min) / span;
    // Положение шкалы: x(v) = xL + f(v)·D. Условия — линейные по (xL, D):
    // справа  xL + f·D + e ≤ width  →  xL ≤ width − e − f·D;
    // слева   xL + f·D − e ≥ 0      →  xL ≥ e − f·D.
    final upper = <(double, double)>[(1, 0)];
    final lower = <(double, double)>[(0, 0)];
    for (var i = 0; i < rows.length; i++) {
      final r = rows[i];
      upper.add((f(r.rightKnown), i < rightExtra.length ? rightExtra[i] : 0));
      lower.add((f(-r.leftKnown), i < leftExtra.length ? leftExtra[i] : 0));
      if (r.marker != null) {
        upper.add((f(r.marker!), markerRadius));
        lower.add((f(r.marker!), markerRadius));
      }
    }
    double lowOf(double d) =>
        lower.fold<double>(0, (m, c) => math.max(m, c.$2 - c.$1 * d));
    double highOf(double d) => upper.fold<double>(
      double.infinity,
      (m, c) => math.min(m, width - c.$2 - c.$1 * d),
    );
    bool ok(double d) => lowOf(d) <= highOf(d) + 1e-6;
    var good = 0.0, bad = width;
    if (ok(width)) {
      good = width;
    } else {
      for (var k = 0; k < 40; k++) {
        final m = (good + bad) / 2;
        if (ok(m)) {
          good = m;
        } else {
          bad = m;
        }
      }
    }
    final xL = lowOf(good);
    return DivergingGeometry._build(
      rows,
      scale,
      width,
      xL,
      math.max(0.0, width - xL - good),
    );
  }

  factory DivergingGeometry._build(
    List<DivergingRow> rows,
    ChartScale scale,
    double width,
    double padLeft,
    double padRight,
  ) {
    final marks = <DivergingMark>[];
    final g = DivergingGeometry._(scale, width, padLeft, padRight, marks);
    final z = g.x(0);
    for (var i = 0; i < rows.length; i++) {
      final r = rows[i];
      // ── вправо ─────────────────────────────────────────────────────
      if (r.rightUnknown) {
        marks.add(_stub(i, false, z, z + stubWidth));
      } else {
        num acc = 0;
        final drawn = <DivergingMark>[];
        for (var s = 0; s < r.right.length; s++) {
          final v = r.right[s];
          if (v == null || v <= 0) continue;
          var a = g.x(acc);
          final b = g.x(acc + v);
          acc += v;
          if (drawn.isNotEmpty && b - a > gap + 1) a += gap;
          final e = b - a < 1.5 ? a + 1.5 : b;
          drawn.add(_solid(i, s, false, a, e));
        }
        if (drawn.isNotEmpty && !r.rightPartial) {
          drawn.add(_rounded(drawn.removeLast()));
        }
        marks.addAll(drawn);
        if (r.rightPartial) {
          final s0 = drawn.isEmpty ? z : drawn.last.x1 + gap;
          marks.add(_stub(i, false, s0, s0 + stubWidth));
        }
      }
      // ── влево ──────────────────────────────────────────────────────
      if (r.leftUnknown) {
        marks.add(_stub(i, true, z - stubWidth, z));
      } else {
        num acc = 0;
        final drawn = <DivergingMark>[];
        for (var s = 0; s < r.left.length; s++) {
          final v = r.left[s];
          if (v == null || v <= 0) continue;
          var b = g.x(-acc);
          final a = g.x(-(acc + v));
          acc += v;
          if (drawn.isNotEmpty && b - a > gap + 1) b -= gap;
          final s0 = b - a < 1.5 ? b - 1.5 : a;
          drawn.add(_solid(i, s, true, s0, b));
        }
        if (drawn.isNotEmpty && !r.leftPartial) {
          drawn.add(_rounded(drawn.removeLast()));
        }
        marks.addAll(drawn);
        if (r.leftPartial) {
          final e = drawn.isEmpty ? z : drawn.last.x0 - gap;
          marks.add(_stub(i, true, e - stubWidth, e));
        }
      }
    }
    return g;
  }

  static DivergingMark _stub(int row, bool left, double x0, double x1) =>
      DivergingMark(
        row: row,
        series: -1,
        left: left,
        x0: x0,
        x1: x1,
        kind: DivergingMarkKind.unknown,
      );

  static DivergingMark _solid(
    int row,
    int series,
    bool left,
    double x0,
    double x1,
  ) => DivergingMark(
    row: row,
    series: series,
    left: left,
    x0: x0,
    x1: x1,
    kind: DivergingMarkKind.solid,
  );

  static DivergingMark _rounded(DivergingMark m) => DivergingMark(
    row: m.row,
    series: m.series,
    left: m.left,
    x0: m.x0,
    x1: m.x1,
    kind: m.kind,
    roundEnd: true,
  );

  final ChartScale scale;
  final double width;
  final double padLeft;
  final double padRight;
  final List<DivergingMark> marks;

  /// Положение значения [v] на общей оси.
  double x(num v) =>
      padLeft + scale.frac(v) * math.max(0.0, width - padLeft - padRight);

  /// Отрезки строки [row].
  Iterable<DivergingMark> marksOf(int row) => marks.where((m) => m.row == row);

  /// Внешний край правой стороны строки (конец полосы или заглушки).
  double rightEnd(int row) => marksOf(
    row,
  ).where((m) => !m.left).fold<double>(x(0), (e, m) => math.max(e, m.x1));

  /// Внешний край левой стороны строки.
  double leftEnd(int row) => marksOf(
    row,
  ).where((m) => m.left).fold<double>(x(0), (e, m) => math.min(e, m.x0));
}

/// Расходящиеся полосы по строкам на ОДНОЙ оси сом с линией нуля: части
/// вправо стопкой (поступило, оплаты долгов), части влево стопкой
/// (возвраты, расходы), точка на той же оси (результат), подписи итогов на
/// концах полос, приглушённые цифры строки текстом (остаток наличных —
/// уровень, его не складывают и полосой не рисуют).
///
/// Для отчёта 11 «По клиникам» (поступило вправо, возвраты + расходы
/// влево, точка — результат) и отчёта 6 «по типу» (оплаты + оплаты долгов
/// вправо, возвраты влево). Строки упорядочивает вызывающий.
///
/// Неизвестная часть (`null`) — серая штриховка 28 px с рамкой; итог
/// стороны — «не менее …» или «—». Полоса не толще 24 px, конец данных
/// скруглён на 4 px, у нуля углы прямые, между частями 2 px фона. Нажатие
/// на строку — [onTap]; наведение (долгое нажатие на телефоне) — подсказка
/// со всеми частями. Уже 560 px — подпись строки над полосой.
class DivergingBars extends StatelessWidget {
  const DivergingBars({
    super.key,
    required this.rows,
    required this.right,
    this.left = const <DivergingSeries>[],
    this.marker,
    this.format = chartMoney,
    this.axisFormat = chartAxisCompact,
    this.thickness = 16,
    this.labelWidth = 168,
    this.showLegend = true,
    this.unknownLabel = 'Не посчитано — не ноль',
    this.boundLabel = 'Граница — «не более» / «не менее»',
    this.residual = const <RankedResidual>[],
    this.onTap,
    this.tipOf,
    this.semanticLabel,
  });

  /// Подпись штриховки «граница» в легенде ([DivergingRow.bound]).
  final String boundLabel;

  /// Строки под осью — не в рейтинге и без полосы («нет норм», остатки):
  /// как строки под рейтингом ([RankedBars.residual]).
  final List<RankedResidual> residual;

  final List<DivergingRow> rows;

  /// Ряды частей вправо (по индексам [DivergingRow.right]).
  final List<DivergingSeries> right;

  /// Ряды частей влево (по индексам [DivergingRow.left]).
  final List<DivergingSeries> left;

  /// Ряд точки [DivergingRow.marker]; `null` — точки не рисуются.
  final DivergingSeries? marker;

  /// Итоги на концах полос, в подсказке и цифрах строки.
  final String Function(num v) format;

  /// Деления оси.
  final String Function(num v) axisFormat;

  /// Толщина полосы; больше 24 px не бывает ([barThickness]).
  final double thickness;

  /// Ширина колонки подписей строк на широком экране.
  final double labelWidth;

  /// Своя легенда над строками. Внутри `ChartCard` — `false`, а пункты
  /// передаются карточке из [legendItems] (иначе легенды две).
  final bool showLegend;

  /// Подпись штриховки «неизвестно» в легенде.
  final String unknownLabel;

  /// Нажатие на строку (расшифровка).
  final void Function(int index)? onTap;

  /// Своя подсказка строки; `null` — собирается из частей.
  final ChartTip? Function(int index)? tipOf;

  /// Итог одной фразой; `null` — собирается из данных.
  final String? semanticLabel;

  /// Ширина экрана, уже которой подпись строки ставится над полосой.
  static const double narrowWidth = 560;

  /// Толщина полосы с потолком 24 px (полоса толще читалась бы как блок).
  double get barThickness => thickness.clamp(6.0, 24.0).toDouble();

  /// Пункты легенды: ряды, которые где-то нарисованы, точка (если есть) и
  /// штриховка «неизвестно» (если встречается).
  static List<ChartLegendItem> legendItems({
    required List<DivergingRow> rows,
    required List<DivergingSeries> right,
    List<DivergingSeries> left = const <DivergingSeries>[],
    DivergingSeries? marker,
    String unknownLabel = 'Не посчитано — не ноль',
    String boundLabel = 'Граница — «не более» / «не менее»',
    ChartPalette? palette,
  }) {
    bool drawn(int k, bool isLeft) => rows.any((r) {
      final l = isLeft ? r.left : r.right;
      return k < l.length && l[k] != null && l[k]! > 0;
    });
    // Штриховка границы — цветом той части, где она нарисована: раньше
    // других — основной ряд справа, затем остальные справа, затем слева
    // (у вклада граница обычно у прибыльной услуги, реже — у «Прочих» или
    // у убытка).
    (int, Color)? boundAt;
    for (final r in rows) {
      if (r.bound == null) continue;
      for (var k = 0; k < r.right.length && k < right.length; k++) {
        final v = r.right[k];
        if (v != null && v > 0 && (boundAt == null || k < boundAt.$1)) {
          boundAt = (k, right[k].color);
        }
      }
      for (var k = 0; k < r.left.length && k < left.length; k++) {
        final v = r.left[k];
        final rank = 100 + k;
        if (v != null && v > 0 && (boundAt == null || rank < boundAt.$1)) {
          boundAt = (rank, left[k].color);
        }
      }
    }
    final boundColor = boundAt?.$2;
    return <ChartLegendItem>[
      for (var k = 0; k < right.length; k++)
        if (drawn(k, false)) ChartLegendItem(right[k].label, right[k].color),
      for (var k = 0; k < left.length; k++)
        if (drawn(k, true)) ChartLegendItem(left[k].label, left[k].color),
      // Результат — одинокая точка на строке, без линии между строками:
      // в легенде — точка ([ChartLegendKind.point]), а не «линия с точкой».
      if (marker != null && rows.any((r) => r.marker != null))
        ChartLegendItem(
          marker.label,
          marker.color,
          kind: ChartLegendKind.point,
        ),
      // Цвет штриховки — палитры темы (раньше — светлая константа
      // `ChartHex.unknownStripe` и в тёмной теме).
      if (boundColor != null)
        ChartLegendItem(boundLabel, boundColor, kind: ChartLegendKind.bound),
      if (rows.any((r) => r.rightPartial || r.leftPartial))
        ChartLegendItem(
          unknownLabel,
          palette?.unknownStripe ?? ChartHex.unknownStripe,
          kind: ChartLegendKind.unknown,
        ),
    ];
  }

  String _signed(num v) {
    if (v == 0) return format(0);
    return '${v > 0 ? '+' : '−'}${format(v.abs())}';
  }

  /// Итог правой стороны у конца полосы.
  String? _rightText(DivergingRow r, String Function(num v) f) {
    if (r.rightLabel != null) return r.rightLabel;
    if (r.right.isEmpty) return null;
    final k = r.rightKnown;
    if (r.rightPartial) return k > 0 ? 'не менее ${f(k)}' : '—';
    final b = r.bound;
    if (b != null && k > 0) return '${chartBoundWord(b)} ${format(k)}';
    return k > 0 ? f(k) : null;
  }

  /// Итог левой стороны у конца полосы: «−8 300». При неполноте —
  /// «не менее 8 300»: величина ухода без знака, знак здесь показывает
  /// сторона. Граница значения строки ([DivergingRow.bound]) — к числу со
  /// знаком: «не более −500».
  String? _leftText(DivergingRow r, String Function(num v) f) {
    if (r.leftLabel != null) return r.leftLabel;
    if (r.left.isEmpty) return null;
    final k = r.leftKnown;
    if (r.leftPartial) return k > 0 ? 'не менее ${f(k)}' : '—';
    final b = r.bound;
    if (b != null && k > 0) return '${chartBoundWord(b)} −${format(k)}';
    return k > 0 ? '−${f(k)}' : null;
  }

  String _figureText(DivergingFigure f) {
    final v = f.value;
    if (v == null) return '${f.label} —';
    return '${f.label} ${f.partial ? 'не менее ' : ''}'
        '${f.signed ? _signed(v) : format(v)}';
  }

  String _value(num? v) => v == null ? 'не посчитано' : format(v);

  static TextStyle _nameStyle(ChartPalette p) =>
      ChartText.body(13.5, color: p.ink, weight: FontWeight.w600);

  static TextStyle _subStyle(ChartPalette p) =>
      ChartText.body(11.5, color: p.sub, tabular: true);

  /// Приглушённые строки под подписью: пометка и цифры строки.
  List<String> _subOf(DivergingRow r) => <String>[
    ?r.note,
    ...r.figures.map(_figureText),
  ];

  String _autoSemantics() {
    const cap = 8;
    final parts = <String>['Строк: ${rows.length}'];
    for (final r in rows.take(cap)) {
      final bits = <String>[
        for (var k = 0; k < right.length && k < r.right.length; k++)
          '${right[k].label} ${_value(r.right[k])}',
        for (var k = 0; k < left.length && k < r.left.length; k++)
          '${left[k].label} ${r.left[k] == null ? 'не посчитано' : '−${format(r.left[k]!)}'}',
        if (marker != null)
          '${marker!.label} ${r.marker == null ? 'не посчитано' : _signed(r.marker!)}',
        for (final f in r.figures)
          f.value == null ? '${f.label} не посчитано' : _figureText(f),
      ];
      final b = r.bound;
      parts.add(
        '${r.label}${b == null ? '' : ' (${chartBoundWord(b)})'}: '
        '${bits.join(', ')}',
      );
    }
    if (rows.length > cap) parts.add('ещё строк: ${rows.length - cap}');
    return '${parts.join('; ')}. Все значения — в таблице.';
  }

  ChartTip _defaultTip(int i) {
    final r = rows[i];
    return ChartTip(r.label, <ChartTipLine>[
      for (var k = 0; k < right.length && k < r.right.length; k++)
        ChartTipLine(
          '${right[k].label}: ${r.right[k] == null ? '— не посчитано' : format(r.right[k]!)}',
          swatch: right[k].color,
        ),
      for (var k = 0; k < left.length && k < r.left.length; k++)
        ChartTipLine(
          '${left[k].label}: ${r.left[k] == null ? '— не посчитано' : '−${format(r.left[k]!)}'}',
          swatch: left[k].color,
        ),
      if (marker != null)
        ChartTipLine(
          '${marker!.label}: ${r.marker == null ? '— не посчитано' : _signed(r.marker!)}',
          strong: true,
          swatch: marker!.color,
        ),
      for (final f in r.figures) ChartTipLine(_figureText(f)),
      if (r.bound != null)
        ChartTipLine('${chartBoundWord(r.bound!)}: значение — граница'),
      if (r.note != null) ChartTipLine(r.note!),
    ]);
  }

  static double _textWidth(String t, TextStyle style, TextScaler scaler) {
    final tp = TextPainter(
      text: TextSpan(text: t, style: style),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
      maxLines: 1,
    )..layout();
    final w = tp.width;
    tp.dispose();
    return w;
  }

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    // Замер — тем стилем, которым текст РИСУЕТСЯ: Text наследует стиль
    // окружения (у Material — межбуквенный 0,25), и без слияния подпись
    // выходила на пиксель за край, который замер ей отвёл.
    final inherited = DefaultTextStyle.of(context).style;
    final legend = showLegend
        ? legendItems(
            rows: rows,
            right: right,
            left: left,
            marker: marker,
            unknownLabel: unknownLabel,
            boundLabel: boundLabel,
            palette: ChartPalette.of(context),
          )
        : const <ChartLegendItem>[];
    return Semantics(
      container: true,
      label: semanticLabel ?? _autoSemantics(),
      child: ExcludeSemantics(
        child: LayoutBuilder(
          builder: (context, c) {
            final narrow = c.maxWidth < narrowWidth;
            final gutter = narrow ? 0.0 : labelWidth + 12;
            final plotW = math.max(80.0, c.maxWidth - gutter);
            final valueStyle = ChartText.body(
              narrow ? 11 : 11.5,
              color: p.ink,
              weight: FontWeight.w700,
              tabular: true,
            );
            // На телефоне итоги на концах — сокращённо («612 тыс»): полные
            // суммы съедали бы ширину полос; точные — в подсказке и таблице.
            final f = narrow ? axisFormat : format;
            final rTexts = <String?>[for (final r in rows) _rightText(r, f)];
            final lTexts = <String?>[for (final r in rows) _leftText(r, f)];
            const labelGap = 6.0;
            const stubRoom =
                DivergingGeometry.stubWidth + DivergingGeometry.gap;
            // Место за концом каждой полосы — замером её подписи, а не на
            // глаз: подпись не должна уходить за край карточки.
            double extra(String? t, bool partial) =>
                (partial ? stubRoom : 0) +
                (t == null
                    ? 0
                    : labelGap +
                          _textWidth(
                            t,
                            inherited.merge(valueStyle),
                            scaler,
                          ).ceilToDouble() +
                          1);
            final geo = DivergingGeometry.fit(
              rows: rows,
              width: plotW,
              rightExtra: <double>[
                for (var i = 0; i < rows.length; i++)
                  extra(rTexts[i], rows[i].rightPartial),
              ],
              leftExtra: <double>[
                for (var i = 0; i < rows.length; i++)
                  extra(lTexts[i], rows[i].leftPartial),
              ],
              ticks: narrow ? 2 : 4,
            );
            final t = barThickness;
            final hasFigures = rows.any(
              (r) => r.figures.isNotEmpty || r.note != null,
            );
            final bandH = narrow
                ? t + 12
                : math.max(t + 16, hasFigures ? 54.0 : 36.0);
            // Высота строки на широком экране — по её подписи: название в
            // две строки и пометка под ним. Раньше название резалось в одну
            // строку многоточием, и «Консультация гепатолога первичная» и
            // «… повторная» читались одной и той же услугой.
            final nameStyle = inherited.merge(_nameStyle(p));
            final subStyle = inherited.merge(_subStyle(p));
            double linesH(String text, TextStyle style) {
              final tp = TextPainter(
                text: TextSpan(text: text, style: style),
                textDirection: TextDirection.ltr,
                textScaler: scaler,
                maxLines: 2,
                ellipsis: '…',
              )..layout(maxWidth: labelWidth);
              final h = tp.height;
              tp.dispose();
              return h;
            }

            final bands = <double>[
              for (final r in rows)
                narrow
                    ? bandH
                    : math.max(
                        bandH,
                        linesH(r.label, nameStyle) +
                            (_subOf(r).isEmpty
                                ? 0
                                : 2 + linesH(_subOf(r).join(' · '), subStyle)) +
                            10,
                      ),
            ];
            final children = <Widget>[
              if (legend.isNotEmpty) ...[
                ChartLegend(items: legend, compact: narrow),
                const SizedBox(height: 12),
              ],
              for (var i = 0; i < rows.length; i++)
                _row(
                  context,
                  p,
                  i,
                  geo,
                  narrow: narrow,
                  plotW: plotW,
                  bandH: bands[i],
                  valueStyle: valueStyle,
                  rightText: rTexts[i],
                  leftText: lTexts[i],
                ),
              _axis(
                p,
                geo,
                gutter: gutter,
                plotW: plotW,
                narrow: narrow,
                scaler: scaler,
                inherited: inherited,
              ),
              if (residual.isNotEmpty) _residual(p),
            ];
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            );
          },
        ),
      ),
    );
  }

  Widget _row(
    BuildContext context,
    ChartPalette p,
    int i,
    DivergingGeometry geo, {
    required bool narrow,
    required double plotW,
    required double bandH,
    required TextStyle valueStyle,
    required String? rightText,
    required String? leftText,
  }) {
    final r = rows[i];
    final name = Text(
      r.label,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: _nameStyle(p),
    );
    final sub = _subOf(r);
    final figures = sub.isEmpty
        ? null
        : Text(
            sub.join(' · '),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: _subStyle(p),
          );
    final plot = SizedBox(
      width: plotW,
      height: bandH,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: CustomPaint(
              painter: _DivergingRowPainter(
                geo: geo,
                row: i,
                right: <Color>[for (final s in right) s.color],
                left: <Color>[for (final s in left) s.color],
                marker: marker?.color,
                markerValue: r.marker,
                palette: p,
                thickness: barThickness,
                bound: r.bound != null,
              ),
            ),
          ),
          if (rightText != null)
            Positioned(
              left: geo.rightEnd(i) + 6,
              top: 0,
              bottom: 0,
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  rightText,
                  maxLines: 1,
                  softWrap: false,
                  style: valueStyle,
                ),
              ),
            ),
          if (leftText != null)
            Positioned(
              right: plotW - geo.leftEnd(i) + 6,
              top: 0,
              bottom: 0,
              child: Align(
                alignment: Alignment.centerRight,
                child: Text(
                  leftText,
                  maxLines: 1,
                  softWrap: false,
                  style: valueStyle,
                ),
              ),
            ),
        ],
      ),
    );
    final Widget body = narrow
        ? Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                name,
                if (figures != null) ...[const SizedBox(height: 1), figures],
                plot,
              ],
            ),
          )
        : Row(
            children: [
              SizedBox(
                width: labelWidth,
                height: bandH,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    name,
                    if (figures != null) ...[
                      const SizedBox(height: 2),
                      figures,
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 12),
              plot,
            ],
          );
    final tip = tipOf?.call(i) ?? _defaultTip(i);
    return Tooltip(
      richMessage: WidgetSpan(child: ChartTooltipBox(tip: tip)),
      decoration: const BoxDecoration(),
      padding: EdgeInsets.zero,
      preferBelow: false,
      waitDuration: const Duration(milliseconds: 250),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onTap == null ? null : () => onTap!(i),
          child: body,
        ),
      ),
    );
  }

  /// Строки под осью: подпись и пометка слева, значение справа — как
  /// строки под рейтингом ([RankedBars]).
  Widget _residual(ChartPalette p) => Container(
    margin: const EdgeInsets.only(top: 10),
    padding: const EdgeInsets.only(top: 8),
    decoration: BoxDecoration(
      border: Border(top: BorderSide(color: p.grid)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final r in residual)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    r.note == null ? r.label : '${r.label} — ${r.note}',
                    style: ChartText.body(13, color: p.sub),
                  ),
                ),
                const SizedBox(width: 10),
                Text(r.valueText, style: ChartText.number(13.5, color: p.ink)),
              ],
            ),
          ),
      ],
    ),
  );

  /// Деления общей оси под строками. Подписи, которые наехали бы на
  /// соседнюю, пропускаются (ноль — всегда): сетка остаётся, а число —
  /// в подсказке и таблице.
  Widget _axis(
    ChartPalette p,
    DivergingGeometry geo, {
    required double gutter,
    required double plotW,
    required bool narrow,
    required TextScaler scaler,
    required TextStyle inherited,
  }) {
    final style = ChartText.body(narrow ? 10 : 11, color: p.sub, tabular: true);
    // Ближние к нулю — первыми: ноль подписан всегда.
    final ticks = List<double>.of(geo.scale.ticks)
      ..sort((a, b) => a.abs().compareTo(b.abs()));
    // (значение, левый край, ширина) — рамка подписи по её замеру, а не
    // общей ширины: иначе пустые края рамок «наезжали» друг на друга.
    final shown = <(double, double, double)>[];
    for (final t in ticks) {
      final tw =
          _textWidth(axisFormat(t), inherited.merge(style), scaler).ceil() +
          2.0;
      final a = (geo.x(t) - tw / 2)
          .clamp(0.0, math.max(0.0, plotW - tw))
          .toDouble();
      final b = a + tw;
      if (shown.any((r) => a < r.$2 + r.$3 + 6 && b + 6 > r.$2)) continue;
      shown.add((t, a, tw));
    }
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: SizedBox(
        height: 16,
        child: Row(
          children: [
            SizedBox(width: gutter),
            SizedBox(
              width: plotW,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  for (final (t, a, tw) in shown)
                    Positioned(
                      left: a,
                      width: tw,
                      top: 0,
                      child: Text(
                        axisFormat(t),
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.visible,
                        style: style,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DivergingRowPainter extends CustomPainter {
  _DivergingRowPainter({
    required this.geo,
    required this.row,
    required this.right,
    required this.left,
    required this.marker,
    required this.markerValue,
    required this.palette,
    required this.thickness,
    this.bound = false,
  });

  /// Значение строки — граница: части штриховкой своего цвета.
  final bool bound;

  final DivergingGeometry geo;
  final int row;
  final List<Color> right;
  final List<Color> left;
  final Color? marker;
  final num? markerValue;
  final ChartPalette palette;
  final double thickness;

  @override
  void paint(Canvas canvas, Size size) {
    final p = palette;
    final cy = size.height / 2;
    // Сетка — тонкие сплошные вертикали на делениях; через всю высоту
    // строки, чтобы у соседних строк линии сходились в одну.
    final grid = Paint()
      ..color = p.grid
      ..strokeWidth = 1;
    for (final t in geo.scale.ticks) {
      if (t == 0) continue;
      final x = geo.x(t).roundToDouble() + 0.5;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), grid);
    }
    for (final m in geo.marksOf(row)) {
      final rect = Rect.fromLTRB(
        m.x0,
        cy - thickness / 2,
        m.x1,
        cy + thickness / 2,
      );
      if (m.kind == DivergingMarkKind.unknown) {
        paintUnknownHatch(
          canvas,
          RRect.fromRectAndRadius(rect, const Radius.circular(3)),
          p,
        );
        continue;
      }
      final colors = m.left ? left : right;
      final color = colors.isEmpty ? p.muted : colors[m.series % colors.length];
      final r = Radius.circular(
        math.min(4.0, math.min(rect.width, thickness / 2)),
      );
      final rrect = !m.roundEnd
          ? RRect.fromRectAndRadius(rect, Radius.zero)
          : (m.left
                ? RRect.fromRectAndCorners(rect, topLeft: r, bottomLeft: r)
                : RRect.fromRectAndCorners(rect, topRight: r, bottomRight: r));
      if (bound) {
        paintBoundHatch(canvas, rrect, p, color);
      } else {
        canvas.drawRRect(rrect, Paint()..color = color);
      }
    }
    // Ноль — поверх оснований полос.
    final zx = geo.x(0).roundToDouble() + 0.5;
    canvas.drawLine(
      Offset(zx, 0),
      Offset(zx, size.height),
      Paint()
        ..color = p.zero
        ..strokeWidth = 1,
    );
    // Точка на той же оси: 8 px с кольцом цвета фона 2 px — видна поверх
    // полосы.
    final mc = marker, mv = markerValue;
    if (mc != null && mv != null) {
      final o = Offset(geo.x(mv), cy);
      canvas.drawCircle(o, 6, Paint()..color = p.surface);
      canvas.drawCircle(o, 4, Paint()..color = mc);
    }
  }

  @override
  bool shouldRepaint(_DivergingRowPainter old) =>
      old.geo != geo ||
      old.row != row ||
      old.palette != palette ||
      old.marker != marker ||
      old.markerValue != markerValue ||
      old.thickness != thickness ||
      old.bound != bound;
}
