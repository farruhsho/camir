import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/clinic_types.dart';
import '../../../core/auth/module_access.dart';
import '../../../core/pdf/document_number.dart';
import '../../../core/pdf/pdf_brand.dart';
import '../../../core/export/xlsx_export.dart';
import '../../../core/navigation/patient_intents.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/input_formatters.dart';
import '../../../core/widgets/reason_dialog.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/confirm_dialog.dart';
import '../../../core/widgets/patient_search.dart';
import '../../../core/widgets/detail_sheet.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../analysis_types/data/analysis_types_repository.dart';
import '../../analysis_types/domain/analysis_type.dart';
import '../../access_log/data/access_log_repository.dart';
import '../../access_log/domain/access_log_entry.dart';
import '../../staff/data/staff_media_repository.dart';
import '../../auth/application/auth_controller.dart';
import '../../auth/domain/auth_user.dart';
import '../../clinics/data/clinics_repository.dart';
import '../../lab_docs/presentation/lab_blank_print.dart';
import '../../lab_docs/presentation/lab_blank_simple_print.dart';
import '../../lab_refs/domain/lab_workflow_gate.dart';
import '../../orders/data/orders_repository.dart';
import '../../orders/domain/lab_order.dart';
import '../../patients/data/patients_repository.dart';
import '../../../core/search/patient_search_index.dart' show normalizeForSearch;
import '../../patients/domain/patient.dart';
import '../../patients/domain/patient_duplicates.dart';
import '../../patients/presentation/birth_date_field.dart';
import '../../patients/presentation/patient_duplicates_dialog.dart';
import '../data/analyses_repository.dart';
import '../domain/analysis_record.dart';
import '../domain/analysis_result_view.dart';
import '../../service_costing/domain/auto_writeoff.dart';
import '../domain/analysis_value.dart';
import '../domain/fibrosis_index.dart';
import '../domain/lab_revision.dart';
import '../domain/lab_values.dart';
import '../domain/result_status.dart';
import '../domain/result_writes.dart' show labHeaderAsked, labHeaderClean;
import 'analyses_journal_pdf.dart';
import 'analysis_pdf.dart';
import 'lab_norms_watch.dart';
import 'lab_result_entry.dart';
import 'lab_results_providers.dart';
import 'panel_result_field.dart';
import '../../../core/utils/date_range.dart';
import '../../../core/utils/error_reporter.dart';
import '../../followup/data/followup_repository.dart';

/// Записи БЕЗ КАРТЫ за окно «Наблюдения» — для фильтра «Только без карты».
///
/// Окно то же, что у recall-листа ([kFollowUpLookbackMonths]): ровно эти
/// записи «Наблюдение» называет не учтёнными в контроле и отправляет сюда
/// привязывать. autoDispose — читается только пока фильтр включён: выборка
/// за два года дорогая, держать её в памяти без экрана незачем.
final _unlinkedAnalysesProvider =
    FutureProvider.autoDispose<AnalysisRecordList>((ref) {
      final now = DateTime.now();
      return ref
          .watch(analysesRepositoryProvider)
          .listUnlinked(
            DateRange(
              DateTime(now.year, now.month - kFollowUpLookbackMonths, now.day),
              now,
            ),
          );
    });

/// Модуль «Анализы» (лабораторные исследования — ОАК, биохимия, маркеры
/// вирусных гепатитов, ПЦР …). Запись = пациент (ФИО, год рождения, телефон) +
/// вид анализа (из справочника [activeAnalysisTypesProvider]) + дата + результат.
///
/// Ввод результата зависит от вида анализа: количественный — число + единица и
/// «живая» оценка нормы (classify); качественный — выбор из вариантов
/// (положительно / отрицательно / …). Для типов вне справочника остаётся
/// свободный текстовый ввод (легаси/неизвестные виды).
class AnalysesScreen extends ConsumerStatefulWidget {
  const AnalysesScreen({super.key});

  @override
  ConsumerState<AnalysesScreen> createState() => _AnalysesScreenState();
}

class _AnalysesScreenState extends ConsumerState<AnalysesScreen> {
  final _formKey = GlobalKey<FormState>();
  final _fullName = TextEditingController();
  final _birthYear = TextEditingController();
  final _phone = TextEditingController(); // локальная часть (+996 в префиксе)
  final _result = TextEditingController(); // число / свободный текст
  final _date = TextEditingController();

  // Ссылка на карту пациента, если запись создаётся по выбранному пациенту.
  // При ручном вводе остаётся null.
  String? _patientId;
  String? _analysisType;
  String? _resultOption; // выбранный вариант для качественного типа

  /// Значения панели (для видов с [AnalysisType.isPanel]). Собираются виджетом
  /// [PanelResultField] вместе с уже применённым флагом отклонения.
  List<AnalysisValue> _panelValues = const <AnalysisValue>[];

  /// По какой версии норм измерены [_panelValues] в бланке лаборатории
  /// (`0` — без утверждённой версии; `null` — не бланком лаборатории).
  ///
  /// Сетка пересоздаётся при новой версии норм, но значения прежней сетки
  /// оставались в [_panelValues]: утвердили v2, пока лаборант вносил ОАК по
  /// v1, — и запись уходила с template_version 2 и флагами v1 (или без
  /// флагов, если вносили до утверждения) и печаталась номерным бланком.
  int? _panelNormsVersion;

  /// Пол и возраст выбранного пациента — от них зависит референс, поэтому они
  /// нужны В МОМЕНТ ввода, а не только в карте. При ручном вводе (без карты)
  /// остаются null, и показатели с разными нормами по полу оценку не получают.
  String? _patientSex;
  int? _patientAge;

  /// Дата рождения при вводе пациента вручную в простом режиме («Бланк без
  /// утверждения»): по ней заводится карта, и бланк печатает полную дату.
  DateTime? _birthDate;

  /// Ошибка под полем даты рождения (простой режим, ввод вручную).
  String? _birthDateError;

  /// Карта, заведённая (или выбранная в окне дублей) при сохранении, которое
  /// не дошло до записи анализа: повторное «Сохранить» берёт её, а не
  /// заводит вторую карту того же человека.
  Patient? _pendingCard;

  /// Год рождения пришёл из карты (а не пуст в ней). Пока пациент выбран из
  /// картотеки, ФИО и такой год только для чтения — см. поля формы.
  bool _birthYearFromCard = false;

  bool _saving = false;
  String? _error;

  /// Поля шапки бланка в простом режиме («Кем направлен», «Метод», …) —
  /// по ключу поля. После сохранения НЕ очищаются: метод и анализатор те же
  /// у следующего анализа того же пациента. Смена пациента очищает поля
  /// пациента ([kPatientHeaderKeys]): шапка после записи не правится, и
  /// «Кем направлен» прежнего пациента осталась бы на бланке нового навсегда.
  final Map<String, TextEditingController> _headerCtl =
      <String, TextEditingController>{};

  TextEditingController _headerField(String key) =>
      _headerCtl.putIfAbsent(key, TextEditingController.new);

  /// Поля шапки, которые относятся к пациенту, а не к прибору.
  static const Set<String> kPatientHeaderKeys = <String>{
    'referred_by',
    'institution',
    'registered_at',
  };

  void _clearPatientHeader() {
    for (final k in kPatientHeaderKeys) {
      _headerCtl[k]?.clear();
    }
  }

  /// Журнал показывает только записи без карты за окно «Наблюдения», а не
  /// последние [kAnalysesJournalLimit] записей. Иначе ручная запись старше
  /// окна журнала была недостижима: ни найти, ни привязать к карте.
  bool _onlyUnlinked = false;

  // Счётчик сбросов формы: меняет ключ выпадашки вида, чтобы после сохранения
  // она визуально очистилась (DropdownButtonFormField хранит своё значение и не
  // реагирует на обнуление зеркальной переменной без пересоздания).
  int _formGen = 0;

  @override
  void initState() {
    super.initState();
    // Дата по умолчанию — сегодня (ДД.ММ.ГГГГ).
    _date.text = _fmtDmy(DateTime.now());
    // Через microtask: читать провайдеры и показывать снэк из initState
    // напрямую нельзя — контекст ещё не готов.
    Future.microtask(_applyPrefill);
  }

  /// Пациент, переданный с другого экрана (после оплаты приёма с
  /// направлением на анализы). Раньше лаборанта приводили на пустую форму, и
  /// пациента, которого только что видели на регистратуре, искали заново.
  ///
  /// Намерение читается ОДИН раз и обнуляется сразу, ещё до загрузки карты:
  /// иначе повторный заход в «Анализы» подставил бы того же пациента снова.
  Future<void> _applyPrefill() async {
    if (!mounted) return;
    final id = ref.read(analysesPrefillProvider);
    if (id == null) return;
    ref.read(analysesPrefillProvider.notifier).state = null;
    if (id.isEmpty) return;
    try {
      final p = await ref.read(patientsRepositoryProvider).byId(id);
      if (!mounted) return;
      // byId на отсутствующую (или чужую) карту отдаёт пустую карту с одним
      // id. Подставить её — значит заполнить форму пустым ФИО и выдать это за
      // выбранного пациента; говорим словами, что карты нет.
      if (p.fullName.trim().isEmpty) {
        _snack('Карта пациента не найдена — найдите его в поиске', error: true);
        return;
      }
      if (_patientId == p.id) return;
      // Пока карта грузилась, сотрудник мог уже выбрать или вписать другого
      // пациента — его ввод не перетираем. Но и молча не отказываем:
      // намерение теперь приходит и на уже открытый экран (ref.listen в
      // build), где после сохранения в форме остаётся прежний пациент, —
      // кассир ждал бы подстановки, а увидел бы чужое ФИО.
      if (_patientId != null || _fullName.text.trim().isNotEmpty) {
        _snack(
          '${p.fullName} не подставлен: в форме другой пациент. '
          'Нажмите «Другой пациент» и найдите его в поиске.',
          error: true,
        );
        return;
      }
      _selectPatient(p);
    } catch (e) {
      if (mounted) _snack(friendlyError(e), error: true);
    }
  }

  @override
  void dispose() {
    _fullName.dispose();
    _birthYear.dispose();
    _phone.dispose();
    _result.dispose();
    _date.dispose();
    for (final c in _headerCtl.values) {
      c.dispose();
    }
    super.dispose();
  }

  // ── Дата ─────────────────────────────────────────────────────────────────

  static String _fmtDmy(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}.'
      '${d.month.toString().padLeft(2, '0')}.'
      '${d.year}';

  /// Парсит дату из поля (маска `ДД.ММ.ГГГГ`) в [DateTime] или null.
  DateTime? _parseDate() => _parseDmy(_date.text);

  /// Дата для бэкенда (`YYYY-MM-DD`).
  String? _iso() => _isoFromDmy(_date.text);

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final first = DateTime(1900);
    final last = DateTime(now.year + 1);
    var initial = _parseDate() ?? now;
    if (initial.isBefore(first)) initial = first;
    if (initial.isAfter(last)) initial = last;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: first,
      lastDate: last,
      helpText: 'Дата анализа',
    );
    if (picked != null) setState(() => _date.text = _fmtDmy(picked));
  }

  // ── Поиск пациента ───────────────────────────────────────────────────────

  /// Поиск пациента — общее окно картотеки ([pickPatient]).
  ///
  /// РАНЬШЕ здесь было своё поле поверх `PatientsRepository.list(q:)`: оно
  /// видело только 2000 последних карт, искало подстроку без нормализации
  /// («Омурбеков» не находил «Өмүрбеков», «0700 12 34 56» — «+996700123456»),
  /// молча резало совпадения до восьми, а пустой ответ и сбой связи не
  /// показывало никак. Лаборант решал, что пациента нет, вписывал ФИО
  /// вручную — и анализ уходил мимо карты, назначения и контроля
  /// наблюдения. Общее окно ищет по индексу всей картотеки и различает
  /// «не найдено», «нет связи», «показаны не все» и «проверены не все».
  Future<void> _pickFromCard() async {
    final p = await pickPatient(context);
    if (p == null || !mounted) return;
    _selectPatient(p);
  }

  void _selectPatient(Patient p) {
    setState(() {
      // Смена пациента пересоздаёт сетку панели (ключ поля включает id) —
      // и она приходит пустой. Значения предыдущего пациента нельзя оставить
      // в памяти формы: «Сохранить» без правки сетки записал бы их новому.
      if (p.id != _patientId) {
        _panelValues = const <AnalysisValue>[];
        _clearPatientHeader();
      }
      _patientId = p.id;
      _pendingCard = null;
      _fullName.text = p.fullName;
      _birthYear.text = p.birthYear > 0 ? p.birthYear.toString() : '';
      _birthYearFromCard = p.birthYear > 0;
      _phone.text = extractUzPhoneLocal(p.phone);
      // Пол и возраст нужны панели для выбора референса.
      _patientSex = p.sex;
      _patientAge = p.age;
    });
  }

  /// «Другой пациент» — полный сброс пациента. После сохранения пациент в
  /// форме теперь ОСТАЁТСЯ (см. [_resetForm]), и это единственный путь сменить
  /// его, не выбирая нового в поиске.
  void _clearPatient() {
    setState(() {
      // Сетка панели пересоздастся пустой (ключ поля включает id пациента) —
      // вместе с ней забываем и значения, введённые прежнему пациенту.
      if (_patientId != null) _panelValues = const <AnalysisValue>[];
      _clearPatientHeader();
      _patientId = null;
      _fullName.clear();
      _birthYear.clear();
      _birthYearFromCard = false;
      _phone.clear();
      _patientSex = null;
      _patientAge = null;
      _birthDate = null;
      _birthDateError = null;
      _pendingCard = null;
    });
  }

  /// Простой режим, пациент вписан вручную: дата рождения и пол — поля
  /// карты, которую заведёт «Сохранить».
  bool get _simpleManualPatient =>
      _patientId == null && ref.read(labBlankSimpleProvider);

  /// Заводит карту пациента, вписанного вручную (простой режим): клиника
  /// работает только в «Анализах», и без карты сохранённого пациента не
  /// найти поиском. Дубли — тем же окном, что в «Пациентах». `ok == false`
  /// — сохранение надо остановить (отмена или ошибка ввода); `card` —
  /// заведённая или выбранная карта (`null` — карта не нужна или нет права).
  ///
  /// Форму карта НЕ переключает ([_selectPatient] очистил бы введённые
  /// значения панели) — это делает [_attachCard] после сохранения.
  Future<({bool ok, Patient? card})> _ensureSimplePatientCard() async {
    const stop = (ok: false, card: null);
    const noCard = (ok: true, card: null);
    if (!_simpleManualPatient) return noCard;
    // Дата рождения обязательна и без права заводить карты: поле года в
    // простом режиме скрыто, год берётся из неё.
    final birth = _birthDate;
    if (birth == null) {
      setState(() => _birthDateError = 'Укажите дату рождения (ДД.ММ.ГГГГ)');
      return stop;
    }
    final me = ref.read(authControllerProvider).user;
    // Без права заводить карты запись уходит, как раньше, без карты (под
    // полем даты об этом написано).
    if (me == null || !me.can('patients.create')) return noCard;
    final pending = _pendingCard;
    if (pending != null &&
        pending.birthDate == birth &&
        normalizeForSearch(pending.fullName) ==
            normalizeForSearch(_fullName.text)) {
      return (ok: true, card: pending);
    }
    final draft = simplePatientDraft(
      fullName: _fullName.text,
      birthDate: birth,
      phone: assembleUzPhone(_phone.text),
    );
    if (draft == null) {
      setState(() => _error = 'Впишите фамилию и имя пациента');
      return stop;
    }
    final decision = await resolvePatientDuplicates(context, ref, draft);
    if (!mounted || decision == null) return stop;
    final Patient card;
    if (decision.existing != null) {
      card = decision.existing!;
    } else {
      card = await ref
          .read(patientsRepositoryProvider)
          .create(
            lastName: draft.lastName,
            firstName: draft.firstName,
            middleName: draft.middleName,
            sex: _patientSex,
            birthYear: birth.year,
            birthDate: birth,
            phone: draft.phone,
            duplicateNote: decision.auditNote,
          );
    }
    if (!mounted) return stop;
    _pendingCard = card;
    // Выбрана карта с другим полом: значения оценены по введённому полу —
    // поправляем пол, и лаборант сохраняет ещё раз (флаги пересчитаются).
    if (card.sex != null && card.sex != _patientSex) {
      setState(() {
        _patientSex = card.sex;
        _error =
            'В карте пациента пол «${kSexLabels[card.sex] ?? card.sex}». '
            'Пол исправлен — проверьте и нажмите «Сохранить» ещё раз.';
      });
      return stop;
    }
    return (ok: true, card: card);
  }

  /// Привязывает форму к карте [p], заведённой при сохранении: следующий
  /// анализ уйдёт этому же пациенту, а поиск его найдёт.
  void _attachCard(Patient p) {
    setState(() {
      _patientId = p.id;
      _fullName.text = p.fullName;
      _birthYear.text = p.birthYear > 0 ? p.birthYear.toString() : '';
      _birthYearFromCard = p.birthYear > 0;
      _phone.text = extractUzPhoneLocal(p.phone);
      _patientSex = p.sex;
      _patientAge = p.age;
      _birthDate = null;
      _birthDateError = null;
      _pendingCard = null;
    });
  }

  // ── Сохранение ───────────────────────────────────────────────────────────

  Future<void> _save(AnalysisType? selectedType) async {
    // Сохранение теперь запускается и Enter'ом из последнего показателя
    // панели: два быстрых нажатия успевают до перерисовки, когда кнопка ещё
    // не заблокирована, и завели бы два одинаковых анализа.
    if (_saving) return;
    if (!_formKey.currentState!.validate()) return;
    if (_analysisType == null) {
      setState(() => _error = 'Выберите вид анализа');
      return;
    }
    final iso = _iso();
    if (iso == null) {
      setState(() => _error = 'Укажите корректную дату (ДД.ММ.ГГГГ)');
      return;
    }
    // Клиника с «Лабораторным процессом»: вид — только из справочника, а
    // нормы — утверждённая версия вида либо «не утверждено». Пока версия не
    // загрузилась, результат не сохраняется: иначе он ушёл бы без норм,
    // которые у вида утверждены.
    // Пока неизвестно, лаборатория ли это, результат не пишется: прежний
    // путь поставил бы флаги по черновым нормам справочника (см.
    // labWorkflowState). У «Цадмир» это лишь первые секунды после входа.
    final labState = ref.read(labWorkflowStateProvider);
    if (labState == LabWorkflowState.unknown) {
      setState(() => _error = kLabWorkflowUnknownSaveText);
      return;
    }
    final labOn = labState == LabWorkflowState.on;
    LabNorms? labNorms;
    if (labOn) {
      if (selectedType == null) {
        setState(
          () => _error =
              'Вид «$_analysisType» не найден в справочнике анализов — '
              'выберите вид из списка.',
        );
        return;
      }
      final av = labNormsOf(
        ref,
        labNormsSourceForEntry(selectedType),
        listen: false,
      );
      labNorms = av.valueOrNull;
      if (labNorms == null) {
        setState(
          () => _error = av.hasError
              ? 'Утверждённые нормы вида не загрузились — результат не '
                    'сохранён. Нажмите «Повторить» у бланка.'
              : 'Утверждённые нормы вида ещё загружаются — подождите.',
        );
        return;
      }
      final nowVersion = labNorms.version;
      if (labValuesStale(
        values: _panelValues,
        measuredWith: _panelNormsVersion,
        current: nowVersion,
      )) {
        setState(() {
          _panelValues = const <AnalysisValue>[];
          _panelNormsVersion = null;
          _error = labNormsChangedText(nowVersion);
        });
        return;
      }
    }
    final link = newResultTemplateLink(labOn: labOn, norms: labNorms);
    final isPanel = selectedType?.isPanel ?? false;
    // Простой режим: запись по виду-панели несёт поля шапки бланка и сразу
    // печатается бланком лаборатории.
    final simpleBlank = !labOn && isPanel && ref.read(labBlankSimpleProvider);
    final header = simpleBlank
        ? labHeaderClean(<String, String>{
            for (final k in labHeaderAsked(selectedType!))
              k: _headerField(k).text,
          })
        : const <String, String>{};
    // Одиночный вид в клинике с модулем вводится строкой бланка: его снимок
    // (единица, норма, флаг, квалификатор) — в `result_value`.
    final labSingle = labOn && !isPanel && _panelValues.isNotEmpty
        ? _panelValues.first
        : null;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      // Простой режим: пациент, вписанный вручную, получает карту — её
      // находит поиск, а бланк печатает дату рождения и пол.
      // Значения панели — до карты: окно дублей перестраивает форму.
      final panelValues = _panelValues;
      final simpleCard = await _ensureSimplePatientCard();
      if (!simpleCard.ok) return;
      final patientId = simpleCard.card?.id ?? _patientId;
      // Если у пациента есть ровно одно открытое назначение на этот вид
      // исследования — результат закрывает именно его. Несколько одинаковых
      // назначений не разрешаем автоматически: угадывать, какое из них закрыл
      // документ, нельзя, иначе связь молча уйдёт не туда.
      //
      // Без модуля «Назначения» коллекция orders закрыта правилами, и поиск в
      // ней лишь отправлял бы на сервер заведомо отклоняемый запрос при
      // каждом сохранении. Назначений у такой клиники нет — искать нечего.
      final ordersOn = ref.read(moduleOnProvider(kModOrders));
      final writeOffOn = ref.read(moduleOnProvider(kModCosting));
      final ordersRepo = ref.read(ordersRepositoryProvider);
      LabOrder? match;
      if (ordersOn && patientId != null && patientId.isNotEmpty) {
        try {
          match = await ordersRepo.findOpenMatch(
            patientId: patientId,
            analysisTypeName: _analysisType!,
          );
        } catch (e) {
          // Назначения — не обязательный контур: ввод результата не должен
          // падать из-за них.
          debugPrint('analyses: поиск назначения не удался: $e');
        }
      }

      final created = await ref
          .read(analysesRepositoryProvider)
          .create(
            patientId: patientId,
            fullName: simpleCard.card?.fullName ?? _fullName.text.trim(),
            birthYear: (simpleCard.card?.birthYear ?? 0) > 0
                ? simpleCard.card!.birthYear
                : int.parse(_birthYear.text.trim()),
            phone: assembleUzPhone(_phone.text),
            analysisType: _analysisType!,
            result: labOn
                ? (labSingle == null ? null : labResultString(labSingle))
                : _resultFor(selectedType),
            results: isPanel ? panelValues : const <AnalysisValue>[],
            orderId: match?.id,
            date: iso,
            // Связь по id — у новой записи любой клиники, когда вид из
            // справочника; запасной список без справочника id не имеет.
            analysisTypeId: (selectedType?.id ?? '').isEmpty
                ? null
                : selectedType!.id,
            trackTemplate: link.trackTemplate,
            templateVersion: link.templateVersion,
            resultValue: labOn && !isPanel ? labSingle : null,
            header: header,
          );

      var closed = false;
      WriteOffOutcome? writeOff;
      if (match != null) {
        try {
          writeOff = await _closeOrder(
            match,
            resultId: created.id,
            writeOff: writeOffOn,
          );
          closed = true;
        } catch (e) {
          // Результат уже сохранён — терять его из-за сбоя в назначениях
          // нельзя. Заказ останется открытым и будет виден в рабочем списке.
          debugPrint('analyses: не удалось закрыть назначение: $e');
        }
      }

      _invalidateAfterMutation();
      if (mounted) {
        if (simpleCard.card != null) _attachCard(simpleCard.card!);
        _resetForm();
        // О нехватке на складе говорим ОТДЕЛЬНЫМ сообщением и красным: это
        // расхождение между остатком в системе и остатком на полке, и увидеть
        // его должен тот, кто его создал, — а не бухгалтер через месяц.
        final shortage = writeOff != null && !writeOff.isComplete;
        // Пациент после сохранения остаётся в форме — говорим об этом прямо,
        // чтобы следующую панель не внесли ему по ошибке, думая, что форма
        // пуста.
        final savedFor = 'Сохранено для ${created.fullName}';
        // Зависимости печати снимаем сейчас, пока экран жив: снэк переживает
        // уход в другой раздел (см. [_analysisPrinter]).
        final printSaved = _freshAnalysisPrinter(created, selectedType);
        // Прежний снэк убираем: Enter в последнем показателе сохраняет
        // следующую запись быстрее шести секунд, и новый снэк вставал в
        // очередь — на экране оставалась «Печать» от ПРЕДЫДУЩЕЙ записи.
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        _snack(
          shortage
              ? writeOff.summary
              : closed
              ? '$savedFor, назначение закрыто'
                    '${writeOff != null && writeOff.written.isNotEmpty ? ' · ${writeOff.summary}' : ''}'
                    '. Следующий анализ — этому же пациенту'
              : '$savedFor. Следующий анализ — этому же пациенту',
          error: shortage,
          // Пациент ждёт бланк у окна: раньше ради печати свежую запись
          // искали в журнале и открывали меню из трёх точек.
          // Простой режим печатает сам (ниже): кнопка «Печать» здесь взяла
          // бы ВТОРОЙ номер на тот же результат. Повторная печать — из
          // карточки записи, осознанно.
          action: simpleBlank
              ? null
              : SnackBarAction(label: 'Печать', onPressed: printSaved),
          duration: Duration(seconds: simpleBlank ? 3 : 6),
        );
        // Простой режим: бланк — сразу после «Сохранить», без лишнего
        // нажатия (пациент ждёт его у окна).
        if (simpleBlank) unawaited(printSaved());
      }
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Закрывает назначение [order] результатом [resultId].
  ///
  /// Автосписание расходников по нормам — модуль «Нормы расхода» (он требует
  /// «Склад»). Без него closeWithResult всё равно читал бы нормы и писал
  /// движения склада, правила бы это отклонили, и КАЖДОЕ сохранение анализа
  /// заканчивалось бы красным «списание не прошло» — по функции, которую
  /// клиника не подключала. Поэтому без модуля назначение закрывается теми же
  /// шагами маршрута, но без списания.
  Future<WriteOffOutcome?> _closeOrder(
    LabOrder order, {
    required String resultId,
    required bool writeOff,
  }) async {
    final repo = ref.read(ordersRepositoryProvider);
    if (writeOff) return repo.closeWithResult(order, resultId: resultId);
    // Те же недостающие шаги, что в closeWithResult: лаборант вносит
    // результат, не нажимая «В работу», а маршрут статусов проверяют правила.
    var current = order;
    // takeInWork сам проходит «материал взят» (фаза 0: хранимого «оплачено»
    // нет, в работу — только из collected).
    if (current.canTakeInWork) {
      await repo.takeInWork(current);
      current = LabOrder.fromMap({
        ...current.toMap(),
        'id': current.id,
        'status': kOrderInProgress,
      });
    }
    await repo.attachResult(current, resultId: resultId);
    return null;
  }

  /// Итоговая строка результата с учётом вида: для качественного — выбранный
  /// вариант; иначе — текст/число из поля. Пусто → null (результат необязателен,
  /// его можно внести позже).
  String? _resultFor(AnalysisType? type) {
    // У панели результат живёт в списке показателей, а не в строке.
    if (type != null && type.isPanel) return null;
    if (type != null && type.isQualitative) {
      final v = _resultOption?.trim();
      return (v == null || v.isEmpty) ? null : v;
    }
    final t = _result.text.trim();
    return t.isEmpty ? null : t;
  }

  /// Сброс ПОЛЕЙ АНАЛИЗА после сохранения. Пациент остаётся.
  ///
  /// Раньше форма стирала пациента целиком — вместе с полом и возрастом, от
  /// которых зависят нормы. Пациент, сдавший ОАК и биохимию, для второй
  /// панели искался в картотеке заново, а при ручном вводе ФИО пол терялся и
  /// панель писала, что нормы не применены. Сменить пациента — кнопка
  /// «Другой пациент» ([_clearPatient]) или выбор в поиске.
  void _resetForm() {
    setState(() {
      _analysisType = null;
      _resultOption = null;
      _panelValues = const <AnalysisValue>[];
      _error = null;
      _formGen++;
      _result.clear();
      // Дата — поле анализа, а не пациента: возвращаем «сегодня», как и
      // раньше, чтобы задним числом не ушла следующая запись другому.
      _date.text = _fmtDmy(DateTime.now());
    });
  }

  /// После создания/правки/удаления обновляем список экрана. Карточка пациента
  /// (agent B) читает анализы через autoDispose-family — она перечитает данные
  /// при следующем открытии, поэтому только что внесённый результат там виден.
  void _invalidateAfterMutation() {
    ref.invalidate(analysesListProvider);
    // Фильтр «Только без карты» — тот же журнал другой выборкой: привязанная
    // или погашенная запись должна из него уйти сразу.
    ref.invalidate(_unlinkedAnalysesProvider);
    // Рабочие списки лаборатории (autoDispose: у «Цадмир» их никто не
    // слушает, и сброс ничего не читает).
    ref.invalidate(labResultsWorklistProvider);
    ref.invalidate(approvalWorklistProvider);
  }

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
        // нажмут кнопку, — и все следующие сообщения ждут за ним в очереди:
        // «Сохранено» со «Печатью» заслонил бы итог следующего сохранения.
        persist: false,
      ),
    );
  }

  // ── Детальный просмотр / редактирование / гашение ─────────────────────────

  /// Открывает единый детальный просмотр записи (все поля + референс + оценка).
  /// Внизу — действия «Печать/Экспорт», «Изменить», «Погасить».
  Future<void> _openDetail(AnalysisRecord r, AnalysisType? type) async {
    // ВХОД ИНДЕКСОВ СОБИРАЕТСЯ ИЗ ИСТОРИИ ПАЦИЕНТА, а не из одной записи.
    //
    // FIB-4 требует АСТ, АЛТ и тромбоциты вместе, но тромбоциты заведены в
    // панели ОАК, а АЛТ/АСТ — в «Биохимии печени»: значений одной записи не
    // хватает НИКОГДА. Пока сюда подавались `r.results`, индекс не
    // показывался ни разу — при том что подпись ниже велела врачу «сдать обе
    // панели», как будто после этого он появится.
    //
    // Опорная дата — дата ПОКАЗЫВАЕМОЙ записи: архивный анализ не должен
    // дособираться сегодняшними значениями, иначе его индекс менялся бы со
    // временем сам по себе.
    //
    // Индексы — модуль «Индексы фиброза». Без него нет ни индекса, ни строк
    // «чего не хватает для индекса», и историю пациента ради них не читаем:
    // пороги FIB-4/APRI заданы для вирусных гепатитов, и клинике другого
    // профиля такая строка в карточке анализа только мешала бы.
    final fibOn = ref.read(moduleOnProvider(kModFibrosisIndices));
    // Не утверждённый результат лаборатории индексов не получает вовсе
    // (ревью фазы 3): FIB-4 по цифрам, которые никто не проверял, читался
    // бы как результат. Сказано строкой вместо индекса; история пациента
    // ради него не читается.
    final fibHeld = fibOn && r.unapprovedLabResult;
    // Клиника с «Лабораторным процессом»: нормы и флаги — только снимок
    // утверждённой версии в записи; черновые нормы справочника не читаются.
    final labOn = ref.read(labWorkflowOnProvider);
    var fib = FibrosisInputs(values: r.results, sources: const {});
    final pid = r.patientId;
    if (fibOn && !fibHeld && pid != null && pid.isNotEmpty) {
      try {
        final history = await ref
            .read(analysesRepositoryProvider)
            .listForPatient(pid, fullName: r.fullName);
        fib = collectFibrosisInputs(records: history, asOfIso: r.date);
      } catch (e) {
        // История не прочиталась — считаем по одной записи, как раньше.
        // Молчать об этом нельзя только если индекс из-за этого не вышел;
        // текст нехватки ниже это и скажет.
        await reportError(e, module: 'analyses', operation: 'fibrosis_inputs');
      }
    }
    if (!mounted) return;

    // Возраст — НА ДАТУ АНАЛИЗА, а не на сегодня: FIB-4 линеен по возрасту, и
    // счёт «на сегодня» заставлял индекс архивной записи расти каждый год сам
    // по себе, меняя трактовку уже выданного результата.
    // История редакций (фаза 4): у исправления и у заменённого — цепочка
    // по результатам того же назначения (только фильтры равенства). Не
    // прочиталась — сказано словами, а не «редакций нет».
    RevisionChain? chain;
    String? chainError;
    final chainOrder = r.orderId;
    if ((r.isRevision || r.isSuperseded) && chainOrder != null) {
      try {
        final forOrder = await ref
            .read(analysesRepositoryProvider)
            .listForOrder(chainOrder);
        chain = revisionChain(r, forOrder);
      } catch (e) {
        chainError = friendlyError(e);
      }
      if (!mounted) return;
    }

    final asOf = DateTime.tryParse(r.date) ?? DateTime.now();
    final age = approximateAge(birthYear: r.birthYear, now: asOf);
    final indexes = fibOn && !fibHeld
        ? calcFibrosisIndexes(
            values: fib.values,
            age: age,
            approvedBoundsOnly: labOn,
          )
        : const <FibrosisIndex>[];
    final gaps = fibHeld
        ? const <String>[kFibrosisHeldUnapprovedText]
        : fibOn
        ? fibrosisIndexGaps(
            values: fib.values,
            age: age,
            approvedBoundsOnly: labOn,
          )
        : const <String>[];

    final single = singleResultView(r, type, labWorkflow: labOn);
    // Показатели панели — без флагов и норм, если нормы не утверждены
    // (analysisNormsUnapproved): записанное по черновику не показывается.
    final shown = withoutUnapprovedNorms(r, labWorkflow: labOn);
    final hasResult = (r.result ?? '').trim().isNotEmpty;
    // Нормы не утверждены (или запись без версии норм в клинике с модулем)
    // — говорим это одной строкой над результатом, а не пустотой в колонке
    // нормы: пустота читалась бы как «отклонений нет».
    final normsMissing = analysisPrintsAsDraft(r, labWorkflow: labOn);
    // Права — те же, что у правил (см. result_status.dart): кнопки, которую
    // правила отклонят, нет — и у записей «Цадмир» без статуса тоже (фаза
    // 5а: права клиента — сохранённые staff.permissions, как у правил).
    final user = ref.read(authControllerProvider).user;
    final writable = !ClinicScope.isForeign;
    final editable = writable && canEdit(r, user, labWorkflow: labOn);
    final voidRight = writable && canVoid(r, user, labWorkflow: labOn);
    // «Исправить (новая редакция)» — у утверждённого результата лаборатории,
    // держателю ввода и назначений (контракт Q1). У «Цадмир» модуля нет —
    // кнопки нет никогда.
    final revisable = canStartRevision(
      r,
      user,
      labWorkflow: labOn,
      foreign: ClinicScope.isForeign,
    );
    // Выданный утверждённый не гасится (решение владельца 04.12.2026, D1):
    // правила откажут по маркеру выдачи. Выдан ли — с СЕРВЕРА и только у
    // того, кому гашение доступно правами; пока не доказано «не выдан»,
    // кнопки «Погасить» нет, а почему — сказано строкой «Гашение».
    String? voidBlock;
    IssuedBlankFact? fact;
    if (voidRight && voidNeedsIssueCheck(r)) {
      String? readError;
      try {
        fact = await ref.read(analysesRepositoryProvider).issuedBlankFact(r.id);
      } catch (e) {
        readError = friendlyError(e);
      }
      if (!mounted) return;
      voidBlock = issuedVoidBlock(r, fact, readError: readError);
    }
    // Выдан ли бланк по прежней редакции ЭТОГО ряда (ревью D3): выданный
    // предшественник редакции (issued_ancestor_id) бывает и вне ряда —
    // результат, погашенный до ввода заново, его бланк и так
    // «Недействителен». Ряд прочитан выше (chain); не прочитан — гашения
    // нет, и это сказано строкой «Гашение»: от ряда зависит, что станет с
    // выданным бланком, и выбирать вслепую нельзя.
    final chainIssued = issuedBlankInChain(r, chain);
    if (voidBlock == null &&
        voidRight &&
        chainIssued == null &&
        canVoidWrongPatient(r, user, labWorkflow: labOn)) {
      voidBlock = chainUnknownVoidText(chainError);
    }
    final voidable = voidRight && voidBlock == null;
    // «Результат не этого пациента…» (решение владельца 04.12.2026, D3) —
    // единственное гашение выданного: у выданного утверждённого (выдача —
    // с сервера, выше) и у редакции, у которой выдан бланк прежней
    // редакции ряда. Вторичное действие: прочие ошибки исправляют
    // редакцией, и «Исправить (новая редакция)» остаётся первым.
    final wrongPatient =
        writable &&
        canVoidWrongPatient(r, user, labWorkflow: labOn) &&
        (fact?.issued == true || chainIssued == true);
    final shortCode = labOn ? ref.read(studyNoShortCodeProvider) : null;
    await showDetailSheet(
      context,
      title: r.analysisType,
      rows: [
        // Первой строкой, до всего остального: погашенный результат нельзя
        // читать как действующий, и узнать об этом надо ДО того, как глаз
        // зацепится за цифру.
        if (r.voided) ...[
          const DetailRow.section('Запись погашена'),
          // Результат ДРУГОГО пациента (D3) — категорией: значение не
          // «ошибочное», а чужое, и бланк по нему недействителен.
          if (r.wrongPatientVoid)
            const DetailRow('Категория', kWrongPatientCategory, strong: true),
          DetailRow('Причина', r.voidReason ?? 'не указана', strong: true),
          DetailRow('Учёт', voidedUseText(r)),
          if (r.wrongPatientVoid && r.orderId != null)
            DetailRow('Дальше', wrongPatientNextText(r)),
        ] else if (r.isSuperseded) ...[
          // Заменённый редакцией — так же первым: значение признано
          // ошибочным тем, кто его исправил (фаза 4).
          DetailRow.section('Заменён редакцией ${r.replacedByRevisionNo}'),
          DetailRow(
            'Замена',
            supersededLine(r, meId: user?.id, meName: user?.fullName) ?? '',
            strong: true,
          ),
          // Что с бланком — по цепочке редакций (D3): если последнюю
          // редакцию погасили как «результат не этого пациента», бланк
          // заменённого «Недействителен», а не «заменённый».
          DetailRow('Учёт', supersededUseText(chain)),
        ],
        if (revisionLine(r) != null)
          DetailRow('Редакция', revisionLine(r)!, strong: true),
        const DetailRow.section('Пациент'),
        DetailRow('ФИО', r.fullName, strong: true),
        DetailRow(
          'Источник',
          _isLinked(r) ? 'из картотеки' : 'введён вручную, без карты',
        ),
        DetailRow('Год рождения', r.birthYear.toString()),
        if ((r.phone ?? '').trim().isNotEmpty) DetailRow('Телефон', r.phone!),
        const DetailRow.section('Анализ'),
        DetailRow('Вид анализа', r.analysisType),
        DetailRow('Дата', _dmyFromIso(r.date)),
        // Процесс исследования (фаза 3) — у клиники с «Лабораторным
        // процессом» и у записей, внесённых там. У «Цадмир» статусов нет, и
        // строки «статус не вёлся» у каждой её записи были бы шумом.
        if (labOn || r.statusTracked) ...[
          DetailRow('Статус', resultStatusLabel(r), strong: !r.isApproved),
          if (r.orderId != null || r.studyNo != null)
            DetailRow(
              'Исследование',
              studyNoLabel(shortCode, year: r.studyYear, seq: r.studyNo),
            ),
          if (r.collectedAt != null)
            DetailRow('Материал взят', labMomentLabel(r.collectedAt)),
          if (r.performedByName != null)
            DetailRow(
              'Выполнил(а)',
              '${r.performedByName} · ${labMomentLabel(r.performedAt)}',
            ),
          if (r.verifiedByName != null)
            DetailRow(
              'Проверил(а)',
              '${r.verifiedByName} · ${labMomentLabel(r.verifiedAt)}',
            ),
          if (r.approvedByName != null)
            DetailRow(
              'Утвердил(а)',
              [
                r.approvedByName!,
                r.approvedByPosition ?? 'должность не указана',
                labMomentLabel(r.approvedAt),
              ].join(' · '),
            ),
          if (r.labComment != null)
            DetailRow('Комментарий лаборанта', r.labComment!),
          if (r.conclusion != null)
            DetailRow('Заключение', r.conclusion!, strong: true),
          if (!r.isApproved && !r.outOfUse)
            const DetailRow(
              'Бланк пациенту',
              'не выдаётся, пока результат не утверждён — печатается только '
                  'предварительный, без номера',
            ),
          if (voidBlock != null) DetailRow('Гашение', voidBlock, strong: true),
        ],
        if (normsMissing && r.hasResult)
          const DetailRow(
            'Нормы',
            '$kNormsNotApprovedText — отклонения не отмечены, печать только '
                'черновиком без номера',
            strong: true,
          )
        else if (r.templateVersion != null)
          DetailRow('Нормы', 'утверждённая версия № ${r.templateVersion}'),
        // Панель разворачивается построчно: показатель → значение, норма и
        // отклонение из СНИМКА, сделанного при выпуске результата.
        if (r.isPanel) ...[
          for (final v in shown.results)
            DetailRow(
              v.name,
              [
                v.display,
                if (v.refLabel != null) '(норма ${v.refLabel})',
                if (v.isAbnormal) '— ${v.flagLabel}',
                // Почему без оценки — словами («пол не указан»). У записей
                // клиник без модуля этой пометки нет.
                if (!v.isAbnormal && v.flagNote != null) '— ${v.flagNote}',
              ].join(' '),
              strong: v.isAbnormal,
            ),
          if (shown.abnormal.isNotEmpty)
            DetailRow(
              'Отклонений',
              '${shown.abnormal.length} из ${shown.results.length}',
              strong: true,
            ),
          if (shown.hasCritical)
            const DetailRow(
              'Внимание',
              'Есть критические значения — срочная консультация врача',
              strong: true,
            ),
          for (final i in indexes)
            DetailRow(i.name, '${i.display} — ${i.band.label}'),
          // Оговорка (например «индекс валидирован для 35–75 лет») идёт
          // отдельной строкой, а не хвостом к значению: её должно быть видно
          // так же отчётливо, как само число.
          for (final i in indexes.where((i) => i.caveat != null))
            DetailRow('${i.name} — оговорка', i.caveat!),
          if (indexes.isNotEmpty) ...[
            const DetailRow(
              'Возраст для индекса',
              'взят по году рождения на дату анализа (±1 год)',
            ),
            // Показатели из РАЗНЫХ дней — это оговорка, а не мелочь: формула
            // предполагает, что они сняты примерно одновременно.
            if (!fib.sameDay && fib.earliest != null)
              DetailRow(
                'Показатели для индекса',
                'собраны из анализов за '
                    '${_dmyFromIso(fib.earliest!)} – ${_dmyFromIso(fib.latest!)}',
              ),
          ],
          for (final g in gaps) DetailRow('Индексы фиброза', g),
        ] else ...[
          DetailRow(
            'Результат',
            hasResult ? single.text : 'ожидается',
            strong: hasResult,
          ),
          if (single.reference.isNotEmpty)
            DetailRow('Референс (норма)', single.reference),
          if (single.flag.isNotEmpty)
            DetailRow('Заключение', single.flag, strong: true),
          if (hasResult &&
              single.flag.isEmpty &&
              single.note != null &&
              !normsMissing)
            DetailRow('Оценка нормы', single.note!),
        ],
        // История редакций одного исследования — от первой к действующей.
        if (chain != null || chainError != null) ...[
          const DetailRow.section('История редакций'),
          if (chainError != null)
            DetailRow(
              'Не прочитана',
              '$chainError — это не значит, что других редакций нет.',
            )
          else ...[
            for (final c in chain!.items)
              DetailRow(
                c.id == r.id ? 'Эта запись' : 'Редакция ${c.revisionNo}',
                revisionChainRow(c),
                strong: c.id == r.id,
              ),
            if (chain.broken)
              const DetailRow(
                'Неполная',
                'ссылка на редакцию ведёт к записи, которой нет среди '
                    'прочитанных результатов назначения',
              ),
          ],
        ],
      ],
      extra: [
        // У погашенной записи действий нет вовсе. Раньше «Печать» здесь
        // оставалась и выдавала бланк с номером и подписью без единой
        // пометки о гашении — погашенный результат уходил к пациенту как
        // действующий. Править и гасить повторно не дадут правила.
        //
        // Кнопки — по правам (фаза 3): «Изменить», «Привязать к карте» и
        // «Погасить» видит только тот, кого пустят правила; у
        // проверенного и утверждённого правки нет. Исправление
        // утверждённого — редакцией; гашение утверждённого — только пока
        // бланк по нему не выдан (решение владельца 04.12.2026, D1).
        if (!r.outOfUse)
          Builder(
            builder: (sheetCtx) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                GradientButton(
                  label: 'Печать',
                  icon: Icons.print_outlined,
                  onPressed: () {
                    Navigator.of(sheetCtx).pop();
                    _print(r, type);
                  },
                ),
                const SizedBox(height: 10),
                if (revisable) ...[
                  OutlinedButton.icon(
                    key: const ValueKey('detail_revise'),
                    icon: const Icon(Icons.edit_note, size: 18),
                    label: const Text('Исправить (новая редакция)'),
                    onPressed: () {
                      Navigator.of(sheetCtx).pop();
                      _startRevision(r);
                    },
                  ),
                  const SizedBox(height: 10),
                ],
                // Вторичное, ПОСЛЕ «Исправить (новая редакция)»: гашение
                // выданного — только для результата другого пациента (D3).
                if (wrongPatient) ...[
                  TextButton.icon(
                    key: const ValueKey('detail_wrong_patient'),
                    style: TextButton.styleFrom(foregroundColor: AppColors.red),
                    icon: const Icon(Icons.person_off_outlined, size: 18),
                    label: const Text(kWrongPatientAction),
                    onPressed: () {
                      Navigator.of(sheetCtx).pop();
                      _confirmWrongPatient(
                        r,
                        number: fact?.issued == true ? fact?.number : null,
                        // Ряд не прочитан — null, и окно говорит «и бланки
                        // прежних редакций, если они есть»: правила и
                        // реестр гасят весь ряд (окончательная интеграция
                        // D3; раньше здесь стояло `== true`, и окно молчало
                        // о прежних бланках).
                        chain: chainIssued,
                        markerless: fact?.markerless ?? false,
                      );
                    },
                  ),
                  const SizedBox(height: 10),
                ],
                if (!_isLinked(r) &&
                    writable &&
                    canLinkToCard(r, user, labWorkflow: labOn)) ...[
                  OutlinedButton.icon(
                    icon: const Icon(Icons.link, size: 18),
                    label: const Text('Привязать к карте'),
                    onPressed: () {
                      Navigator.of(sheetCtx).pop();
                      _linkToCard(r);
                    },
                  ),
                  const SizedBox(height: 10),
                ],
                if (editable || voidable)
                  Row(
                    children: [
                      if (editable)
                        Expanded(
                          child: OutlinedButton.icon(
                            key: const ValueKey('detail_edit'),
                            icon: const Icon(Icons.edit_outlined, size: 18),
                            label: const Text('Изменить'),
                            onPressed: () {
                              Navigator.of(sheetCtx).pop();
                              _openEdit(r);
                            },
                          ),
                        ),
                      if (editable && voidable) const SizedBox(width: 10),
                      if (voidable)
                        Expanded(
                          child: OutlinedButton.icon(
                            key: const ValueKey('detail_void'),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: AppColors.red,
                            ),
                            icon: const Icon(Icons.block_outlined, size: 18),
                            // Раньше у утверждённого — «Погасить (исправить)»:
                            // гашение было путём исправления (фаза 3). С
                            // фазы 4 исправляют редакцией, а выданный не
                            // гасится вовсе (решение владельца, D1) —
                            // гасят только заведённое по ошибке.
                            label: const Text('Погасить'),
                            onPressed: () {
                              Navigator.of(sheetCtx).pop();
                              _confirmVoid(r);
                            },
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          )
        // Заменённый редакцией — ссылка на заменившую: исправление видно
        // из старой записи, а не только из новой.
        else if (r.isSuperseded && !r.voided)
          Builder(
            builder: (sheetCtx) => OutlinedButton.icon(
              key: const ValueKey('detail_open_revision'),
              icon: const Icon(Icons.arrow_forward, size: 18),
              label: Text('Открыть редакцию ${r.replacedByRevisionNo}'),
              onPressed: () {
                Navigator.of(sheetCtx).pop();
                _openById(r.supersededById!, type);
              },
            ),
          )
        // Исправление в фазе 3: погашенный результат по назначению вносится
        // заново тем же назначением (номер исследования — прежний).
        else if (r.orderId != null && _canReenter(r, user))
          Builder(
            builder: (sheetCtx) => OutlinedButton.icon(
              key: const ValueKey('detail_reenter'),
              icon: const Icon(Icons.restart_alt, size: 18),
              label: const Text('Внести заново по назначению'),
              onPressed: () {
                Navigator.of(sheetCtx).pop();
                _reenterForOrder(r);
              },
            ),
          ),
      ],
    );
  }

  /// Печать / экспорт бланка результата в PDF (кириллический шрифт, превью).
  Future<void> _print(AnalysisRecord r, AnalysisType? type) =>
      _analysisPrinter()(r, type);

  /// Печать бланка с зависимостями, снятыми СЕЙЧАС, пока экран жив.
  ///
  /// ЗАЧЕМ. Кнопка «Печать» живёт и в снэке «Сохранено», а снэк принадлежит
  /// корневому ScaffoldMessenger и переживает уход с экрана. Раньше
  /// обработчик проверял `mounted` и после перехода в другой раздел молча
  /// ничего не делал — пациент у окна, бланка нет, сообщения нет. Так же
  /// устроена печать заключения фиброскана.
  Future<void> Function(AnalysisRecord, AnalysisType?) _analysisPrinter() {
    final me = ref.read(authControllerProvider).user;
    final brand = ref.read(pdfBrandProvider);
    // Журнал доступа и факсимиле — сейчас, пока экран жив (кнопка живёт и
    // в снэке «Сохранено»).
    final accessLog = ref.read(accessLogRepositoryProvider);
    final media = ref.read(staffMediaRepositoryProvider);
    // Три состояния, а не закрытый при неизвестности labWorkflowOnProvider:
    // тот в первые секунды отвечал «не лаборатория», и запись лаборатории
    // без ключа версии вышла бы номерным бланком с флагами по черновым
    // нормам справочника.
    final labState = ref.read(labWorkflowStateProvider);
    final messenger = ScaffoldMessenger.of(context);
    final errorColor = Theme.of(context).colorScheme.error;
    // Бланк лаборатории (фаза 3, P4): номер — только утверждённому
    // результату по утверждённой версии норм, тем же пакетом, что шаг
    // счётчика и запись о выдаче со снимком; иначе предварительный
    // «ПРЕДВАРИТЕЛЬНЫЙ, НЕ УТВЕРЖДЁН» без номера. Прежний путь ниже
    // (issueDocumentNumber) выдал бы номер черновику «готово» или
    // «проверено» — у лаборатории его нет. У «Цадмир» (модуль выключен)
    // ничего не собирается вовсе: печать ровно прежняя.
    // Пока ворота неизвестны, принтер не собирается заранее: запись без
    // ключа версии ниже получит отказ словами, а запись лаборатории
    // соберёт его в момент печати (экран ещё жив — печать из журнала).
    final labPrinter = labState == LabWorkflowState.on
        ? labBlankPrinter(context, ref)
        : null;
    // Простой режим (модуль «Бланк без утверждения»): запись прежней формы
    // по виду-панели печатается настоящим бланком лаборатории. Закрыт, пока
    // документ клиники неизвестен, — тогда печать прежняя.
    final simplePrinter =
        labState == LabWorkflowState.off && ref.read(labBlankSimpleProvider)
        ? labBlankSimplePrinter(context, ref)
        : null;
    return (r, type) async {
      // Последний рубеж: кнопок печати у погашенной записи нет, но бланк с
      // номером и подписью без единой пометки о гашении выглядел бы как
      // действующий результат, и по нему могли бы назначить лечение. Раньше
      // погашенный анализ печатался из меню и из детального просмотра.
      if (r.voided) {
        messenger.showSnackBar(
          SnackBar(
            content: const Text(
              'Запись погашена — бланк по ней не выдаётся. '
              'Если нужен бланк, внесите анализ заново.',
            ),
            backgroundColor: errorColor,
          ),
        );
        return;
      }
      // Заменённый редакцией (фаза 4) — так же: новый бланк по исправленному
      // значению выдал бы ошибку пациенту второй раз. Выданный раньше бланк
      // повторяется дубликатом из реестра (с пометкой «заменён»).
      if (r.isSuperseded) {
        messenger.showSnackBar(
          SnackBar(
            content: Text(supersededPrintText(r.replacedByRevisionNo)),
            backgroundColor: errorColor,
          ),
        );
        return;
      }
      // Путь печати (analysisPrintRoute). Неизвестно, лаборатория ли это, а
      // запись сама не решает (ключа версии нет) — не печатаем и не берём
      // номер, говорим почему. Запись процесса исследования (со статусом)
      // прежним путём не печатается НИКОГДА (ревью фазы 3): при выключенном
      // модуле она уходила бланком с номером, подписанным тем, кто нажал
      // «Печать», хотя её никто не утверждал.
      final route = analysisPrintRoute(r, labState);
      if (route == AnalysisPrintRoute.unknown ||
          route == AnalysisPrintRoute.labModuleOff) {
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              route == AnalysisPrintRoute.unknown
                  ? kLabWorkflowUnknownPrintText
                  : kLabResultModuleOffPrintText,
            ),
            backgroundColor: errorColor,
          ),
        );
        return;
      }
      final labOn = route == AnalysisPrintRoute.lab;
      if (!labOn && simplePrinter != null && labBlankSimplePrints(r, type)) {
        await simplePrinter.print(r, type!);
        return;
      }
      // Клиника с «Лабораторным процессом» (или запись из неё, пока ворота
      // неизвестны) — бланк лаборатории; он сам решает, номерной или
      // предварительный, и пишет журнал доступа (P5).
      if (labOn) {
        var printer = labPrinter;
        if (printer == null && mounted) printer = labBlankPrinter(context, ref);
        if (printer == null) {
          messenger.showSnackBar(
            SnackBar(
              content: const Text(kLabWorkflowUnknownPrintText),
              backgroundColor: errorColor,
            ),
          );
          return;
        }
        await printer.print(r);
        return;
      }
      // Результат без утверждённых норм (клиника с «Лабораторным
      // процессом») — только внутренний черновик: водяной знак, без норм и
      // БЕЗ НОМЕРА. Номер не берётся вовсе: нумеруются бланки, выданные
      // пациенту, а черновик не выдаётся, и дыра в нумерации от него была
      // бы хуже, чем её отсутствие.
      final draft = analysisPrintsAsDraft(r, labWorkflow: labOn);
      try {
        // Номер выдаётся В МОМЕНТ печати: нумеруются выданные бланки, а не
        // записи в журнале. Если счётчик недоступен, печать не блокируется —
        // бланк выйдет без номера и QR.
        // Номер не только присваивается, но и РЕГИСТРИРУЕТСЯ: иначе
        // предъявленный бланк не с чем сверить.
        final documentNumber = draft
            ? null
            : await issueDocumentNumber(
                FirebaseFirestore.instance,
                kind: 'analysis_result',
                entity: 'analysis',
                entityId: r.id,
                patientName: r.fullName,
              );
        // Факсимиле — из staff_media, иначе из профиля (фаза 5в).
        final facsimile = await media.ownFacsimile(me);
        await printAnalysisRecord(
          r,
          type,
          brand: brand,
          labWorkflow: labOn,
          documentNumber: documentNumber,
          specialistName: me?.fullName,
          specialistPosition: me?.position,
          signaturePng: facsimile.png,
        );
        // Журнал доступа (фаза 5в): результат ушёл из системы — и
        // черновик тоже (ТЗ 7). Запись без карты пациента журнал не пишет.
        unawaited(
          accessLog.log(
            patientId: r.patientId ?? '',
            action: kAccessPrint,
            objectId: draft
                ? '$kAccessObjAnalysisDraft${r.id}'
                : '$kAccessObjAnalysisPrint${documentNumber ?? r.id}',
          ),
        );
        if (draft) {
          messenger.showSnackBar(
            const SnackBar(
              content: Text(
                'Напечатан внутренний черновик без номера: референсные '
                'значения не утверждены. Пациенту выдаётся бумажный бланк '
                'лаборатории.',
              ),
            ),
          );
        }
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

  /// Печать бланка по записи [id], ПЕРЕЧИТАННОЙ из базы в момент нажатия
  /// кнопки в снэке «Сохранено».
  ///
  /// ЗАЧЕМ. Раньше снэк печатал объект, прочитанный сразу после создания:
  /// запись успевали исправить или погасить, а бланк с номером уходил по
  /// старому снимку. Свежая версия проходит через [_analysisPrinter], который
  /// погашенное не печатает. Если вид анализа в записи успели сменить, вид
  /// берётся заново — иначе единицы и норма на бланке были бы от прежнего.
  Future<void> Function() _freshAnalysisPrinter(
    AnalysisRecord created,
    AnalysisType? typeAtSave,
  ) {
    final printer = _analysisPrinter();
    final repo = ref.read(analysesRepositoryProvider);
    final allTypes =
        ref.read(analysisTypesProvider).valueOrNull ?? const <AnalysisType>[];
    final messenger = ScaffoldMessenger.of(context);
    final errorColor = Theme.of(context).colorScheme.error;
    void fail(String message) => messenger.showSnackBar(
      SnackBar(content: Text(message), backgroundColor: errorColor),
    );
    return () async {
      final AnalysisRecord? fresh;
      try {
        fresh = await repo.byId(created.id);
      } catch (e) {
        fail(friendlyError(e));
        return;
      }
      // Записи нет или она чужой клиники (снэк пережил смену сессии) —
      // говорим это словами, а не молчим.
      if (fresh == null) {
        fail(
          'Запись не найдена — бланк не напечатан. '
          'Откройте анализ в журнале.',
        );
        return;
      }
      final type = fresh.analysisType == created.analysisType
          ? typeAtSave
          : findAnalysisTypeFor(allTypes, fresh);
      await printer(fresh, type);
    };
  }

  // ── Журнал анализов (отчёт за период) ─────────────────────────────────────

  /// Открывает небольшой выбор периода (сегодня / 7 дней / 30 дней) и строит
  /// журнал-таблицу PDF за выбранный период поверх текущего списка записей.
  Future<void> _openJournalExport(
    AsyncValue<List<AnalysisRecord>> records,
  ) async {
    final choice = await showModalBottomSheet<_JournalPeriod>(
      context: context,
      builder: (sheetCtx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 4),
              child: Row(
                children: [
                  Icon(
                    Icons.summarize_outlined,
                    size: 20,
                    color: AppColors.accent,
                  ),
                  SizedBox(width: 8),
                  Text(
                    'Журнал анализов — за период',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: AppColors.ink,
                    ),
                  ),
                ],
              ),
            ),
            for (final p in _JournalPeriod.values)
              ListTile(
                leading: Icon(p.icon, color: AppColors.accent),
                title: Text(p.title),
                onTap: () => Navigator.of(sheetCtx).pop(p),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (choice == null || !mounted) return;
    await _generateJournal(choice);
  }

  /// Собирает журнал анализов за период и строит PDF или выгрузку.
  ///
  /// Записи запрашиваются С СЕРВЕРА за выбранный период. РАНЬШЕ журнал
  /// строился из уже загруженного списка экрана — а это `list()` с лимитом
  /// 200 свежих записей, профильтрованный по дате. За тридцать дней работы
  /// лаборатории двухсот записей не хватает и близко, но шапка бланка всё
  /// равно печатала «Всего записей: N» и выдавала часть за журнал периода.
  /// Серверная выборка `listForPeriod` при этом существовала и не вызывалась.
  Future<void> _generateJournal(_JournalPeriod period) async {
    final types =
        ref.read(analysisTypesProvider).valueOrNull ?? const <AnalysisType>[];
    final now = DateTime.now();
    final from = now.subtract(Duration(days: period.days - 1));
    final fromIso = _isoDate(from);
    final toIso = _isoDate(now);

    AnalysisRecordList filtered;
    try {
      filtered = await ref
          .read(analysesRepositoryProvider)
          .listForPeriod(DateRange(from, now));
    } catch (e) {
      if (mounted) _snack(friendlyError(e), error: true);
      return;
    }
    if (!mounted) return;
    filtered.sort((a, b) => b.date.compareTo(a.date));

    // Упор в потолок означает, что записей в периоде больше, чем выгружено.
    // Журнал тогда НЕПОЛНЫЙ, и об этом сказано в шапке бланка и в заголовке
    // выгрузки: бумага уходит из системы и сверяется уже без экрана. Признак
    // считает репозиторий по ПРИШЕДШИМ документам: раньше здесь сравнивали
    // длину разобранного списка, и нечитаемая запись маскировала упор.
    final truncated = filtered.truncated;
    // Нечитаемые записи в журнал не попадают — и «Всего записей: N» без
    // пометки выдавало бы часть за целое.
    final unreadable = filtered.unreadable;

    if (filtered.isEmpty) {
      _snack(
        unreadable > 0
            ? 'Записи за период есть, но прочитать их не удалось '
                  '($unreadable) — журнал не построен. Сообщите администратору.'
            : 'За выбранный период записей нет',
        error: unreadable > 0,
      );
      return;
    }

    final basePeriodLabel = period == _JournalPeriod.today
        ? 'за ${_dmyFromIso(toIso)}'
        : 'за период ${_dmyFromIso(fromIso)} – ${_dmyFromIso(toIso)}';
    final periodLabel = [
      basePeriodLabel,
      if (truncated) 'ДАННЫЕ НЕПОЛНЫЕ (показаны не все записи)',
      if (unreadable > 0)
        'НЕ ПРОЧИТАНО ЗАПИСЕЙ: $unreadable (в журнал не вошли)',
    ].join(' — ');

    // Пользователь выбирает: печать (PDF → принтер) или выгрузка в Excel.
    final format = await pickExportFormat(context);
    if (format == null || !mounted) return;

    // Журнал уходит из системы: пока неизвестно, лаборатория ли это, записи
    // без ключа версии вышли бы с флагами по черновым нормам справочника
    // (labWorkflowOnProvider при неизвестности отвечал «не лаборатория»).
    final labOn = labWorkflowForRecords(
      filtered,
      ref.read(labWorkflowStateProvider),
    );
    if (labOn == null) {
      _snack(kLabWorkflowUnknownPrintText, error: true);
      return;
    }

    try {
      if (format == ExportFormat.printPdf) {
        await printAnalysesJournal(
          records: filtered,
          types: types,
          periodLabel: periodLabel,
          brand: ref.read(pdfBrandProvider),
          labWorkflow: labOn,
        );
      } else {
        // Те же колонки, что и в PDF-журнале (analyses_journal_pdf.dart):
        // Дата · ФИО · Г.р. · Вид анализа · Результат (+ флаг отклонения).
        const headers = <String>[
          'Дата',
          'ФИО',
          'Г.р.',
          'Вид анализа',
          'Результат',
        ];
        final rows = <List<Object?>>[];
        // Ряд редакций заменённых — по всем записям периода (ревью D3).
        final chains = SupersededChains.of(filtered);
        for (final r in filtered) {
          final type = findAnalysisTypeFor(types, r);
          // Та же ячейка, что в PDF-журнале (journalResultCell): у панели —
          // перечень показателей с пометкой отклонения у каждого (раньше
          // выполненная панель уходила в файл как «ожидается»); у одиночного
          // — значение и заключение. Пометка о гашении — ниже, со значением.
          final withFlag = journalResultCell(
            r.withoutRetirementMarks(),
            type,
            labWorkflow: labOn,
          );
          // Пометка погашенного или заменённого редакцией (фаза 4) — та же,
          // что в PDF-журнале (и с рядом «не этого пациента», D3).
          final retired = journalRetiredMark(r, chains: chains);
          rows.add(<Object?>[
            _dmyFromIso(r.date),
            r.fullName,
            r.birthYear,
            r.analysisType,
            // Выгрузка уходит из системы и живёт своей жизнью, поэтому пометка
            // едет вместе со значением: файл, где погашенный или исправленный
            // результат выглядит как действующий, опаснее отсутствия файла.
            retired != null ? '$withFlag — $retired' : withFlag,
          ]);
        }
        await exportRowsToXlsx(
          fileName: 'Журнал_анализов_${_isoDate(DateTime.now())}',
          sheetName: 'Анализы',
          title: periodLabel,
          headers: headers,
          rows: rows,
        );
      }
      // Журнал доступа к медданным (P5): выгрузка уходит из системы — по
      // записи на каждого пациента журнала. С фазы 5в — в каждой клинике
      // (решение владельца 06.12.2026, ответ 3).
      await ref
          .read(accessLogRepositoryProvider)
          .logExport(
            patientIds: filtered.map((r) => r.patientId),
            objectId: 'analyses_journal:$fromIso..$toIso',
          );
    } catch (e) {
      if (mounted) _snack(friendlyError(e), error: true);
    }
  }

  /// Открывает диалог правки записи (дозаполнить результат / исправить данные).
  ///
  /// Запись со статусом (клиника с «Лабораторным процессом», фаза 3) —
  /// бланком лаборатории: правка черновика/«готово» с переходом «Готово»,
  /// исполнителем и шагом назначения одним пакетом (`openLabResultEdit`).
  /// Прежний диалог статуса не знает и переход не сделал бы.
  Future<void> _openEdit(AnalysisRecord r) async {
    if (r.statusTracked) {
      final saved = await openLabResultEdit(context, ref, record: r);
      if (saved && mounted) _invalidateAfterMutation();
      return;
    }
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _EditAnalysisDialog(r),
    );
    if (saved == true && mounted) {
      _invalidateAfterMutation();
      _snack('Запись обновлена');
    }
  }

  /// Гашение ошибочной записи. Причина обязательна и уходит в аудит.
  ///
  /// Не удаление: результат анализа — медицинский факт, на который могли
  /// опереться при назначении лечения. Он остаётся видимым и перечёркнутым, а
  /// из расчётов (FIB-4, динамика) выбывает.
  Future<void> _confirmVoid(AnalysisRecord r) async {
    // Выданный утверждённый не гасится (решение владельца 04.12.2026, D1).
    // Карточка проверила это при открытии, но бланк могли выдать на другом
    // рабочем месте, пока она была открыта, — перепроверка с сервера ДО окна
    // причины: иначе человек вписывал бы причину ради отказа.
    if (voidNeedsIssueCheck(r)) {
      IssuedBlankFact? fact;
      String? readError;
      try {
        fact = await ref.read(analysesRepositoryProvider).issuedBlankFact(r.id);
      } catch (e) {
        readError = friendlyError(e);
      }
      if (!mounted) return;
      final block = issuedVoidBlock(r, fact, readError: readError);
      if (block != null) {
        await _explainNoVoid(r, block);
        return;
      }
    }
    // Редакция, у которой пациенту выдан бланк предшественника (D3): как
    // погасить — решает, что станет с этим бланком. Обычное гашение
    // оставляет его «Заменён» (дубликат печатается), «результат не этого
    // пациента» делает недействительными бланки всего ряда редакций.
    // Выбрать надо сейчас: категорию погашенной записи не дописать.
    //
    // Выбор — только если бланк выдан по прежней редакции ЭТОГО ряда (ревью
    // D3): выданный предшественник бывает и вне ряда (погашенный до ввода
    // заново — его бланк и так «Недействителен»), и тогда «бланк прежней
    // редакции останется «Заменён»» было бы неправдой. Ряд читается здесь
    // (меню «⋮» его не знает); не прочитан — гашения нет, словами.
    final user = ref.read(authControllerProvider).user;
    if (chainHasIssuedBlank(r) &&
        canVoidWrongPatient(
          r,
          user,
          labWorkflow: ref.read(labWorkflowOnProvider),
        )) {
      RevisionChain? chain;
      String? chainError;
      final oid = r.orderId;
      if (oid != null) {
        try {
          final forOrder = await ref
              .read(analysesRepositoryProvider)
              .listForOrder(oid);
          chain = revisionChain(r, forOrder);
        } catch (e) {
          chainError = friendlyError(e);
        }
        if (!mounted) return;
      }
      final inChain = issuedBlankInChain(r, chain);
      if (inChain == null) {
        _snack(
          chainUnknownVoidText(chainError),
          error: true,
          duration: const Duration(seconds: 10),
        );
        return;
      }
      if (inChain) {
        final choice = await _askVoidKind(r, chain);
        if (choice == null || !mounted) return;
        if (choice == _VoidChoice.wrongPatient) {
          await _confirmWrongPatient(r, chain: true);
          return;
        }
      }
    }
    // Исправление утверждённого результата с фазы 4 — новой редакцией:
    // история исправления и выданный бланк («взамен») сохраняются. Гашение —
    // для записи, заведённой по ошибке; после него результат вносится
    // заново по тому же назначению. Сказать это до гашения.
    final correction = r.isRevision
        // Редакция: гашение не возвращает заменённый ею результат (он
        // заморожен) — по исследованию не останется действующего. Сказать
        // до гашения (интеграция фазы 4а).
        ? ' Это редакция ${r.revisionNo}: погашение НЕ вернёт результат, '
              'который она заменила, — он останется заменённым, и по '
              'исследованию не будет действующего результата, пока его не '
              'внесут заново по назначению. Если в редакции ошибка — '
              'исправьте её значения («Изменить»), а не гасите.'
        : r.statusTracked && r.orderId != null
        ? (r.isApproved
              // Сюда доходит только утверждённый, по которому бланк НЕ
              // выдан (проверено выше с сервера): выданный не гасится
              // (решение владельца 04.12.2026, D1). Раньше окно
              // предупреждало, что после гашения выданного новый бланк
              // выйдет «взамен» него (ревью фазы 4а), — теперь такого
              // гашения нет.
              ? ' Бланк по этой записи пациенту не выдавался. Если нужно '
                    'исправить значение — закройте это окно и нажмите '
                    '«Исправить (новая редакция)». Гасят запись, заведённую по '
                    'ошибке; после гашения результат вносится заново по тому '
                    'же назначению.'
              : ' Чтобы исправить результат, после гашения внесите его заново '
                    'по тому же назначению — номер исследования сохранится.')
        : '';
    final reason = await askReason(
      context,
      title: 'Погасить запись?',
      message:
          'Анализ «${r.analysisType}» — ${r.fullName}. Запись останется в '
          'карте перечёркнутой, но перестанет учитываться в расчётах и '
          'графиках. Причина попадёт в журнал.$correction',
      confirmText: 'Погасить',
    );
    if (reason == null || !mounted) return;
    try {
      await ref
          .read(analysesRepositoryProvider)
          .voidRecord(r.id, reason: reason);
      _invalidateAfterMutation();
      if (!mounted) return;
      final voided = r.copyWith(voided: true);
      if (r.orderId != null && _canReenter(voided, user)) {
        _snack(
          'Запись погашена',
          action: SnackBarAction(
            label: 'Внести заново',
            onPressed: () => _reenterForOrder(voided),
          ),
          duration: const Duration(seconds: 8),
        );
      } else {
        _snack('Запись погашена');
      }
    } catch (e) {
      if (mounted) _snack(friendlyError(e), error: true);
    }
  }

  /// Как погасить редакцию [r], у которой выдан бланк предшественника:
  /// обычное гашение или «результат не этого пациента» — с честными
  /// последствиями каждого (D3). `null` — отказались. [chain] — прочитанный
  /// ряд [r]: от его длины зависит, будет ли у бланка прежней редакции
  /// дубликат ([ordinaryChainVoidText]).
  Future<_VoidChoice?> _askVoidKind(AnalysisRecord r, RevisionChain? chain) =>
      showDialog<_VoidChoice>(
        context: context,
        builder: (ctx) {
          Widget option(
            _VoidChoice value,
            String key,
            String title,
            String t,
          ) => OutlinedButton(
            key: ValueKey(key),
            style: OutlinedButton.styleFrom(
              alignment: Alignment.centerLeft,
              padding: const EdgeInsets.all(12),
            ),
            onPressed: () => Navigator.of(ctx).pop(value),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 4),
                Text(
                  t,
                  style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
                ),
              ],
            ),
          );
          return AlertDialog(
            title: Text('Как погасить редакцию ${r.revisionNo}?'),
            content: SizedBox(
              width: 460,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'По прежней редакции этого исследования пациенту выдан '
                    'бланк. Что случилось?',
                    style: TextStyle(fontSize: 13, color: AppColors.sub),
                  ),
                  const SizedBox(height: 12),
                  option(
                    _VoidChoice.ordinary,
                    'void_choice_ordinary',
                    'Обычное гашение',
                    ordinaryChainVoidText(r, chain),
                  ),
                  const SizedBox(height: 8),
                  option(
                    _VoidChoice.wrongPatient,
                    'void_choice_wrong_patient',
                    kWrongPatientCategory,
                    kWrongPatientChainChoiceText,
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: const Text('Отмена'),
              ),
            ],
          );
        },
      );

  /// Гашение «результат не этого пациента» (решение владельца 04.12.2026,
  /// D3): когда применять, что будет с бланками, расчётами и назначением —
  /// в окне причины; причина обязательна. [number] — номер бланка,
  /// выданного по самой записи (`null` — не выдан или не прочитан);
  /// [chain] — бланк выдан по прежней редакции этого ряда
  /// (`issuedBlankInChain`; `null` — ряд не прочитан); [markerless] — бланк
  /// записи выдан до маркеров выдачи (фаза 3).
  ///
  /// Это единственное гашение выданного: правила пропускают его только с
  /// категорией и только у держателя `analyses.approve`. Запись выбывает
  /// из учёта так же, как погашенная; реестр называет бланк и бланки
  /// прежних редакций «Недействителен».
  Future<void> _confirmWrongPatient(
    AnalysisRecord r, {
    String? number,
    bool? chain = false,
    bool markerless = false,
  }) async {
    final reason = await askReason(
      context,
      title: 'Результат не этого пациента',
      message:
          'Анализ «${r.analysisType}» — ${r.fullName}.\n'
          '${wrongPatientVoidText(number: number, chain: chain, markerless: markerless)}',
      hint: 'чья пробирка, какое назначение перепутано…',
      confirmText: 'Погасить как «не этого пациента»',
    );
    if (reason == null || !mounted) return;
    try {
      await ref
          .read(analysesRepositoryProvider)
          .voidRecord(r.id, reason: reason, kind: kVoidKindWrongPatient);
      _invalidateAfterMutation();
      if (!mounted) return;
      final user = ref.read(authControllerProvider).user;
      final voided = r.copyWith(voided: true, voidKind: kVoidKindWrongPatient);
      const done =
          'Погашено как «результат не этого пациента» — бланк в '
          'реестре недействителен';
      if (r.orderId != null && _canReenter(voided, user)) {
        _snack(
          done,
          action: SnackBarAction(
            label: 'Внести заново',
            onPressed: () => _reenterForOrder(voided),
          ),
          duration: const Duration(seconds: 8),
        );
      } else {
        _snack(done);
      }
    } catch (e) {
      if (mounted) _snack(friendlyError(e), error: true);
    }
  }

  /// Погасить [r] нельзя — по нему выдан бланк (или выдачу не удалось
  /// проверить): [why] словами и, если можно, сразу «Исправить (новая
  /// редакция)» — исправление выданного результата (решение владельца
  /// 04.12.2026, D1).
  Future<void> _explainNoVoid(AnalysisRecord r, String why) async {
    final user = ref.read(authControllerProvider).user;
    final revisable = canStartRevision(
      r,
      user,
      labWorkflow: ref.read(labWorkflowOnProvider),
      foreign: ClinicScope.isForeign,
    );
    if (!revisable) {
      _snack(why, error: true, duration: const Duration(seconds: 10));
      return;
    }
    final revise = await confirmDialog(
      context,
      title: 'Погасить нельзя',
      message: why,
      confirmLabel: 'Исправить (новая редакция)',
      danger: false,
    );
    if (revise && mounted) await _startRevision(r);
  }

  /// Внести заново по назначению погашенный результат [r] — только у
  /// клиники с «Лабораторным процессом»: у «Цадмир» назначение закрывается
  /// прежним путём экрана, и этой кнопки там нет.
  bool _canReenter(AnalysisRecord r, AuthUser? user) =>
      r.voided &&
      r.orderId != null &&
      ref.read(labWorkflowStateProvider) == LabWorkflowState.on &&
      !ClinicScope.isForeign &&
      user != null &&
      user.can('analyses.write') &&
      user.can('orders.read');

  Future<void> _reenterForOrder(AnalysisRecord r) async {
    try {
      final order = await ref.read(ordersRepositoryProvider).byId(r.orderId!);
      if (!mounted) return;
      if (order == null) {
        _snack(
          'Назначение этой записи не найдено — внесите результат в форме '
          '«Новая запись».',
          error: true,
        );
        return;
      }
      final saved = await openLabResultEntry(context, ref, order: order);
      if (saved && mounted) _invalidateAfterMutation();
    } catch (e) {
      if (mounted) _snack(friendlyError(e), error: true);
    }
  }

  /// «Исправить (новая редакция)» (фаза 4): причина, затем бланк ввода со
  /// значениями исправляемого.
  Future<void> _startRevision(AnalysisRecord r) async {
    try {
      final saved = await openLabResultRevision(context, ref, record: r);
      if (saved && mounted) _invalidateAfterMutation();
    } catch (e) {
      if (mounted) _snack(friendlyError(e), error: true);
    }
  }

  /// Открыть запись [id] (редакцию, заменившую показанную) — свежим чтением.
  Future<void> _openById(String id, AnalysisType? type) async {
    try {
      final rec = await ref.read(analysesRepositoryProvider).byId(id);
      if (!mounted) return;
      if (rec == null) {
        _snack(
          'Редакция не найдена — возможно, у вас нет к ней доступа или список '
          'устарел.',
          error: true,
        );
        return;
      }
      await _openDetail(rec, type);
    } catch (e) {
      if (mounted) _snack(friendlyError(e), error: true);
    }
  }

  static bool _isLinked(AnalysisRecord r) =>
      r.patientId != null && r.patientId!.isNotEmpty;

  /// «Привязать к карте» — для анализа, внесённого без карты.
  ///
  /// ЗАЧЕМ. Такая запись попадает в карту пациента только при совпадении
  /// ФИО и не видна контролю наблюдения. Поиск на этом экране долго не
  /// находил часть картотеки, и анализы вносили вручную — без привязки они
  /// так и остались бы вне истории пациента. Перед привязкой показываем, ЧТО
  /// к ЧЕМУ привязывается: ошибка тут переносит анализ в чужую карту.
  Future<void> _linkToCard(AnalysisRecord r) async {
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
      title: 'Привязать анализ к карте?',
      message:
          'Анализ «${r.analysisType}» от ${_dmyFromIso(r.date)}: '
          '${r.fullName}, ${r.birthYear} г.р.\n'
          'Карта № ${p.mrn}: ${p.fullName}'
          '${p.birthYear > 0 ? ', ${p.birthYear} г.р.' : ''}.$yearNote',
      confirmLabel: 'Привязать',
      danger: yearDiffers,
    );
    if (!ok || !mounted) return;
    try {
      await ref
          .read(analysesRepositoryProvider)
          .linkToPatient(
            r.id,
            patientId: p.id,
            patientLabel: '№ ${p.mrn} (${p.fullName})',
          );
      _invalidateAfterMutation();
      // Привязанная запись входит в контроль наблюдения и уходит из его
      // перечня «без карты» — recall-лист держится в памяти и без этого
      // показывал бы её непривязанной до ручного обновления. Без модуля
      // «Наблюдение» листа нет, и будить его запросы незачем.
      if (ref.read(moduleOnProvider(kModFollowup))) {
        ref.invalidate(followUpTasksProvider);
      }
      if (mounted) _snack('Анализ привязан к карте ${p.fullName}');
    } on StateError catch (e) {
      if (mounted) _snack(e.message, error: true);
    } catch (e) {
      if (mounted) _snack(friendlyError(e), error: true);
    }
  }

  // ── UI ───────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    // Намерение «ввести анализ этому пациенту» может прийти, когда экран уже
    // открыт: кассир сам зашёл в «Анализы» и нажал «К анализам» на ещё
    // видимом снэке регистратуры. Переход на тот же адрес initState не
    // повторяет, и раньше намерение оставалось в провайдере до конца сессии —
    // и молча подставлялось при следующем заходе, уже другому пациенту.
    ref.listen<String?>(analysesPrefillProvider, (_, id) {
      if (id != null) Future.microtask(_applyPrefill);
    });
    final records = ref.watch(analysesListProvider);
    // Активные виды — для выпадашки ввода; все виды — для сопоставления при
    // отображении (запись может ссылаться на отключённый ныне вид).
    final activeTypes =
        ref.watch(activeAnalysisTypesProvider).valueOrNull ??
        const <AnalysisType>[];
    final allTypes =
        ref.watch(analysisTypesProvider).valueOrNull ?? const <AnalysisType>[];
    // В клинике с «Лабораторным процессом» формы нет вовсе (фаза 3):
    // результат там рождается только по назначению со взятым материалом —
    // номер исследования, пациент и вид из назначения (правила закрыли
    // прежнее создание без назначения). Пустая форма с отказом на
    // «Сохранить» была бы кнопкой без действия.
    final labOnForForm =
        ref.watch(labWorkflowStateProvider) == LabWorkflowState.on;
    // Форма (или подсказка о вводе по назначению) — тому, кого правила
    // пустят: `analyses.write`, домашняя клиника; остальным — «просмотр и
    // печать». В ЛЮБОЙ клинике (фаза 5а). До 5а у «Цадмир» форму видел
    // каждый, кто открыл экран: права клиента шли из роли, а правила — из
    // сохранённых staff.permissions, и врач с «Анализы: ввод результатов»
    // по галочке иначе потерял бы форму (ревью фазы 3). Теперь права
    // клиента — тот же сохранённый список, и «Сохранить», которому правила
    // откажут, — дефект.
    final user = ref.watch(authControllerProvider).user;
    final writable =
        user != null && !ClinicScope.isForeign && user.can('analyses.write');
    final Widget form = !writable
        ? const _ReadOnlyNotice(key: ValueKey('analyses_read_only'))
        : labOnForForm
        ? const _LabEntryHint(key: ValueKey('analyses_lab_entry_hint'))
        : _formCard(activeTypes);
    final list = _listCard(records, allTypes);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Анализы'),
        actions: [
          TextButton.icon(
            onPressed: () => _openJournalExport(records),
            icon: const Icon(Icons.summarize_outlined, size: 20),
            label: const Text('Отчёт / Экспорт'),
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.onSurface,
            ),
          ),
          const SizedBox(width: 8),
        ],
      ),
      // Две колонки решаются по ширине ТЕЛА экрана, а не всего окна: раньше
      // считалось `MediaQuery.width >= 1000`, хотя 248 px занимает боковое
      // меню, и на ноутбуке с окном 1000–1200 px форма и журнал сжимались
      // так, что ФИО рвалось по три-четыре буквы на строку.
      body: LayoutBuilder(
        builder: (context, c) {
          final wide = c.maxWidth >= 1000;
          return SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: wide
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(flex: 2, child: form),
                      const SizedBox(width: 16),
                      Expanded(flex: 3, child: list),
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

  Widget _formCard(List<AnalysisType> activeTypes) {
    // Подсказка о том, чего лишится анализ без карты, называет только
    // подключённые функции: у клиники без «Назначений» и «Наблюдения»
    // обещание «не закроет назначение» было бы о том, чего у неё нет.
    final ordersOn = ref.watch(moduleOnProvider(kModOrders));
    final followupOn = ref.watch(moduleOnProvider(kModFollowup));
    final noCardHint = ordersOn && followupOn
        ? 'Без карты анализ не закроет назначение и не попадёт в контроль '
              'наблюдения.'
        : ordersOn
        ? 'Без карты анализ не закроет назначение.'
        : followupOn
        ? 'Без карты анализ не попадёт в контроль наблюдения.'
        : 'Без карты анализ попадёт в карту пациента только при совпадении '
              'ФИО.';
    // Имена для выпадашки: из справочника, иначе — стандартный список (в
    // клинике с «Лабораторным процессом» — ничего: пустой справочник там
    // «не заполнен», а не повод подсунуть чужой список). Текущее выбранное
    // значение всегда включаем, чтобы dropdown не упал.
    //
    // Пока неизвестно, лаборатория ли это (labWorkflowState), запасного
    // списка тоже нет: раньше в эти секунды лаборатория видела
    // гепатологический список «Цадмир» (labWorkflowOnProvider закрыт при
    // неизвестности, то есть отвечал «не лаборатория»).
    final labState = ref.watch(labWorkflowStateProvider);
    final labOn = labState == LabWorkflowState.on;
    final labUnknown = labState == LabWorkflowState.unknown;
    // Простой режим («Бланк без утверждения») — тоже лаборатория: пустой
    // справочник там «не заполнен», а не повод для списка «Цадмир».
    final names = entryAnalysisTypeNames(
      activeTypes,
      _analysisType,
      labWorkflow: labOn || labUnknown || ref.watch(labBlankSimpleProvider),
    );
    final selectedType = findAnalysisType(activeTypes, _analysisType);

    return AppCard(
      child: Form(
        key: _formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _SectionTitle(
              icon: Icons.add_chart_outlined,
              text: 'Новая запись',
            ),
            const SizedBox(height: 14),
            // Поиск пациента в картотеке — по желанию: подставит ФИО, год и
            // телефон. Телефон затем можно поправить; ФИО и год у пациента из
            // картотеки меняются только сменой пациента (см. поля ниже).
            // Окно поиска общее для всей программы — см. [_pickFromCard].
            OutlinedButton.icon(
              onPressed: _pickFromCard,
              icon: const Icon(Icons.search, size: 18),
              label: const Text('Найти пациента в картотеке'),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'По ФИО, телефону или № карты. $noCardHint',
                style: const TextStyle(fontSize: 11.5, color: AppColors.sub),
              ),
            ),
            // Плашка видна и у пациента, введённого вручную, когда он остался
            // в форме после сохранения: иначе сменить его можно было бы, только
            // стирая три поля по одному.
            if (_patientId != null || _fullName.text.trim().isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Row(
                  children: [
                    Icon(
                      _patientId != null
                          ? Icons.badge_outlined
                          : Icons.edit_note_outlined,
                      size: 16,
                      color: AppColors.accent,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      // ФИО карты — прямо в плашке: пациент остаётся после
                      // сохранения, и по безымянному «из картотеки» не
                      // понять, чья карта получит следующий анализ.
                      child: Text(
                        _patientId != null
                            ? 'Из картотеки: ${_fullName.text.trim()}'
                            : 'Пациент введён вручную',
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
                      onPressed: _clearPatient,
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        minimumSize: const Size(0, 32),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      // Пациент теперь остаётся после сохранения, поэтому
                      // кнопка — явная смена пациента (полный сброс), а не
                      // «ввести вручную».
                      child: const Text('Другой пациент'),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 12),
            // ФИО (и год, если он есть в карте) у пациента из картотеки —
            // только для чтения. Пациент теперь остаётся в форме после
            // сохранения, и раньше следующего пациента вписывали поверх
            // прежнего: ФИО менялось, а привязка к карте — нет. Анализ Б
            // уходил в карту А, закрывал назначение А и оценивался по полу
            // и возрасту А, а плашка продолжала писать «из картотеки».
            // Сменить пациента — «Другой пациент» или выбор в поиске.
            TextFormField(
              controller: _fullName,
              readOnly: _patientId != null,
              textCapitalization: TextCapitalization.words,
              inputFormatters: nameFormatters,
              decoration: InputDecoration(
                labelText: 'ФИО пациента',
                helperText: _patientId != null
                    ? 'Из карты. Сменить — «Другой пациент» или поиск'
                    : null,
                isDense: true,
              ),
              validator: validateName,
            ),
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Простой режим, ввод вручную: вместо года — полная дата
                // рождения ниже (год берётся из неё).
                if (!(_patientId == null && ref.watch(labBlankSimpleProvider)))
                  Expanded(
                    child: TextFormField(
                      controller: _birthYear,
                      // Год без значения в карте остаётся редактируемым: иначе
                      // пациента без года рождения было бы не сохранить вовсе.
                      readOnly: _patientId != null && _birthYearFromCard,
                      keyboardType: TextInputType.number,
                      inputFormatters: digitsOnly(4),
                      decoration: const InputDecoration(
                        labelText: 'Год рождения',
                        hintText: 'ГГГГ',
                        isDense: true,
                      ),
                      validator: _validateYear,
                    ),
                  ),
                if (!(_patientId == null && ref.watch(labBlankSimpleProvider)))
                  const SizedBox(width: 12),
                Expanded(
                  child: TextFormField(
                    controller: _phone,
                    keyboardType: TextInputType.phone,
                    inputFormatters: uzPhoneLocal,
                    decoration: const InputDecoration(
                      labelText: 'Телефон',
                      hintText: '700 12 34 56',
                      prefixText: '+996 ',
                      isDense: true,
                    ),
                  ),
                ),
              ],
            ),
            ..._simplePatientFields(),
            const SizedBox(height: 12),
            if (labOn && names.isEmpty)
              const _CatalogEmptyNotice()
            else if (labUnknown && names.isEmpty)
              // «Не заполнен» сказать нельзя: неизвестно, лаборатория ли это.
              const _LabLoadingNotice()
            else
              DropdownButtonFormField<String>(
                key: ValueKey('type_$_formGen'),
                initialValue: _analysisType,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Вид анализа',
                  isDense: true,
                ),
                items: [
                  for (final t in names)
                    DropdownMenuItem(value: t, child: Text(t)),
                ],
                validator: (v) => v == null ? 'Выберите вид анализа' : null,
                onChanged: (v) => setState(() {
                  _analysisType = v;
                  // Смена вида сбрасывает несовместимый результат.
                  _result.clear();
                  _resultOption = null;
                  // И значения прежней панели: сетка новой приходит пустой
                  // (ключ поля — id вида), а «Сохранить» без правки сетки
                  // записал бы показатели панели А под названием панели Б.
                  _panelValues = const <AnalysisValue>[];
                }),
              ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _date,
              keyboardType: TextInputType.number,
              inputFormatters: const [DateInputFormatter()],
              decoration: InputDecoration(
                labelText: 'Дата анализа',
                hintText: 'ДД.ММ.ГГГГ',
                isDense: true,
                suffixIcon: IconButton(
                  tooltip: 'Выбрать в календаре',
                  icon: const Icon(Icons.calendar_today, size: 18),
                  onPressed: _pickDate,
                ),
              ),
              validator: (v) => _parseDate() == null ? 'Неверная дата' : null,
            ),
            ..._simpleHeaderFields(selectedType),
            const SizedBox(height: 12),
            _createResultField(selectedType),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            const SizedBox(height: 16),
            GradientButton(
              label: 'Сохранить',
              icon: Icons.save_outlined,
              loading: _saving,
              onPressed: _saving ? null : () => _save(selectedType),
            ),
          ],
        ),
      ),
    );
  }

  /// Простой режим, пациент вписан вручную: дата рождения (ДД.ММ.ГГГГ) и
  /// пол. По ним «Сохранить» заводит карту, а норма выбирается по полу.
  List<Widget> _simplePatientFields() {
    if (_patientId != null || !ref.watch(labBlankSimpleProvider)) {
      return const <Widget>[];
    }
    final me = ref.watch(authControllerProvider).user;
    final canCreate = me != null && me.can('patients.create');
    return <Widget>[
      const SizedBox(height: 12),
      if (!canCreate) ...[
        const Text(
          'Нет права «Пациенты: создание» — пациент НЕ сохранится в картотеке '
          '(поиск его не найдёт). Право даёт администратор клиники.',
          style: TextStyle(fontSize: 12.5, color: AppColors.red),
        ),
        const SizedBox(height: 8),
      ],
      BirthDateField(
        key: ValueKey('simple_birth_$_formGen'),
        value: _birthDate,
        isDense: true,
        errorText: _birthDateError,
        onChanged: (d) => setState(() {
          _birthDate = d;
          _birthDateError = null;
          if (d != null) {
            _birthYear.text = d.year.toString();
            final now = DateTime.now();
            var years = now.year - d.year;
            if (now.month < d.month ||
                (now.month == d.month && now.day < d.day)) {
              years--;
            }
            _patientAge = years < 0 ? 0 : years;
          }
        }),
      ),
      const SizedBox(height: 12),
      Wrap(
        spacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          const Text('Пол:'),
          for (final sx in const <String>[kSexMale, kSexFemale])
            ChoiceChip(
              key: ValueKey('simple_sex_$sx'),
              label: Text(kSexLabels[sx] ?? sx),
              selected: _patientSex == sx,
              onSelected: (on) => setState(() => _patientSex = on ? sx : null),
            ),
        ],
      ),
    ];
  }

  /// Поля шапки бланка в простом режиме — те, что шаблон вида просит
  /// ВНЕСТИ (`labHeaderAsked`); «Адрес» берётся из карты, «Биоматериал» — из
  /// шаблона. Вне простого режима — ничего.
  List<Widget> _simpleHeaderFields(AnalysisType? type) {
    if (type == null || !type.isPanel) return const <Widget>[];
    if (ref.watch(labWorkflowStateProvider) != LabWorkflowState.off) {
      return const <Widget>[];
    }
    if (!ref.watch(labBlankSimpleProvider)) return const <Widget>[];
    return <Widget>[
      for (final k in labHeaderAsked(type)) ...[
        const SizedBox(height: 12),
        TextFormField(
          key: ValueKey('simple_header_$k'),
          controller: _headerField(k),
          maxLength: 200,
          decoration: InputDecoration(
            labelText: '${kLabHeaderFieldLabels[k] ?? k} (на бланк)',
            isDense: true,
            counterText: '',
          ),
        ),
      ],
    ];
  }

  /// Поле результата, зависящее от вида анализа (задача 3):
  /// количественный → число + единица + «живая» оценка нормы;
  /// качественный → выбор из вариантов; иначе → свободный текст.
  Widget _createResultField(AnalysisType? type) {
    final labState = ref.watch(labWorkflowStateProvider);
    // Неизвестно, лаборатория ли это, — бланка нет вовсе. Прежний бланк
    // показал бы лаборатории нормы и флаги ЧЕРНОВИКА справочника (раньше
    // здесь стоял labWorkflowOnProvider, закрытый при неизвестности).
    if (labState == LabWorkflowState.unknown) return const _LabLoadingNotice();
    // Клиника с «Лабораторным процессом»: и панель, и одиночный вид —
    // строками бланка с нормами ТОЛЬКО из утверждённой версии. Свободного
    // текста «вне справочника» здесь нет: вид без шаблона не выбрать.
    if (labState == LabWorkflowState.on) {
      return type == null ? const SizedBox.shrink() : _labResultField(type);
    }
    if (type != null && type.isPanel) {
      return PanelResultField(
        // Ключ пересоздаёт поле при смене вида анализа или пациента: иначе в
        // сетке остались бы значения от предыдущей панели.
        key: ValueKey('panel_${type.id}_${_patientId ?? ''}_$_formGen'),
        type: type,
        patientSex: _patientSex,
        age: _patientAge,
        onChanged: (v) {
          _panelValues = v;
          _panelNormsVersion = null;
        },
        // Enter в последнем показателе — сохранить. Пока идёт сохранение,
        // второй Enter не должен завести дубликат.
        onSubmitLast: _saving ? null : () => _save(type),
        showFibrosisIndexes: ref.watch(moduleOnProvider(kModFibrosisIndices)),
      );
    }

    if (type != null && type.isQualitative) {
      final options = type.options.isNotEmpty
          ? type.options
          : kDefaultQualitativeOptions;
      final value = (_resultOption != null && options.contains(_resultOption))
          ? _resultOption
          : null;
      return DropdownButtonFormField<String>(
        key: ValueKey('qual_${type.id}'),
        initialValue: value,
        isExpanded: true,
        decoration: const InputDecoration(
          labelText: 'Результат',
          hintText: 'можно заполнить позже',
          isDense: true,
        ),
        items: [
          for (final o in options) DropdownMenuItem(value: o, child: Text(o)),
        ],
        onChanged: (v) => setState(() => _resultOption = v),
      );
    }

    if (type != null && type.isQuantitative) {
      final flag = resultFlag(_result.text, type);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextFormField(
            controller: _result,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: money(),
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: 'Результат',
              hintText: 'число',
              isDense: true,
              suffixText: (type.unit ?? '').trim().isEmpty ? null : type.unit,
            ),
          ),
          if (referenceRange(type).isNotEmpty || flag.isNotEmpty) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                if (referenceRange(type).isNotEmpty)
                  Expanded(
                    child: Text(
                      'Норма: ${referenceRange(type)}',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.sub,
                      ),
                    ),
                  ),
                _flagBadge(flag),
              ],
            ),
          ],
        ],
      );
    }

    // Свободный текст — для типов вне справочника / пустого справочника.
    return TextFormField(
      controller: _result,
      maxLines: 2,
      decoration: const InputDecoration(
        labelText: 'Результат',
        hintText: 'необязательно',
        isDense: true,
      ),
    );
  }

  /// Бланк ввода по виду [type] в клинике с «Лабораторным процессом».
  Widget _labResultField(AnalysisType type) {
    final source = labNormsSourceForEntry(type);
    return labNormsOf(ref, source).when(
      skipLoadingOnRefresh: false,
      loading: () => const Padding(
        padding: EdgeInsets.symmetric(vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LinearProgressIndicator(),
            SizedBox(height: 6),
            Text(
              'Загружаются утверждённые нормы вида…',
              style: TextStyle(fontSize: 12, color: AppColors.sub),
            ),
          ],
        ),
      ),
      error: (e, _) => _LabNormsError(
        message: e is StateError ? e.message : friendlyError(e),
        onRetry: () => retryLabNorms(ref, source),
      ),
      data: (norms) => PanelResultField(
        // Ключ — вид, ВЕРСИЯ норм и пациент: новая версия или другой
        // пациент — новая сетка, значения прежней не переезжают.
        key: ValueKey(
          'lab_${type.id}_${norms.version ?? 0}_${_patientId ?? ''}_$_formGen',
        ),
        type: labEntryType(type, norms),
        norms: norms,
        patientSex: _patientSex,
        age: _patientAge,
        onChanged: (v) {
          _panelValues = v;
          _panelNormsVersion = norms.version ?? 0;
        },
        onSubmitLast: _saving ? null : () => _save(type),
        showFibrosisIndexes: ref.watch(moduleOnProvider(kModFibrosisIndices)),
      ),
    );
  }

  Widget _listCard(
    AsyncValue<AnalysisRecordList> records,
    List<AnalysisType> allTypes,
  ) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: _SectionTitle(
                  icon: Icons.bloodtype_outlined,
                  text: 'Записи анализов',
                ),
              ),
              IconButton(
                tooltip: 'Обновить',
                icon: const Icon(Icons.refresh, size: 20),
                onPressed: () {
                  if (_onlyUnlinked) {
                    ref.invalidate(_unlinkedAnalysesProvider);
                  } else {
                    ref.invalidate(analysesListProvider);
                  }
                },
              ),
            ],
          ),
          const SizedBox(height: 4),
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
            _unlinkedJournal(allTypes)
          else
            AsyncValueWidget<AnalysisRecordList>(
              value: records,
              onRetry: () => ref.invalidate(analysesListProvider),
              builder: (items) {
                // «Записей пока нет» — только когда их действительно нет:
                // нечитаемые записи в базе есть, просто не показаны.
                if (items.isEmpty && items.unreadable == 0) {
                  return const Padding(
                    padding: EdgeInsets.symmetric(vertical: 28),
                    child: Center(
                      child: Text(
                        'Записей пока нет',
                        style: TextStyle(color: AppColors.sub),
                      ),
                    ),
                  );
                }
                // Чем кончается ряд редакций заменённых — по тем же
                // записям журнала (окончательная интеграция D3). Журнал —
                // последние записи по created_at, а редакция новее
                // заменённой: если в журнале заменённый, в нём и конец его
                // ряда, так что «не прочитана» здесь — только у записи,
                // которую не удалось прочитать.
                final chains = SupersededChains.of(items);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ..._journalNotices(items),
                    for (final r in items)
                      _recordTile(
                        r,
                        findAnalysisTypeFor(allTypes, r),
                        chains: chains,
                      ),
                  ],
                );
              },
            ),
        ],
      ),
    );
  }

  /// Что журнал НЕ показывает — словами, над списком.
  ///
  /// Раньше журнал молча показывал 200 последних записей (поиска на экране
  /// нет — запись старше них было не найти, и ничто не говорило, что она
  /// есть) и молча пропускал записи, которые не удалось прочитать.
  List<Widget> _journalNotices(AnalysisRecordList items) => [
    if (items.unreadable > 0)
      _JournalNotice(
        'Не удалось прочитать записей: ${items.unreadable}. В базе они есть, '
        'но в журнал не попали (повреждены или старого формата). '
        'Сообщите администратору.',
        color: AppColors.red,
      ),
    // Раньше здесь стояло «они есть в карте пациента и в «Отчёт / Экспорт» за
    // период» — для записей без карты это было неправдой: в карту они
    // попадают только при совпадении ФИО, а отчёт строится не дальше 30
    // дней. Ручная запись двухмесячной давности не находилась нигде.
    if (items.truncated)
      const _JournalNotice(
        'Показаны последние $kAnalysesJournalLimit записей — более ранние '
        'здесь не видны. Привязанные к карте — в карте пациента; за '
        'последние 30 дней — в «Отчёт / Экспорт». Записи без карты в карту '
        'попадают только при совпадении ФИО — их за '
        '$kFollowUpLookbackMonths мес. показывает фильтр «Только без карты».',
        color: AppColors.amber,
      ),
  ];

  /// Журнал в режиме «Только без карты»: непогашенные записи без карты за
  /// окно «Наблюдения», каждая со своим меню «⋮ → Привязать к карте».
  ///
  /// Плитки те же, что в обычном журнале, — с теми же действиями и
  /// пометками; отличается только выборка.
  Widget _unlinkedJournal(List<AnalysisType> allTypes) {
    final unlinked = ref.watch(_unlinkedAnalysesProvider);
    // Про «Наблюдение» говорим, только если оно у клиники подключено.
    final followupNote = ref.watch(moduleOnProvider(kModFollowup))
        ? 'В контроль наблюдения они не попадают. '
        : '';
    return AsyncValueWidget<AnalysisRecordList>(
      value: unlinked,
      onRetry: () => ref.invalidate(_unlinkedAnalysesProvider),
      builder: (items) {
        final notices = <Widget>[
          if (items.unreadable > 0)
            _JournalNotice(
              'Не удалось прочитать записей: ${items.unreadable}. Среди них '
              'могут быть записи без карты — список ниже неполный. '
              'Сообщите администратору.',
              color: AppColors.red,
            ),
          if (items.truncated)
            const _JournalNotice(
              'Прочитаны не все записи за период (упор в потолок выборки) — '
              'записей без карты может быть больше, чем показано.',
              color: AppColors.red,
            ),
        ];
        // «Нет» — только если прочитано всё: при усечении или нечитаемых
        // документах пустой список не значит, что записей без карты нет.
        if (items.isEmpty) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ...notices,
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 28),
                child: Center(
                  child: Text(
                    notices.isEmpty
                        ? 'Записей без карты за $kFollowUpLookbackMonths мес. '
                              'нет — все анализы этого периода привязаны к '
                              'картам.'
                        : 'Среди прочитанного записей без карты нет — но '
                              'прочитано не всё (см. выше).',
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
            _JournalNotice(
              'Записей без карты за $kFollowUpLookbackMonths мес.: '
              '${items.length}${notices.isEmpty ? '' : ' (не меньше)'}. '
              '$followupNote'
              'Если это пациент клиники — «⋮ → Привязать к карте»; разовым '
              'пациентам привязка не нужна.',
              color: AppColors.sub,
            ),
            for (final r in items)
              _recordTile(r, findAnalysisTypeFor(allTypes, r)),
          ],
        );
      },
    );
  }

  /// Плитка журнала. [chains] — чем кончаются ряды редакций заменённых
  /// среди тех же записей ([SupersededChains.of]); у «Только без карты»
  /// заменённых нет (там только действующие) — приписки не нужно.
  Widget _recordTile(
    AnalysisRecord r,
    AnalysisType? type, {
    SupersededChains chains = SupersededChains.none,
  }) {
    // «Ожидается» — только когда результата действительно нет. Раньше признак
    // считался по пустой строке `result`, а у панели результат хранится в
    // показателях: внесённый ОАК из 18 чисел висел в журнале «ожидается», и
    // выполненный анализ было не отличить от невыполненного.
    final pending = !r.hasResult;
    final labOn = ref.watch(labWorkflowOnProvider);
    final single = singleResultView(r, type, labWorkflow: labOn);
    final flag = single.flag;
    // Без утверждённых норм отсутствие плашки «вне нормы» ничего не значит —
    // это сказано на самой плитке.
    final normsMissing =
        !pending && analysisPrintsAsDraft(r, labWorkflow: labOn);
    // Плашки «вне нормы»/«критические» — по записи без неутверждённых норм.
    final shown = withoutUnapprovedNorms(r, labWorkflow: labOn);
    // Строка заменённого: когда и кем — и чем кончается его ряд редакций.
    final me = r.isSuperseded ? ref.watch(authControllerProvider).user : null;
    final supersededText = r.isSuperseded
        ? '${supersededLine(r, meId: me?.id, meName: me?.fullName) ?? ''}'
                  '${chains.note(r)}'
              .trim()
        : null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppColors.rField),
          onTap: () => _openDetail(r, type),
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.card,
              borderRadius: BorderRadius.circular(AppColors.rField),
              border: Border.all(color: AppColors.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        r.fullName,
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: r.outOfUse ? AppColors.sub : AppColors.ink,
                          // Перечёркнутое имя видно боковым зрением при
                          // пролистывании — раньше такой записи в журнале не
                          // было вовсе, и теперь она не должна затеряться
                          // среди действующих. Заменённая редакцией (фаза
                          // 4) — так же, как погашенная.
                          decoration: r.outOfUse
                              ? TextDecoration.lineThrough
                              : null,
                        ),
                      ),
                    ),
                    if (r.voided) ...[
                      const Pill(
                        label: 'погашено',
                        color: AppColors.red,
                        bg: AppColors.redBg,
                      ),
                      const SizedBox(width: 6),
                    ] else if (r.isSuperseded) ...[
                      const Pill(
                        label: 'заменён',
                        color: AppColors.red,
                        bg: AppColors.redBg,
                      ),
                      const SizedBox(width: 6),
                    ],
                    Pill(
                      label: _dmyFromIso(r.date),
                      color: AppColors.tealDark,
                      bg: AppColors.tealBg,
                    ),
                    const SizedBox(width: 2),
                    _tileMenu(r, type),
                  ],
                ),
                if (r.voided)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    // Категория «результат не этого пациента» (D3) —
                    // рядом с причиной; без неё строка прежняя.
                    child: Text(
                      voidReasonLine(r),
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AppColors.red,
                      ),
                    ),
                  )
                else if (r.isSuperseded)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    // Ряд, погашенный как «результат не этого пациента»
                    // (D3), — припиской: под одним «Заменён редакцией N»
                    // прежнее значение на плитке читалось как значение
                    // ЭТОГО пациента, исправленное позже, — а оно чужое.
                    // Первая версия D3 несла приписку только в PDF, Excel
                    // и карте пациента и называла журнал на экране
                    // ограничением (ревью клиента окончательной
                    // интеграции: это главный рабочий список лаборатории,
                    // голова ряда рядом бывает не всегда).
                    child: Text(
                      supersededText ?? '',
                      key: ValueKey('tile_superseded_${r.id}'),
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: AppColors.red,
                      ),
                    ),
                  ),
                const SizedBox(height: 4),
                Text(
                  [
                    r.analysisType,
                    'г.р. ${r.birthYear}',
                    if (r.phone != null && r.phone!.isNotEmpty) r.phone!,
                    // Запись без карты не видна карте пациента (кроме
                    // совпадения ФИО) и контролю наблюдения — лаборант
                    // должен видеть, какие из них привязать (меню «⋮»).
                    if (!_isLinked(r) && !r.outOfUse) 'без карты',
                  ].join('  ·  '),
                  style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
                ),
                // Статус результата и номер исследования (фаза 3) — у
                // клиники с «Лабораторным процессом» и её записей. Запись
                // без статуса там — «статус не вёлся», НЕ «утверждено».
                if ((labOn || r.statusTracked) && !r.outOfUse)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        // Редакция (исправление) — номером и причиной: рядом в
                        // журнале стоит заменённая.
                        if (revisionLine(r) != null)
                          Text(
                            revisionLine(r)!,
                            key: ValueKey('tile_revision_${r.id}'),
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: AppColors.ink,
                            ),
                          ),
                        StatusBadge(
                          resultStatusLabel(r),
                          kind: r.isApproved
                              ? BadgeKind.success
                              : r.statusTracked
                              ? BadgeKind.info
                              : BadgeKind.neutral,
                        ),
                        if (r.studyNo != null)
                          Text(
                            studyNoLabel(
                              ref.watch(studyNoShortCodeProvider),
                              year: r.studyYear,
                              seq: r.studyNo,
                            ),
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppColors.sub,
                            ),
                          ),
                      ],
                    ),
                  ),
                const SizedBox(height: 6),
                if (pending)
                  const StatusBadge(
                    'Результат ожидается',
                    kind: BadgeKind.warning,
                  )
                else if (r.isPanel)
                  // Панель в журнале — число внесённых показателей и плашки
                  // отклонений: двадцать значений в строку не уместить, а
                  // «вне нормы» и «критические» должны быть видны без
                  // открытия записи.
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        'Показателей: '
                        '${r.results.where((v) => v.hasValue).length}',
                        style: const TextStyle(
                          fontSize: 13,
                          color: AppColors.ink,
                        ),
                      ),
                      if (shown.abnormal.isNotEmpty)
                        StatusBadge(
                          'вне нормы: ${shown.abnormal.length}',
                          kind: BadgeKind.warning,
                        ),
                      if (shown.hasCritical)
                        const StatusBadge(
                          'критические',
                          kind: BadgeKind.danger,
                        ),
                      // Не оценённые по причине («пол не указан»): без
                      // плашки такая панель выглядела как «всё в норме».
                      if (shown.unevaluated.isNotEmpty)
                        StatusBadge('без оценки: ${shown.unevaluated.length}'),
                      if (normsMissing)
                        const StatusBadge('нормы не утверждены'),
                    ],
                  )
                else
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Результат: ${single.text}',
                          style: const TextStyle(
                            fontSize: 13,
                            color: AppColors.ink,
                          ),
                        ),
                      ),
                      if (flag.isNotEmpty) _flagBadge(flag),
                      // Заключения нет по причине (снимок утверждённой
                      // версии) — сказано; причина словами — в карточке.
                      if (flag.isEmpty &&
                          !normsMissing &&
                          (single.note ?? '').trim().isNotEmpty)
                        const StatusBadge('без оценки'),
                      if (normsMissing)
                        const StatusBadge('нормы не утверждены'),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Меню действий записи (три точки): «Изменить» / «Печать» / «Погасить».
  Widget _tileMenu(AnalysisRecord r, AnalysisType? type) {
    // У погашенной записи меню нет вовсе: править и гасить повторно правила
    // не дадут, а печать погашенного результата запрещена. Раньше здесь
    // оставался пункт «Печать», и бланк уходил к пациенту как действующий.
    // Место под кнопку сохраняем, чтобы даты в журнале стояли ровно.
    // Заменённая редакцией (фаза 4) — так же: её не правят, не гасят и не
    // печатают; заменившая открывается из карточки записи.
    if (r.outOfUse) return const SizedBox(width: 40);
    // Пункты — по правам, как у правил (result_status.dart): без
    // «Анализы: ввод результатов» (врач и директор по роли) — только
    // «Печать», в любой клинике; у проверенного и утверждённого результата
    // правки и привязки нет. С фазы 5а права клиента — сохранённые в
    // профиле, поэтому и галочка сверх роли видна здесь сразу.
    final user = ref.watch(authControllerProvider).user;
    final labOn = ref.watch(labWorkflowStateProvider) == LabWorkflowState.on;
    final writable = !ClinicScope.isForeign;
    final editable = writable && canEdit(r, user, labWorkflow: labOn);
    // Утверждённый — без «Погасить» в меню (решение владельца 04.12.2026,
    // D1): выданный не гасится, а выдан ли, меню не знает — читать маркер
    // на каждую плитку журнала значило бы чтение на строку. Гашение
    // утверждённого — из карточки записи: она читает выдачу с сервера и
    // либо даёт кнопку, либо говорит, почему нельзя и что вместо этого.
    final voidable =
        writable &&
        canVoid(r, user, labWorkflow: labOn) &&
        !voidNeedsIssueCheck(r);
    final revisable = canStartRevision(
      r,
      user,
      labWorkflow: labOn,
      foreign: !writable,
    );
    return PopupMenuButton<String>(
      key: ValueKey('tile_menu_${r.id}'),
      tooltip: 'Действия',
      icon: const Icon(Icons.more_vert, size: 18, color: AppColors.sub),
      padding: EdgeInsets.zero,
      onSelected: (v) {
        if (v == 'edit') _openEdit(r);
        if (v == 'print') _print(r, type);
        if (v == 'link') _linkToCard(r);
        if (v == 'void') _confirmVoid(r);
        if (v == 'revise') _startRevision(r);
      },
      itemBuilder: (_) => [
        if (!_isLinked(r) &&
            writable &&
            canLinkToCard(r, user, labWorkflow: labOn))
          const PopupMenuItem(
            value: 'link',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.link),
              title: Text('Привязать к карте'),
            ),
          ),
        if (editable)
          const PopupMenuItem(
            value: 'edit',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.edit_outlined),
              title: Text('Изменить'),
            ),
          ),
        const PopupMenuItem(
          value: 'print',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.print_outlined),
            title: Text('Печать'),
          ),
        ),
        if (revisable)
          const PopupMenuItem(
            value: 'revise',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.edit_note),
              title: Text('Исправить (новая редакция)'),
            ),
          ),
        if (voidable)
          const PopupMenuItem(
            value: 'void',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.block_outlined, color: AppColors.red),
              title: Text('Погасить', style: TextStyle(color: AppColors.red)),
            ),
          ),
      ],
    );
  }
}

/// Печать заменённого редакцией результата (фаза 4) — отказ словами.
String supersededPrintText(int revisionNo) =>
    'Результат заменён редакцией $revisionNo — бланк по нему не выдаётся. '
    'Печатается действующая редакция; выданный раньше бланк повторяется '
    'дубликатом из «Выданных бланков» с пометкой «заменён».';

/// Строка «Индексы фиброза» у не утверждённого результата лаборатории.
const String kFibrosisHeldUnapprovedText =
    'не считаются: результат не утверждён — индексы появятся после '
    'утверждения';

/// Вместо формы новой записи — у того, кому правила ввод не дадут.
///
/// До фазы 5а текст говорил «по вашей роли»: клиент знал права РОЛИ, а
/// правила — сохранённые в профиле, и утверждать, что права нет, клиент не
/// мог. С 5а права клиента — тот же сохранённый список. «Здесь у вас», а
/// не «у вас нет права»: форму не видит и владелец платформы в чужой
/// клинике, у которого право есть, но запись туда правила не примут.
const String kAnalysesReadOnlyText =
    'Внесение и правка результатов — у сотрудников с правом «Анализы: ввод '
    'результатов», в своей клинике. Здесь у вас — просмотр и печать.';

/// Клиника с «Лабораторным процессом»: где вносится результат.
const String kAnalysesLabEntryText =
    'Результат вносится по назначению: «Лаборатория» → «Взятие материала» '
    '(номер исследования присваивается при взятии) → ввод результата → '
    'проверка и утверждение. Здесь — журнал результатов: просмотр, печать, '
    'правка черновиков и гашение с причиной.';

class _LabEntryHint extends StatelessWidget {
  const _LabEntryHint({super.key});

  @override
  Widget build(BuildContext context) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            kAnalysesLabEntryText,
            style: TextStyle(fontSize: 12.5, color: AppColors.ink),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            icon: const Icon(Icons.vaccines_outlined, size: 18),
            label: const Text('Открыть «Лабораторию»'),
            onPressed: () => GoRouter.of(context).go('/lab'),
          ),
        ],
      ),
    );
  }
}

class _ReadOnlyNotice extends StatelessWidget {
  const _ReadOnlyNotice({super.key});

  @override
  Widget build(BuildContext context) {
    return const AppCard(
      child: Text(
        kAnalysesReadOnlyText,
        style: TextStyle(fontSize: 12.5, color: AppColors.sub),
      ),
    );
  }
}

/// Пометка над журналом о том, чего в нём не видно.
class _JournalNotice extends StatelessWidget {
  const _JournalNotice(this.text, {required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12,
          color: color,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// Бейдж оценки нормы результата.
///
/// Первые три — прежние подписи количественного результата. Остальные
/// приходят только из снимка утверждённой нормы (клиника с «Лабораторным
/// процессом»): критические значения и ответ-выбор «вне нормы».
Widget _flagBadge(String flag) {
  switch (flag) {
    case 'норма':
      return const StatusBadge('норма', kind: BadgeKind.success);
    case 'выше нормы':
      return const StatusBadge('выше нормы', kind: BadgeKind.danger);
    case 'ниже нормы':
      return const StatusBadge('ниже нормы', kind: BadgeKind.warning);
    case 'вне нормы':
      return const StatusBadge('вне нормы', kind: BadgeKind.warning);
    case 'критически низкий':
    case 'критически высокий':
      return StatusBadge(flag, kind: BadgeKind.danger);
    default:
      return const SizedBox.shrink();
  }
}

/// Настройки клиники ещё не загружены — бланка ввода нет, и это сказано
/// (см. [kLabWorkflowLoadingText]).
class _LabLoadingNotice extends ConsumerWidget {
  const _LabLoadingNotice();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Не загрузилось — не «загружается»: прервавшаяся подписка сама не
    // возобновится, поэтому рядом кнопка, которая подписывается заново.
    final failed = ref.watch(currentClinicProvider).hasError;
    return Container(
      key: const ValueKey('lab_workflow_loading'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.line2,
        borderRadius: BorderRadius.circular(AppColors.rField),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            failed ? kLabWorkflowFailedText : kLabWorkflowLoadingText,
            style: const TextStyle(fontSize: 12.5, color: AppColors.ink),
          ),
          if (failed)
            TextButton(
              key: const ValueKey('lab_workflow_retry'),
              onPressed: () => ref.invalidate(currentClinicProvider),
              child: const Text('Повторить'),
            ),
        ],
      ),
    );
  }
}

/// Пустой справочник в клинике с «Лабораторным процессом» — словами вместо
/// выпадашки видов. Раньше на этом месте появлялся стандартный
/// гепатологический список с нормами из программы.
class _CatalogEmptyNotice extends StatelessWidget {
  const _CatalogEmptyNotice();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.amberBg,
        borderRadius: BorderRadius.circular(AppColors.rField),
      ),
      child: const Text(
        kLabCatalogEmptyText,
        style: TextStyle(fontSize: 12.5, color: AppColors.ink),
      ),
    );
  }
}

/// Утверждённые нормы вида не загрузились — словами и с «Повторить».
class _LabNormsError extends StatelessWidget {
  const _LabNormsError({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.redBg,
        borderRadius: BorderRadius.circular(AppColors.rField),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Утверждённые нормы вида не загрузились: $message Результат '
            'без них не сохраняется — иначе он ушёл бы без норм, которые '
            'утверждены.',
            style: const TextStyle(fontSize: 12, color: AppColors.red),
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: onRetry,
              child: const Text('Повторить'),
            ),
          ),
        ],
      ),
    );
  }
}

/// Заголовок секции карточки: иконка бренда + текст.
class _SectionTitle extends StatelessWidget {
  const _SectionTitle({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 20, color: AppColors.accent),
        const SizedBox(width: 8),
        Text(
          text,
          style: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w700,
            color: AppColors.ink,
          ),
        ),
      ],
    );
  }
}

// ── Валидаторы / хелперы дат (общие для создания и диалога правки) ────────────

/// Валидатор года рождения (ГГГГ, 1900…текущий).
String? _validateYear(String? v) {
  final t = (v ?? '').trim();
  if (t.isEmpty) return 'Обязательное поле';
  final year = int.tryParse(t);
  final now = DateTime.now().year;
  if (year == null || t.length != 4) return 'ГГГГ';
  if (year < 1900 || year > now) return 'Неверный год';
  return null;
}

/// Форматирует [DateTime] как `ДД.ММ.ГГГГ` для полей ввода.
String _fmtDmyDate(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}.'
    '${d.month.toString().padLeft(2, '0')}.'
    '${d.year}';

/// Парсит `ДД.ММ.ГГГГ` в [DateTime] (с проверкой «перетекания» вроде 31.02)
/// или `null`, если дата некорректна.
DateTime? _parseDmy(String text) {
  final m = RegExp(r'^(\d{2})\.(\d{2})\.(\d{4})$').firstMatch(text.trim());
  if (m == null) return null;
  final day = int.parse(m.group(1)!);
  final month = int.parse(m.group(2)!);
  final year = int.parse(m.group(3)!);
  if (month < 1 || month > 12 || day < 1 || day > 31) return null;
  if (year < 1900) return null;
  final d = DateTime(year, month, day);
  if (d.year != year || d.month != month || d.day != day) return null;
  return d;
}

/// `ДД.ММ.ГГГГ` → ISO `YYYY-MM-DD` (для записи в Firestore) или `null`.
String? _isoFromDmy(String text) {
  final d = _parseDmy(text);
  return d == null
      ? null
      : '${d.year.toString().padLeft(4, '0')}-'
            '${d.month.toString().padLeft(2, '0')}-'
            '${d.day.toString().padLeft(2, '0')}';
}

/// ISO `YYYY-MM-DD…` → `ДД.ММ.ГГГГ`; если не распознано — как есть.
String _dmyFromIso(String raw) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(raw);
  if (m == null) return raw;
  return '${m.group(3)}.${m.group(2)}.${m.group(1)}';
}

/// [DateTime] → ISO `YYYY-MM-DD` (для сравнения периода с полем `date`).
String _isoDate(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// Период журнала анализов для отчёта/экспорта. [days] — сколько последних дней
/// (включительно) попадает в выборку по дате анализа.
enum _JournalPeriod {
  today(1, 'Сегодня', Icons.today_outlined),
  week(7, 'Последние 7 дней', Icons.date_range_outlined),
  month(30, 'Последние 30 дней', Icons.calendar_month_outlined);

  const _JournalPeriod(this.days, this.title, this.icon);

  final int days;
  final String title;
  final IconData icon;
}

/// Диалог правки записи анализа — те же поля, что и при создании, с тем же
/// зависящим от вида вводом результата. Главный сценарий: внести результат
/// позже или исправить опечатку. Привязка к карте пациента (`patient_id`) не
/// меняется. По сохранении обновляет запись; список инвалидирует вызывающий.
class _EditAnalysisDialog extends ConsumerStatefulWidget {
  const _EditAnalysisDialog(this.record);

  final AnalysisRecord record;

  @override
  ConsumerState<_EditAnalysisDialog> createState() =>
      _EditAnalysisDialogState();
}

class _EditAnalysisDialogState extends ConsumerState<_EditAnalysisDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _fullName;
  late final TextEditingController _birthYear;
  late final TextEditingController _phone;
  late final TextEditingController _result;
  late final TextEditingController _date;
  late String? _analysisType;
  String? _resultOption;
  bool _saving = false;
  String? _error;

  /// Значения бланка, исправленные в черновике (клиника с «Лабораторным
  /// процессом»). `null` — бланк не трогали: сохранённые значения и их
  /// оценка остаются как есть.
  List<AnalysisValue>? _labValues;

  /// Коды строк сетки правки ([_labResultField]): сохранённые значения
  /// других кодов при сохранении остаются (mergeEditedLabValues).
  List<String> _labGridCodes = const <String>[];

  /// Пол пациента из карты — для оценки исправленного значения по той же
  /// утверждённой версии. Пока карта читается, бланк не показывается:
  /// сетка, созданная без пола, оценила бы правку «без пола».
  String? _patientSex;
  bool _sexLoading = false;

  @override
  void initState() {
    super.initState();
    final r = widget.record;
    _fullName = TextEditingController(text: r.fullName);
    _birthYear = TextEditingController(text: r.birthYear.toString());
    _phone = TextEditingController(text: extractUzPhoneLocal(r.phone));
    _result = TextEditingController(text: r.result ?? '');
    _resultOption = (r.result ?? '').trim().isEmpty ? null : r.result!.trim();
    _date = TextEditingController(text: _dmyFromIso(r.date));
    _analysisType = r.analysisType;
    final pid = r.patientId;
    if (pid != null &&
        pid.isNotEmpty &&
        (r.templateTracked || ref.read(labWorkflowOnProvider))) {
      _sexLoading = true;
      Future.microtask(() async {
        try {
          final p = await ref.read(patientsRepositoryProvider).byId(pid);
          if (mounted) setState(() => _patientSex = p.sex);
        } catch (e) {
          // Пол не прочитался — оценка по полу будет «пол не указан», и это
          // сказано у каждого такого показателя.
          await reportError(e, module: 'analyses', operation: 'edit_sex');
        } finally {
          if (mounted) setState(() => _sexLoading = false);
        }
      });
    }
  }

  /// Правка идёт по бланку (клиника с модулем или запись из неё).
  bool get _labEdit =>
      widget.record.templateTracked || ref.read(labWorkflowOnProvider);

  /// Запись без ключа версии, а неизвестно, лаборатория ли это: прежний
  /// бланк правки показал бы нормы и флаг ЧЕРНОВИКА справочника. Как у
  /// новой записи — бланка нет, сохранение отказывает словами. Запись с
  /// ключом версии решает сама и правится всегда.
  bool _gateUnknownFor(LabWorkflowState state) =>
      !widget.record.templateTracked && state == LabWorkflowState.unknown;

  /// Вид закреплён за записью: у неё есть `analysis_type_id`, а правила не
  /// дают его сменить. Сменить одно название значило бы оставить запись,
  /// у которой имя от одного вида, а нормы и связь — от другого.
  bool get _typeLocked => widget.record.analysisTypeId != null;

  @override
  void dispose() {
    _fullName.dispose();
    _birthYear.dispose();
    _phone.dispose();
    _result.dispose();
    _date.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _parseDmy(_date.text) ?? now,
      firstDate: DateTime(1900),
      lastDate: DateTime(now.year + 1),
      helpText: 'Дата анализа',
    );
    if (picked != null) setState(() => _date.text = _fmtDmyDate(picked));
  }

  Future<void> _save(AnalysisType? selectedType) async {
    if (!_formKey.currentState!.validate()) return;
    if (_analysisType == null) {
      setState(() => _error = 'Выберите вид анализа');
      return;
    }
    final iso = _isoFromDmy(_date.text);
    if (iso == null) {
      setState(() => _error = 'Укажите корректную дату (ДД.ММ.ГГГГ)');
      return;
    }
    if (_gateUnknownFor(ref.read(labWorkflowStateProvider))) {
      setState(() => _error = kLabWorkflowUnknownSaveText);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final lab = _labEdit;
    final labValues = _labValues;
    final isPanel = widget.record.isPanel || (selectedType?.isPanel ?? false);
    final labSingle = lab && !isPanel && labValues != null
        ? (labValues.isEmpty ? null : labValues.first)
        : null;
    try {
      await ref
          .read(analysesRepositoryProvider)
          .update(
            widget.record.id,
            fullName: _fullName.text.trim(),
            birthYear: int.parse(_birthYear.text.trim()),
            // Пустая строка очищает телефон; assembleUzPhone(...) даёт +996….
            phone: assembleUzPhone(_phone.text) ?? '',
            analysisType: _analysisType,
            // Бланк не трогали — значения и их оценку не переписываем.
            result: !lab
                ? _resultFor(selectedType)
                : (isPanel || labValues == null
                      ? null
                      : (labSingle == null
                            ? ''
                            : (labResultString(labSingle) ?? ''))),
            // Сетка правки строится по ТЕКУЩЕМУ черновику (без версии) —
            // значения строк, которых в нём уже нет, не стираются.
            results: lab && isPanel && labValues != null
                ? mergeEditedLabValues(
                    stored: widget.record.results,
                    edited: labValues,
                    gridCodes: _labGridCodes,
                  )
                : null,
            resultValue: labSingle,
            clearResultValue:
                lab && !isPanel && labValues != null && labSingle == null,
            date: iso,
          );
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Итоговая строка результата (пустая = очистить). Для качественного вида —
  /// выбранный вариант; иначе — текст/число из поля.
  String _resultFor(AnalysisType? type) {
    if (type != null && type.isQualitative) return _resultOption?.trim() ?? '';
    return _result.text.trim();
  }

  @override
  Widget build(BuildContext context) {
    // Для правки берём все виды, кроме архивных (запись может ссылаться на
    // отключённый вид); архивный — только если на него ссылается сама
    // запись. Повторы названий убраны: см. editableAnalysisTypeNames.
    final allTypes =
        ref.watch(analysisTypesProvider).valueOrNull ?? const <AnalysisType>[];
    // В клинике с «Лабораторным процессом» запасного списка нет — и пока
    // неизвестно, лаборатория ли это, тоже (см. форму новой записи).
    final labOff = ref.watch(labWorkflowStateProvider) == LabWorkflowState.off;
    final names = editableAnalysisTypeNames(
      allTypes,
      _analysisType,
      fallback: labOff ? kAnalysisTypes : const <String>[],
    );
    final selectedType = _typeLocked
        ? findAnalysisTypeFor(allTypes, widget.record)
        : findAnalysisType(allTypes, _analysisType);

    return AlertDialog(
      title: const Text('Изменить запись'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  controller: _fullName,
                  textCapitalization: TextCapitalization.words,
                  inputFormatters: nameFormatters,
                  decoration: const InputDecoration(
                    labelText: 'ФИО пациента',
                    isDense: true,
                  ),
                  validator: validateName,
                ),
                const SizedBox(height: 12),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: TextFormField(
                        controller: _birthYear,
                        keyboardType: TextInputType.number,
                        inputFormatters: digitsOnly(4),
                        decoration: const InputDecoration(
                          labelText: 'Год рождения',
                          hintText: 'ГГГГ',
                          isDense: true,
                        ),
                        validator: _validateYear,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextFormField(
                        controller: _phone,
                        keyboardType: TextInputType.phone,
                        inputFormatters: uzPhoneLocal,
                        decoration: const InputDecoration(
                          labelText: 'Телефон',
                          hintText: '700 12 34 56',
                          prefixText: '+996 ',
                          isDense: true,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: _analysisType,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: 'Вид анализа',
                    isDense: true,
                    helperText: _typeLocked
                        ? 'Вид закреплён за записью. Выбран ошибочно — '
                              'погасите запись и внесите заново.'
                        : null,
                    helperMaxLines: 2,
                  ),
                  items: [
                    for (final t in names)
                      DropdownMenuItem(value: t, child: Text(t)),
                  ],
                  validator: (v) => v == null ? 'Выберите вид анализа' : null,
                  onChanged: _typeLocked
                      ? null
                      : (v) => setState(() {
                          _analysisType = v;
                          _result.clear();
                          _resultOption = null;
                        }),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _date,
                  keyboardType: TextInputType.number,
                  inputFormatters: const [DateInputFormatter()],
                  decoration: InputDecoration(
                    labelText: 'Дата анализа',
                    hintText: 'ДД.ММ.ГГГГ',
                    isDense: true,
                    suffixIcon: IconButton(
                      tooltip: 'Выбрать в календаре',
                      icon: const Icon(Icons.calendar_today, size: 18),
                      onPressed: _pickDate,
                    ),
                  ),
                  validator: (v) =>
                      _parseDmy(_date.text) == null ? 'Неверная дата' : null,
                ),
                const SizedBox(height: 12),
                _resultField(selectedType),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: _saving ? null : () => _save(selectedType),
          child: _saving
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Сохранить'),
        ),
      ],
    );
  }

  /// Ввод результата по виду анализа (как в форме создания).
  Widget _resultField(AnalysisType? type) {
    if (_gateUnknownFor(ref.watch(labWorkflowStateProvider))) {
      return const _LabLoadingNotice();
    }
    if (_labEdit) return _labResultField(type);
    if (type != null && type.isQualitative) {
      final options = <String>[
        ...(type.options.isNotEmpty
            ? type.options
            : kDefaultQualitativeOptions),
      ];
      // Текущее значение вне списка вариантов (легаси) — добавим, чтобы показать.
      if (_resultOption != null &&
          _resultOption!.isNotEmpty &&
          !options.contains(_resultOption)) {
        options.add(_resultOption!);
      }
      return DropdownButtonFormField<String>(
        key: ValueKey('qual_${type.id}'),
        initialValue: (_resultOption != null && options.contains(_resultOption))
            ? _resultOption
            : null,
        isExpanded: true,
        decoration: const InputDecoration(
          labelText: 'Результат',
          hintText: 'можно заполнить позже',
          isDense: true,
        ),
        items: [
          for (final o in options) DropdownMenuItem(value: o, child: Text(o)),
        ],
        onChanged: (v) => setState(() => _resultOption = v),
      );
    }

    if (type != null && type.isQuantitative) {
      final flag = resultFlag(_result.text, type);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextFormField(
            controller: _result,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: money(),
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: 'Результат',
              hintText: 'число',
              isDense: true,
              suffixText: (type.unit ?? '').trim().isEmpty ? null : type.unit,
            ),
          ),
          if (referenceRange(type).isNotEmpty || flag.isNotEmpty) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                if (referenceRange(type).isNotEmpty)
                  Expanded(
                    child: Text(
                      'Норма: ${referenceRange(type)}',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.sub,
                      ),
                    ),
                  ),
                _flagBadge(flag),
              ],
            ),
          ],
        ],
      );
    }

    return TextFormField(
      controller: _result,
      maxLines: 2,
      decoration: const InputDecoration(
        labelText: 'Результат',
        hintText: 'можно заполнить позже',
        isDense: true,
      ),
    );
  }

  /// Правка черновика по бланку (клиника с «Лабораторным процессом»).
  ///
  /// Нормы — той версии, по которой запись ВНЕСЕНА (`template_version`), а
  /// не текущей: утверждение новой версии или правка черновика не меняют
  /// оценку уже внесённого результата. Без версии — «не утверждено». Бланк
  /// заполняется сохранёнными значениями (`PanelResultField.initial`).
  Widget _labResultField(AnalysisType? type) {
    final r = widget.record;
    if (_sexLoading) return const LinearProgressIndicator();
    final source = labNormsSourceForRecord(
      r,
      labWorkflow: ref.watch(labWorkflowOnProvider),
    );
    return labNormsOf(ref, source).when(
      skipLoadingOnRefresh: false,
      loading: () => const LinearProgressIndicator(),
      error: (e, _) => _LabNormsError(
        message: e is StateError ? e.message : friendlyError(e),
        onRetry: () => retryLabNorms(ref, source),
      ),
      data: (norms) {
        // Без утверждённой версии строки берутся из черновика справочника;
        // нет и его — исправлять показатели не по чему, и это сказано.
        final AnalysisType? draft =
            type ??
            (norms.isApproved
                ? AnalysisType.fromMap(<String, dynamic>{
                    ...norms.snapshot!.toMap(),
                    'id': r.analysisTypeId ?? '',
                  })
                : null);
        if (draft == null) {
          return Text(
            'Вид «${r.analysisType}» не найден в справочнике — показатели '
            'этой записи здесь не исправить.',
            style: const TextStyle(fontSize: 12, color: AppColors.red),
          );
        }
        final entry = labEntryType(draft, norms);
        _labGridCodes = [for (final c in entry.components) c.code];
        final asOf = DateTime.tryParse(r.date) ?? DateTime.now();
        return PanelResultField(
          key: ValueKey('edit_${r.id}_${norms.version ?? 0}'),
          type: entry,
          norms: norms,
          patientSex: _patientSex,
          age: approximateAge(
            birthYear: int.tryParse(_birthYear.text.trim()),
            now: asOf,
          ),
          initial: _initialValues(r, entry),
          onChanged: (v) => _labValues = v,
          showFibrosisIndexes: ref.watch(moduleOnProvider(kModFibrosisIndices)),
        );
      },
    );
  }

  /// Сохранённые значения записи для бланка правки.
  ///
  /// У панели — её значения. У одиночного — снимок `result_value`, а у
  /// записи без снимка — строка результата, разобранная в число или
  /// оставленная словом, под кодом строки бланка.
  static List<AnalysisValue> _initialValues(
    AnalysisRecord r,
    AnalysisType entry,
  ) {
    if (r.isPanel) return r.results;
    if (entry.components.isEmpty) return const <AnalysisValue>[];
    final c = entry.components.first;
    final snap = r.resultValue;
    if (snap != null) {
      return [
        AnalysisValue(
          code: c.code,
          name: c.name,
          value: snap.value,
          qualifier: snap.qualifier,
          text: snap.text,
        ),
      ];
    }
    final raw = r.result?.trim() ?? '';
    if (raw.isEmpty) return const <AnalysisValue>[];
    // «<0,10» строкой — предел прибора: квалификатор и число.
    final q = raw.isNotEmpty && kQualifiers.contains(raw[0]) ? raw[0] : null;
    final n = parseResultNum(q == null ? raw : raw.substring(1));
    return [
      AnalysisValue(
        code: c.code,
        name: c.name,
        value: n,
        qualifier: n == null ? null : q,
        text: n == null ? raw : null,
      ),
    ];
  }
}

/// Выбор в окне гашения редакции, у которой выдан бланк предшественника
/// (решение владельца D3).
enum _VoidChoice {
  /// Редакция заведена по ошибке — бланк прежней остаётся «Заменён».
  ordinary,

  /// Результат не этого пациента — бланки ряда «Недействителен».
  wrongPatient,
}

/// Карта пациента из ФИО одной строкой (простой режим, ввод вручную):
/// «Фамилия Имя Отчество…». `null` — нет хотя бы фамилии и имени.
@visibleForTesting
PatientDraft? simplePatientDraft({
  required String fullName,
  required DateTime birthDate,
  String? phone,
}) {
  final parts = fullName
      .trim()
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty)
      .toList();
  if (parts.length < 2) return null;
  return PatientDraft(
    lastName: parts[0],
    firstName: parts[1],
    middleName: parts.length > 2 ? parts.sublist(2).join(' ') : null,
    birthDate: birthDate,
    phone: phone,
  );
}
