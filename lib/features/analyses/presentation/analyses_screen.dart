import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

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
import '../../auth/application/auth_controller.dart';
import '../../orders/data/orders_repository.dart';
import '../../orders/domain/lab_order.dart';
import '../../patients/data/patients_repository.dart';
import '../../patients/domain/patient.dart';
import '../data/analyses_repository.dart';
import '../domain/analysis_record.dart';
import '../domain/analysis_result_view.dart';
import '../../service_costing/domain/auto_writeoff.dart';
import '../domain/analysis_value.dart';
import '../domain/fibrosis_index.dart';
import 'analyses_journal_pdf.dart';
import 'analysis_pdf.dart';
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

  /// Пол и возраст выбранного пациента — от них зависит референс, поэтому они
  /// нужны В МОМЕНТ ввода, а не только в карте. При ручном вводе (без карты)
  /// остаются null, и показатели с разными нормами по полу оценку не получают.
  String? _patientSex;
  int? _patientAge;

  /// Год рождения пришёл из карты (а не пуст в ней). Пока пациент выбран из
  /// картотеки, ФИО и такой год только для чтения — см. поля формы.
  bool _birthYearFromCard = false;

  bool _saving = false;
  String? _error;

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
      if (p.id != _patientId) _panelValues = const <AnalysisValue>[];
      _patientId = p.id;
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
      _patientId = null;
      _fullName.clear();
      _birthYear.clear();
      _birthYearFromCard = false;
      _phone.clear();
      _patientSex = null;
      _patientAge = null;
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
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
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
      if (ordersOn && _patientId != null && _patientId!.isNotEmpty) {
        try {
          match = await ordersRepo.findOpenMatch(
            patientId: _patientId!,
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
            patientId: _patientId,
            fullName: _fullName.text.trim(),
            birthYear: int.parse(_birthYear.text.trim()),
            phone: assembleUzPhone(_phone.text),
            analysisType: _analysisType!,
            result: _resultFor(selectedType),
            results: (selectedType?.isPanel ?? false)
                ? _panelValues
                : const <AnalysisValue>[],
            orderId: match?.id,
            date: iso,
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
          action: SnackBarAction(label: 'Печать', onPressed: printSaved),
          duration: const Duration(seconds: 6),
        );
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
    var fib = FibrosisInputs(values: r.results, sources: const {});
    final pid = r.patientId;
    if (fibOn && pid != null && pid.isNotEmpty) {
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
    final asOf = DateTime.tryParse(r.date) ?? DateTime.now();
    final age = approximateAge(birthYear: r.birthYear, now: asOf);
    final indexes = fibOn
        ? calcFibrosisIndexes(values: fib.values, age: age)
        : const <FibrosisIndex>[];
    final gaps = fibOn
        ? fibrosisIndexGaps(values: fib.values, age: age)
        : const <String>[];

    final flag = resultFlag(r.result, type);
    final reference = referenceRange(type);
    final hasResult = (r.result ?? '').trim().isNotEmpty;
    await showDetailSheet(
      context,
      title: r.analysisType,
      rows: [
        // Первой строкой, до всего остального: погашенный результат нельзя
        // читать как действующий, и узнать об этом надо ДО того, как глаз
        // зацепится за цифру.
        if (r.voided) ...[
          const DetailRow.section('Запись погашена'),
          DetailRow('Причина', r.voidReason ?? 'не указана', strong: true),
          const DetailRow(
            'Учёт',
            'Не участвует в расчётах и графиках динамики',
          ),
        ],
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
        // Панель разворачивается построчно: показатель → значение, норма и
        // отклонение из СНИМКА, сделанного при выпуске результата.
        if (r.isPanel) ...[
          for (final v in r.results)
            DetailRow(
              v.name,
              [
                v.display,
                if (v.refLabel != null) '(норма ${v.refLabel})',
                if (v.isAbnormal) '— ${v.flagLabel}',
              ].join(' '),
              strong: v.isAbnormal,
            ),
          if (r.abnormal.isNotEmpty)
            DetailRow(
              'Отклонений',
              '${r.abnormal.length} из ${r.results.length}',
              strong: true,
            ),
          if (r.hasCritical)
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
            hasResult ? resultWithUnit(r.result, type) : 'ожидается',
            strong: hasResult,
          ),
          if (reference.isNotEmpty) DetailRow('Референс (норма)', reference),
          if (flag.isNotEmpty) DetailRow('Заключение', flag, strong: true),
        ],
      ],
      extra: [
        // У погашенной записи действий нет вовсе. Раньше «Печать» здесь
        // оставалась и выдавала бланк с номером и подписью без единой
        // пометки о гашении — погашенный результат уходил к пациенту как
        // действующий. Править и гасить повторно не дадут правила.
        if (!r.voided)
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
                if (!_isLinked(r)) ...[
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
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        icon: const Icon(Icons.edit_outlined, size: 18),
                        label: const Text('Изменить'),
                        onPressed: () {
                          Navigator.of(sheetCtx).pop();
                          _openEdit(r);
                        },
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: AppColors.red,
                        ),
                        icon: const Icon(Icons.block_outlined, size: 18),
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
    final messenger = ScaffoldMessenger.of(context);
    final errorColor = Theme.of(context).colorScheme.error;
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
      try {
        // Номер выдаётся В МОМЕНТ печати: нумеруются выданные бланки, а не
        // записи в журнале. Если счётчик недоступен, печать не блокируется —
        // бланк выйдет без номера и QR.
        await printAnalysisRecord(
          r,
          type,
          brand: brand,
          // Номер не только присваивается, но и РЕГИСТРИРУЕТСЯ: иначе
          // предъявленный бланк не с чем сверить.
          documentNumber: await issueDocumentNumber(
            FirebaseFirestore.instance,
            kind: 'analysis_result',
            entity: 'analysis',
            entityId: r.id,
            patientName: r.fullName,
          ),
          specialistName: me?.fullName,
          specialistPosition: me?.position,
          signaturePng: me?.signaturePng,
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
          : findAnalysisType(allTypes, fresh.analysisType);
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

    try {
      if (format == ExportFormat.printPdf) {
        await printAnalysesJournal(
          records: filtered,
          types: types,
          periodLabel: periodLabel,
          brand: ref.read(pdfBrandProvider),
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
        for (final r in filtered) {
          final type = findAnalysisType(types, r.analysisType);
          final String withFlag;
          if (r.isPanel) {
            // У панели результат живёт в показателях, а не в строке `result`.
            // Раньше выполненная панель уходила в файл как «ожидается» —
            // выгрузка утверждала, что анализа нет, когда он был. Теперь —
            // перечень показателей с пометкой отклонения у каждого.
            withFlag = r.panelLine ?? 'ожидается';
          } else {
            final hasResult = (r.result ?? '').trim().isNotEmpty;
            final resultText = hasResult
                ? resultWithUnit(r.result, type)
                : 'ожидается';
            final flag = resultFlag(r.result, type);
            withFlag = flag.isEmpty ? resultText : '$resultText ($flag)';
          }
          rows.add(<Object?>[
            _dmyFromIso(r.date),
            r.fullName,
            r.birthYear,
            r.analysisType,
            // Выгрузка уходит из системы и живёт своей жизнью, поэтому пометка
            // едет вместе со значением: файл, где погашенный результат
            // выглядит как действующий, опаснее отсутствия файла.
            r.voided
                ? '$withFlag — ПОГАШЕНО'
                      '${r.voidReason != null ? ': ${r.voidReason}' : ''}'
                : withFlag,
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
    } catch (e) {
      if (mounted) _snack(friendlyError(e), error: true);
    }
  }

  /// Открывает диалог правки записи (дозаполнить результат / исправить данные).
  Future<void> _openEdit(AnalysisRecord r) async {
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
    final reason = await askReason(
      context,
      title: 'Погасить запись?',
      message:
          'Анализ «${r.analysisType}» — ${r.fullName}. Запись останется в '
          'карте перечёркнутой, но перестанет учитываться в расчётах и '
          'графиках. Причина попадёт в журнал.',
      confirmText: 'Погасить',
    );
    if (reason == null || !mounted) return;
    try {
      await ref
          .read(analysesRepositoryProvider)
          .voidRecord(r.id, reason: reason);
      _invalidateAfterMutation();
      if (mounted) _snack('Запись погашена');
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
    final form = _formCard(activeTypes);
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
    // Имена для выпадашки: из справочника, иначе — стандартный список. Текущее
    // выбранное значение всегда включаем, чтобы dropdown не упал.
    final names = activeTypes.isNotEmpty
        ? activeTypes.map((t) => t.name).toList()
        : List<String>.from(kAnalysisTypes);
    if (_analysisType != null && !names.contains(_analysisType)) {
      names.add(_analysisType!);
    }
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

  /// Поле результата, зависящее от вида анализа (задача 3):
  /// количественный → число + единица + «живая» оценка нормы;
  /// качественный → выбор из вариантов; иначе → свободный текст.
  Widget _createResultField(AnalysisType? type) {
    if (type != null && type.isPanel) {
      return PanelResultField(
        // Ключ пересоздаёт поле при смене вида анализа или пациента: иначе в
        // сетке остались бы значения от предыдущей панели.
        key: ValueKey('panel_${type.id}_${_patientId ?? ''}_$_formGen'),
        type: type,
        patientSex: _patientSex,
        age: _patientAge,
        onChanged: (v) => _panelValues = v,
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
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ..._journalNotices(items),
                    for (final r in items)
                      _recordTile(
                        r,
                        findAnalysisType(allTypes, r.analysisType),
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
              _recordTile(r, findAnalysisType(allTypes, r.analysisType)),
          ],
        );
      },
    );
  }

  Widget _recordTile(AnalysisRecord r, AnalysisType? type) {
    // «Ожидается» — только когда результата действительно нет. Раньше признак
    // считался по пустой строке `result`, а у панели результат хранится в
    // показателях: внесённый ОАК из 18 чисел висел в журнале «ожидается», и
    // выполненный анализ было не отличить от невыполненного.
    final pending = !r.hasResult;
    final flag = resultFlag(r.result, type);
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
                          color: r.voided ? AppColors.sub : AppColors.ink,
                          // Перечёркнутое имя видно боковым зрением при
                          // пролистывании — раньше такой записи в журнале не
                          // было вовсе, и теперь она не должна затеряться
                          // среди действующих.
                          decoration: r.voided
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
                    child: Text(
                      'Причина: ${r.voidReason ?? 'не указана'}',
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
                    if (!_isLinked(r) && !r.voided) 'без карты',
                  ].join('  ·  '),
                  style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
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
                      if (r.abnormal.isNotEmpty)
                        StatusBadge(
                          'вне нормы: ${r.abnormal.length}',
                          kind: BadgeKind.warning,
                        ),
                      if (r.hasCritical)
                        const StatusBadge(
                          'критические',
                          kind: BadgeKind.danger,
                        ),
                    ],
                  )
                else
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Результат: ${resultWithUnit(r.result, type)}',
                          style: const TextStyle(
                            fontSize: 13,
                            color: AppColors.ink,
                          ),
                        ),
                      ),
                      if (flag.isNotEmpty) _flagBadge(flag),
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
    if (r.voided) return const SizedBox(width: 40);
    return PopupMenuButton<String>(
      tooltip: 'Действия',
      icon: const Icon(Icons.more_vert, size: 18, color: AppColors.sub),
      padding: EdgeInsets.zero,
      onSelected: (v) {
        if (v == 'edit') _openEdit(r);
        if (v == 'print') _print(r, type);
        if (v == 'link') _linkToCard(r);
        if (v == 'void') _confirmVoid(r);
      },
      itemBuilder: (_) => [
        if (!_isLinked(r))
          const PopupMenuItem(
            value: 'link',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.link),
              title: Text('Привязать к карте'),
            ),
          ),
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

/// Бейдж оценки нормы количественного результата.
Widget _flagBadge(String flag) {
  switch (flag) {
    case 'норма':
      return const StatusBadge('норма', kind: BadgeKind.success);
    case 'выше нормы':
      return const StatusBadge('выше нормы', kind: BadgeKind.danger);
    case 'ниже нормы':
      return const StatusBadge('ниже нормы', kind: BadgeKind.warning);
    default:
      return const SizedBox.shrink();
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
  }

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
    setState(() {
      _saving = true;
      _error = null;
    });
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
            result: _resultFor(selectedType),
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
    final names = editableAnalysisTypeNames(
      allTypes,
      _analysisType,
      fallback: kAnalysisTypes,
    );
    final selectedType = findAnalysisType(allTypes, _analysisType);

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
}
