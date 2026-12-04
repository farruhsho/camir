import '../../fibroscan/domain/fibroscan_record.dart';
import 'analysis_record.dart';
import 'analysis_result_view.dart' show withoutUnapprovedNorms;

/// Точка на графике динамики показателя.
class TrendPoint {
  const TrendPoint({required this.dateIso, required this.value, this.flag});

  /// День наблюдения `YYYY-MM-DD` (ISO сортируется хронологически).
  final String dateIso;
  final num value;

  /// Флаг отклонения на момент выпуска (для панельных значений) — по нему
  /// точка подсвечивается на графике.
  final String? flag;
}

/// Ряд наблюдений одного показателя у одного пациента.
///
/// Зачем. Для хронического пациента с гепатитом главный клинический артефакт
/// визита — ДИНАМИКА: как менялась жёсткость печени (LSM), вирусная нагрузка
/// (ПЦР) и трансаминазы за годы наблюдения. Сейчас врач собирает её глазами по
/// плоскому списку записей. При этом всё для графика уже есть: индексы
/// `(clinic_id, patient_id)` созданы, `listForPatient` реализован в обоих
/// репозиториях, `fl_chart` в зависимостях.
class TrendSeries {
  const TrendSeries({
    required this.code,
    required this.name,
    this.unit,
    required this.points,
  });

  /// Код показателя: код компонента панели (`ALT`, `PLT`), либо служебные
  /// `LSM`/`CAP` для фиброскана, либо название одиночного вида анализа.
  final String code;
  final String name;
  final String? unit;

  /// Точки в хронологическом порядке (старые → новые).
  final List<TrendPoint> points;

  bool get isEmpty => points.isEmpty;

  /// Достаточно ли точек, чтобы говорить о динамике (минимум две).
  bool get hasDynamics => points.length >= 2;

  TrendPoint? get last => points.isEmpty ? null : points.last;
  TrendPoint? get previous =>
      points.length < 2 ? null : points[points.length - 2];

  num get minValue =>
      points.map((p) => p.value).reduce((a, b) => a < b ? a : b);
  num get maxValue =>
      points.map((p) => p.value).reduce((a, b) => a > b ? a : b);

  /// Изменение относительно предыдущего измерения (`null`, если его нет).
  num? get delta {
    final l = last, p = previous;
    if (l == null || p == null) return null;
    return l.value - p.value;
  }

  /// Изменение в процентах (`null`, если предыдущее значение нулевое —
  /// делить нельзя, а «+∞%» не информативно).
  double? get deltaPercent {
    final d = delta;
    final p = previous;
    if (d == null || p == null || p.value == 0) return null;
    return d.toDouble() / p.value.toDouble() * 100;
  }

  /// Подпись изменения: «+2.3 кПа (+18%)», «без изменений», либо пусто.
  String get deltaLabel {
    final d = delta;
    if (d == null) return '';
    if (d == 0) return 'без изменений';
    final sign = d > 0 ? '+' : '−';
    final abs = d.abs();
    final num rounded = abs is int ? abs : double.parse(abs.toStringAsFixed(2));
    final pct = deltaPercent;
    final pctPart = pct == null
        ? ''
        : ' ($sign${pct.abs().toStringAsFixed(0)}%)';
    return '$sign$rounded${unit == null ? '' : ' $unit'}$pctPart';
  }
}

/// Служебные коды рядов фиброскана (в панелях таких показателей нет).
const String kTrendLsm = 'LSM';
const String kTrendCap = 'CAP';

/// Собирает ряды динамики из записей анализов и фиброскана одного пациента.
///
/// Источники значений:
///  * панельные результаты — по коду показателя (`ALT`, `PLT`, `AST`…);
///  * одиночные количественные анализы — по НАЗВАНИЮ вида, если результат
///    разбирается в число (так подхватываются исторические записи, где
///    результат хранился строкой);
///  * фиброскан — LSM и CAP.
///
/// Ряды с одной точкой сохраняются: одна точка — это ещё не динамика, но
/// показать «последнее значение» полезно, а решение о показе принимает UI.
///
/// [labWorkflow] — у клиники сессии «Лабораторный процесс». Обязательный, а
/// не со значением по умолчанию: запись без утверждённых норм
/// (`analysisNormsUnapproved`) красит точки и подпись «Последнее: … · выше
/// нормы» по флагам, поставленным по ЧЕРНОВЫМ нормам справочника. Экран,
/// журнал, печать и сводка карты их снимали, а график — нет: правило было
/// одно, но этого потребителя забыли. Теперь точка такой записи без флага
/// (значение остаётся — динамику числа это не меняет).
List<TrendSeries> buildTrendSeries({
  required List<AnalysisRecord> analyses,
  required List<FibroscanRecord> fibroscans,
  required bool labWorkflow,
}) {
  final buckets =
      <String, ({String name, String? unit, List<TrendPoint> pts})>{};

  void add(
    String code,
    String name,
    String? unit,
    String dateIso,
    num value, {
    String? flag,
  }) {
    final b = buckets.putIfAbsent(
      code,
      () => (name: name, unit: unit, pts: <TrendPoint>[]),
    );
    b.pts.add(TrendPoint(dateIso: dateIso, value: value, flag: flag));
  }

  for (final rec in analyses) {
    // Погашенная запись в график не идёт. Она заведена по ошибке, и точка на
    // кривой АЛТ, за которой стоит чужой или задвоенный результат, опаснее
    // отсутствия точки: по динамике решают, работает ли терапия.
    // Заменённая редакцией (фаза 4) — так же: её значение признано
    // ошибочным, на кривой стоит точка исправленной редакции.
    if (rec.outOfUse) continue;
    // Не утверждённый результат лаборатории — тоже (ревью фазы 3): по
    // кривой решают, работает ли терапия, а черновик никто не проверял.
    if (rec.unapprovedLabResult) continue;
    // Без утверждённых норм — без флагов (то же правило, что у журнала).
    final r = withoutUnapprovedNorms(rec, labWorkflow: labWorkflow);
    if (r.isPanel) {
      for (final v in r.results) {
        final val = v.value;
        if (val == null) continue;
        // «<0,10» — порог прибора, а не измерение (как «< 20» у строкового
        // результата ниже): точка на кривой изображала бы значение, которого
        // никто не мерил.
        if (v.qualifier != null) continue;
        add(v.code, v.name, v.unit, r.date, val, flag: v.flag);
      }
      continue;
    }
    // Исторические записи: результат строкой. Берём только то, что честно
    // разбирается в число — «положительно» и «ожидается» точками не станут.
    final parsed = _parseNumeric(r.result);
    if (parsed != null) {
      // Снимок одиночного результата (клиника с «Лабораторным процессом»)
      // несёт флаг утверждённой нормы — точка красится по нему. У старых
      // записей снимка нет, и точка, как раньше, без флага.
      add(
        r.analysisType,
        r.analysisType,
        null,
        r.date,
        parsed,
        flag: r.resultValue?.flag,
      );
    }
  }

  for (final f in fibroscans) {
    if (f.voided) continue;
    if (f.lsm != null) {
      add(kTrendLsm, 'Жёсткость печени (LSM)', 'кПа', f.date, f.lsm!);
    }
    if (f.cap != null) {
      add(kTrendCap, 'Стеатоз (CAP)', 'дБ/м', f.date, f.cap!);
    }
  }

  final out = <TrendSeries>[];
  for (final e in buckets.entries) {
    final pts = e.value.pts..sort((a, b) => a.dateIso.compareTo(b.dateIso));
    out.add(
      TrendSeries(
        code: e.key,
        name: e.value.name,
        unit: e.value.unit,
        points: pts,
      ),
    );
  }

  // Профильные показатели центра — первыми: врач-гепатолог смотрит на LSM и
  // трансаминазы, а не на базофилы.
  const priority = <String>[
    kTrendLsm,
    kTrendCap,
    'ALT',
    'AST',
    'PLT',
    'TBIL',
    'ALB',
  ];
  out.sort((a, b) {
    final ia = priority.indexOf(a.code);
    final ib = priority.indexOf(b.code);
    final ra = ia < 0 ? priority.length : ia;
    final rb = ib < 0 ? priority.length : ib;
    if (ra != rb) return ra.compareTo(rb);
    return a.name.compareTo(b.name);
  });
  return out;
}

/// Разбирает число из свободного текста результата: «12,5», «12.5 Ед/л»,
/// «< 20» → 20 не берём (это не измерение, а порог обнаружения — в динамике
/// такая точка врала бы). Возвращает `null`, если числа нет.
num? _parseNumeric(String? raw) {
  final t = raw?.trim();
  if (t == null || t.isEmpty) return null;
  // Значения ниже порога обнаружения («< 20 МЕ/мл» в ПЦР) — не измерение.
  if (t.startsWith('<') || t.startsWith('>')) return null;
  final m = RegExp(r'^-?\d+(?:[.,]\d+)?').firstMatch(t.replaceAll(' ', ''));
  if (m == null) return null;
  return num.tryParse(m.group(0)!.replaceAll(',', '.'));
}
