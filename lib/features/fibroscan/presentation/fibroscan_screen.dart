import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/pdf/document_number.dart';
import '../../../core/pdf/pdf_brand.dart';
import '../../../core/export/xlsx_export.dart';
import '../../../core/navigation/patient_intents.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/input_formatters.dart';
import '../../../core/widgets/reason_dialog.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/confirm_dialog.dart';
import '../../../core/widgets/patient_search.dart';
import '../../../core/widgets/detail_sheet.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../access_log/data/access_log_repository.dart';
import '../../access_log/domain/access_log_entry.dart';
import '../../staff/data/staff_media_repository.dart';
import '../../fibroscan_refs/data/fibroscan_refs_repository.dart';
import '../../fibroscan_refs/domain/fibro_ref.dart';
import '../../auth/application/auth_controller.dart';
import '../../patients/data/patients_repository.dart';
import '../../patients/domain/patient.dart';
import '../../followup/data/followup_repository.dart';
import '../data/fibroscan_repository.dart';
import '../domain/fibroscan_record.dart';
import 'fibroscan_journal_pdf.dart';
import 'fibroscan_pdf.dart';

/// Исследования БЕЗ КАРТЫ за окно «Наблюдения» — для фильтра «Только без
/// карты».
///
/// Окно то же, что у recall-листа ([kFollowUpLookbackMonths]): ровно эти
/// записи «Наблюдение» называет не учтёнными в контроле и отправляет сюда
/// привязывать. autoDispose — читается только пока фильтр включён.
final _unlinkedFibroscansProvider =
    FutureProvider.autoDispose<FibroscanRecordList>((ref) {
      final now = DateTime.now();
      final range = DateRange(
        DateTime(now.year, now.month - kFollowUpLookbackMonths, now.day),
        now,
      );
      return ref
          .watch(fibroscanRepositoryProvider)
          .listUnlinked(range.fromIso, range.toIso);
    });

/// Период журнального отчёта по фиброскану (app-bar «Отчёт / Экспорт»).
/// По умолчанию — [today] (сегодня).
enum _JournalPeriod {
  today('Сегодня', 0),
  week('За 7 дней', 6),
  month('За 30 дней', 29);

  const _JournalPeriod(this.label, this.daysBack);

  /// Человекочитаемая метка для меню и шапки PDF.
  final String label;

  /// На сколько дней назад от сегодня начинается период (включительно):
  /// 0 — только сегодня, 6 — окно из 7 дней, 29 — окно из 30 дней.
  final int daysBack;
}

/// Журнал исследований на фиброскане: список записей + форма записи
/// (ФИО · год рождения · дата · диагноз из справочника из 6). Пациента можно
/// выбрать из картотеки (поиск как на «Анализах» / ресепшене) — тогда запись
/// привязывается к карте по `patient_id`; либо ввести данные вручную (разовая
/// запись без карты). Существующие записи можно править и удалять.
class FibroscanScreen extends ConsumerStatefulWidget {
  const FibroscanScreen({super.key});

  @override
  ConsumerState<FibroscanScreen> createState() => _FibroscanScreenState();
}

class _FibroscanScreenState extends ConsumerState<FibroscanScreen> {
  final _fullName = TextEditingController();
  final _birthYear = TextEditingController();
  final _date = TextEditingController();
  final _lsm = TextEditingController();
  final _cap = TextEditingController();
  final _iqrMed = TextEditingController();
  final _validMeasurements = TextEditingController();
  String? _diagnosis;
  bool _busy = false;

  // Карта пациента, переданного с Регистратуры, ещё грузится (см.
  // [_applyPrefill]) — кнопка поиска показывает это и не даёт выбрать
  // другого пациента поверх.
  bool _searching = false;

  // Ссылка на карту пациента, если запись создаётся по выбранному пациенту.
  // При ручном вводе остаётся null.
  String? _patientId;

  /// Год рождения пришёл из карты (а не пуст в ней). Пока пациент выбран из
  /// картотеки, ФИО и такой год только для чтения — см. поля формы.
  bool _birthYearFromCard = false;

  /// Журнал показывает только записи без карты за окно «Наблюдения», а не
  /// последние [kFibroscanJournalLimit]. Иначе разовая запись старше окна
  /// журнала была недостижима: ни найти, ни привязать к карте.
  bool _onlyUnlinked = false;

  // id редактируемой записи (null — режим создания новой).
  String? _editingId;

  /// Запись, открытая на правку, — чтобы при сохранении понять, менялось ли
  /// само измерение и нужно ли пересчитывать снимок заключения.
  FibroscanRecord? _editingRecord;

  @override
  void initState() {
    super.initState();
    // Предзаполняем дату сегодняшним числом — обычно запись вносят в день
    // исследования.
    _date.text = _formatDate(DateTime.now());
    // Микрозадача: в initState менять провайдер нельзя (идёт построение
    // дерева), а прочитать намерение нужно до того, как лаборант начнёт ввод.
    Future.microtask(_applyPrefill);
  }

  /// Пациент, переданный с Регистратуры после оплаты приёма с направлением
  /// на фиброскан. Раньше кассира уводили сюда автоматически, а пациента на
  /// этом экране приходилось искать заново по ФИО. Намерение читаем ОДИН раз
  /// и сразу обнуляем — иначе повторный заход в раздел подставил бы
  /// вчерашнего пациента в новую запись.
  Future<void> _applyPrefill() async {
    if (!mounted) return;
    final id = ref.read(fibroscanPrefillProvider);
    if (id == null || id.isEmpty) return;
    ref.read(fibroscanPrefillProvider.notifier).state = null;
    setState(() => _searching = true);
    try {
      final p = await ref.read(patientsRepositoryProvider).byId(id);
      if (!mounted) return;
      // byId для отсутствующей или чужой карты отдаёт пустую карту с одним id:
      // подставить её — значит привязать запись к пустому месту без ФИО.
      if (p.fullName.isEmpty) {
        _snack(
          'Карта пациента не найдена — выберите пациента вручную',
          error: true,
        );
        return;
      }
      if (_patientId == p.id) return;
      // Пока карта грузилась, лаборант мог открыть запись на правку, сам
      // выбрать пациента или вписать ФИО вручную — его ввод важнее подсказки.
      // Раньше ручное ФИО не проверялось: намерение, пришедшее на уже
      // открытый экран (см. ref.listen в build), перетёрло бы начатую запись.
      // Молча не отказываем: кассир ждёт, что пациент подставится.
      if (_editingId != null ||
          _patientId != null ||
          _fullName.text.trim().isNotEmpty) {
        _snack(
          '${p.fullName} не подставлен: в форме уже начата другая запись. '
          'Сохраните или очистите её и найдите пациента в поиске.',
          error: true,
        );
        return;
      }
      _selectPatient(p);
    } catch (e) {
      if (mounted) _snack(friendlyError(e), error: true);
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  @override
  void dispose() {
    _fullName.dispose();
    _birthYear.dispose();
    _date.dispose();
    _lsm.dispose();
    _cap.dispose();
    _iqrMed.dispose();
    _validMeasurements.dispose();
    super.dispose();
  }

  // ── Дата ─────────────────────────────────────────────────────────────────

  static String _two(int v) => v.toString().padLeft(2, '0');
  static String _formatDate(DateTime d) =>
      '${_two(d.day)}.${_two(d.month)}.${d.year}';

  /// Проверяет формат ДД.ММ.ГГГГ и возвращает дату (или null, если некорректно).
  static DateTime? _parseDate(String raw) {
    final m = RegExp(r'^(\d{2})\.(\d{2})\.(\d{4})$').firstMatch(raw.trim());
    if (m == null) return null;
    final day = int.parse(m.group(1)!);
    final month = int.parse(m.group(2)!);
    final year = int.parse(m.group(3)!);
    if (month < 1 || month > 12 || day < 1 || day > 31) return null;
    final d = DateTime(year, month, day);
    // Отсекаем «переехавшие» даты (например, 31.02) — DateTime их нормализует.
    if (d.day != day || d.month != month || d.year != year) return null;
    return d;
  }

  /// [DateTime] → ISO `YYYY-MM-DD` (формат хранения во всех коллекциях).
  static String _iso(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${_two(d.month)}-${_two(d.day)}';

  /// ISO-дата записи (`YYYY-MM-DD…`) → отображение `ДД.ММ.ГГГГ`; иначе как есть
  /// (совместимость со старыми записями, где дата была ДД.ММ.ГГГГ).
  static String _displayDate(String raw) {
    final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(raw);
    if (m == null) return raw;
    return '${m.group(3)}.${m.group(2)}.${m.group(1)}';
  }

  /// [DateTime] → `ДД.ММ.ГГГГ ЧЧ:ММ` (для «Создано» в детальном просмотре).
  static String _displayDateTime(DateTime d) =>
      '${_two(d.day)}.${_two(d.month)}.${d.year} '
      '${_two(d.hour)}:${_two(d.minute)}';

  // ── LSM / CAP ──────────────────────────────────────────────────────────────

  /// Необязательное число из ввода (десятичный разделитель — точка или запятая).
  /// Пустой ввод → `null`; нечисловой ввод → `null` (валидатор в [_submit]
  /// отличает пустое поле от мусора по непустому тексту).
  static num? _parseNum(String raw) {
    final t = raw.trim().replaceAll(',', '.');
    if (t.isEmpty) return null;
    return num.tryParse(t);
  }

  /// Число без лишнего `.0`: `8.0`→`8`, `8.2`→`8.2`.
  static String _numStr(num v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toString();

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final first = DateTime(now.year - 5);
    final last = DateTime(now.year + 1);
    // Клампим начальную дату в диапазон [first, last]: у старой записи дата
    // может быть раньше first, иначе showDatePicker падает по ассерту.
    var initial = _parseDate(_date.text) ?? now;
    if (initial.isBefore(first)) initial = first;
    if (initial.isAfter(last)) initial = last;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: first,
      lastDate: last,
      helpText: 'Дата исследования',
    );
    if (picked != null) setState(() => _date.text = _formatDate(picked));
  }

  // ── Поиск пациента ─────────────────────────────────────────────────────────

  /// Поиск пациента — общее окно картотеки ([pickPatient]).
  ///
  /// РАНЬШЕ здесь было своё поле поверх `PatientsRepository.list(q:)`: оно
  /// видело только 2000 последних карт, искало подстроку без нормализации
  /// («Омурбеков» не находил «Өмүрбеков», «0700 12 34 56» — «+996700123456»),
  /// молча резало совпадения до восьми, а пустой ответ и сбой связи не
  /// показывало никак. Лаборант решал, что пациента нет, вписывал ФИО
  /// вручную — и исследование уходило мимо карты и контроля наблюдения.
  /// Общее окно ищет по индексу всей картотеки и различает «не найдено»,
  /// «нет связи», «показаны не все» и «проверены не все».
  Future<void> _pickFromCard() async {
    final p = await pickPatient(context);
    if (p == null || !mounted) return;
    _selectPatient(p);
  }

  void _selectPatient(Patient p) {
    setState(() {
      _patientId = p.id;
      _fullName.text = p.fullName;
      _birthYear.text = p.birthYear > 0 ? p.birthYear.toString() : '';
      _birthYearFromCard = p.birthYear > 0;
    });
  }

  void _clearPatient() {
    setState(() {
      _patientId = null;
      _fullName.clear();
      _birthYear.clear();
      _birthYearFromCard = false;
    });
  }

  // ── Редактирование / удаление ────────────────────────────────────────────────

  void _startEdit(FibroscanRecord r) {
    // Снэк «Запись добавлена · Печать заключения» напечатал бы версию из базы,
    // пока в форме уже правят LSM: бланк разошёлся бы с тем, что лаборант
    // видит на экране. На время правки печать — только из журнала.
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    setState(() {
      _editingId = r.id;
      _editingRecord = r;
      _patientId = r.patientId;
      _fullName.text = r.fullName;
      _birthYear.text = r.birthYear > 0 ? r.birthYear.toString() : '';
      // При правке ФИО и год остаются редактируемыми — исправить опечатку:
      // привязка к карте правкой не меняется (см. поля формы).
      _birthYearFromCard = false;
      _date.text = _displayDate(r.date);
      _lsm.text = r.lsm != null ? _numStr(r.lsm!) : '';
      _cap.text = r.cap != null ? _numStr(r.cap!) : '';
      _iqrMed.text = r.iqrMed != null ? _numStr(r.iqrMed!) : '';
      _validMeasurements.text = r.validMeasurements != null
          ? r.validMeasurements.toString()
          : '';
      // Диагноз ставим только если он есть в справочнике (иначе выпадашка
      // упадёт на неизвестном значении из старой записи).
      _diagnosis = kFibroscanDiagnoses.contains(r.diagnosis)
          ? r.diagnosis
          : null;
    });
  }

  void _cancelEdit() {
    setState(() {
      _editingId = null;
      _editingRecord = null;
      _patientId = null;
      _fullName.clear();
      _birthYear.clear();
      _birthYearFromCard = false;
      _lsm.clear();
      _cap.clear();
      _iqrMed.clear();
      _validMeasurements.clear();
      _diagnosis = null;
      _date.text = _formatDate(DateTime.now());
    });
  }

  /// Гашение ошибочной записи. Причина обязательна и уходит в аудит.
  ///
  /// Не удаление: измерение, по которому уже выставили стадию фиброза,
  /// остаётся в карте перечёркнутым, но выбывает из графиков динамики.
  Future<void> _confirmVoid(FibroscanRecord r) async {
    final reason = await askReason(
      context,
      title: 'Погасить запись?',
      message:
          '${r.fullName} · ${_displayDate(r.date)} · ${r.diagnosis}. Запись '
          'останется в журнале перечёркнутой, но перестанет учитываться в '
          'графиках динамики. Причина попадёт в журнал.',
      confirmText: 'Погасить',
    );
    if (reason == null || !mounted) return;
    try {
      await ref
          .read(fibroscanRepositoryProvider)
          .voidRecord(
            r.id,
            reason: reason,
            summary: '${r.fullName} · ${_displayDate(r.date)} · ${r.diagnosis}',
          );
      if (!mounted) return;
      // Если погасили запись, которую сейчас редактируем, — выходим из правки:
      // погашенная запись заморожена, сохранить её правила не дадут.
      if (_editingId == r.id) _cancelEdit();
      // Висящий снэк «Запись добавлена · Печать заключения» мог относиться к
      // только что погашенной записи. Печать из него всё равно перечитает
      // запись и откажет, но кнопку, которая заведомо откажет, лучше убрать —
      // и «Запись погашена» не должна ждать в очереди за ней.
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      _snack('Запись погашена');
      _invalidateJournals();
    } catch (e) {
      if (mounted) _snack(friendlyError(e), error: true);
    }
  }

  // ── Печать заключения ────────────────────────────────────────────────────────

  /// Строит и открывает PDF-заключение по записи (превью/печать/сохранение).
  /// [refs] — справочник для стадии фиброза/степени стеатоза и интерпретации.
  Future<void> _printReport(FibroscanRecord r, List<FibroRef> refs) =>
      _reportPrinter()(r, refs);

  /// Печать заключения с зависимостями, снятыми СЕЙЧАС, пока экран жив.
  ///
  /// ЗАЧЕМ. Кнопка «Печать заключения» живёт и в снэке «Запись добавлена», а
  /// снэк принадлежит ScaffoldMessenger и переживает уход с экрана. Если бы
  /// печать читала `ref` в момент нажатия, после перехода в другой раздел
  /// кнопка молча ничего не делала бы — пациент у окна, бланка нет.
  Future<void> Function(FibroscanRecord, List<FibroRef>) _reportPrinter() {
    final me = ref.read(authControllerProvider).user;
    final brand = ref.read(pdfBrandProvider);
    final messenger = ScaffoldMessenger.of(context);
    final errorColor = Theme.of(context).colorScheme.error;
    final accessLog = ref.read(accessLogRepositoryProvider);
    final media = ref.read(staffMediaRepositoryProvider);
    return (r, refs) async {
      // Последний рубеж: кнопок печати у погашенной записи на экране нет, но
      // если путь к печати появится снова, бланк погашенного исследования —
      // по нему назначают терапию — уйти к пациенту не должен.
      if (r.voided) {
        messenger.showSnackBar(
          SnackBar(
            content: const Text(
              'Запись погашена — заключение по ней не выдаётся. '
              'Если нужен бланк, заведите новое исследование.',
            ),
            backgroundColor: errorColor,
          ),
        );
        return;
      }
      try {
        final documentNumber = await issueDocumentNumber(
          FirebaseFirestore.instance,
          kind: 'fibroscan_conclusion',
          entity: 'fibroscan_record',
          entityId: r.id,
          patientName: r.fullName,
        );
        // Факсимиле — из staff_media, иначе из профиля (фаза 5в).
        final facsimile = await media.ownFacsimile(me);
        await printFibroscanReport(
          r,
          refs,
          brand: brand,
          documentNumber: documentNumber,
          specialistName: me?.fullName,
          specialistPosition: me?.position,
          signaturePng: facsimile.png,
        );
        // Журнал доступа (фаза 5в, ТЗ 7): заключение ушло из системы.
        unawaited(
          accessLog.log(
            patientId: r.patientId ?? '',
            action: kAccessPrint,
            objectId: '$kAccessObjFibroscanPrint${documentNumber ?? r.id}',
          ),
        );
      } catch (e) {
        messenger.showSnackBar(
          SnackBar(
            content: Text(friendlyError(e)),
            backgroundColor: errorColor,
          ),
        );
      }
    };
  }

  /// Печать заключения по записи [id], ПЕРЕЧИТАННОЙ из базы в момент нажатия.
  ///
  /// ЗАЧЕМ. Кнопка в снэке «Запись добавлена» раньше печатала объект,
  /// прочитанный сразу после создания. Лаборант записал LSM 82 вместо 8.2,
  /// исправил запись (или погасил её) — и снэк выдавал бланк с номером по
  /// старому снимку: F4 у пациента без фиброза или заключение по погашенному
  /// исследованию. Свежая версия проходит через [_reportPrinter], который
  /// погашенное не печатает. Зависимости сняты сейчас — по той же причине,
  /// что и там: снэк переживает уход с экрана.
  Future<void> Function() _freshReportPrinter(String id, List<FibroRef> refs) {
    final printer = _reportPrinter();
    final repo = ref.read(fibroscanRepositoryProvider);
    final messenger = ScaffoldMessenger.of(context);
    final errorColor = Theme.of(context).colorScheme.error;
    void fail(String message) => messenger.showSnackBar(
      SnackBar(content: Text(message), backgroundColor: errorColor),
    );
    return () async {
      final FibroscanRecord? fresh;
      try {
        fresh = await repo.byId(id);
      } catch (e) {
        fail(friendlyError(e));
        return;
      }
      // Записи нет или она чужой клиники (снэк пережил смену сессии) —
      // печатать нечего, и говорим это словами, а не молчим.
      if (fresh == null) {
        fail(
          'Запись не найдена — заключение не напечатано. '
          'Откройте исследование в журнале.',
        );
        return;
      }
      await printer(fresh, refs);
    };
  }

  // ── Журнальный отчёт за период ───────────────────────────────────────────────

  /// Строит и открывает журнальный PDF (таблица исследований за [period]:
  /// сегодня / 7 дней / 30 дней) с превью/печатью/сохранением. Записи берутся
  /// диапазонным запросом по `date` (без составного индекса). [refs] — для
  /// стадии фиброза / степени стеатоза в колонках таблицы.
  Future<void> _exportJournal(
    _JournalPeriod period,
    List<FibroRef> refs,
  ) async {
    final now = DateTime.now();
    final to = DateTime(now.year, now.month, now.day);
    final from = to.subtract(Duration(days: period.daysBack));
    try {
      final records = await ref
          .read(fibroscanRepositoryProvider)
          .listForPeriod(_iso(from), _iso(to));
      if (!mounted) return;
      // Нечитаемые исследования в журнал не попадают. Раньше они пропадали
      // молча, и бланк выдавал часть за целое — а при пустом остатке
      // говорил «исследований нет», хотя они были.
      final unreadable = records.unreadable;
      if (records.isEmpty) {
        _snack(
          unreadable > 0
              ? 'Исследования за период есть, но прочитать их не удалось '
                    '($unreadable) — журнал не построен. Сообщите '
                    'администратору.'
              : 'За выбранный период (${period.label.toLowerCase()}) '
                    'исследований нет',
          error: unreadable > 0,
        );
        return;
      }
      // Пометка едет в шапку бланка и выгрузки: файл уходит из системы и
      // сверяется уже без экрана.
      final periodLabel = unreadable > 0
          ? '${period.label} — НЕ ПРОЧИТАНО ЗАПИСЕЙ: $unreadable '
                '(в журнал не вошли)'
          : period.label;
      // Пользователь выбирает: печать (PDF → принтер) или выгрузка в Excel.
      final format = await pickExportFormat(context);
      if (format == null || !mounted) return;
      final accessLog = ref.read(accessLogRepositoryProvider);
      if (format == ExportFormat.printPdf) {
        await printFibroscanJournal(
          records: records,
          refs: refs,
          periodLabel: periodLabel,
          from: from,
          to: to,
          brand: ref.read(pdfBrandProvider),
        );
      } else {
        await _exportJournalXlsx(periodLabel, records, refs, from, to);
      }
      // Журнал доступа (фаза 5в, ТЗ 7): журнал фиброскана ушёл из системы —
      // и печатью, и выгрузкой; по записи на каждого пациента, как журнал
      // анализов.
      await accessLog.logExport(
        patientIds: records.map((r) => r.patientId),
        objectId: '$kAccessObjFibroscanJournal${_iso(from)}..${_iso(to)}',
      );
    } catch (e) {
      if (mounted) _snack(friendlyError(e), error: true);
    }
  }

  /// Выгрузка журнала фиброскана в .xlsx. Колонки один-в-один с PDF-журналом
  /// (fibroscan_journal_pdf.dart): Дата · ФИО · Г.р. · Диагноз · LSM (кПа) ·
  /// CAP (дБ/м) · IQR/Med — с производной стадией фиброза (F..) и степенью
  /// стеатоза (S..) в ячейках LSM/CAP.
  Future<void> _exportJournalXlsx(
    String periodLabel,
    List<FibroscanRecord> records,
    List<FibroRef> refs,
    DateTime from,
    DateTime to,
  ) async {
    // Ячейка LSM: «8.2 · F2» (значение + стадия) или «—», если не измерялось.
    String lsmCell(FibroscanRecord r) {
      // У погашенной записи стадию не выводим: «F2» рядом с аннулированным
      // измерением читается как действующий диагноз.
      if (r.voided) return 'погашено';
      final lsm = r.lsm;
      if (lsm == null) return '—';
      // Снимок, сделанный при выдаче, а не трактовка по сегодняшнему
      // справочнику: иначе правка порога переписывает выданные заключения.
      final v = r.stageForDisplay(stageForLsm(lsm, refs));
      if (v.label.isEmpty) return _numStr(lsm);
      // Звёздочка у записей без снимка — стадия выведена по текущим порогам.
      return '${_numStr(lsm)} · ${v.label}${v.fromSnapshot ? '' : ' *'}';
    }

    // Ячейка CAP: «250 · S1» (значение + степень) или «—».
    String capCell(FibroscanRecord r) {
      if (r.voided) return 'погашено';
      final cap = r.cap;
      if (cap == null) return '—';
      final v = r.steatosisForDisplay(gradeForCap(cap, refs));
      if (v.label.isEmpty) return _numStr(cap);
      return '${_numStr(cap)} · ${v.label}${v.fromSnapshot ? '' : ' *'}';
    }

    const headers = <String>[
      'Дата',
      'ФИО',
      'Г.р.',
      'Диагноз',
      'LSM (кПа)',
      'CAP (дБ/м)',
      'IQR/Med',
    ];
    final rows = <List<Object?>>[
      for (final r in records)
        <Object?>[
          _displayDate(r.date),
          r.fullName,
          r.birthYear > 0 ? r.birthYear : '—',
          r.diagnosis,
          lsmCell(r),
          capCell(r),
          r.iqrMed != null ? '${_numStr(r.iqrMed!)} %' : '—',
        ],
    ];

    final periodText = from.isAtSameMomentAs(to)
        ? _formatDate(from)
        : '${_formatDate(from)} – ${_formatDate(to)}';

    await exportRowsToXlsx(
      fileName: 'Журнал_фиброскана_${_iso(DateTime.now())}',
      sheetName: 'Фиброскан',
      title: 'Период: $periodLabel · $periodText',
      headers: headers,
      rows: rows,
    );
  }

  // ── Сохранение ───────────────────────────────────────────────────────────────

  void _snack(
    String message, {
    bool error = false,
    SnackBarAction? action,
    Duration? duration,
  }) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: error ? Theme.of(context).colorScheme.error : null,
        action: action,
        duration: duration ?? const Duration(milliseconds: 4000),
        // Во Flutter снэк С ДЕЙСТВИЕМ по умолчанию не исчезает сам, пока не
        // нажмут кнопку. Раньше «Запись добавлена · Печать заключения»
        // висел бесконечно: следующая запись и все проверки формы («Укажите
        // ФИО», «Некорректный LSM») ждали за ним в очереди, кнопка
        // «Добавить запись» казалась мёртвой, а «Печать» выдавала бланк
        // ПРЕДЫДУЩЕГО пациента — и снэк переживал даже выход из системы.
        persist: false,
      ),
    );
  }

  Future<void> _submit() async {
    final fullName = _fullName.text.trim();
    final year = int.tryParse(_birthYear.text.trim());
    final date = _parseDate(_date.text);
    final diagnosis = _diagnosis;
    final currentYear = DateTime.now().year;

    if (fullName.isEmpty) {
      _snack('Укажите ФИО', error: true);
      return;
    }
    if (year == null || year < 1900 || year > currentYear) {
      _snack('Некорректный год рождения (1900–$currentYear)', error: true);
      return;
    }
    if (date == null) {
      _snack('Некорректная дата (формат ДД.ММ.ГГГГ)', error: true);
      return;
    }
    if (diagnosis == null) {
      _snack('Выберите диагноз', error: true);
      return;
    }
    // LSM/CAP необязательны, но если поле заполнено — оно должно быть
    // положительным числом.
    final lsm = _parseNum(_lsm.text);
    if (_lsm.text.trim().isNotEmpty && (lsm == null || lsm <= 0)) {
      _snack('Некорректный LSM (положительное число, кПа)', error: true);
      return;
    }
    final cap = _parseNum(_cap.text);
    if (_cap.text.trim().isNotEmpty && (cap == null || cap <= 0)) {
      _snack('Некорректный CAP (положительное число, дБ/м)', error: true);
      return;
    }
    // IQR/Med (%) необязателен, но если задан — 0..100 (это относительная мера).
    final iqrMed = _parseNum(_iqrMed.text);
    if (_iqrMed.text.trim().isNotEmpty &&
        (iqrMed == null || iqrMed < 0 || iqrMed > 100)) {
      _snack('Некорректный IQR/Med (0–100 %)', error: true);
      return;
    }
    // Число валидных измерений необязательно; если задано — положительное целое.
    final valid = int.tryParse(_validMeasurements.text.trim());
    if (_validMeasurements.text.trim().isNotEmpty &&
        (valid == null || valid <= 0)) {
      _snack('Некорректное число измерений (целое > 0)', error: true);
      return;
    }

    final iso = _iso(date);
    // Снимок заключения ДЕЙСТВУЮЩИМ справочником — делается здесь, в момент
    // записи. Без него стадия выводилась бы из живого справочника при каждом
    // показе, и правка порога переписывала бы уже выданные заключения:
    // пациент держит бланк с F2, система показывает F3.
    // Справочник обязан быть ЗАГРУЖЕН. Пустой список `stageForLsm` молча
    // подменяет порогами ПО УМОЛЧАНИЮ (`kDefaultFibroRefs`), и в снимок —
    // который потом не переписывается никогда — попала бы стадия по чужой
    // шкале. Клиника, настроившая свои границы, получила бы заключения по
    // стандартным, и отличить их было бы нечем.
    final refsAsync = ref.read(fibroRefsProvider);
    final liveRefs = refsAsync.valueOrNull ?? const <FibroRef>[];
    if ((lsm != null || cap != null) && liveRefs.isEmpty) {
      _snack(
        'Справочник порогов не загружен — заключение зафиксировать нельзя: '
        'стадия вышла бы по стандартной шкале, а не по вашей. Обновите экран '
        'и повторите.',
        error: true,
      );
      return;
    }
    // При ПРАВКЕ снимок пересчитывается, только если изменилось само
    // измерение. Исправление ФИО или диагноза не должно переписывать уже
    // выданное заключение по сегодняшним порогам.
    final editing = _editingRecord;
    final keepStage =
        editing != null &&
        editing.lsm == lsm &&
        (editing.stageLabel ?? '').isNotEmpty;
    final keepGrade =
        editing != null &&
        editing.cap == cap &&
        (editing.steatosisLabel ?? '').isNotEmpty;
    final stageSnapshot = keepStage
        ? editing.stageLabel
        : (lsm == null ? null : stageForLsm(lsm, liveRefs));
    final steatosisSnapshot = keepGrade
        ? editing.steatosisLabel
        : (cap == null ? null : gradeForCap(cap, liveRefs));

    setState(() => _busy = true);
    try {
      final repo = ref.read(fibroscanRepositoryProvider);
      if (_editingId == null) {
        final created = await repo.create(
          patientId: _patientId,
          fullName: fullName,
          birthYear: year,
          date: iso,
          diagnosis: diagnosis,
          lsm: lsm,
          cap: cap,
          iqrMed: iqrMed,
          validMeasurements: valid,
          stageLabel: stageSnapshot,
          steatosisLabel: steatosisSnapshot,
        );
        if (!mounted) return;
        // Пациент ждёт бланк у окна. Раньше после сохранения лаборант искал
        // свежую запись в журнале и открывал меню из трёх точек. Печатаем
        // по тому же справочнику, по которому только что сделан снимок
        // стадии, — чтобы бланк и запись не разошлись. Печатается свежая
        // версия записи: к нажатию её могли исправить или погасить.
        final printCreated = _freshReportPrinter(created.id, liveRefs);
        // Прежний снэк убираем: кнопка «Печать заключения» на экране всегда
        // должна относиться к ПОСЛЕДНЕЙ записи. Иначе новый снэк вставал в
        // очередь, на экране оставалась кнопка от предыдущего пациента, и
        // его бланк отдавали следующему. ФИО в тексте — чтобы было видно,
        // чей бланк выйдет.
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        _snack(
          'Запись добавлена: ${created.fullName}',
          duration: const Duration(seconds: 6),
          action: SnackBarAction(
            label: 'Печать заключения',
            onPressed: printCreated,
          ),
        );
        // Сброс формы (дату оставляем — обычно за день вносят несколько записей).
        setState(() {
          _patientId = null;
          _fullName.clear();
          _birthYear.clear();
          _birthYearFromCard = false;
          _lsm.clear();
          _cap.clear();
          _iqrMed.clear();
          _validMeasurements.clear();
          _diagnosis = null;
        });
      } else {
        await repo.update(
          _editingId!,
          fullName: fullName,
          birthYear: year,
          date: iso,
          diagnosis: diagnosis,
          lsm: lsm,
          cap: cap,
          iqrMed: iqrMed,
          validMeasurements: valid,
          stageLabel: stageSnapshot,
          steatosisLabel: steatosisSnapshot,
        );
        if (!mounted) return;
        _snack('Запись обновлена');
        _cancelEdit();
      }
      _invalidateJournals();
    } catch (e) {
      if (mounted) _snack(friendlyError(e), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ── UI ───────────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    // Намерение «ввести исследование этому пациенту» может прийти, когда экран
    // уже открыт: кассир сам зашёл в «Фиброскан» и нажал «К фиброскану» на
    // ещё видимом снэке регистратуры. Переход на тот же адрес initState не
    // повторяет, и раньше намерение оставалось в провайдере до конца сессии —
    // и молча подставлялось при следующем заходе, уже другому пациенту.
    ref.listen<String?>(fibroscanPrefillProvider, (_, id) {
      if (id != null) Future.microtask(_applyPrefill);
    });
    // Референсы для «на лету» стадии фиброза (F..) и степени стеатоза (S..).
    // Пусто/ещё не загружено — stageForLsm/gradeForCap подстрахуются
    // стандартными порогами (kDefaultFibroRefs).
    final refs = ref.watch(fibroRefsProvider).valueOrNull ?? const <FibroRef>[];
    final list = _listSection(refs);
    final form = _formSection(refs);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Фиброскан'),
        actions: [
          PopupMenuButton<_JournalPeriod>(
            tooltip: 'Отчёт / Экспорт',
            icon: const Icon(Icons.summarize_outlined),
            onSelected: (p) => _exportJournal(p, refs),
            itemBuilder: (_) => [
              for (final p in _JournalPeriod.values)
                PopupMenuItem<_JournalPeriod>(
                  value: p,
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(
                      Icons.picture_as_pdf_outlined,
                      size: 20,
                    ),
                    title: Text('Отчёт: ${p.label.toLowerCase()}'),
                  ),
                ),
            ],
          ),
        ],
      ),
      // Две колонки решаем по ширине ТЕЛА экрана, а не всего окна: раньше
      // сравнивали ширину окна, и при окне 1000–1200 px (из них 248 px —
      // боковое меню) журнал сжимался так, что ФИО рвалось по слогам.
      body: LayoutBuilder(
        builder: (context, c) {
          final wide = c.maxWidth >= 1000;
          return SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: wide
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(flex: 3, child: list),
                      const SizedBox(width: 16),
                      Expanded(flex: 2, child: form),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [form, const SizedBox(height: 16), list],
                  ),
          );
        },
      ),
    );
  }

  // ── Форма записи ─────────────────────────────────────────────────────────────

  Widget _formSection(List<FibroRef> refs) {
    final editing = _editingId != null;
    return _card(editing ? 'Изменить исследование' : 'Новое исследование', [
      // Поиск пациента показываем только при создании — правка существующей
      // записи не меняет привязку к карте.
      if (!editing) ...[
        // Окно поиска общее для всей программы — см. [_pickFromCard].
        OutlinedButton.icon(
          onPressed: _searching || _busy ? null : _pickFromCard,
          icon: _searching
              ? const SizedBox(
                  height: 16,
                  width: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.search, size: 18),
          label: const Text('Найти пациента в картотеке'),
        ),
        const Padding(
          padding: EdgeInsets.only(top: 4),
          child: Text(
            'По ФИО, телефону или № карты. Без карты исследование не '
            'попадёт в контроль наблюдения.',
            style: TextStyle(fontSize: 11.5, color: AppColors.sub),
          ),
        ),
        if (_patientId != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Row(
              children: [
                const Icon(
                  Icons.badge_outlined,
                  size: 16,
                  color: AppColors.accent,
                ),
                const SizedBox(width: 6),
                // ФИО карты — прямо в плашке. Раньше здесь стояло безымянное
                // «Пациент из картотеки», и при автоподстановке с Регистратуры
                // лаборант не видел, чья карта получит исследование.
                Expanded(
                  child: Text(
                    'Из картотеки: ${_fullName.text.trim()}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.accent,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: _busy ? null : _clearPatient,
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 32),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('Ввести вручную'),
                ),
              ],
            ),
          ),
        const SizedBox(height: 12),
      ],
      if (editing)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Row(
            children: [
              const Icon(
                Icons.edit_outlined,
                size: 16,
                color: AppColors.accent,
              ),
              const SizedBox(width: 6),
              const Expanded(
                child: Text(
                  'Редактирование записи',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.accent,
                  ),
                ),
              ),
              TextButton(
                onPressed: _busy ? null : _cancelEdit,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 32),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('Отмена'),
              ),
            ],
          ),
        ),
      // ФИО (и год, если он есть в карте) у пациента из картотеки — только
      // для чтения. Раньше это были обычные поля: регистратура подставляла
      // пациента А, лаборант с направлением Б стирал ФИО и год и вписывал Б —
      // а привязка оставалась к карте А. Исследование Б с его LSM и стадией
      // уходило в карту и recall-лист А, и по этой стадии решали, звать ли А
      // на АФП-скрининг ГЦК. В «Анализах» этот же дефект закрыт так же.
      // Сменить пациента — «Ввести вручную» или выбор в поиске. При ПРАВКЕ
      // поля открыты: привязка там не меняется, а опечатку исправить надо.
      TextField(
        controller: _fullName,
        readOnly: _patientId != null && !editing,
        textCapitalization: TextCapitalization.words,
        decoration: InputDecoration(
          labelText: 'ФИО',
          hintText: 'Фамилия Имя Отчество',
          helperText: _patientId != null && !editing
              ? 'Из карты. Сменить — «Ввести вручную» или поиск'
              : null,
          isDense: true,
        ),
      ),
      const SizedBox(height: 12),
      TextField(
        controller: _birthYear,
        // Год без значения в карте остаётся редактируемым: иначе пациента без
        // года рождения было бы не сохранить вовсе.
        readOnly: _patientId != null && !editing && _birthYearFromCard,
        keyboardType: TextInputType.number,
        inputFormatters: digitsOnly(4),
        decoration: const InputDecoration(
          labelText: 'Год рождения',
          hintText: 'например, 1980',
          counterText: '',
          isDense: true,
        ),
      ),
      const SizedBox(height: 12),
      TextField(
        controller: _date,
        keyboardType: TextInputType.number,
        inputFormatters: const [DateInputFormatter()],
        decoration: InputDecoration(
          labelText: 'Дата исследования',
          hintText: 'ДД.ММ.ГГГГ',
          isDense: true,
          suffixIcon: IconButton(
            tooltip: 'Выбрать дату',
            icon: const Icon(Icons.calendar_today_outlined, size: 20),
            onPressed: _pickDate,
          ),
        ),
      ),
      const SizedBox(height: 12),
      // LSM (жёсткость печени) → стадия фиброза F.. показывается прямо в поле.
      _measureField(
        controller: _lsm,
        label: 'LSM (кПа)',
        hint: 'жёсткость печени',
        unit: 'кПа',
        derive: (v) => stageForLsm(v, refs),
      ),
      const SizedBox(height: 12),
      // CAP (затухание УЗ) → степень стеатоза S.. показывается прямо в поле.
      _measureField(
        controller: _cap,
        label: 'CAP (дБ/м)',
        hint: 'стеатоз печени',
        unit: 'дБ/м',
        derive: (v) => gradeForCap(v, refs),
      ),
      const SizedBox(height: 12),
      // IQR/Med (%) — надёжность измерения LSM. Подсказка «надёжно» (≤ 30 %,
      // зелёным) / «низкая надёжность» (> 30 %, янтарным) прямо в поле.
      _iqrMedField(),
      const SizedBox(height: 12),
      TextField(
        controller: _validMeasurements,
        keyboardType: TextInputType.number,
        inputFormatters: digitsOnly(2),
        decoration: const InputDecoration(
          labelText: 'Валидных измерений',
          hintText: 'обычно 10',
          counterText: '',
          isDense: true,
          suffix: Text(
            'изм.',
            style: TextStyle(fontSize: 12.5, color: AppColors.sub),
          ),
        ),
      ),
      const SizedBox(height: 12),
      DropdownButtonFormField<String>(
        key: ValueKey('fibro-diag-${_editingId ?? 'new'}'),
        initialValue: _diagnosis,
        isExpanded: true,
        decoration: const InputDecoration(labelText: 'Диагноз', isDense: true),
        hint: const Text('Выберите диагноз'),
        items: [
          for (final d in kFibroscanDiagnoses)
            DropdownMenuItem(value: d, child: Text(d)),
        ],
        onChanged: _busy ? null : (v) => setState(() => _diagnosis = v),
      ),
      const SizedBox(height: 16),
      GradientButton(
        label: editing ? 'Сохранить изменения' : 'Добавить запись',
        icon: editing ? Icons.save_outlined : Icons.add,
        loading: _busy,
        onPressed: _busy ? null : _submit,
      ),
    ]);
  }

  /// Числовое поле измерения (LSM/CAP) с единицей и производной стадией/степенью
  /// прямо в поле: по мере ввода показывает, напр., «кПа · F2» / «дБ/м · S1».
  /// [derive] превращает введённое число в подпись (`stageForLsm`/`gradeForCap`).
  Widget _measureField({
    required TextEditingController controller,
    required String label,
    required String hint,
    required String unit,
    required String Function(num) derive,
  }) {
    final value = _parseNum(controller.text);
    final tag = (value != null && value > 0) ? derive(value) : '';
    return TextField(
      controller: controller,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: money(),
      // Перерисовываем поле, чтобы стадия/степень пересчитывались на лету.
      onChanged: (_) => setState(() {}),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        isDense: true,
        suffix: Text.rich(
          TextSpan(
            children: [
              TextSpan(
                text: unit,
                style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
              ),
              if (tag.isNotEmpty)
                TextSpan(
                  text: '  ·  $tag',
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.accent,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// Поле IQR/Med (%) с подсказкой надёжности измерения LSM прямо в поле:
  /// «надёжно» (≤ 30 %, зелёным) / «низкая надёжность» (> 30 %, янтарным).
  Widget _iqrMedField() {
    final value = _parseNum(_iqrMed.text);
    final show = value != null && value >= 0 && value <= 100;
    final reliable = show && isFibroIqrReliable(value);
    final label = show ? fibroReliabilityLabel(value) : '';
    return TextField(
      controller: _iqrMed,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: money(),
      onChanged: (_) => setState(() {}),
      decoration: InputDecoration(
        labelText: 'IQR/Med (%)',
        hintText: 'надёжность LSM',
        isDense: true,
        suffix: Text.rich(
          TextSpan(
            children: [
              const TextSpan(
                text: '%',
                style: TextStyle(fontSize: 12.5, color: AppColors.sub),
              ),
              if (label.isNotEmpty)
                TextSpan(
                  text: '  ·  $label',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: reliable ? AppColors.green : AppColors.amber,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  // ── Список исследований ──────────────────────────────────────────────────────

  Widget _listSection(List<FibroRef> refs) {
    final async = ref.watch(fibroscanListProvider);
    return _card('Журнал исследований', [
      Align(
        alignment: Alignment.centerLeft,
        child: FilterChip(
          avatar: const Icon(Icons.link_off, size: 16),
          label: Text('Только без карты · $kFollowUpLookbackMonths мес.'),
          selected: _onlyUnlinked,
          onSelected: (v) => setState(() => _onlyUnlinked = v),
        ),
      ),
      const SizedBox(height: 8),
      if (_onlyUnlinked)
        _unlinkedJournal(refs)
      else
        AsyncValueWidget<FibroscanRecordList>(
          value: async,
          onRetry: () => ref.invalidate(fibroscanListProvider),
          builder: (items) {
            // «Пока нет записей» — только когда их действительно нет:
            // нечитаемые исследования в базе есть, просто не показаны.
            if (items.isEmpty && items.unreadable == 0) {
              return const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Center(
                  child: Text(
                    'Пока нет записей. Добавьте первое исследование.',
                    style: TextStyle(color: AppColors.sub),
                  ),
                ),
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ..._journalNotices(items),
                for (final r in items) _recordTile(r, refs),
              ],
            );
          },
        ),
    ]);
  }

  /// Что журнал НЕ показывает — словами, над списком.
  ///
  /// Раньше журнал молча показывал 200 последних исследований (поиска на
  /// экране нет — запись старше них было не найти, и ничто не говорило, что
  /// она есть) и молча пропускал записи, которые не удалось прочитать.
  List<Widget> _journalNotices(FibroscanRecordList items) => [
    if (items.unreadable > 0)
      _notice(
        'Не удалось прочитать записей: ${items.unreadable}. В базе они есть, '
        'но в журнал не попали (повреждены или старого формата). '
        'Сообщите администратору.',
        AppColors.red,
      ),
    // Раньше здесь стояло «они есть в карте пациента и в отчёте за период» —
    // для разовых записей без карты это было неправдой: в карту они попадают
    // только при совпадении ФИО, а отчёт строится не дальше 30 дней.
    if (items.truncated)
      _notice(
        'Показаны последние $kFibroscanJournalLimit исследований — более '
        'ранние здесь не видны. Привязанные к карте — в карте пациента; за '
        'последние 30 дней — в отчёте (кнопка вверху). Записи без карты в '
        'карту попадают только при совпадении ФИО — их за '
        '$kFollowUpLookbackMonths мес. показывает фильтр «Только без карты».',
        AppColors.amber,
      ),
  ];

  /// Журнал в режиме «Только без карты»: непогашенные исследования без карты
  /// за окно «Наблюдения», каждое со своим меню «⋮ → Привязать к карте».
  ///
  /// Плитки те же, что в обычном журнале, — с теми же действиями и
  /// пометками; отличается только выборка.
  Widget _unlinkedJournal(List<FibroRef> refs) {
    final unlinked = ref.watch(_unlinkedFibroscansProvider);
    return AsyncValueWidget<FibroscanRecordList>(
      value: unlinked,
      onRetry: () => ref.invalidate(_unlinkedFibroscansProvider),
      builder: (items) {
        final notices = <Widget>[
          if (items.unreadable > 0)
            _notice(
              'Не удалось прочитать записей: ${items.unreadable}. Среди них '
              'могут быть записи без карты — список ниже неполный. '
              'Сообщите администратору.',
              AppColors.red,
            ),
          if (items.truncated)
            _notice(
              'Прочитаны не все исследования за период — записей без карты '
              'может быть больше, чем показано.',
              AppColors.red,
            ),
        ];
        // «Нет» — только если прочитано всё: при нечитаемых документах
        // пустой список не значит, что записей без карты нет.
        if (items.isEmpty) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ...notices,
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 24),
                child: Center(
                  child: Text(
                    notices.isEmpty
                        ? 'Исследований без карты за $kFollowUpLookbackMonths '
                              'мес. нет — все привязаны к картам.'
                        : 'Среди прочитанного исследований без карты нет — '
                              'но прочитано не всё (см. выше).',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: AppColors.sub),
                  ),
                ),
              ),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ...notices,
            _notice(
              'Исследований без карты за $kFollowUpLookbackMonths мес.: '
              '${items.length}${notices.isEmpty ? '' : ' (не меньше)'}. В '
              'контроль наблюдения они не попадают. Если это пациент '
              'клиники — «⋮ → Привязать к карте»; разовым пациентам привязка '
              'не нужна.',
              AppColors.sub,
            ),
            for (final r in items) _recordTile(r, refs),
          ],
        );
      },
    );
  }

  static Widget _notice(String text, Color color) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(
      text,
      style: TextStyle(fontSize: 12, color: color, fontWeight: FontWeight.w600),
    ),
  );

  static bool _isLinked(FibroscanRecord r) =>
      r.patientId != null && r.patientId!.isNotEmpty;

  /// После правки, гашения или привязки перечитываем обе выборки журнала:
  /// фильтр «Только без карты» — тот же журнал, и привязанная или погашенная
  /// запись должна из него уйти сразу.
  void _invalidateJournals() {
    ref.invalidate(fibroscanListProvider);
    ref.invalidate(_unlinkedFibroscansProvider);
  }

  /// «Привязать к карте» — для исследования, внесённого без карты.
  ///
  /// ЗАЧЕМ. Такая запись попадает в карту пациента только при совпадении
  /// ФИО и не видна контролю наблюдения. Поиск на этом экране долго не
  /// находил часть картотеки, и исследования вносили вручную — без привязки
  /// они так и остались бы вне истории пациента. Перед привязкой показываем,
  /// ЧТО к ЧЕМУ привязывается: ошибка тут переносит исследование в чужую
  /// карту.
  Future<void> _linkToCard(FibroscanRecord r) async {
    final p = await pickPatient(context);
    if (p == null || !mounted) return;
    final yearDiffers =
        p.birthYear > 0 && r.birthYear > 0 && p.birthYear != r.birthYear;
    final yearNote = yearDiffers
        ? '\n\nГод рождения в записи и в карте РАЗНЫЙ — проверьте, тот ли '
              'это пациент.'
        : '';
    final ok = await confirmDialog(
      context,
      title: 'Привязать исследование к карте?',
      message:
          'Исследование от ${_displayDate(r.date)}: ${r.fullName}, '
          '${r.birthYear} г.р.\n'
          'Карта № ${p.mrn}: ${p.fullName}'
          '${p.birthYear > 0 ? ', ${p.birthYear} г.р.' : ''}.$yearNote',
      confirmLabel: 'Привязать',
      danger: yearDiffers,
    );
    if (!ok || !mounted) return;
    try {
      await ref
          .read(fibroscanRepositoryProvider)
          .linkToPatient(
            r.id,
            patientId: p.id,
            patientLabel: '№ ${p.mrn} (${p.fullName})',
          );
      if (!mounted) return;
      _snack('Исследование привязано к карте ${p.fullName}');
      _invalidateJournals();
      // Привязанное исследование входит в контроль наблюдения и уходит из его
      // перечня «без карты» — recall-лист держится в памяти и без этого
      // показывал бы его непривязанным до ручного обновления.
      ref.invalidate(followUpTasksProvider);
    } on StateError catch (e) {
      if (mounted) _snack(e.message, error: true);
    } catch (e) {
      if (mounted) _snack(friendlyError(e), error: true);
    }
  }

  Widget _recordTile(FibroscanRecord r, List<FibroRef> refs) {
    final highlight = _editingId == r.id;
    // Компактная строка измерений с производной стадией/степенью (если заданы).
    // У погашенной записи её не показываем: «8.2 кПа · F2» рядом с
    // аннулированным измерением читается как действующая стадия фиброза.
    final measures = <String>[
      if (!r.voided && r.lsm != null)
        'LSM ${_measureText(r.lsm!, 'кПа', _stageTag(r, refs))}',
      if (!r.voided && r.cap != null)
        'CAP ${_measureText(r.cap!, 'дБ/м', _steatosisTag(r, refs))}',
    ];
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      decoration: highlight
          ? BoxDecoration(
              color: AppColors.tealBg,
              borderRadius: BorderRadius.circular(AppColors.rField),
            )
          : null,
      child: InkWell(
        onTap: () => _showDetail(r, refs),
        borderRadius: BorderRadius.circular(AppColors.rField),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
          child: Row(
            children: [
              const Icon(
                Icons.waves_outlined,
                size: 20,
                color: AppColors.accent,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      r.fullName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: r.voided ? AppColors.sub : AppColors.ink,
                        // Раньше погашенное исследование в журнале выглядело
                        // как действующее: по нему могли снова выдать бланк
                        // или сравнить динамику. Перечёркнутое имя видно при
                        // пролистывании.
                        decoration: r.voided
                            ? TextDecoration.lineThrough
                            : null,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      // Запись без карты не видна карте пациента (кроме
                      // совпадения ФИО) и контролю наблюдения — лаборант
                      // должен видеть, какие из них привязать (меню «⋮»).
                      '${_displayDate(r.date)}  ·  ${r.birthYear} г.р.'
                      '${!_isLinked(r) && !r.voided ? '  ·  без карты' : ''}',
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: AppColors.sub,
                      ),
                    ),
                    if (r.voided) ...[
                      const SizedBox(height: 2),
                      Text(
                        'Причина: ${r.voidReason ?? 'не указана'}',
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: AppColors.red,
                        ),
                      ),
                    ],
                    if (measures.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        measures.join('     '),
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: AppColors.accent,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (r.voided)
                const Pill(
                  label: 'погашено',
                  color: AppColors.red,
                  bg: AppColors.redBg,
                )
              else
                StatusBadge(r.diagnosis, kind: BadgeKind.info),
              // У погашенной записи меню нет вовсе: править и гасить повторно
              // правила не дадут, а печать погашенного заключения запрещена.
              // Раньше в меню оставался пункт «Печать заключения», который
              // отвечал отказом, — кнопка, которая врёт, хуже отсутствующей.
              if (r.voided)
                const SizedBox(width: 40)
              else
                PopupMenuButton<String>(
                  tooltip: 'Действия',
                  icon: const Icon(
                    Icons.more_vert,
                    size: 20,
                    color: AppColors.sub,
                  ),
                  onSelected: (v) {
                    if (v == 'print') _printReport(r, refs);
                    if (v == 'link') _linkToCard(r);
                    if (v == 'edit') _startEdit(r);
                    if (v == 'void') _confirmVoid(r);
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(
                      value: 'print',
                      child: ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(Icons.print_outlined, size: 20),
                        title: Text('Печать заключения'),
                      ),
                    ),
                    if (!_isLinked(r))
                      const PopupMenuItem(
                        value: 'link',
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.link, size: 20),
                          title: Text('Привязать к карте'),
                        ),
                      ),
                    ...[
                      const PopupMenuItem(
                        value: 'edit',
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.edit_outlined, size: 20),
                          title: Text('Изменить'),
                        ),
                      ),
                      const PopupMenuItem(
                        value: 'void',
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.block_outlined, size: 20),
                          title: Text('Погасить'),
                        ),
                      ),
                    ],
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// «8.2 кПа · F2» — число + единица + производная подпись (пустая подпись
  /// опускается).
  static String _measureText(num v, String unit, String tag) =>
      tag.isEmpty ? '${_numStr(v)} $unit' : '${_numStr(v)} $unit · $tag';

  /// Стадия фиброза для журнала и карточки — из снимка, сделанного при
  /// внесении, как в выгрузке и в бланке.
  ///
  /// Раньше журнал и карточка выводили стадию по СЕГОДНЯШНЕМУ справочнику, а
  /// выгрузка — по снимку: после правки порогов одна и та же запись на экране
  /// была «F3», а в файле и на выданном бланке «F2». Звёздочка — запись старая,
  /// снимка нет, и стадия выведена по текущим порогам.
  static String _stageTag(FibroscanRecord r, List<FibroRef> refs) {
    final lsm = r.lsm;
    if (lsm == null) return '';
    final v = r.stageForDisplay(stageForLsm(lsm, refs));
    if (v.label.isEmpty) return '';
    return v.fromSnapshot ? v.label : '${v.label} *';
  }

  /// Степень стеатоза — по тому же правилу, что [_stageTag].
  static String _steatosisTag(FibroscanRecord r, List<FibroRef> refs) {
    final cap = r.cap;
    if (cap == null) return '';
    final v = r.steatosisForDisplay(gradeForCap(cap, refs));
    if (v.label.isEmpty) return '';
    return v.fromSnapshot ? v.label : '${v.label} *';
  }

  /// Есть ли в записи подпись, выведенная по текущему справочнику.
  static bool _hasLiveDerived(FibroscanRecord r, List<FibroRef> refs) =>
      _stageTag(r, refs).endsWith(' *') ||
      _steatosisTag(r, refs).endsWith(' *');

  /// Детальный просмотр записи (единый bottom-sheet «список → деталь»): все поля
  /// записи, LSM/CAP с производной стадией фиброза и степенью стеатоза.
  Future<void> _showDetail(FibroscanRecord r, List<FibroRef> refs) {
    final hasMeasures =
        r.lsm != null ||
        r.cap != null ||
        r.iqrMed != null ||
        r.validMeasurements != null;
    final linked = _isLinked(r);
    return showDetailSheet(
      context,
      title: 'Исследование фиброскана',
      rows: [
        // Гашение — первое, что видно в карточке: раньше о нём здесь не было
        // ни слова, и погашенное измерение читалось как действующее.
        if (r.voided) ...[
          const DetailRow.section('Запись погашена'),
          DetailRow('Причина', r.voidReason ?? 'не указана', strong: true),
        ],
        DetailRow('ФИО', r.fullName, strong: true),
        DetailRow('Год рождения', r.birthYear > 0 ? '${r.birthYear} г.р.' : ''),
        DetailRow('Дата исследования', _displayDate(r.date)),
        DetailRow('Диагноз', r.diagnosis),
        if (hasMeasures) ...[
          const DetailRow.section('Измерения'),
          if (r.lsm != null)
            DetailRow(
              'LSM (фиброз)',
              _measureText(r.lsm!, 'кПа', _stageTag(r, refs)),
            ),
          if (r.cap != null)
            DetailRow(
              'CAP (стеатоз)',
              _measureText(r.cap!, 'дБ/м', _steatosisTag(r, refs)),
            ),
          if (_hasLiveDerived(r, refs))
            const DetailRow(
              '*',
              'Стадия по текущим порогам справочника: при внесении этой '
                  'записи она не была зафиксирована',
            ),
          if (r.iqrMed != null)
            DetailRow(
              'IQR/Med',
              '${_numStr(r.iqrMed!)} % · ${fibroReliabilityLabel(r.iqrMed!)}',
            ),
          if (r.validMeasurements != null)
            DetailRow('Валидных измерений', '${r.validMeasurements}'),
        ],
        const DetailRow.section('Учёт'),
        DetailRow(
          'Пациент',
          linked ? 'Из картотеки' : 'Разовая запись (без карты)',
        ),
        DetailRow(
          'Создано',
          r.createdAt != null ? _displayDateTime(r.createdAt!) : '',
        ),
      ],
      extra: [
        // Погашенная запись не печатается: бланк, по которому назначают
        // противовирусную терапию, ничем не показал бы, что он отозван.
        // Раньше эта кнопка печатала его, хотя меню из трёх точек уже
        // отказывало.
        if (!r.voided)
          OutlinedButton.icon(
            onPressed: () {
              Navigator.of(context).pop();
              _printReport(r, refs);
            },
            icon: const Icon(Icons.print_outlined, size: 18),
            label: const Text('Печать заключения'),
          ),
        if (!r.voided && !linked) ...[
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: () {
              Navigator.of(context).pop();
              _linkToCard(r);
            },
            icon: const Icon(Icons.link, size: 18),
            label: const Text('Привязать к карте'),
          ),
        ],
      ],
    );
  }

  Widget _card(String title, List<Widget> children) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: AppColors.ink,
            ),
          ),
          const SizedBox(height: 12),
          ...children,
        ],
      ),
    );
  }
}
