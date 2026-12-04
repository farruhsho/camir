/// Ввод результата лаборатории по назначению (фаза 3 «Ибн Сина», контракт
/// P3/P6): тот же бланк фазы 2 (`PanelResultField`, нормы — только из
/// утверждённой версии), заполненный тем, что известно по назначению, —
/// пациент, вид анализа, номер исследования, когда взят материал.
///
/// Сохраняется ЧЕРНОВИКОМ (назначение «в работе») или «ГОТОВО» (исполнитель
/// — тот, кто нажал; назначение «результат внесён») — одним пакетом с шагом
/// назначения. «Проверить» и «утвердить» здесь нет: это другое рабочее
/// место и другое право (`approval_worklist.dart`).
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

Future<bool> _open(
  BuildContext context, {
  LabOrder? order,
  AnalysisRecord? record,
}) async {
  final saved = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => LabResultEntryDialog(order: order, record: record),
  );
  return saved == true;
}

/// Сохранение не подтверждено сервером: запись в очереди. «Сохранено» тут
/// было бы неправдой — правила её ещё не видели.
const String kLabSavePendingText =
    'Сервер пока не подтвердил запись — похоже, пропала связь. Результат '
    'в очереди и уйдёт сам, как только связь появится. НЕ вносите его '
    'повторно: проверьте список «Результаты» позже.';

/// Диалог ввода/правки результата лаборатории. Ровно одно из [order] и
/// [record].
class LabResultEntryDialog extends ConsumerStatefulWidget {
  const LabResultEntryDialog({super.key, this.order, this.record})
    : assert((order == null) != (record == null));

  final LabOrder? order;
  final AnalysisRecord? record;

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
      ResultOrderLink? link;
      final order = widget.order;
      if (order != null) {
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
        final plan = planLabEntry(orderStatus: link.status, forOrder: forOrder);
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
        if (fresh.status != kResultDraft && fresh.status != kResultDone) {
          return _refuse(
            'Правится только черновик или «Готово» (сейчас: '
            '${resultStatusLabel(fresh)}). Исправить проверенный или '
            'утверждённый результат можно так: погасить с причиной и внести '
            'заново.',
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
      final pid = existing?.patientId ?? link?.patientId;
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
      if (existing == null && patient == null) {
        return _refuse(
          'Карта пациента по назначению не найдена — результат по нему не '
          'внести. Сообщите администратору.',
        );
      }

      // Вид — только из справочника (фаза 2): по id, иначе по названию.
      final types = await ref.read(analysisTypesProvider.future);
      final typeId = existing?.analysisTypeId ?? link?.analysisTypeId;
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
        existing?.analysisType ?? link?.analysisTypeName,
      );
      if (existing == null && type == null) {
        return _refuse(
          'Вид «${link?.analysisTypeName ?? '?'}» не найден в справочнике '
          'анализов — бланка для ввода нет. Заведите вид или проверьте '
          'назначение.',
        );
      }

      if (!mounted) return;
      setState(() {
        _existing = existing;
        _link = link;
        _patient = patient;
        _type = type;
        _comment.text = existing?.labComment ?? '';
        final y = patient?.birthYear ?? existing?.birthYear ?? 0;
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
  /// взятии — сегодня.
  String get _date =>
      _existing?.date ??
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
    );
    return plan.before != null || plan.withResult != null;
  }

  Future<void> _save(
    LabNorms norms,
    AnalysisType entry, {
    required bool done,
  }) async {
    if (_saving) return;
    final existing = _existing;
    final values = _values;
    final filled = (values ?? existing?.results ?? const <AnalysisValue>[])
        .where((v) => v.hasValue)
        .toList();
    final hasStored = existing != null && existing.hasResult;
    if (done && filled.isEmpty && !(values == null && hasStored)) {
      setState(
        () => _error = 'Нет ни одного значения — отметить «Готово» нечего.',
      );
      return;
    }
    if (existing == null && filled.isEmpty && _comment.text.trim().isEmpty) {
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
    if (existing == null && (birthYear == null || birthYear < 1900)) {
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
      final orderStepWasNeeded = _orderStepNeeded(done: done);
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
      if (done &&
          orderStepWasNeeded &&
          serviceId != null &&
          ref.read(moduleOnProvider(kModCosting))) {
        try {
          final w = await ref
              .read(serviceMaterialsRepositoryProvider)
              .writeOffFor(
                serviceId: serviceId,
                reason: 'По норме: ${link?.analysisTypeName ?? _type?.name}',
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
    final type = _type;
    final source = existing == null
        ? labNormsSourceForEntry(type!)
        : labNormsSourceForRecord(existing, labWorkflow: true);
    final normsAv = labNormsOf(ref, source);
    final width = MediaQuery.sizeOf(context).width;
    return AlertDialog(
      title: Text(
        existing == null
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
    final existing = _existing;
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
    final existing = _existing;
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
      if (existing != null) ('Статус', resultStatusLabel(existing)),
      if (existing?.performedByName != null)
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
    final existing = _existing;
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
          child: const Text('Сохранить черновик'),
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
