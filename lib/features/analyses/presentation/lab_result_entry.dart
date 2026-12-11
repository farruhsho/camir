/// Ввод результата лаборатории по назначению (фаза 3 «Ибн Сина», контракт
/// P3/P6): тот же бланк фазы 2 (`PanelResultField`, нормы — только из
/// утверждённой версии), заполненный тем, что известно по назначению, —
/// пациент, вид анализа, номер исследования, когда взят материал.
///
/// Сохраняется ЧЕРНОВИКОМ (назначение «в работе») или «ГОТОВО» (исполнитель
/// — тот, кто нажал; назначение «результат внесён») — одним пакетом с шагом
/// назначения. «Проверить» и «утвердить» здесь нет: это другое рабочее
/// место и другое право (`approval_worklist.dart`).
///
/// Тот же бланк вносит и НОВУЮ РЕДАКЦИЮ утверждённого результата (фаза 4,
/// `openLabResultRevision`): заполнен значениями исправляемого, нормы — его
/// утверждённая версия, сохраняется черновиком или «Готово» одним пакетом с
/// пометкой «заменён» у старого и замком назначения (`lab_revision.dart`).
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/clinic_types.dart';
import '../../../core/auth/module_access.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/server_ack.dart';
import '../../../core/widgets/reason_dialog.dart';
import '../../analysis_types/data/analysis_types_repository.dart';
import '../../analysis_types/domain/analysis_type.dart';
import '../../auth/application/auth_controller.dart';
import '../../orders/data/orders_repository.dart';
import '../../orders/domain/lab_order.dart';
import '../../patients/data/patients_repository.dart';
import '../../patients/domain/patient.dart';
import '../../service_costing/data/service_materials_repository.dart';
import '../data/analyses_repository.dart';
import '../domain/analysis_record.dart';
import '../domain/analysis_result_view.dart';
import '../domain/analysis_value.dart';
import '../domain/fibrosis_index.dart' show approximateAge;
import '../domain/lab_revision.dart';
import '../domain/lab_values.dart';
import '../domain/result_status.dart';
import '../domain/result_writes.dart';
import 'lab_norms_watch.dart';
import 'lab_results_providers.dart';
import 'panel_result_field.dart';

/// Открывает ввод результата по назначению [order].
///
/// Действующий черновик или «готово» по этому назначению открывается на
/// правку (второй результат по одному назначению не заводится); по
/// проверенному или утверждённому — отказ словами (исправление —
/// погасить и внести заново). `true` — что-то сохранено.
Future<bool> openLabResultEntry(
  BuildContext context,
  WidgetRef ref, {
  required LabOrder order,
}) => _open(context, order: order);

/// Правка черновика или «готово» [record] — из списка «Результаты» или
/// экрана «Анализы» (в том числе записи без назначения).
Future<bool> openLabResultEdit(
  BuildContext context,
  WidgetRef ref, {
  required AnalysisRecord record,
}) => _open(context, record: record);

/// «Исправить (новая редакция)» утверждённого результата [record] (фаза 4,
/// контракт Q1): сначала причина (обязательна, [kCorrectionReasonMin]–
/// [kCorrectionReasonMax] символов — как в правилах), затем бланк ввода,
/// заполненный значениями исправляемого. `true` — редакция записана.
///
/// Сохраняется черновиком или «Готово» и дальше идёт обычным путём —
/// проверка и утверждение другим сотрудником. Ничего не утверждается само.
Future<bool> openLabResultRevision(
  BuildContext context,
  WidgetRef ref, {
  required AnalysisRecord record,
}) async {
  final reason = await askReason(
    context,
    title: 'Исправить результат новой редакцией?',
    message:
        '«${record.analysisType}» — ${record.fullName}. Будет заведена '
        'редакция ${record.revisionNo + 1}: её снова проверят и утвердят. '
        'Нынешний результат останется в карте как «заменён редакцией '
        '${record.revisionNo + 1}» и выбудет из расчётов, графиков, выгрузки '
        'и печати. Выданный по нему бланк останется в реестре; новый бланк '
        'выйдет «взамен». Причина попадёт в результат и в журнал.',
    label: 'Причина исправления',
    hint: 'ошибка ввода, повторное исследование…',
    confirmText: 'Дальше — к бланку',
    minLength: kCorrectionReasonMin,
    maxLength: kCorrectionReasonMax,
  );
  if (reason == null || !context.mounted) return false;
  return _open(context, revisionOf: record, correctionReason: reason);
}

Future<bool> _open(
  BuildContext context, {
  LabOrder? order,
  AnalysisRecord? record,
  AnalysisRecord? revisionOf,
  String? correctionReason,
}) async {
  final saved = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => LabResultEntryDialog(
      order: order,
      record: record,
      revisionOf: revisionOf,
      correctionReason: correctionReason,
    ),
  );
  return saved == true;
}

/// Сохранение не подтверждено сервером: запись в очереди. «Сохранено» тут
/// было бы неправдой — правила её ещё не видели.
const String kLabSavePendingText =
    'Сервер пока не подтвердил запись — похоже, пропала связь. Результат '
    'в очереди и уйдёт сам, как только связь появится. НЕ вносите его '
    'повторно: проверьте список «Результаты» позже.';

/// Диалог ввода/правки результата лаборатории. Ровно одно из [order],
/// [record] и [revisionOf] (новая редакция — с [correctionReason]).
class LabResultEntryDialog extends ConsumerStatefulWidget {
  const LabResultEntryDialog({
    super.key,
    this.order,
    this.record,
    this.revisionOf,
    this.correctionReason,
  }) : assert(
         (order == null ? 0 : 1) +
                 (record == null ? 0 : 1) +
                 (revisionOf == null ? 0 : 1) ==
             1,
       ),
       assert(revisionOf == null || correctionReason != null);

  final LabOrder? order;
  final AnalysisRecord? record;

  /// Исправляемый утверждённый результат (новая редакция, фаза 4).
  final AnalysisRecord? revisionOf;

  /// Причина исправления — уже спрошена ([openLabResultRevision]).
  final String? correctionReason;

  @override
  ConsumerState<LabResultEntryDialog> createState() =>
      _LabResultEntryDialogState();
}

class _LabResultEntryDialogState extends ConsumerState<LabResultEntryDialog> {
  bool _loading = true;

  /// Почему ввод невозможен — вместо бланка.
  String? _refusal;

  /// Пояснения над бланком (прежний результат погашен, назначение не
  /// прочитано и т. п.).
  final List<String> _notes = <String>[];

  ResultOrderLink? _link;
  AnalysisRecord? _existing;

  /// Исправляемый результат, ПЕРЕЧИТАННЫЙ с сервера (новая редакция).
  AnalysisRecord? _revisionOf;
  Patient? _patient;
  AnalysisType? _type;

  /// Значения бланка; `null` — бланк не трогали (у правки значения и их
  /// оценка остаются как есть).
  List<AnalysisValue>? _values;

  /// Версия норм сетки, в которой их вводили (см. [labValuesStale]).
  int? _measuredWith;

  /// Коды строк сетки — для [mergeEditedLabValues] у правки панели.
  List<String> _gridCodes = const <String>[];

  final _comment = TextEditingController();
  final _birthYear = TextEditingController();

  /// Поля шапки бланка, которые вносит лаборатория (сверка 09.12.2026):
  /// показываются те, что просит шаблон версии (`header_fields`).
  final Map<String, TextEditingController> _headerCtl =
      <String, TextEditingController>{
        for (final k in kLabHeaderEntered) k: TextEditingController(),
      };

  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    Future.microtask(_load);
  }

  @override
  void dispose() {
    _comment.dispose();
    _birthYear.dispose();
    for (final c in _headerCtl.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _refuse(String text) {
    if (!mounted) return;
    setState(() {
      _refusal = text;
      _loading = false;
    });
  }

  Future<void> _load() async {
    final repo = ref.read(analysesRepositoryProvider);
    try {
      AnalysisRecord? existing;
      AnalysisRecord? revisionOf;
      ResultOrderLink? link;
      final order = widget.order;
      if (widget.revisionOf != null) {
        // Новая редакция: исправляемый, его назначение и все результаты
        // назначения — СВЕЖИМ чтением, и все проверки пакета (личность,
        // замок назначения, «один действующий») — до того, как лаборант
        // начнёт вносить значения.
        final fresh = await repo.byId(widget.revisionOf!.id);
        if (fresh == null) {
          return _refuse('Запись не найдена — обновите список.');
        }
        final block = revisionBlock(fresh);
        if (block != null) return _refuse(block);
        link = await repo.orderLink(fresh.orderId!);
        if (link == null) {
          return _refuse(
            'Назначение исправляемого результата не найдено — редакция не '
            'заводится. Сообщите администратору.',
          );
        }
        final forOrder = await repo.listForOrder(link.orderId);
        if (forOrder.unreadable > 0) {
          return _refuse(
            'По назначению есть результаты, которые не удалось прочитать '
            '(${forOrder.unreadable}) — редакция не заводится. Сообщите '
            'администратору.',
          );
        }
        final check = buildRevisionWrites(
          fresh,
          RevisionValues.copyOf(fresh),
          widget.correctionReason ?? '',
          const ResultSigner(uid: '-', name: '-'),
          newId: '${fresh.id}__check',
          order: link,
          forOrder: forOrder,
          clinicId: '-',
          done: false,
          serverTime: 0,
          // Проверка «можно ли начать» пакет не пишет: выданный
          // предшественник отказа не даёт, его маркер читает сохранение.
          oldIssued: false,
          // Значения ещё не внесены — «редакция ничего не меняет» здесь не
          // отказ; его скажет сохранение.
          requireChange: false,
        );
        if (check.refusal != null) return _refuse(check.refusal!);
        revisionOf = fresh;
      } else if (order != null) {
        // Назначение — СВЕЖИМ чтением: статус мог смениться с тех пор, как
        // строился список, а номер исследования копируется в результат.
        link = await repo.orderLink(order.id);
        if (link == null) {
          return _refuse(
            'Назначение не найдено — список устарел. Обновите его.',
          );
        }
        final forOrder = await repo.listForOrder(link.orderId);
        // Нечитаемый документ мог быть как раз действующим результатом —
        // завести «новый» поверх него значило бы второй ответ пациенту.
        if (forOrder.unreadable > 0) {
          return _refuse(
            'По назначению есть результаты, которые не удалось прочитать '
            '(${forOrder.unreadable}) — какой из них действующий, неизвестно. '
            'Сообщите администратору.',
          );
        }
        // Замок назначения (Q2): новый результат правила примут, только
        // если прежний `result_id` пуст или погашен — сказать до бланка.
        final plan = planLabEntry(
          orderStatus: link.status,
          forOrder: forOrder,
          orderResultId: link.resultId,
        );
        if (plan.refusal != null) return _refuse(plan.refusal!);
        existing = plan.edit;
        if (plan.note != null) _notes.add(plan.note!);
      } else {
        final fresh = await repo.byId(widget.record!.id);
        if (fresh == null) {
          return _refuse('Запись не найдена — обновите список.');
        }
        if (fresh.voided) {
          return _refuse('Запись погашена — правка невозможна.');
        }
        if (fresh.isSuperseded) {
          return _refuse(
            'Запись заменена редакцией ${fresh.replacedByRevisionNo} — '
            'правится действующая редакция.',
          );
        }
        if (fresh.status != kResultDraft && fresh.status != kResultDone) {
          return _refuse(
            'Правится только черновик или «Готово» (сейчас: '
            '${resultStatusLabel(fresh)}). Утверждённый результат '
            'исправляется новой редакцией («Исправить (новая редакция)»); '
            'проверенный — после утверждения или гашением с причиной.',
          );
        }
        existing = fresh;
        final oid = fresh.orderId;
        if (oid != null &&
            ref.read(authControllerProvider).user?.can('orders.read') == true) {
          try {
            link = await repo.orderLink(oid);
          } catch (e) {
            _notes.add(
              'Назначение этого результата не прочиталось '
              '(${friendlyError(e)}) — «Готово» не сможет закрыть его.',
            );
          }
        }
      }

      // Пациент — для пола и возраста (от них зависит норма) и ФИО.
      final pid =
          existing?.patientId ?? revisionOf?.patientId ?? link?.patientId;
      Patient? patient;
      if (pid != null && pid.isNotEmpty) {
        try {
          final p = await ref.read(patientsRepositoryProvider).byId(pid);
          if (p.fullName.trim().isNotEmpty) patient = p;
        } catch (_) {
          patient = null;
        }
        if (patient == null) {
          _notes.add(
            'Карта пациента не прочиталась — пол и возраст неизвестны: '
            'показатели с нормой по полу будут «оценка невозможна».',
          );
        }
      }
      if (existing == null && revisionOf == null && patient == null) {
        return _refuse(
          'Карта пациента по назначению не найдена — результат по нему не '
          'внести. Сообщите администратору.',
        );
      }

      // Вид — только из справочника (фаза 2): по id, иначе по названию.
      final types = await ref.read(analysisTypesProvider.future);
      final typeId =
          existing?.analysisTypeId ??
          revisionOf?.analysisTypeId ??
          link?.analysisTypeId;
      AnalysisType? type;
      if (typeId != null) {
        for (final t in types) {
          if (t.id == typeId) type = t;
        }
      }
      // У назначения вид указан по id — результат обязан быть ИМЕННО его
      // (правила сверяют analysis_type_id результата с назначением): вид
      // с тем же названием, но другим id, дал бы отказ без объяснения.
      if (existing == null && typeId != null && type == null) {
        return _refuse(
          'Вид анализа назначения («${link?.analysisTypeName ?? typeId}») не '
          'найден в справочнике — возможно, его убрали в архив и завели '
          'заново. Результат по этому назначению не внести; сообщите '
          'заведующему лабораторией.',
        );
      }
      type ??= findAnalysisType(
        types,
        existing?.analysisType ??
            revisionOf?.analysisType ??
            link?.analysisTypeName,
      );
      if (existing == null && revisionOf == null && type == null) {
        return _refuse(
          'Вид «${link?.analysisTypeName ?? '?'}» не найден в справочнике '
          'анализов — бланка для ввода нет. Заведите вид или проверьте '
          'назначение.',
        );
      }

      if (!mounted) return;
      setState(() {
        _existing = existing;
        _revisionOf = revisionOf;
        _link = link;
        _patient = patient;
        _type = type;
        // Комментарий исправляемого — в редакцию как есть: лаборант правит
        // его вместе со значениями (у редакции он подписан заново).
        _comment.text = existing?.labComment ?? revisionOf?.labComment ?? '';
        // Шапка — как записана (у редакции — как у исправляемого). У нового
        // результата «Дата регистрации» подсказана датой взятия материала:
        // лаборант исправит, если регистрировали в другой день.
        final storedHeader =
            existing?.header ?? revisionOf?.header ?? const <String, String>{};
        for (final e in _headerCtl.entries) {
          e.value.text = storedHeader[e.key] ?? '';
        }
        final collected = link?.collectedAt;
        if (existing == null && revisionOf == null && collected != null) {
          _headerCtl['registered_at']!.text = labMomentLabel(
            collected,
          ).split(' ').first;
        }
        final y =
            patient?.birthYear ??
            existing?.birthYear ??
            revisionOf?.birthYear ??
            0;
        _birthYear.text = y > 0 ? '$y' : '';
        _loading = false;
      });
    } catch (e) {
      _refuse('Не загрузилось: ${friendlyError(e)}');
    }
  }

  /// Пол пациента — из карты (у записи без карты — неизвестен).
  String? get _sex => _patient?.sex;

  /// Дата результата — день взятия материала по Бишкеку; без отметки о
  /// взятии — сегодня. У редакции — дата исправляемого: исследование то же.
  String get _date =>
      _existing?.date ??
      _revisionOf?.date ??
      (_link?.collectedAt != null
          ? clinicTodayIso(_link!.collectedAt)
          : clinicTodayIso());

  /// Возраст НА ДАТУ РЕЗУЛЬТАТА (от него зависит норма): по полной дате
  /// рождения из карты, иначе приблизительно по году (±1 год).
  int? get _age {
    final asOf = DateTime.tryParse(_date) ?? DateTime.now();
    final birth = _patient?.birthDate;
    if (birth != null) {
      var years = asOf.year - birth.year;
      if (asOf.month < birth.month ||
          (asOf.month == birth.month && asOf.day < birth.day)) {
        years--;
      }
      return years < 0 ? 0 : years;
    }
    return approximateAge(
      birthYear: int.tryParse(_birthYear.text.trim()),
      now: asOf,
    );
  }

  /// Нужен ли шаг назначения, если сохранить [done] — и есть ли на него
  /// право: назначение двигает держатель `orders.write`.
  bool _orderStepNeeded({required bool done}) {
    final link = _link;
    if (link == null) return false;
    final plan = planOrderStep(
      orderStatus: link.status,
      done: done,
      resultId: '',
      clinicId: '',
      uid: null,
      serverTime: 0,
      // Новый результат и редакция всегда переставляют замок назначения
      // (Q2) — без права на назначение их не записать.
      create: _existing == null,
    );
    return plan.before != null || plan.withResult != null;
  }

  /// Новая редакция: собрать значения и записать пакет (Q1).
  Future<void> _saveRevision(
    AnalysisRecord old,
    AnalysisType entry, {
    required bool done,
    required List<AnalysisValue>? values,
  }) async {
    final repo = ref.read(analysesRepositoryProvider);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final signer = await repo.currentSigner();
    if (signer == null) {
      setState(() => _error = kSignerNoNameText);
      return;
    }
    final isPanel =
        entry.components.length > 1 || (_type?.isPanel ?? old.isPanel);
    final RevisionValues revisionValues;
    if (values == null) {
      // Бланк не трогали — значения исправляемого как есть (исправляется,
      // например, комментарий): снимок норм и флагов — той же версии.
      revisionValues = RevisionValues.copyOf(old);
    } else if (isPanel) {
      revisionValues = RevisionValues(
        results: mergeEditedLabValues(
          stored: old.results,
          edited: values,
          gridCodes: _gridCodes,
        ),
      );
    } else {
      final single = values.isEmpty ? null : values.first;
      revisionValues = RevisionValues(
        result: single == null ? null : labResultString(single),
        resultValue: single,
      );
    }
    // Редакция без изменений не заводится (её проверяет и сборка пакета —
    // здесь, чтобы сказать до чтений с сервера).
    if (revisionChangesNothing(
          old,
          revisionValues,
          labComment: _comment.text,
        ) &&
        labHeaderSame(labHeaderClean(_headerValues(entry)), old.header)) {
      setState(() => _error = kRevisionUnchangedText);
      return;
    }
    final id = await repo.saveLabRevision(
      old: old,
      signer: signer,
      done: done,
      reason: widget.correctionReason ?? '',
      values: revisionValues,
      labComment: _comment.text,
      header: _headerValues(entry),
    );
    ref.invalidate(labResultsWorklistProvider);
    ref.invalidate(approvalWorklistProvider);
    ref.invalidate(analysesListProvider);
    ref.invalidate(openOrdersProvider);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          'Редакция ${old.revisionNo + 1} записана '
          '(${done ? '«Готово» — ждёт проверки и утверждения' : 'черновик'}). '
          'Прежний результат заменён и выбыл из расчётов; бланк пациенту — '
          'после утверждения редакции.',
        ),
      ),
    );
    assert(id.isNotEmpty);
    navigator.pop(true);
  }

  /// Поля шапки, которые просит шаблон [entry]; `null` — шаблон шапку не
  /// просит (ничего не трогаем: запись без шапки остаётся без неё).
  Map<String, String>? _headerValues(AnalysisType entry) {
    final keys = labHeaderAsked(entry);
    if (keys.isEmpty) return null;
    return <String, String>{for (final k in keys) k: _headerCtl[k]!.text};
  }

  Future<void> _save(
    LabNorms norms,
    AnalysisType entry, {
    required bool done,
  }) async {
    if (_saving) return;
    final existing = _existing;
    final revisionOf = _revisionOf;
    final values = _values;
    final filled =
        (values ??
                existing?.results ??
                revisionOf?.results ??
                const <AnalysisValue>[])
            .where((v) => v.hasValue)
            .toList();
    // У редакции «сохранённое» — значения исправляемого, которыми бланк
    // заполнен: «Готово» без правки значений — их повтор, а не пустота.
    final hasStored =
        (existing != null && existing.hasResult) ||
        (revisionOf != null && revisionOf.hasResult);
    if (done && filled.isEmpty && !(values == null && hasStored)) {
      setState(
        () => _error = 'Нет ни одного значения — отметить «Готово» нечего.',
      );
      return;
    }
    if (existing == null &&
        revisionOf == null &&
        filled.isEmpty &&
        _comment.text.trim().isEmpty) {
      setState(() => _error = 'Внесите хотя бы одно значение или комментарий.');
      return;
    }
    if (values != null &&
        labValuesStale(
          values: values,
          measuredWith: _measuredWith,
          current: norms.version,
        )) {
      setState(() {
        _values = null;
        _measuredWith = null;
        _error = labNormsChangedText(norms.version);
      });
      return;
    }
    final birthYear = int.tryParse(_birthYear.text.trim());
    if (existing == null &&
        revisionOf == null &&
        (birthYear == null || birthYear < 1900)) {
      setState(() => _error = 'Укажите год рождения пациента (ГГГГ).');
      return;
    }

    // Правка без изменений не отправляется: у «готово» любая запись
    // переподписывает исполнителя (так требуют правила), и пустое
    // «Сохранить» сделало бы исполнителем того, кто ничего не вносил.
    if (existing != null &&
        labResultEditIsEmpty(
          current: existing,
          markDone: done,
          valuesChanged: values != null,
          labComment: _comment.text,
          header: _headerValues(entry),
        )) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Изменений нет — ничего не записано.')),
      );
      Navigator.of(context).pop(false);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final repo = ref.read(analysesRepositoryProvider);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    try {
      if (revisionOf != null) {
        await _saveRevision(revisionOf, entry, done: done, values: values);
        return;
      }
      final signer = await repo.currentSigner();
      if (signer == null) {
        setState(() => _error = kSignerNoNameText);
        return;
      }
      final isPanel =
          entry.components.length > 1 ||
          (_type?.isPanel ?? existing?.isPanel ?? false);
      final single = !isPanel && values != null
          ? (values.isEmpty ? null : values.first)
          : null;
      final link = _link;
      // Закрывает ли эта запись назначение — по статусу ДО записи
      // (orderClosedByResult): «нужна ли правка назначения» с фазы 4 у
      // создания всегда «да» (замок), и по ней списание шло повторно.
      final closesOrder =
          link != null &&
          orderClosedByResult(orderStatus: link.status, done: done);
      final id = await repo.saveLabResult(
        existing: existing,
        signer: signer,
        done: done,
        order: link,
        takeInWork: link == null
            ? null
            : () => ref
                  .read(ordersRepositoryProvider)
                  .takeInWork(
                    LabOrder.fromMap(<String, dynamic>{
                      'id': link.orderId,
                      'status': link.status,
                      'patient_id': link.patientId,
                      'patient_name': link.patientName ?? '',
                      'analysis_type_name': link.analysisTypeName ?? '',
                    }),
                  ),
        patientId: _patient?.id ?? link?.patientId,
        fullName: _patient?.fullName ?? link?.patientName ?? '',
        birthYear: birthYear,
        phone: _patient?.phone,
        analysisType: _type?.name ?? link?.analysisTypeName,
        analysisTypeId: _type?.id,
        templateVersion: norms.version,
        date: _date,
        result: values == null
            ? null
            : (isPanel
                  ? null
                  : (single == null ? '' : (labResultString(single) ?? ''))),
        results: values == null || !isPanel
            ? null
            : (existing == null
                  ? values
                  : mergeEditedLabValues(
                      stored: existing.results,
                      edited: values,
                      gridCodes: _gridCodes,
                    )),
        resultValue: single,
        clearResultValue: values != null && !isPanel && single == null,
        labComment: _comment.text,
        header: _headerValues(entry),
      );
      ref.invalidate(labResultsWorklistProvider);
      ref.invalidate(approvalWorklistProvider);
      ref.invalidate(analysesListProvider);
      ref.invalidate(openOrdersProvider);

      // Автосписание по нормам услуги — как при закрытии назначения на
      // экране «Анализы» (`closeWithResult`): только когда назначение
      // закрыто этим результатом и у клиники «Нормы расхода». Сбой склада
      // результат не отменяет — он назван словами.
      String? writeOffNote;
      final serviceId = link?.serviceId;
      if (closesOrder &&
          serviceId != null &&
          ref.read(moduleOnProvider(kModCosting))) {
        try {
          final w = await ref
              .read(serviceMaterialsRepositoryProvider)
              .writeOffFor(
                serviceId: serviceId,
                reason: 'По норме: ${link.analysisTypeName ?? _type?.name}',
              );
          if (!w.isEmpty) writeOffNote = w.summary;
        } catch (e) {
          writeOffNote = 'Списание по нормам не прошло: ${friendlyError(e)}';
        }
      }
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            [
              done
                  ? 'Результат «Готово» записан — ждёт проверки и утверждения.'
                  : 'Черновик результата записан.',
              ?writeOffNote,
            ].join(' '),
          ),
        ),
      );
      assert(id.isNotEmpty);
      navigator.pop(true);
    } on WriteNotConfirmed {
      if (mounted) setState(() => _error = kLabSavePendingText);
    } on LabResultRefused catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const AlertDialog(
        content: SizedBox(
          height: 80,
          child: Center(child: CircularProgressIndicator()),
        ),
      );
    }
    final refusal = _refusal;
    if (refusal != null) {
      return AlertDialog(
        title: const Text('Ввод результата'),
        content: Text(refusal, key: const ValueKey('lab_entry_refusal')),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Закрыть'),
          ),
        ],
      );
    }
    final existing = _existing;
    final revisionOf = _revisionOf;
    final type = _type;
    // Редакция оценивается нормами ИСПРАВЛЯЕМОГО (его утверждённая версия):
    // исправляются значения, а не нормы, и бланк «взамен» должен совпадать
    // с прежним во всём, кроме исправленного.
    final normsRecord = existing ?? revisionOf;
    final source = normsRecord == null
        ? labNormsSourceForEntry(type!)
        : labNormsSourceForRecord(normsRecord, labWorkflow: true);
    final normsAv = labNormsOf(ref, source);
    final width = MediaQuery.sizeOf(context).width;
    return AlertDialog(
      title: Text(
        revisionOf != null
            ? 'Исправление: ${revisionOf.analysisType} — редакция '
                  '${revisionOf.revisionNo + 1}'
            : existing == null
            ? 'Результат: ${type?.name ?? _link?.analysisTypeName ?? ''}'
            : 'Результат: ${existing.analysisType}',
      ),
      content: SizedBox(
        width: width < 640 ? width : 600,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              _header(),
              for (final n in _notes)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    n,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AppColors.amber,
                    ),
                  ),
                ),
              const SizedBox(height: 12),
              normsAv.when(
                skipLoadingOnRefresh: false,
                loading: () => const LinearProgressIndicator(),
                error: (e, _) => Text(
                  'Утверждённые нормы вида не загрузились: '
                  '${e is StateError ? e.message : friendlyError(e)} '
                  'Результат без них не сохраняется.',
                  style: const TextStyle(fontSize: 12, color: AppColors.red),
                ),
                data: (norms) => _form(norms),
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(
                  _error!,
                  key: const ValueKey('lab_entry_error'),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: const Text('Отмена'),
        ),
        ...normsAv.maybeWhen(
          data: (norms) => _actions(norms),
          orElse: () => const <Widget>[],
        ),
      ],
    );
  }

  AnalysisType? _entryType(LabNorms norms) {
    final existing = _existing ?? _revisionOf;
    final draft =
        _type ??
        (norms.isApproved && existing != null
            ? AnalysisType.fromMap(<String, dynamic>{
                ...norms.snapshot!.toMap(),
                'id': existing.analysisTypeId ?? '',
              })
            : null);
    return draft == null ? null : labEntryType(draft, norms);
  }

  Widget _header() {
    final link = _link;
    final revisionOf = _revisionOf;
    final existing = _existing ?? revisionOf;
    final p = _patient;
    final shortCode = ref.watch(studyNoShortCodeProvider);
    final studyNo = studyNoLabel(
      shortCode,
      year: existing?.studyYear ?? link?.studyYear,
      seq: existing?.studyNo ?? link?.studyNo,
    );
    final collected = existing?.collectedAt ?? link?.collectedAt;
    final rows = <(String, String)>[
      (
        'Пациент',
        p?.fullName ?? existing?.fullName ?? link?.patientName ?? '—',
      ),
      (
        'Дата рождения',
        p != null && p.birthDisplay.isNotEmpty
            ? p.birthDisplay
            : (existing != null && existing.birthYear > 0
                  ? 'г.р. ${existing.birthYear}'
                  : 'не указана'),
      ),
      ('Пол', p?.sexLabel ?? 'не указан (нет карты)'),
      if (link != null || existing?.orderId != null) ('Исследование', studyNo),
      if (link != null || existing?.orderId != null)
        ('Материал взят', labMomentLabel(collected)),
      if (revisionOf != null) ...[
        (
          'Редакция',
          '${revisionOf.revisionNo + 1} — исправление: '
              '${widget.correctionReason ?? ''}',
        ),
        (
          'Исправляется',
          [
            'редакция ${revisionOf.revisionNo}, ${resultStatusLabel(revisionOf)}',
            if (revisionOf.approvedByName != null)
              'утвердил(а) ${revisionOf.approvedByName}',
            labMomentLabel(revisionOf.approvedAt),
          ].join(' · '),
        ),
      ] else if (existing != null)
        ('Статус', resultStatusLabel(existing)),
      if (revisionOf == null && existing?.isRevision == true)
        ('Редакция', revisionLine(existing!)!),
      if (revisionOf == null && existing?.performedByName != null)
        (
          'Выполнил(а)',
          '${existing!.performedByName} · ${labMomentLabel(existing.performedAt)}',
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (label, value) in rows)
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: '$label: ',
                    style: const TextStyle(color: AppColors.sub),
                  ),
                  TextSpan(
                    text: value,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ],
              ),
              style: const TextStyle(fontSize: 13),
            ),
          ),
      ],
    );
  }

  Widget _form(LabNorms norms) {
    final entry = _entryType(norms);
    final revisionOf = _revisionOf;
    final existing = _existing ?? revisionOf;
    if (entry == null) {
      return Text(
        'Вид «${existing?.analysisType ?? ''}» не найден в справочнике — '
        'показатели этой записи здесь не исправить.',
        style: const TextStyle(fontSize: 12, color: AppColors.red),
      );
    }
    _gridCodes = [for (final c in entry.components) c.code];
    final birthFromCard = (_patient?.birthYear ?? 0) > 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          norms.isApproved
              ? 'Нормы: утверждённая версия № ${norms.version}'
                    '${revisionOf != null ? ' — как в исправляемом результате' : ''}'
              : 'Нормы: $kNormsNotApprovedText — отклонения не отмечаются, '
                    'номерной бланк пациенту не выдаётся',
          style: TextStyle(
            fontSize: 12,
            color: norms.isApproved ? AppColors.sub : AppColors.red,
          ),
        ),
        const SizedBox(height: 8),
        if (existing == null && !birthFromCard) ...[
          TextField(
            controller: _birthYear,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            maxLength: 4,
            decoration: const InputDecoration(
              labelText: 'Год рождения (в карте не указан)',
              isDense: true,
              counterText: '',
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 8),
        ],
        // Поля шапки бланка — те, что просит шаблон (сверка 09.12.2026).
        for (final k in labHeaderAsked(entry)) ...[
          TextField(
            key: ValueKey('lab_entry_header_$k'),
            controller: _headerCtl[k],
            maxLength: kLabHeaderValueMax,
            decoration: InputDecoration(
              labelText: '${kLabHeaderFieldLabels[k] ?? k} (на бланк)',
              isDense: true,
              counterText: '',
            ),
          ),
          const SizedBox(height: 8),
        ],
        PanelResultField(
          key: ValueKey(
            'lab_entry_${entry.id}_${norms.version ?? 0}_${existing?.id ?? ''}',
          ),
          type: entry,
          norms: norms,
          patientSex: _sex,
          age: _age,
          initial: existing == null
              ? const <AnalysisValue>[]
              : _initialValues(existing, entry),
          onChanged: (v) {
            _values = v;
            _measuredWith = norms.version ?? 0;
          },
          showFibrosisIndexes: ref.watch(moduleOnProvider(kModFibrosisIndices)),
        ),
        const SizedBox(height: 10),
        TextField(
          key: const ValueKey('lab_entry_comment'),
          controller: _comment,
          maxLines: 3,
          minLines: 1,
          maxLength: 1000,
          decoration: const InputDecoration(
            labelText: 'Комментарий лаборанта',
            hintText: 'необязательно: гемолиз, повторное исследование…',
            isDense: true,
          ),
        ),
      ],
    );
  }

  List<Widget> _actions(LabNorms norms) {
    final entry = _entryType(norms);
    if (entry == null) return const <Widget>[];
    final user = ref.watch(authControllerProvider).user;
    final writable =
        user != null && user.can('analyses.write') && !ClinicScope.isForeign;
    if (!writable) return const <Widget>[];
    final canMoveOrder = user.can('orders.write');
    final existing = _existing;
    final isDone = existing?.status == kResultDone;
    final revision = _revisionOf != null;
    bool allowed(bool done) => canMoveOrder || !_orderStepNeeded(done: done);
    final draftOk = allowed(false);
    // У черновика по назначению, которое не прочитано (нет права
    // «Назначения: просмотр»), «Готово» не закрыло бы назначение: результат
    // стал бы готовым, а назначение навсегда осталось бы «в работе».
    final orderUnread = existing?.orderId != null && _link == null && !isDone;
    final doneOk = allowed(true) && !orderUnread;
    return [
      if (!isDone)
        OutlinedButton(
          key: const ValueKey('lab_entry_save_draft'),
          onPressed: _saving || !draftOk
              ? null
              : () => _save(norms, entry, done: false),
          child: Text(revision ? 'Черновик редакции' : 'Сохранить черновик'),
        ),
      Tooltip(
        message: doneOk
            ? ''
            : orderUnread
            ? 'Назначение этого результата не прочитано — «Готово» не '
                  'закрыло бы его. Отметьте «Готово» из «Лаборатории» '
                  '(нужно право «Назначения»).'
            : 'Назначение переводит сотрудник с правом «Назначения: '
                  'оформление» — у вас его нет.',
        child: FilledButton(
          key: const ValueKey('lab_entry_done'),
          onPressed: _saving || !doneOk
              ? null
              : () => _save(norms, entry, done: true),
          child: Text(isDone ? 'Сохранить' : 'Готово'),
        ),
      ),
    ];
  }

  /// Сохранённые значения записи для бланка правки (как у правки на
  /// экране «Анализы»): панель — её значения, одиночный — снимок.
  static List<AnalysisValue> _initialValues(
    AnalysisRecord r,
    AnalysisType entry,
  ) {
    if (r.isPanel) return r.results;
    if (entry.components.isEmpty) return const <AnalysisValue>[];
    final c = entry.components.first;
    final snap = r.resultValue;
    if (snap == null) return const <AnalysisValue>[];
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
}
