import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_types.dart' show kModAttachments, kModNotices;
import '../../../core/auth/module_access.dart';
import '../../../core/navigation/leave_guard.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/error_reporter.dart';
import '../../../core/utils/server_ack.dart';
import '../../../core/widgets/confirm_dialog.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../attachments/domain/attachment.dart';
import '../../attachments/presentation/attachments_card.dart';
import '../../auth/application/auth_controller.dart';
import '../../icd/data/icd_repository.dart';
import '../../notices/data/notices_repository.dart';
import '../../notices/domain/emergency_notice.dart';
import '../../icd/domain/icd_code.dart';
import '../data/encounters_repository.dart';
import '../domain/encounter.dart';

/// Рабочее место врача: один приём.
///
/// Черновик правится и сохраняется сколько угодно; подпись делает запись
/// НЕИЗМЕНЯЕМОЙ. Подписанный приём открывается только на чтение — исправить его
/// можно лишь новым приёмом со ссылкой на этот.
class EncounterScreen extends ConsumerStatefulWidget {
  const EncounterScreen({super.key, required this.encounter});

  final Encounter encounter;

  @override
  ConsumerState<EncounterScreen> createState() => _EncounterScreenState();
}

class _EncounterScreenState extends ConsumerState<EncounterScreen> {
  late Encounter _enc = widget.encounter;

  late final _complaints = TextEditingController(text: _enc.complaints ?? '');
  late final _anamnesis = TextEditingController(text: _enc.anamnesis ?? '');
  late final _exam = TextEditingController(text: _enc.exam ?? '');
  late final _diagnosis = TextEditingController(text: _enc.diagnosisText ?? '');
  late final _plan = TextEditingController(text: _enc.plan ?? '');
  late final _recommendations = TextEditingController(
    text: _enc.recommendations ?? '',
  );
  late String? _icd = _enc.icdCode;

  bool _busy = false;

  /// Идёт подпись — на это время ввод в форму закрыт.
  ///
  /// ЗАЧЕМ. Пока подпись писалась (секунды, а без связи — до её появления),
  /// поля оставались открытыми, и после закрытия вопроса «Подписать?» фокус
  /// возвращался прямо в них. Допечатанное в базу не попадало, но на экране
  /// стояло под «Приём подписан»; при уходе пропадало без вопроса, а
  /// сменённый код МКБ уходил в извещение, хотя в подписанном приёме его нет.
  /// Черновик ввод не закрывает: допечатанное во время сохранения ловит
  /// счётчик [_edits], а запертое поле теряло бы нажатия посреди фразы.
  bool _signing = false;

  /// Есть ли в форме несохранённые правки.
  ///
  /// ЗАЧЕМ. Врач набирал жалобы и осмотр, жал «назад», чтобы глянуть анализы
  /// в карте, — и всё набранное пропадало без вопроса. Флаг включает вопрос
  /// при выходе и снимается только успешным сохранением или подписью.
  bool _dirty = false;

  /// Счётчик правок. Сохранение снимает [_dirty], только если за время записи
  /// врач ничего не допечатал: иначе допечатанное во время сохранения
  /// считалось бы сохранённым и пропало бы на выходе без вопроса.
  int _edits = 0;

  /// Идущая запись (черновик или подпись) и номер правки, с которого она
  /// началась.
  ///
  /// ЗАЧЕМ. Врач жал Ctrl+S и сразу «назад»: вопрос при уходе открывался
  /// поверх идущей записи, а «Сохранить и выйти» натыкалось на занятый [_run]
  /// и молча оставляло врача на экране. Теперь путь ухода сначала дожидается
  /// этой записи ([_ask]).
  Future<bool>? _saving;
  int _savingEdits = 0;

  /// Вопрос при уходе — один на все пути ухода сразу.
  ///
  /// ЗАЧЕМ. Пока висел вопрос после нажатия «Касса» в меню, «назад» браузера
  /// открывал второй такой же поверх первого. Во втором врач выбирал «Выйти
  /// без сохранения», экран закрывался, а первый вопрос оставался — и его
  /// «Остаться» уводило врача в «Кассу». Теперь все пути получают один ответ.
  Future<bool>? _asking;

  /// Отметить правку. Вызывается внутри setState — тот же setState
  /// пересчитывает готовность к подписи.
  void _touch() {
    _dirty = true;
    _edits++;
  }

  /// Может ли сотрудник вносить приёмы.
  static bool _canWrite(AuthState auth) =>
      auth.user?.can('encounters.write') ?? false;

  /// Форма только для чтения: приём подписан ИЛИ у сотрудника нет права
  /// вносить приёмы.
  ///
  /// ЗАЧЕМ ПРАВО. Ресепшен и директор открывают приёмы из карты пациента на
  /// чтение. Раньше черновик открывался им для правки: появлялись иконка
  /// сохранения, Ctrl+S и вопрос «Приём не сохранён» при уходе, а запись
  /// отклонялась правилами — и уйти можно было только «без сохранения».
  ///
  /// Для колбэков (Ctrl+S, вопрос при уходе) — через `ref.read`; build следит
  /// за тем же через `ref.watch`.
  bool get _readOnly =>
      _enc.isSigned || !_canWrite(ref.read(authControllerProvider));

  @override
  void initState() {
    super.initState();
    LeaveGuards.add(_mayLeave);
  }

  @override
  void dispose() {
    LeaveGuards.remove(_mayLeave);
    for (final c in [
      _complaints,
      _anamnesis,
      _exam,
      _diagnosis,
      _plan,
      _recommendations,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  /// Снимок текущего состояния формы — по нему считается готовность к подписи.
  Encounter get _current => _enc.copyWith(
    complaints: _complaints.text,
    anamnesis: _anamnesis.text,
    exam: _exam.text,
    diagnosisText: _diagnosis.text,
    icdCode: _icd ?? '',
    plan: _plan.text,
    recommendations: _recommendations.text,
  );

  @override
  Widget build(BuildContext context) {
    final signed = _enc.isSigned;
    final canWrite = _canWrite(ref.watch(authControllerProvider));
    final readOnly = signed || !canWrite;

    // Подписанный приём не редактируется, а без права на запись не
    // редактируется и черновик — терять в них нечего, вопроса нет.
    //
    // Идущая запись ([_busy]) тоже не пускает сразу, даже без правок.
    // ЗАЧЕМ. Обычный порядок — Ctrl+S, потом «Подписать»: форма чистая, и
    // системный «назад» закрывал экран посреди подписи, минуя [_ask]. Ни
    // ожидания, ни предупреждения «подпись сервер не подтвердил» врач не
    // получал. `_busy`, а не `_saving`: только первый меняется через setState.
    return PopScope<Object?>(
      canPop: readOnly || (!_dirty && !_busy),
      onPopInvokedWithResult: _onBack,
      // Ctrl+S (на Mac — Cmd+S) сохраняет черновик: кнопка внизу длинной
      // формы, и тянуться к ней посреди набора неудобно. Focus с autofocus
      // нужен, чтобы сочетание ловилось и тогда, когда курсор не в поле.
      child: CallbackShortcuts(
        bindings: <ShortcutActivator, VoidCallback>{
          const SingleActivator(LogicalKeyboardKey.keyS, control: true):
              _saveByShortcut,
          const SingleActivator(LogicalKeyboardKey.keyS, meta: true):
              _saveByShortcut,
        },
        child: Focus(
          autofocus: true,
          child: _scaffold(readOnly, signed: signed, canWrite: canWrite),
        ),
      ),
    );
  }

  Widget _scaffold(
    bool readOnly, {
    required bool signed,
    required bool canWrite,
  }) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('Приём врача'),
        actions: [
          // Та же запись черновика, что и кнопкой внизу: на телефоне до неё
          // приходится долистывать всю форму.
          if (!readOnly)
            IconButton(
              tooltip: 'Сохранить черновик (Ctrl+S)',
              icon: const Icon(Icons.save_outlined, size: 20),
              onPressed: _busy ? null : _save,
            ),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Center(
              child: StatusBadge(_enc.statusLabel, kind: _enc.statusKind),
            ),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _header(),
                    const SizedBox(height: 16),
                    // «Приём подписан» — только для подписанного: черновик,
                    // открытый без права на запись, получил бы ложный
                    // медицинский статус.
                    if (signed) ...[
                      _signedNotice(),
                      const SizedBox(height: 16),
                    ] else if (readOnly) ...[
                      _viewOnlyNotice(),
                      const SizedBox(height: 16),
                    ],
                    _noticeHint(canWrite),
                    AppCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _field('Жалобы', _complaints, readOnly, lines: 3),
                          _field('Анамнез', _anamnesis, readOnly, lines: 3),
                          _field(
                            'Объективный осмотр',
                            _exam,
                            readOnly,
                            lines: 4,
                          ),
                          const Divider(height: 28),
                          _icdField(readOnly),
                          const SizedBox(height: 12),
                          _field(
                            'Диагноз (уточнение)',
                            _diagnosis,
                            readOnly,
                            lines: 2,
                            hint: 'генотип, фаза, активность',
                          ),
                          const Divider(height: 28),
                          _field('План', _plan, readOnly, lines: 3),
                          _field(
                            'Рекомендации пациенту',
                            _recommendations,
                            readOnly,
                            lines: 3,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    // Файлы приёма: снимок, выписка, распечатка со стороннего
                    // прибора. Доступны и после подписи — приложить документ к
                    // уже подписанному приёму можно, изменить сам приём нельзя.
                    // Без модуля «Вложения» блока нет: коллекцию вложений
                    // тогда закрывают правила.
                    if (ref.watch(moduleOnProvider(kModAttachments)))
                      AttachmentsCard(
                        patientId: _enc.patientId,
                        ownerKind: Attachment.kOwnerEncounter,
                        ownerId: _enc.id,
                        title: 'Файлы приёма',
                        dense: true,
                      ),
                    if (!readOnly) ...[const SizedBox(height: 16), _actions()],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _header() => AppCard(
    child: Row(
      children: [
        InitialsAvatar(_initials(_enc.patientName), size: 44),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _enc.patientName,
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 16,
                  color: AppColors.ink,
                ),
              ),
              const SizedBox(height: 4),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  if (_enc.mrn != null) Pill(label: '№ ${_enc.mrn}'),
                  Pill(label: _dmy(_enc.day)),
                  if (_enc.doctorName != null) Pill(label: _enc.doctorName!),
                  if (_enc.supersedesId != null)
                    const Pill(label: 'исправляет прошлый приём'),
                ],
              ),
            ],
          ),
        ),
      ],
    ),
  );

  /// Напоминание об экстренном извещении.
  ///
  /// Показывается, когда диагноз приёма подлежит извещению. Бланк система
  /// САМА не создаёт: «впервые выявлено» — врачебное суждение, пациент мог
  /// быть диагностирован в другом месте, и вывод из нашей истории был бы
  /// догадкой с юридическими последствиями. Поэтому подсказка, а не действие.
  ///
  /// Подсказка и кнопка — модуль «Экстренные извещения». Без него нет ни
  /// раздела, где извещение потом подают, ни права создать его в правилах:
  /// кнопка привела бы к отказу, а подсказка — в тупик.
  Widget _noticeHint(bool canWrite) {
    if (!ref.watch(moduleOnProvider(kModNotices))) {
      return const SizedBox.shrink();
    }
    if (!isNotifiable(_icd)) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.amberBg,
          borderRadius: BorderRadius.circular(AppColors.rField),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Диагноз подлежит экстренному извещению (ф. 058/у)',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: AppColors.amber,
              ),
            ),
            const SizedBox(height: 4),
            const Text(
              'Если случай выявлен ВПЕРВЫЕ, извещение подаётся в течение 12 '
              'часов с момента установления диагноза. Первичность определяет '
              'врач: пациент мог быть диагностирован в другом месте.',
              style: TextStyle(fontSize: 11.5, color: AppColors.amber),
            ),
            // Создать извещение правила разрешают только с правом на приёмы
            // (emergency_notices: hasPerm('encounters.write')). Без него
            // кнопка лишь показала бы отказ — не показываем её вовсе.
            if (canWrite) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                icon: const Icon(Icons.report_outlined, size: 18),
                label: const Text('Оформить извещение'),
                onPressed: _createNotice,
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Оформляет извещение ф.058/у.
  ///
  /// Момент УСТАНОВЛЕНИЯ ДИАГНОЗА спрашивается, а не берётся как «сейчас».
  /// От него отсчитываются двенадцать часов на подачу, и нажатие кнопки с
  /// этим моментом не совпадает: извещение оформляют и спустя часы, и на
  /// приёме вчерашнего дня. Подстановка «сейчас» обнуляла отсчёт и ПРЯТАЛА
  /// уже начавшуюся просрочку — то есть делала ровно то, против чего эта
  /// форма и существует.
  ///
  /// По умолчанию предлагается момент ПОДПИСАНИЯ приёма: именно тогда диагноз
  /// зафиксирован в медицинской записи. Если приём не подписан — «сейчас», но
  /// врач видит поле и может исправить.
  /// Спрашивает момент установления диагноза: дату и час.
  ///
  /// Будущее не принимается: срок подачи, отсчитанный от будущего, не
  /// наступает никогда — такой записью просрочку можно было бы отменить.
  Future<DateTime?> _askDetectedAt(DateTime initial) async {
    final messenger = ScaffoldMessenger.of(context);
    final date = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: initial.subtract(const Duration(days: 30)),
      lastDate: DateTime.now(),
      helpText: 'Когда установлен диагноз',
      cancelText: 'Отмена',
      confirmText: 'Далее',
    );
    if (date == null || !mounted) return null;

    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(initial),
      helpText: 'Час установления диагноза',
      cancelText: 'Отмена',
      confirmText: 'Готово',
    );
    if (time == null || !mounted) return null;

    final picked = DateTime(
      date.year,
      date.month,
      date.day,
      time.hour,
      time.minute,
    );
    if (picked.isAfter(DateTime.now())) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text(
            'Момент установления диагноза не может быть в будущем: срок '
            'подачи тогда не наступит никогда.',
          ),
          backgroundColor: AppColors.red,
        ),
      );
      return null;
    }
    return picked;
  }

  Future<void> _createNotice() async {
    final messenger = ScaffoldMessenger.of(context);
    final me = ref.read(authControllerProvider).user;

    final detectedAt = await _askDetectedAt(_enc.signedAt ?? DateTime.now());
    if (detectedAt == null || !mounted) return;

    try {
      await ref
          .read(noticesRepositoryProvider)
          .create(
            patientId: _enc.patientId,
            patientName: _enc.patientName,
            mrn: _enc.mrn,
            icdCode: _icd ?? '',
            diagnosis: _diagnosis.text.trim().isEmpty
                ? (_icd ?? '')
                : _diagnosis.text.trim(),
            detectedAt: detectedAt,
            firstVisitIso: _enc.day,
            doctorName: me?.fullName,
          );
      ref.invalidate(noticesProvider);
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Извещение создано — оформите и отправьте в 12 часов'),
        ),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(friendlyError(e)),
          backgroundColor: AppColors.red,
        ),
      );
    }
  }

  Widget _signedNotice() => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: AppColors.greenBg,
      borderRadius: BorderRadius.circular(AppColors.rField),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(Icons.lock_outline, size: 18, color: AppColors.green),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            'Приём подписан ${_enc.signedByName ?? ''} и больше не '
            'редактируется. Чтобы исправить запись, откройте новый приём — '
            'он сошлётся на этот.',
            style: const TextStyle(fontSize: 12, color: AppColors.green),
          ),
        ),
      ],
    ),
  );

  /// Черновик, открытый сотрудником без права на запись (ресепшен, директор).
  Widget _viewOnlyNotice() => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: AppColors.blueBg,
      borderRadius: BorderRadius.circular(AppColors.rField),
    ),
    child: const Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.visibility_outlined, size: 18, color: AppColors.blue),
        SizedBox(width: 8),
        Expanded(
          child: Text(
            'Черновик приёма — только просмотр: у вашей роли нет права '
            'вносить приёмы. Изменить и подписать его может врач.',
            style: TextStyle(fontSize: 12, color: AppColors.blue),
          ),
        ),
      ],
    ),
  );

  Widget _field(
    String label,
    TextEditingController c,
    bool readOnly, {
    int lines = 2,
    String? hint,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextField(
      controller: c,
      // Во время подписи — тоже только чтение, см. [_signing].
      readOnly: readOnly || _signing,
      minLines: lines,
      maxLines: lines + 4,
      textCapitalization: TextCapitalization.sentences,
      onChanged: (_) => setState(_touch),
      decoration: InputDecoration(labelText: label, hintText: hint),
    ),
  );

  Widget _icdField(bool readOnly) {
    final codes =
        ref.watch(activeIcdCodesProvider).valueOrNull ?? const <IcdCode>[];
    final missing = _icd != null && !codes.any((c) => c.code == _icd);
    return DropdownButtonFormField<String?>(
      initialValue: _icd,
      isExpanded: true,
      decoration: const InputDecoration(labelText: 'Диагноз (МКБ-10)'),
      items: [
        const DropdownMenuItem<String?>(value: null, child: Text('Не указан')),
        // Код, которого уже нет в активном справочнике, подмешиваем отдельно —
        // иначе сохранение стёрло бы диагноз.
        if (missing)
          DropdownMenuItem<String?>(
            value: _icd,
            child: Text('$_icd — (нет в справочнике)'),
          ),
        for (final c in codes)
          DropdownMenuItem<String?>(
            value: c.code,
            child: Text(c.display, overflow: TextOverflow.ellipsis),
          ),
      ],
      // Во время подписи код не меняется: иначе извещение взяло бы код,
      // которого нет в подписанном приёме (см. [_signing]).
      onChanged: (readOnly || _signing)
          ? null
          : (v) => setState(() {
              _icd = v;
              _touch();
            }),
    );
  }

  Widget _actions() {
    final canSign = _current.canSign;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: _busy ? null : _save,
                icon: const Icon(Icons.save_outlined, size: 18),
                label: const Text('Сохранить черновик'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: GradientButton(
                label: 'Подписать',
                icon: Icons.check_circle_outline,
                onPressed: (_busy || !canSign) ? null : _sign,
              ),
            ),
          ],
        ),
        if (!canSign) ...[
          const SizedBox(height: 8),
          const Text(
            'Чтобы подписать приём, заполните осмотр и укажите диагноз — '
            'кодом МКБ-10 или текстом.',
            style: TextStyle(fontSize: 12, color: AppColors.sub),
          ),
        ],
      ],
    );
  }

  /// Выполняет запись и сообщает, удалась ли она: от этого зависит, можно ли
  /// уходить с экрана после «Сохранить и выйти».
  ///
  /// [bounded] — ждать сервер не дольше [kServerAckTimeout] (черновик, см.
  /// [_write]). Подпись ждёт без ограничения: подпись, «отпущенная» по
  /// таймауту, могла бы лечь на сервер позже правок, сделанных уже после неё.
  ///
  /// [failed] — что не удалось («Приём не подписан»): сообщение об ошибке
  /// может всплыть уже на другом экране, и без этих слов не понять, о чём оно.
  Future<bool> _run(
    Future<void> Function() action,
    String ok, {
    required String failed,
    bool bounded = false,
  }) {
    // Повторная запись поверх идущей (Ctrl+S, кнопка в шапке и внизу) ничего
    // не добавляет, а снимок `_enc` после неё получился бы гонкой. Кнопки на
    // это время выключены, а путь ухода ждёт идущую запись сам ([_ask]).
    // Если сюда всё же попали — говорим об этом: раньше здесь был молчаливый
    // `return false`, и «Сохранить и выйти» просто ничего не делало.
    if (_busy) {
      _snack('Предыдущая запись ещё не завершена — подождите.');
      return Future<bool>.value(false);
    }
    final editsBefore = _edits;
    final write = _write(
      action,
      ok,
      editsBefore,
      failed: failed,
      bounded: bounded,
    );
    _saving = write;
    _savingEdits = editsBefore;
    unawaited(
      write.then((_) {
        if (identical(_saving, write)) _saving = null;
      }),
    );
    return write;
  }

  Future<bool> _write(
    Future<void> Function() action,
    String ok,
    int editsBefore, {
    required String failed,
    required bool bounded,
  }) async {
    // Мессенджер и контейнер берём до записи: без связи она может завершиться,
    // когда экрана уже нет, а `ref` после dispose бросает — и карта пациента
    // не узнала бы о дошедшем черновике.
    final messenger = ScaffoldMessenger.of(context);
    final container = ProviderScope.containerOf(context, listen: false);
    final patientId = _enc.patientId;
    setState(() => _busy = true);
    try {
      final pending = action();
      if (bounded && !await _ackedInTime(pending)) {
        // Нет связи. Firestore с офлайн-персистентностью уже положил черновик
        // в очередь на этом устройстве и отправит его сам; «Выйти» с
        // неушедшей очередью кэш к очистке не помечает и запоминает uid, а
        // старт не чистит кэш, пока помнит хоть один (cache_reset.dart,
        // решение владельца 07.12.2026). Раньше экран ждал сервер без
        // конца: кнопки выключены, ни слова, а «Сохранить и выйти» не
        // уводило никуда.
        //
        // Текст свой, а не WriteNotConfirmed: тот написан для кассы («НЕ
        // печатайте чек»), а повторное сохранение черновика безвредно.
        unawaited(
          pending.then(
            (_) => container.invalidate(patientEncountersProvider(patientId)),
            onError: (Object e, StackTrace st) {
              // Сервер отверг запись уже после слов «уйдёт сам». Молчать
              // нельзя: врач считает черновик сохранённым. Без ФИО — снэк
              // может всплыть уже на другом экране.
              unawaited(
                reportError(
                  e,
                  module: 'encounters',
                  operation: 'saveDraft (отложенная без связи)',
                  stack: st,
                ),
              );
              messenger.showSnackBar(
                SnackBar(
                  content: Text(
                    'Черновик приёма, отложенный без связи, сервер не '
                    'принял: ${friendlyError(e)}',
                  ),
                  backgroundColor: AppColors.red,
                ),
              );
            },
          ),
        );
        if (_edits == editsBefore) _dirty = false;
        if (mounted) {
          messenger.showSnackBar(
            const SnackBar(
              content: Text(
                'Нет связи: черновик сохранён на этом устройстве и уйдёт на '
                'сервер сам, когда связь появится.',
              ),
              backgroundColor: AppColors.amber,
              duration: Duration(seconds: 8),
            ),
          );
        }
        return true;
      }
      await pending;
      container.invalidate(patientEncountersProvider(patientId));
      // Допечатанное во время записи в неё не попало — флаг остаётся.
      if (_edits == editsBefore) _dirty = false;
      // Итог и ошибку показываем и тогда, когда экрана уже нет: врач мог уйти,
      // пока подпись ждала связь. Раньше здесь стояло `if (mounted)`, и отказ
      // подписи после ухода (правила, нет ФИО в профиле, выход из системы)
      // пропадал молча — врач считал приём подписанным. Проверяем живость
      // самого мессенджера, а не экрана. Без ФИО — снэк может всплыть на
      // другом экране.
      if (messenger.mounted) {
        messenger.showSnackBar(SnackBar(content: Text(ok)));
      }
      return true;
    } catch (e) {
      if (messenger.mounted) {
        messenger.showSnackBar(
          SnackBar(
            content: Text('$failed: ${friendlyError(e)}'),
            backgroundColor: AppColors.red,
          ),
        );
      }
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Подтвердил ли сервер запись за [kServerAckTimeout]. Ошибку записи
  /// пробрасывает: отказ правил — это не «нет связи».
  static Future<bool> _ackedInTime(Future<void> write) => write
      .then((_) => true)
      .timeout(kServerAckTimeout, onTimeout: () => false);

  void _snack(
    String text, {
    Color? color,
    Duration duration = const Duration(seconds: 4),
  }) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), backgroundColor: color, duration: duration),
    );
  }

  /// Ctrl+S. Подписанный приём и приём без права на запись не сохраняют, а
  /// идущую запись не дублируют.
  void _saveByShortcut() {
    if (_readOnly || _busy) return;
    _save();
  }

  /// «Назад» при несохранённых правках: спросить, а не терять молча.
  Future<void> _onBack(bool didPop, Object? result) async {
    if (didPop) return;
    if (await _mayLeave() && mounted) Navigator.of(context).pop();
  }

  /// Можно ли уходить с экрана: при несохранённых правках — спрашивает.
  ///
  /// Один вопрос на все пути ухода: «назад» в шапке и системный (PopScope),
  /// переход в другой раздел и «назад» браузера (через [LeaveGuards] и
  /// GoRoute.onExit). `true` — правки сохранены или сознательно брошены.
  /// Пока вопрос открыт, повторный вызов получает тот же ответ ([_asking]).
  Future<bool> _mayLeave() =>
      _asking ??= _ask().whenComplete(() => _asking = null);

  Future<bool> _ask() async {
    if (!mounted || _readOnly) return true;

    // Ctrl+S и сразу «назад»: запись ещё идёт — сначала дождаться её, а не
    // открывать вопрос поверх. Черновик ждёт сервер не дольше той же
    // отсрочки и к её концу ответит сам; не ответить может только подпись.
    //
    // Ждём и при ЧИСТОЙ форме. Раньше выход по `!_dirty` стоял выше этой
    // проверки, а подписывают обычно уже сохранённый черновик — и врач,
    // ушедший посреди подписи без связи, не получал предупреждения ниже.
    final inFlight = _saving;
    if (inFlight != null) {
      final editsAtStart = _savingEdits;
      final settled = await inFlight
          .then<bool?>((v) => v)
          .timeout(kServerAckTimeout, onTimeout: () => null);
      if (!mounted) return false;
      if (settled == null && _edits == editsAtStart) {
        // Подпись без связи. Содержимое приёма уже в очереди на этом
        // устройстве, правок после неё нет — уходя, ничего не теряем. Но
        // подписи сервер не подтвердил, и врач должен это знать.
        _dirty = false;
        _snack(
          'Нет связи: приём сохранён на этом устройстве и уйдёт на сервер '
          'сам, когда связь появится. Подпись сервер ещё не подтвердил — '
          'когда связь вернётся, проверьте в карте пациента, что приём '
          'подписан.',
          color: AppColors.amber,
          duration: const Duration(seconds: 10),
        );
        return true;
      }
    }
    if (!_dirty || _readOnly) return true;

    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Приём не сохранён'),
        content: const Text(
          'В форме есть несохранённые изменения. Без сохранения они '
          'пропадут.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'stay'),
            child: const Text('Остаться'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, 'discard'),
            child: const Text('Выйти без сохранения'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'save'),
            child: const Text('Сохранить и выйти'),
          ),
        ],
      ),
    );
    // Экран уже закрыт другим переходом — этот вопрос устарел. Раньше здесь
    // стояло `return true`, и «Остаться» в забытом вопросе уводило врача туда,
    // куда он передумал идти.
    if (!mounted) return false;
    switch (choice) {
      case 'save':
        // Запись не удалась — остаёмся на экране: уйти сразу после сообщения
        // об ошибке значило бы потерять набранное, ради которого и спрашивали.
        // Без связи запись ждёт сервер не дольше отсрочки и, встав в
        // очередь, отпускает врача (см. [_write]).
        final saved = await _save();
        if (!mounted) return false;
        return saved;
      case 'discard':
        // Брошено сознательно: второй путь ухода (например, onExit после
        // PopScope) не должен спрашивать то же самое ещё раз.
        _dirty = false;
        return true;
      default:
        return false; // «Остаться» или диалог закрыт мимо кнопок.
    }
  }

  Future<bool> _save() => _run(
    () async {
      await ref
          .read(encountersRepositoryProvider)
          .saveDraft(
            _enc,
            complaints: _complaints.text,
            anamnesis: _anamnesis.text,
            exam: _exam.text,
            diagnosisText: _diagnosis.text,
            icdCode: _icd,
            plan: _plan.text,
            recommendations: _recommendations.text,
          );
      if (mounted) _enc = _current;
    },
    'Черновик сохранён',
    failed: 'Черновик приёма не сохранён',
    bounded: true,
  );

  Future<void> _sign() async {
    final ok = await confirmDialog(
      context,
      title: 'Подписать приём?',
      message:
          'После подписи запись станет неизменяемой. Исправить её можно будет '
          'только новым приёмом со ссылкой на этот.',
      confirmLabel: 'Подписать',
    );
    if (!ok || !mounted) return;

    final me = ref.read(authControllerProvider).user;
    final repo = ref.read(encountersRepositoryProvider);

    // Один снимок формы на всю подпись — его и сохраняем, и подписываем, и
    // показываем. Раньше сохранялся текст на момент нажатия, а подписывался и
    // показывался `_current`, снятый после трёх ожиданий записи: в базе
    // подписано одно, на экране под «Приём подписан» — другое. Ввод на время
    // подписи закрыт ([_signing]); снимок держит запись честной и без этого.
    setState(() => _signing = true);
    final snap = _current;
    final icd = _icd;
    final editsBefore = _edits;
    try {
      final signed = await _run(
        () async {
          // Сначала фиксируем содержимое, потом подписываем: подпись без
          // сохранения закрепила бы то, чего врач не вносил.
          await repo.saveDraft(
            snap,
            complaints: snap.complaints,
            anamnesis: snap.anamnesis,
            exam: snap.exam,
            diagnosisText: snap.diagnosisText,
            icdCode: icd,
            plan: snap.plan,
            recommendations: snap.recommendations,
          );
          await repo.sign(snap, doctorName: me?.fullName);
          _enc = snap.copyWith(status: kEncounterSigned);
        },
        'Приём подписан',
        failed: 'Приём не подписан',
      );
      if (!mounted || !signed || _edits == editsBefore) return;

      // Страховка: если правка всё же прошла мимо запертых полей, форма
      // показывала бы под «Приём подписан» то, чего в подписи нет. Возвращаем
      // подписанное и говорим прямо, куда девать допечатанное.
      _complaints.text = snap.complaints ?? '';
      _anamnesis.text = snap.anamnesis ?? '';
      _exam.text = snap.exam ?? '';
      _diagnosis.text = snap.diagnosisText ?? '';
      _plan.text = snap.plan ?? '';
      _recommendations.text = snap.recommendations ?? '';
      setState(() {
        _icd = icd;
        _dirty = false;
      });
      _snack(
        'Правки, внесённые во время подписи, в подписанный приём не вошли и '
        'не сохранены. Внесите их новым приёмом — он сошлётся на этот.',
        color: AppColors.amber,
        duration: const Duration(seconds: 10),
      );
    } finally {
      if (mounted) setState(() => _signing = false);
    }
  }

  static String _initials(String name) {
    final parts = name.trim().split(RegExp(r'\s+')).where((p) => p.isNotEmpty);
    if (parts.isEmpty) return '—';
    final l = parts.toList();
    return '${l[0][0]}${l.length > 1 ? l[1][0] : ''}'.toUpperCase();
  }

  static String _dmy(String iso) {
    final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(iso);
    return m == null ? iso : '${m.group(3)}.${m.group(2)}.${m.group(1)}';
  }
}
