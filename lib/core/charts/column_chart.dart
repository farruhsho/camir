import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'chart_card.dart';
import 'chart_hatch.dart';
import 'chart_palette.dart';
import 'chart_text.dart';

/// Как рисуются части ряда.
enum ColumnSeriesStyle {
  /// Сплошная заливка цветом ряда (у «ещё идёт» — штриховка цветом ряда).
  solid,

  /// Перемещение (изъятия, внесения): серая штриховка «моста»
  /// ([paintMoveHatch]) — не доход и не расход. Раньше изъятия и внесения на
  /// графике по дням рисовались сплошным серым, как обычный ряд, а в «мосте»
  /// той же страницы — штриховкой: один смысл выглядел двумя способами.
  /// Цвет ряда при этом не используется для заливки — только вызывающим
  /// (метка в подсказке).
  ///
  /// Не путать с «неизвестно»: та штриховка — белый фон с рамкой и «—» над
  /// столбцом, и только там, где значение `null`.
  move,
}

/// Ряд столбчатого графика: подпись, цвет и вид частей.
@immutable
class ColumnSeries {
  const ColumnSeries(
    this.label,
    this.color, {
    this.style = ColumnSeriesStyle.solid,
  });

  final String label;
  final Color color;
  final ColumnSeriesStyle style;
}

/// Столбец: части над нулём (снизу вверх, по рядам [ColumnChart.series]) и
/// под нулём (по рядам [ColumnChart.below], величины — положительные).
///
/// `null` в части — значение НЕИЗВЕСТНО (раздел не загрузился, день не
/// прочитан): часть не рисуется, на её месте — серая штриховка и «—».
/// Ноль — это ноль: ничего не рисуется и прочерка нет.
@immutable
class ColumnDatum {
  const ColumnDatum({
    required this.label,
    this.above = const <num?>[],
    this.below = const <num?>[],
    this.previous,
    this.running = false,
    this.marker,
    this.sublabel,
    this.partial = false,
  });

  /// Подпись под столбцом (короткая: «27.11», «дек»).
  final String label;

  /// Сумма столбца — нижняя граница: раздел прочитан не весь. Подпись числа
  /// — «не менее 44 тыс».
  ///
  /// Раньше флага не было: при неполной дебиторке корзины подписывались
  /// «44 тыс», «18 тыс» как точные, а главная цифра рядом говорила «не
  /// менее 75 400» — о том, что и столбцы — нижние границы, знала только
  /// пометка под графиком.
  final bool partial;

  /// Вторая, приглушённая строка под [label] («14 пациентов» под «0–30
  /// дней», макет Receivables.dc.html). Место под неё оставляется, только
  /// если она есть хоть у одного столбца.
  final String? sublabel;
  final List<num?> above;
  final List<num?> below;

  /// Значение прошлого периода — ступенька линии на ТОЙ ЖЕ оси; `null` —
  /// линии здесь нет (прошлый период короче или не посчитан). Ноль —
  /// отдельный отрезок на нуле: см. [ColumnGeometry.previousRuns].
  final num? previous;

  /// Точка со знаком на ТОЙ ЖЕ оси (сальдо дня: приход над нулём минус
  /// расход под нулём). Не столбец и не вторая ось: вторая ось заставила бы
  /// сравнивать несравнимое. `null` — точки нет (сальдо не посчитано), и
  /// линия между соседними точками рвётся.
  final num? marker;

  /// Ещё идёт (сегодня, текущая неделя): столбец заштрихован — цифра вырастет.
  final bool running;

  /// Всё над нулём неизвестно — заглушка вместо столбца.
  bool get aboveUnknown => above.isNotEmpty && above.every((v) => v == null);

  /// Часть над нулём неизвестна — сверху известных частей «колпачок».
  bool get abovePartial => above.any((v) => v == null);

  bool get belowUnknown => below.isNotEmpty && below.every((v) => v == null);
  bool get belowPartial => below.any((v) => v == null);

  /// Сумма известных частей над нулём.
  num get aboveKnown => above.fold<num>(0, (s, v) => s + (v ?? 0));
  num get belowKnown => below.fold<num>(0, (s, v) => s + (v ?? 0));
}

/// Вид метки столбца.
enum ColumnMarkKind { solid, running, unknown }

/// Прямоугольник части столбца в координатах области рисования.
@immutable
class ColumnMark {
  const ColumnMark({
    required this.column,
    required this.series,
    required this.below,
    required this.rect,
    required this.kind,
    this.roundEnd = false,
  });

  final int column;

  /// Ряд; −1 — заглушка «неизвестно».
  final int series;
  final bool below;
  final Rect rect;
  final ColumnMarkKind kind;

  /// Скруглённый конец данных (верх у верхней части, низ у нижней).
  final bool roundEnd;
}

/// Какие столбцы подписывать числом.
enum ColumnLabels {
  /// Только максимум и последний известный (сегодня) — не каждый столбец.
  selective,

  /// Все (короткие разрезы: 4 корзины возраста долга).
  all,

  /// Никакие.
  none,
}

/// Подписываемые столбцы: максимум и последний известный. Неизвестные и
/// частично неизвестные не подписываются — число на них было бы не итогом.
List<int> selectiveColumnLabels(List<ColumnDatum> columns) {
  int? maxI;
  num maxV = 0;
  int? lastI;
  for (var i = 0; i < columns.length; i++) {
    final c = columns[i];
    if (c.abovePartial) continue;
    final v = c.aboveKnown;
    if (v > 0 && v >= maxV) {
      maxV = v;
      maxI = i;
    }
    if (v > 0) lastI = i;
  }
  return <int>{?maxI, ?lastI}.toList()..sort();
}

/// Занятое место на графике, на которое нельзя класть подпись числа:
/// прямоугольник (часть столбца, точка сальдо, «—») или отрезок линии
/// (прошлый период, сальдо) толщиной 2 px.
@immutable
class ColumnObstacle {
  const ColumnObstacle.rect(Rect this.rect) : a = null, b = null;
  const ColumnObstacle.segment(Offset this.a, Offset this.b) : rect = null;

  final Rect? rect;
  final Offset? a;
  final Offset? b;

  /// Половина толщины линии с запасом в полпикселя.
  static const double _half = 1.5;

  ColumnObstacle shift(Offset d) => rect != null
      ? ColumnObstacle.rect(rect!.shift(d))
      : ColumnObstacle.segment(a! + d, b! + d);

  /// Верх той части препятствия, что лежит в полосе [r] по горизонтали и
  /// задевает [r]; `null` — не задевает. У наклонного отрезка берётся
  /// только кусок над подписью: иначе линия сальдо через весь график
  /// поднимала бы подпись над своим высшим концом.
  double? topWithin(Rect r) {
    final box = rect ?? _segmentBox(r.left, r.right);
    if (box == null || !box.overlaps(r)) return null;
    return box.top;
  }

  Rect? _segmentBox(double x0, double x1) {
    final p = a!, q = b!;
    final lo = math.max(math.min(p.dx, q.dx), x0 - _half);
    final hi = math.min(math.max(p.dx, q.dx), x1 + _half);
    if (lo > hi) return null;
    if ((q.dx - p.dx).abs() < 1e-6) {
      return Rect.fromLTRB(
        p.dx - _half,
        math.min(p.dy, q.dy) - _half,
        p.dx + _half,
        math.max(p.dy, q.dy) + _half,
      );
    }
    double yAt(double x) => p.dy + (q.dy - p.dy) * ((x - p.dx) / (q.dx - p.dx));
    final ya = yAt(lo), yb = yAt(hi);
    return Rect.fromLTRB(
      lo - _half,
      math.min(ya, yb) - _half,
      hi + _half,
      math.max(ya, yb) + _half,
    );
  }
}

/// Подпись числа над столбцом: какой столбец, текст и где.
@immutable
class ColumnValueLabel {
  const ColumnValueLabel(this.column, this.text, this.rect);

  final int column;
  final String text;
  final Rect rect;
}

/// Где поставить подписи чисел [ColumnGeometry.labelled] — чистое
/// вычисление: по нему рисует [ColumnChart] и его же проверяет тест.
///
/// Подпись — по центру своего столбца на 3 px выше его верха; у края
/// области сдвигается внутрь (подпись последнего — вправо к краю), а не
/// обрезается. Легла на препятствие ([ColumnGeometry.labelObstacles] и
/// [extra]: части столбцов, линия прошлого периода, линия и точки сальдо,
/// «—») — поднимается над самым высоким задетым верхом минус 3 px, и так,
/// пока не ляжет свободно. Места нет (вышла бы за верх графика) или
/// наезжает на уже поставленную подпись большего значения — подпись
/// не ставится: число остаётся в подсказке и таблице.
///
/// Раньше препятствиями были только другие подписи: «17,4 тыс» последнего
/// столбца на телефоне ложилась на соседний высокий столбец и на точку
/// сальдо.
///
/// ПОДПИСЬ НЕ ВИСИТ НАД ЧУЖИМ СТОЛБЦОМ. Подпись последнего столбца шире
/// своего места прижималась к правому краю, ложилась на соседний столбец
/// и поднималась над ним: «17,4 тыс» сегодняшнего дня (~17 тыс) стояла на
/// высоте 50 тыс соседа и читалась как его значение (снимки «Доходов»,
/// «Обзора», дашборда). Теперь:
///  * у края подпись может уйти в поле [overhangRight] (его оставляет
///    [ColumnChart] под подпись последнего столбца) и сдвигается вбок так,
///    чтобы не задевать соседний столбец, — центр остаётся в своём месте;
///  * подпись, которую держит выше своего столбца больше чем на 8 px
///    ЧУЖОЕ препятствие (соседний столбец), не ставится: её число — в
///    подсказке, таблице и итоге. Поднятие над своей точкой сальдо или
///    своей линией прошлого периода — законно.
///
/// [measure] — размер текста ТЕМ ЖЕ стилем, которым он будет нарисован
/// (с межстрочным интервалом темы и масштабом шрифта). [top] — сдвиг
/// области рисования в стопке; прямоугольники результата — в координатах
/// стопки, от 0 до `top + geo.size.height`.
List<ColumnValueLabel> placeColumnValueLabels({
  required ColumnGeometry geo,
  required List<ColumnDatum> columns,
  required String Function(num v) format,
  required Size Function(String text) measure,
  double top = 0,
  List<ColumnObstacle> extra = const <ColumnObstacle>[],
  double overhangRight = 0,
}) {
  final obstacles = <ColumnObstacle>[
    for (final o in geo.labelObstacles) o.shift(Offset(0, top)),
    ...extra,
  ];
  final width = geo.size.width;
  final n = columns.length;
  Rect? lift(Rect r) {
    var out = r;
    // Подъём над одним препятствием может положить подпись на другое выше —
    // повторяем, пока не ляжет свободно (не больше раз, чем препятствий).
    for (var pass = 0; pass <= obstacles.length; pass++) {
      double? hit;
      for (final o in obstacles) {
        final t = o.topWithin(out);
        if (t != null) hit = hit == null ? t : math.min(hit, t);
      }
      if (hit == null) return out.top < -0.01 ? null : out;
      out = out.shift(Offset(0, hit - 3 - out.bottom));
      if (out.top < -0.01) return null;
    }
    return null;
  }

  final order = List<int>.of(geo.labelled)
    ..sort((a, b) => columns[b].aboveKnown.compareTo(columns[a].aboveKnown));
  final placed = <ColumnValueLabel>[];
  final right = width + math.max(0.0, overhangRight);
  final half = geo.slot / 2;
  for (final i in order) {
    final text = columnValueText(columns[i], format);
    final s = measure(text);
    if (s.width > right) continue;
    final y = top + geo.y(columns[i].aboveKnown) - 3 - s.height;
    final x = geo.x(i);
    // Кандидаты по порядку: по центру; правее соседа слева; левее соседа
    // справа. Центр подписи — всегда в своём месте.
    final lefts = <double>[
      x - s.width / 2,
      if (i > 0) x - geo.slot + geo.bar / 2 + 1,
      if (i < n - 1) x + geo.slot - geo.bar / 2 - 1 - s.width,
    ];
    Rect? best;
    for (final l in lefts) {
      final left = l.clamp(0.0, math.max(0.0, right - s.width)).toDouble();
      final c = left + s.width / 2;
      if (c < x - half - 0.01 || c > x + half + 0.01) continue;
      final start = Rect.fromLTWH(left, y, s.width, s.height);
      final r = lift(start);
      if (r == null) continue;
      // Сколько подпись подняли бы одни СВОИ препятствия (в полосе своего
      // места): больше на 8 px сверх этого — её держит сосед.
      final band = Rect.fromLTRB(
        math.max(start.left, x - half),
        start.top,
        math.min(start.right, x + half),
        start.bottom,
      );
      final own = lift(band);
      if (own != null && own.top - r.top > 8) continue;
      if (placed.any((p) => p.rect.inflate(2).overlaps(r))) continue;
      best = r;
      break;
    }
    if (best == null) continue;
    placed.add(ColumnValueLabel(i, text, best));
  }
  return placed;
}

/// Текст подписи числа столбца: неполный ([ColumnDatum.partial]) — «не
/// менее …».
String columnValueText(ColumnDatum c, String Function(num v) format) =>
    '${c.partial ? 'не менее ' : ''}${format(c.aboveKnown)}';

/// Поле справа от последнего столбца под его подпись числа: подпись шире
/// своего места иначе прижималась к краю и ложилась на соседний столбец.
/// Не шире [cap].
double columnLabelOverhang({
  required double labelWidth,
  required double slot,
  required double maxBar,
  double cap = 48,
}) {
  final bar = math.min(maxBar, math.max(3.0, slot * 0.62));
  // Правый край подписи: по центру — x + w/2; правее соседа — x − slot +
  // bar/2 + 1 + w. Берётся больший: подпись может понадобиться сдвинуть.
  final need = math.max(labelWidth / 2, labelWidth - slot + bar / 2 + 1);
  return (need - slot / 2).clamp(0.0, cap).ceilToDouble();
}

/// Геометрия графика — чистое вычисление, без рисования: по ней рисует
/// painter и по ней же тест проверяет, что `null` не нарисован нулём.
class ColumnGeometry {
  ColumnGeometry._({
    required this.scale,
    required this.size,
    required this.slot,
    required this.bar,
    required this.marks,
    required this.labelled,
    required this.previousRuns,
    required this.markerRuns,
  });

  /// Высота заглушки «неизвестно» над нулём и под нулём.
  static const double stubHeight = 12;
  static const double stubBelowHeight = 8;
  static const double gap = 2;

  /// Радиус точки сальдо с кольцом цвета фона.
  static const double markerRadius = 6;

  /// Пределы данных (низ ≤ 0 ≤ верх): части, прошлый период и точки.
  static (num, num) domainOf(List<ColumnDatum> columns) {
    num hi = 0, lo = 0;
    for (final c in columns) {
      hi = math.max(hi, c.aboveKnown);
      if (c.previous != null) hi = math.max(hi, c.previous!);
      lo = math.min(lo, -c.belowKnown);
      if (c.marker != null) {
        hi = math.max(hi, c.marker!);
        lo = math.min(lo, c.marker!);
      }
    }
    return (lo, hi);
  }

  /// [maxTicks] — сколько делений оси допустимо ([columnScale]); на
  /// телефоне [ColumnChart] просит 5.
  factory ColumnGeometry.compute({
    required List<ColumnDatum> columns,
    required Size size,
    double maxBar = 24,
    ColumnLabels labels = ColumnLabels.selective,
    int maxTicks = 8,
  }) {
    final (lo, hi) = domainOf(columns);
    final scale = columnScale(lo, hi, maxTicks: maxTicks);
    final n = math.max(columns.length, 1);
    final slot = size.width / n;
    final bar = math.min(maxBar, math.max(3.0, slot * 0.62));
    double y(num v) => size.height * (1 - scale.frac(v));
    final zero = y(0);
    final marks = <ColumnMark>[];
    for (var i = 0; i < columns.length; i++) {
      final c = columns[i];
      final left = slot * i + (slot - bar) / 2;
      // ── над нулём ──────────────────────────────────────────────────
      if (c.aboveUnknown) {
        marks.add(
          ColumnMark(
            column: i,
            series: -1,
            below: false,
            rect: Rect.fromLTWH(left, zero - stubHeight, bar, stubHeight),
            kind: ColumnMarkKind.unknown,
          ),
        );
      } else {
        num acc = 0;
        var top = zero;
        final drawn = <ColumnMark>[];
        for (var s = 0; s < c.above.length; s++) {
          final v = c.above[s];
          if (v == null || v <= 0) continue;
          final y0 = y(acc);
          final y1 = y(acc + v);
          acc += v;
          var bottom = y0;
          if (drawn.isNotEmpty && (y0 - y1) > gap + 1) bottom = y0 - gap;
          var t = y1;
          if (bottom - t < 1.5) t = bottom - 1.5;
          drawn.add(
            ColumnMark(
              column: i,
              series: s,
              below: false,
              rect: Rect.fromLTRB(left, t, left + bar, bottom),
              kind: c.running ? ColumnMarkKind.running : ColumnMarkKind.solid,
            ),
          );
          top = t;
        }
        if (drawn.isNotEmpty && !c.abovePartial) {
          final last = drawn.removeLast();
          drawn.add(
            ColumnMark(
              column: last.column,
              series: last.series,
              below: false,
              rect: last.rect,
              kind: last.kind,
              roundEnd: true,
            ),
          );
        }
        marks.addAll(drawn);
        if (c.abovePartial) {
          final capTop = top - (drawn.isEmpty ? 0 : gap) - stubHeight * 0.7;
          marks.add(
            ColumnMark(
              column: i,
              series: -1,
              below: false,
              rect: Rect.fromLTRB(
                left,
                capTop,
                left + bar,
                capTop + stubHeight * 0.7,
              ),
              kind: ColumnMarkKind.unknown,
            ),
          );
        }
      }
      // ── под нулём ──────────────────────────────────────────────────
      if (c.belowUnknown) {
        marks.add(
          ColumnMark(
            column: i,
            series: -1,
            below: true,
            rect: Rect.fromLTWH(left, zero + 1, bar, stubBelowHeight),
            kind: ColumnMarkKind.unknown,
          ),
        );
      } else if (c.below.isNotEmpty) {
        num acc = 0;
        var bottomEdge = zero;
        final drawn = <ColumnMark>[];
        for (var s = 0; s < c.below.length; s++) {
          final v = c.below[s];
          if (v == null || v <= 0) continue;
          final y0 = y(-acc);
          final y1 = y(-(acc + v));
          acc += v;
          var t = y0 + (drawn.isEmpty ? 1 : gap);
          var b = y1;
          if (b - t < 1.5) b = t + 1.5;
          drawn.add(
            ColumnMark(
              column: i,
              series: s,
              below: true,
              rect: Rect.fromLTRB(left, t, left + bar, b),
              kind: ColumnMarkKind.solid,
            ),
          );
          bottomEdge = b;
        }
        if (drawn.isNotEmpty && !c.belowPartial) {
          final last = drawn.removeLast();
          drawn.add(
            ColumnMark(
              column: last.column,
              series: last.series,
              below: true,
              rect: last.rect,
              kind: last.kind,
              roundEnd: true,
            ),
          );
        }
        marks.addAll(drawn);
        if (c.belowPartial) {
          final t = bottomEdge + (drawn.isEmpty ? 1 : gap);
          marks.add(
            ColumnMark(
              column: i,
              series: -1,
              below: true,
              rect: Rect.fromLTWH(left, t, bar, stubBelowHeight),
              kind: ColumnMarkKind.unknown,
            ),
          );
        }
      }
    }
    final labelled = switch (labels) {
      ColumnLabels.selective => selectiveColumnLabels(columns),
      ColumnLabels.all => <int>[
        for (var i = 0; i < columns.length; i++)
          if (!columns[i].abovePartial && columns[i].aboveKnown > 0) i,
      ],
      ColumnLabels.none => const <int>[],
    };
    // Прошлый период — ступеньки. `null` (не посчитано) — РАЗРЫВ линии.
    // Ноль (день прочитан, операций не было) — свой отдельный отрезок НА
    // НУЛЕ, без вертикалей к соседям.
    //
    // Раньше линия падала в ноль между днями, и на редких данных ступеньки
    // «ноль → значение → ноль» рисовали пустые обведённые прямоугольники —
    // столбцы-призраки. Их убрали, сделав ноль разрывом, как `null`, — и
    // настоящий нулевой день стал выглядеть «не посчитанным» (пометка
    // графика говорит «линия только там, где он посчитан»). Отдельный
    // отрезок на нуле без вертикалей не рисует прямоугольников и отличает
    // ноль от неизвестного.
    final previousRuns = <List<Offset>>[];
    List<Offset>? run;
    for (var i = 0; i < columns.length; i++) {
      final v = columns[i].previous;
      if (v == null) {
        run = null;
        continue;
      }
      if (v == 0) {
        final yy = y(0);
        previousRuns.add(<Offset>[
          Offset(slot * i, yy),
          Offset(slot * (i + 1), yy),
        ]);
        run = null;
        continue;
      }
      final yy = y(v);
      if (run == null) {
        run = <Offset>[Offset(slot * i, yy)];
        previousRuns.add(run);
      } else {
        run.add(Offset(slot * i, yy));
      }
      run.add(Offset(slot * (i + 1), yy));
    }
    // Точки сальдо: линия между соседними известными, `null` — разрыв.
    final markerRuns = <List<Offset>>[];
    List<Offset>? mrun;
    for (var i = 0; i < columns.length; i++) {
      final v = columns[i].marker;
      if (v == null) {
        mrun = null;
        continue;
      }
      final o = Offset(slot * i + slot / 2, y(v));
      if (mrun == null) {
        mrun = <Offset>[o];
        markerRuns.add(mrun);
      } else {
        mrun.add(o);
      }
    }
    return ColumnGeometry._(
      scale: scale,
      size: size,
      slot: slot,
      bar: bar,
      marks: marks,
      labelled: labelled,
      previousRuns: previousRuns,
      markerRuns: markerRuns,
    );
  }

  final ChartScale scale;
  final Size size;

  /// Ширина места под один столбец и ширина самого столбца.
  final double slot;
  final double bar;
  final List<ColumnMark> marks;

  /// Столбцы с числовой подписью.
  final List<int> labelled;

  /// Куски ступенчатой линии прошлого периода (ломаные в координатах
  /// области рисования). Кусок — подряд идущие слоты с ненулевым значением;
  /// `null` — разрыв; ноль — отдельный кусок из двух точек на нуле (без
  /// вертикалей к соседям).
  final List<List<Offset>> previousRuns;

  /// Куски линии сальдо: подряд идущие известные точки (центры точек).
  final List<List<Offset>> markerRuns;

  /// Отрезки линии прошлого периода.
  List<(Offset, Offset)> get previousSegments => _segments(previousRuns);

  /// Отрезки линии сальдо между соседними известными точками.
  List<(Offset, Offset)> get markerSegments => _segments(markerRuns);

  /// Центры всех точек сальдо.
  List<Offset> get markerPoints => <Offset>[for (final r in markerRuns) ...r];

  /// Всё нарисованное, на что нельзя класть подпись числа (координаты
  /// области рисования).
  List<ColumnObstacle> get labelObstacles => <ColumnObstacle>[
    for (final m in marks) ColumnObstacle.rect(m.rect),
    for (final (a, b) in previousSegments) ColumnObstacle.segment(a, b),
    for (final (a, b) in markerSegments) ColumnObstacle.segment(a, b),
    for (final o in markerPoints)
      ColumnObstacle.rect(Rect.fromCircle(center: o, radius: markerRadius)),
  ];

  static List<(Offset, Offset)> _segments(List<List<Offset>> runs) =>
      <(Offset, Offset)>[
        for (final r in runs)
          for (var k = 1; k < r.length; k++)
            if (r[k - 1] != r[k]) (r[k - 1], r[k]),
      ];

  double x(int i) => slot * i + slot / 2;
  double y(num v) => size.height * (1 - scale.frac(v));

  /// Метки столбца [i].
  Iterable<ColumnMark> marksOf(int i) => marks.where((m) => m.column == i);

  /// Столбец под точкой [dx].
  int indexAt(double dx, int count) =>
      count == 0 ? 0 : (dx / slot).floor().clamp(0, count - 1);
}

/// Столбчатый график по времени или по категориям: части стопкой, величины
/// под нулём (возвраты), ступенчатая линия прошлого периода на той же оси,
/// «ещё идёт» и «не загрузилось» штриховкой, подписи только у максимума и
/// последнего столбца, подсказка при наведении, нажатие — расшифровка.
///
/// Мышь: наведение — подсказка, щелчок — расшифровка ([onTap]). Касание:
/// первое касание выбирает столбец и показывает подсказку с действием
/// «Подробнее ›» (оно и открывает расшифровку); касание мимо графика —
/// скрывает. Раньше касание сразу открывало расшифровку, а подсказка
/// требовала долгого нажатия, о котором ничего не говорило.
///
/// Не помещается в ширину (365 дней на телефоне) — прокручивается вбок и
/// открывается на последних датах: самое свежее видно сразу.
class ColumnChart extends StatefulWidget {
  const ColumnChart({
    super.key,
    required this.series,
    this.below = const <ColumnSeries>[],
    required this.columns,
    this.height = 260,
    this.minSlot = 22,
    this.maxBar = 24,
    this.labels = ColumnLabels.selective,
    this.axisFormat = chartAxisCompact,
    this.valueFormat = chartCompact,
    this.previousColor,
    this.markerColor,
    this.tipOf,
    this.onTap,
    this.semanticLabel,
  });

  final List<ColumnSeries> series;

  /// Цвет точек [ColumnDatum.marker] и линии между ними; `null` — точки не
  /// рисуются.
  final Color? markerColor;
  final List<ColumnSeries> below;
  final List<ColumnDatum> columns;
  final double height;

  /// Наименьшая ширина места под столбец; меньше — прокрутка.
  final double minSlot;
  final double maxBar;
  final ColumnLabels labels;
  final String Function(num v) axisFormat;
  final String Function(num v) valueFormat;

  /// Цвет линии прошлого периода (по умолчанию — палитры).
  final Color? previousColor;

  /// Подсказка столбца.
  final ChartTip? Function(int index)? tipOf;

  /// Нажатие на столбец (расшифровка): щелчок мышью или «Подробнее ›» в
  /// подсказке после касания.
  final void Function(int index)? onTap;

  /// Итог графика одной фразой; `null` — собирается из данных.
  final String? semanticLabel;

  /// Наименьший отступ области рисования сверху (место подписи максимума);
  /// при крупном шрифте — больше, по высоте подписи.
  static const double topPad = 22;

  /// Наименьшая полоса подписей оси X под областью рисования; со второй
  /// строкой ([ColumnDatum.sublabel]) или крупным шрифтом — больше.
  static const double axisBand = 24;

  /// Подпись действия в подсказке после касания.
  static const String moreLabel = 'Подробнее ›';

  /// Делений оси на узком (< 520 px) и широком графике.
  static int maxTicksFor({required bool narrow}) => narrow ? 5 : 7;

  /// Стиль подписей оси — как их рисует график.
  static TextStyle tickStyle(TextStyle base, ChartPalette p, bool narrow) =>
      _Styles.of(base, p, narrow).tick;

  /// Ширина полосы подписей оси слева: самая широкая подпись деления
  /// ([axisFormat]) стилем графика + 8 px.
  ///
  /// ЗАЧЕМ ОТКРЫТО. Подпись карточки отчёта решает, писать ли «листайте
  /// влево», — для этого ей нужна та же ширина оси, что у графика. Раньше
  /// она брала постоянные 34/48 px, а график мерил подписи: у границы
  /// график прокручивался, а подсказки не было.
  static double gutterFor({
    required List<ColumnDatum> columns,
    required bool narrow,
    required TextStyle base,
    required TextScaler scaler,
    String Function(num v) axisFormat = chartAxisCompact,
    TextHeightBehavior? textHeightBehavior,
  }) {
    final (lo, hi) = ColumnGeometry.domainOf(columns);
    return axisGutterFor(
      ticks: columnScale(lo, hi, maxTicks: maxTicksFor(narrow: narrow)).ticks,
      style: base.merge(
        ChartText.body(
          narrow ? 10 : 11,
          color: const Color(0xFF000000),
          tabular: true,
        ),
      ),
      scaler: scaler,
      axisFormat: axisFormat,
      textHeightBehavior: textHeightBehavior,
    );
  }

  @override
  State<ColumnChart> createState() => _ColumnChartState();
}

class _ColumnChartState extends State<ColumnChart> {
  /// Столбец под мышью.
  int? _hover;

  /// Столбец, выбранный касанием: подсказка закреплена и с «Подробнее ›».
  int? _selected;

  /// Прокрутка вбок (сдвиг 0 — правый край): по её сдвигу прячутся подписи
  /// оси, которые край окна резал бы пополам, и подсказка держится в окне.
  ///
  /// Контроллер, а не сдвиг из уведомлений прокрутки: раньше сдвиг
  /// запоминался из ScrollNotification, и когда график переставал
  /// прокручиваться и снова начинал (30 дней → 7 → 30 на «Обзоре», смена
  /// ширины окна), новая прокрутка открывалась на нуле без уведомления, а
  /// проверка края брала старый сдвиг — прятала подпись посреди окна и
  /// показывала обрубок у края. Контроллер всегда отдаёт сдвиг текущей
  /// прокрутки.
  final ScrollController _scroll = ScrollController();

  double get _scrollOffset => _scroll.hasClients ? _scroll.offset : 0.0;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  String _autoSemantics() {
    final cols = widget.columns;
    final unknown = cols.where((c) => c.aboveUnknown).length;
    final labelled = selectiveColumnLabels(cols);
    final parts = <String>['Столбцов: ${cols.length}'];
    for (final i in labelled) {
      parts.add('${cols[i].label}: ${chartMoney(cols[i].aboveKnown)}');
    }
    if (unknown > 0) parts.add('не загрузилось: $unknown');
    return '${parts.join('; ')}. Все значения — в таблице.';
  }

  @override
  Widget build(BuildContext context) {
    final p = ChartPalette.of(context);
    // Стиль подписей — уже слитый с DefaultTextStyle: им же меряем и рисуем.
    // Раньше Text наследовал межстрочный интервал темы (1,43) и её
    // разрядку, а замер — нет: рамки подписей выходили на треть ниже
    // настоящих, и подписи ложились на столбцы и обрезались краем.
    final base = DefaultTextStyle.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    Size measure(String text, TextStyle style) {
      final tp = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: TextDirection.ltr,
        textScaler: scaler,
        textHeightBehavior: base.textHeightBehavior,
        maxLines: 1,
      )..layout();
      final s = Size(tp.width.ceilToDouble() + 1, tp.height);
      tp.dispose();
      return s;
    }

    return Semantics(
      container: true,
      label: widget.semanticLabel ?? _autoSemantics(),
      child: ExcludeSemantics(
        child: TapRegion(
          // Касание мимо графика скрывает закреплённую подсказку.
          onTapOutside: (_) {
            if (_selected != null) setState(() => _selected = null);
          },
          child: LayoutBuilder(
            builder: (context, c) {
              final narrow = c.maxWidth < 520;
              final styles = _Styles.of(base.style, p, narrow);
              final cols = widget.columns;
              final n = cols.length;
              // Отступ сверху — под подпись максимума ЭТИМ стилем.
              final valueH = measure('0', styles.value).height;
              final top = math.max(ColumnChart.topPad, valueH + 5);
              final tickH = measure('0', styles.tick).height;
              final hasSub = cols.any((d) => d.sublabel != null);
              final subH = hasSub ? measure('0', styles.sub).height : 0.0;
              final band =
                  math.max(ColumnChart.axisBand, 6 + tickH + 2) +
                  (hasSub ? subH + 1 : 0);
              final plotH = math.max(40.0, widget.height - top - band);
              // Ширина подписей оси — по самой широкой из них. Раньше 34 px
              // на телефоне: «−140 тыс» не помещалась и вылезала в область
              // рисования поверх первого столбца и линии сальдо.
              final maxTicks = narrow ? 5 : 7;
              final axisW = ColumnChart.gutterFor(
                columns: cols,
                narrow: narrow,
                base: base.style,
                scaler: scaler,
                axisFormat: widget.axisFormat,
                textHeightBehavior: base.textHeightBehavior,
              );
              final viewW = math.max(0.0, c.maxWidth - axisW);
              final scroll = n * widget.minSlot > viewW;
              // Поле справа под подпись числа последнего столбца (обычно
              // «сегодня»): без него подпись прижималась к краю, ложилась на
              // соседний столбец и поднималась над ним.
              final last = n - 1;
              final lastLabelled =
                  n > 0 &&
                  switch (widget.labels) {
                    ColumnLabels.selective => selectiveColumnLabels(
                      cols,
                    ).contains(last),
                    ColumnLabels.all =>
                      !cols[last].abovePartial && cols[last].aboveKnown > 0,
                    ColumnLabels.none => false,
                  };
              var pad = 0.0;
              if (lastLabelled) {
                final lw = measure(
                  columnValueText(cols[last], widget.valueFormat),
                  styles.value,
                ).width;
                double padFor(double slot) => columnLabelOverhang(
                  labelWidth: lw,
                  slot: slot,
                  maxBar: widget.maxBar,
                );
                if (scroll) {
                  pad = padFor(widget.minSlot);
                } else {
                  pad = padFor(viewW / n);
                  pad = padFor(math.max(1.0, viewW - pad) / n);
                  pad = math.min(pad, viewW / 2);
                }
              }
              final contentW = scroll
                  ? n * widget.minSlot
                  : math.max(0.0, viewW - pad);
              final plotW = contentW + pad;
              final geo = ColumnGeometry.compute(
                columns: cols,
                size: Size(contentW, plotH),
                maxBar: widget.maxBar,
                labels: widget.labels,
                maxTicks: maxTicks,
              );
              final axis = SizedBox(
                width: axisW,
                height: widget.height,
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    for (final t in geo.scale.ticks)
                      Positioned(
                        right: 6,
                        left: 0,
                        top: top + geo.y(t) - tickH / 2,
                        child: Text(
                          widget.axisFormat(t),
                          textAlign: TextAlign.right,
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.visible,
                          style: styles.tick,
                        ),
                      ),
                  ],
                ),
              );
              final plot = SizedBox(
                width: plotW,
                height: widget.height,
                child: _plot(
                  p,
                  styles,
                  geo,
                  plotW,
                  plotH,
                  top,
                  tickH,
                  measure,
                  pad: pad,
                  window: scroll ? viewW : null,
                ),
              );
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  axis,
                  Expanded(
                    child: scroll
                        ? SingleChildScrollView(
                            controller: _scroll,
                            scrollDirection: Axis.horizontal,
                            // reverse: начало прокрутки — правый край, т. е.
                            // самые свежие даты видны сразу.
                            reverse: true,
                            child: plot,
                          )
                        : plot,
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _plot(
    ChartPalette p,
    _Styles styles,
    ColumnGeometry geo,
    double contentW,
    double plotH,
    double top,
    double tickH,
    Size Function(String text, TextStyle style) measure, {
    double pad = 0,
    double? window,
  }) {
    final cols = widget.columns;
    final n = cols.length;
    // Ширина геометрии: правее неё — поле [pad] под подпись последнего
    // столбца, столбцов там нет.
    final geoW = geo.size.width;
    // Подписи по оси X: не чаще, чем помещаются, и ВСЕГДА у последнего
    // столбца — отсчёт от конца. Ширина — замером, со второй строкой.
    var widestX = 0.0;
    for (final d in cols) {
      widestX = math.max(widestX, measure(d.label, styles.tick).width);
      final s = d.sublabel;
      if (s != null) widestX = math.max(widestX, measure(s, styles.sub).width);
    }
    // До 8 столбцов (корзины возраста долга, дни недели) подписи НЕ
    // прореживаются: снимок телефона показал, что у четырёх корзин
    // пропадали «0–30 дней» и «14 пациентов» — корзину было не узнать.
    // Каждая подпись — в ширине своего места, длинная сокращается
    // многоточием (полностью — в подсказке и таблице).
    final few = n <= 8;
    final labelW = widestX + 10;
    final every = few
        ? 1
        : math.max(1, (labelW / math.max(geo.slot, 1)).ceil());
    final overflow = few ? TextOverflow.ellipsis : TextOverflow.clip;
    // (подпись, левый и правый край её ТЕКСТА в координатах области).
    final xLabels = <(Widget, double, double)>[];
    for (var i = 0; i < n; i++) {
      if ((n - 1 - i) % every != 0) continue;
      final w = few ? math.max(1.0, geo.slot - 2) : math.max(labelW, geo.slot);
      final left = (geo.x(i) - w / 2)
          .clamp(0.0, math.max(0.0, geoW + pad - w))
          .toDouble();
      var tw = measure(cols[i].label, styles.tick).width;
      final sub = cols[i].sublabel;
      if (sub != null) tw = math.max(tw, measure(sub, styles.sub).width);
      tw = math.min(tw, w);
      final inkL = left + (w - tw) / 2;
      xLabels.add((
        Positioned(
          left: left,
          width: w,
          top: top + plotH + 6,
          child: Text(
            cols[i].label,
            textAlign: TextAlign.center,
            maxLines: 1,
            softWrap: false,
            overflow: overflow,
            style: styles.tick,
          ),
        ),
        inkL,
        inkL + tw,
      ));
      if (sub != null) {
        xLabels.add((
          Positioned(
            left: left,
            width: w,
            top: top + plotH + 6 + tickH + 1,
            child: Text(
              sub,
              textAlign: TextAlign.center,
              maxLines: 1,
              softWrap: false,
              overflow: overflow,
              style: styles.sub,
            ),
          ),
          inkL,
          inkL + tw,
        ));
      }
    }
    // Прокрутка: подпись, которую край окна резал бы пополам, не
    // показывается. Раньше график открывался прокрученным в конец, и первая
    // видимая подпись читалась обрубком — «1.11» вместо «21.11», «11»
    // вместо «19.11». Окно — [contentW − window − сдвиг, contentW − сдвиг]
    // (прокрутка развёрнута: сдвиг 0 — правый край).
    final Widget axisLabels = window == null
        ? Stack(
            clipBehavior: Clip.none,
            children: [for (final l in xLabels) l.$1],
          )
        : ListenableBuilder(
            listenable: _scroll,
            builder: (context, _) {
              final visR = contentW - _scrollOffset;
              final visL = visR - window;
              bool cut(double a, double b, double edge) =>
                  a < edge - 0.5 && b > edge + 0.5;
              return Stack(
                clipBehavior: Clip.none,
                children: [
                  for (final l in xLabels)
                    if (!cut(l.$2, l.$3, visL) && !cut(l.$2, l.$3, visR)) l.$1,
                ],
              );
            },
          );
    // «—» над неизвестным столбцом — тоже препятствие подписей чисел.
    final dashSize = measure('—', styles.dash);
    final dashes = <Rect>[
      for (var i = 0; i < n; i++)
        if (cols[i].aboveUnknown)
          Rect.fromLTWH(
            geo.x(i) - math.max(12, dashSize.width / 2),
            top + geo.y(0) - ColumnGeometry.stubHeight - dashSize.height - 1,
            math.max(24, dashSize.width),
            dashSize.height,
          ),
    ];
    final labels = placeColumnValueLabels(
      geo: geo,
      columns: cols,
      format: widget.valueFormat,
      measure: (t) => measure(t, styles.value),
      top: top,
      extra: <ColumnObstacle>[for (final r in dashes) ColumnObstacle.rect(r)],
      overhangRight: pad,
    );
    final selected = _selected != null && _selected! < n ? _selected : null;
    final active = selected ?? (_hover != null && _hover! < n ? _hover : null);
    final tip = active == null ? null : widget.tipOf?.call(active);
    final pinned = selected != null && active == selected;
    const tipW = 230.0;
    void open(int i) {
      setState(() => _selected = null);
      widget.onTap?.call(i);
    }

    return Stack(
      clipBehavior: Clip.none,
      children: [
        if (active != null)
          Positioned(
            left: geo.slot * active,
            width: geo.slot,
            top: top,
            height: plotH,
            child: ColoredBox(
              color: p.grid.withValues(alpha: p.dark ? 0.6 : 0.8),
            ),
          ),
        Positioned.fill(
          child: CustomPaint(
            painter: ColumnChartPainter(
              geo: geo,
              columns: cols,
              above: widget.series,
              below: widget.below,
              palette: p,
              previous: widget.previousColor ?? p.previous,
              marker: widget.markerColor,
              top: top,
            ),
          ),
        ),
        for (final l in labels)
          Positioned(
            left: l.rect.left,
            top: l.rect.top,
            width: l.rect.width,
            child: Text(
              l.text,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.visible,
              style: styles.value,
            ),
          ),
        for (final r in dashes)
          Positioned(
            left: r.left,
            width: r.width,
            top: r.top,
            child: Text('—', textAlign: TextAlign.center, style: styles.dash),
          ),
        Positioned.fill(child: axisLabels),
        Positioned.fill(
          child: MouseRegion(
            cursor: widget.onTap != null
                ? SystemMouseCursors.click
                : MouseCursor.defer,
            onHover: (e) {
              final i = geo.indexAt(e.localPosition.dx, n);
              if (i != _hover) setState(() => _hover = i);
            },
            onExit: (_) => setState(() => _hover = null),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: (d) {
                if (n == 0) return;
                final i = geo.indexAt(d.localPosition.dx, n);
                final mouse =
                    d.kind == PointerDeviceKind.mouse ||
                    d.kind == PointerDeviceKind.trackpad;
                if (mouse) {
                  // Мышь: подсказка уже видна при наведении — щелчок
                  // открывает расшифровку.
                  if (widget.onTap != null) {
                    widget.onTap!(i);
                  } else {
                    setState(() => _hover = _hover == i ? null : i);
                  }
                  return;
                }
                // Касание без подсказки — показывать нечего: сразу
                // расшифровка.
                if (widget.tipOf == null) {
                  widget.onTap?.call(i);
                  return;
                }
                setState(() => _selected = _selected == i ? null : i);
              },
              onLongPressStart: (d) {
                if (n == 0) return;
                setState(() => _selected = geo.indexAt(d.localPosition.dx, n));
              },
            ),
          ),
        ),
        // Подсказка — в видимом окне прокрутки, а закреплённая касанием — не
        // ниже графика: «Подробнее ›» должно быть видно и нажимаемо (см.
        // chartTooltipLayer и ChartTooltipBox.maxHeight).
        if (tip != null && active != null)
          chartTooltipLayer(
            x: geo.x(active),
            contentW: contentW,
            tipW: tipW,
            window: window,
            scroll: _scroll,
            builder: (w) => pinned && widget.onTap != null
                ? Align(
                    alignment: Alignment.topCenter,
                    child: ChartTooltipBox(
                      tip: tip,
                      maxWidth: w,
                      maxHeight: widget.height,
                      actionLabel: ColumnChart.moreLabel,
                      onAction: () => open(active),
                    ),
                  )
                : IgnorePointer(
                    child: Align(
                      alignment: Alignment.topCenter,
                      child: ChartTooltipBox(tip: tip, maxWidth: w),
                    ),
                  ),
          ),
      ],
    );
  }
}

/// Стили подписей графика, слитые со стилем по умолчанию (межстрочный
/// интервал и разрядка темы входят в замер).
class _Styles {
  const _Styles(this.tick, this.sub, this.value, this.dash);

  factory _Styles.of(TextStyle base, ChartPalette p, bool narrow) => _Styles(
    base.merge(ChartText.body(narrow ? 10 : 11, color: p.sub, tabular: true)),
    base.merge(ChartText.body(narrow ? 9.5 : 10.5, color: p.muted)),
    base.merge(
      ChartText.body(
        narrow ? 10.5 : 11,
        color: p.ink,
        weight: FontWeight.w700,
        tabular: true,
      ),
    ),
    base.merge(ChartText.body(11, color: p.sub, weight: FontWeight.w700)),
  );

  final TextStyle tick;
  final TextStyle sub;
  final TextStyle value;
  final TextStyle dash;
}

/// Рисует [ColumnGeometry]: сетку, части столбцов, ноль, ступенчатую линию
/// прошлого периода и точки сальдо. Открыт, чтобы тест брал ту самую
/// геометрию, по которой нарисован график ([geo], [top]).
class ColumnChartPainter extends CustomPainter {
  ColumnChartPainter({
    required this.geo,
    required this.columns,
    required this.above,
    required this.below,
    required this.palette,
    required this.previous,
    required this.top,
    this.marker,
  });

  final ColumnGeometry geo;
  final List<ColumnDatum> columns;
  final List<ColumnSeries> above;
  final List<ColumnSeries> below;
  final ChartPalette palette;
  final Color previous;
  final Color? marker;

  /// Сдвиг области рисования сверху (место подписи максимума).
  final double top;

  @override
  void paint(Canvas canvas, Size size) {
    final p = palette;
    canvas.save();
    canvas.translate(0, top);
    final w = geo.size.width;
    // Сетка — тонкие сплошные линии; ноль — темнее.
    for (final t in geo.scale.ticks) {
      if (t == 0) continue;
      final y = geo.y(t).roundToDouble() + 0.5;
      canvas.drawLine(
        Offset(0, y),
        Offset(w, y),
        Paint()
          ..color = p.grid
          ..strokeWidth = 1,
      );
    }
    for (final m in geo.marks) {
      final list = m.below ? below : above;
      final series = m.series < 0 || list.isEmpty
          ? null
          : list[m.series % list.length];
      final color = series?.color ?? p.unknownStripe;
      final r = math.min(4.0, math.min(m.rect.width / 2, m.rect.height));
      final radius = Radius.circular(r);
      final rrect = switch (m.kind) {
        ColumnMarkKind.unknown => RRect.fromRectAndRadius(
          m.rect,
          const Radius.circular(3),
        ),
        _ =>
          m.roundEnd
              ? (m.below
                    ? RRect.fromRectAndCorners(
                        m.rect,
                        bottomLeft: radius,
                        bottomRight: radius,
                      )
                    : RRect.fromRectAndCorners(
                        m.rect,
                        topLeft: radius,
                        topRight: radius,
                      ))
              : RRect.fromRectAndRadius(m.rect, Radius.zero),
      };
      // Перемещение — своя серая штриховка «моста» и при «ещё идёт»: это
      // не доход и не расход, а «ещё идёт» видно по остальным частям.
      if (m.kind != ColumnMarkKind.unknown &&
          series?.style == ColumnSeriesStyle.move) {
        paintMoveHatch(canvas, rrect, p);
        continue;
      }
      switch (m.kind) {
        case ColumnMarkKind.solid:
          canvas.drawRRect(rrect, Paint()..color = color);
        case ColumnMarkKind.running:
          paintHatch(
            canvas,
            rrect,
            background: p.runningTint(color),
            stripe: color,
          );
        case ColumnMarkKind.unknown:
          paintUnknownHatch(canvas, rrect, p);
      }
    }
    // Ноль — поверх оснований столбцов.
    final zy = geo.y(0).roundToDouble() + 0.5;
    canvas.drawLine(
      Offset(0, zy),
      Offset(w, zy),
      Paint()
        ..color = p.zero
        ..strokeWidth = 1,
    );
    // Прошлый период — ступенчатая линия на той же оси, с разрывами на нуле
    // и `null` ([ColumnGeometry.previousRuns]).
    final line = Paint()
      ..color = previous
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round;
    // Подложка цвета фона (по 1 px с каждой стороны линии): серая линия
    // прошлого периода и светлые ступени стопки (оплаты долгов, счета)
    // различаются хуже порога, а утверждённые цвета не меняются. Раньше
    // линия шла прямо по заливке и на светлой части столбца терялась.
    final halo = Paint()
      ..color = p.surface
      ..strokeWidth = 4
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round;
    for (final run in geo.previousRuns) {
      canvas.drawPath(_path(run), halo);
    }
    for (final run in geo.previousRuns) {
      canvas.drawPath(_path(run), line);
    }
    // Точки на той же оси (сальдо дня): линия 2 px между соседними
    // известными, точка 8 px с кольцом цвета фона — видна поверх столбца.
    final mc = marker;
    if (mc != null) {
      final stroke = Paint()
        ..color = mc
        ..strokeWidth = 2
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round;
      for (final run in geo.markerRuns) {
        if (run.length > 1) canvas.drawPath(_path(run), stroke);
      }
      for (final o in geo.markerPoints) {
        canvas.drawCircle(
          o,
          ColumnGeometry.markerRadius,
          Paint()..color = p.surface,
        );
        canvas.drawCircle(o, 4, Paint()..color = mc);
      }
    }
    canvas.restore();
  }

  static Path _path(List<Offset> pts) {
    final path = Path()..moveTo(pts.first.dx, pts.first.dy);
    for (final o in pts.skip(1)) {
      path.lineTo(o.dx, o.dy);
    }
    return path;
  }

  @override
  bool shouldRepaint(ColumnChartPainter old) =>
      old.geo != geo ||
      old.columns != columns ||
      old.above != above ||
      old.below != below ||
      old.palette != palette ||
      old.previous != previous ||
      old.marker != marker ||
      old.top != top;
}
