import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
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

  @override
  void dispose() {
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
    final readOnly = _enc.isSigned;

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('Приём врача'),
        actions: [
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
                    if (readOnly) ...[
                      _signedNotice(),
                      const SizedBox(height: 16),
                    ],
                    _noticeHint(),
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
  Widget _noticeHint() {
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
            const SizedBox(height: 8),
            OutlinedButton.icon(
              icon: const Icon(Icons.report_outlined, size: 18),
              label: const Text('Оформить извещение'),
              onPressed: _createNotice,
            ),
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
      readOnly: readOnly,
      minLines: lines,
      maxLines: lines + 4,
      textCapitalization: TextCapitalization.sentences,
      onChanged: (_) => setState(() {}),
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
      onChanged: readOnly ? null : (v) => setState(() => _icd = v),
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

  Future<void> _run(Future<void> Function() action, String ok) async {
    setState(() => _busy = true);
    try {
      await action();
      ref.invalidate(patientEncountersProvider(_enc.patientId));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(ok)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(friendlyError(e)),
            backgroundColor: AppColors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() => _run(() async {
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
    _enc = _current;
  }, 'Черновик сохранён');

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
    await _run(() async {
      final repo = ref.read(encountersRepositoryProvider);
      // Сначала фиксируем содержимое, потом подписываем: подпись без сохранения
      // закрепила бы то, чего врач не вносил.
      await repo.saveDraft(
        _enc,
        complaints: _complaints.text,
        anamnesis: _anamnesis.text,
        exam: _exam.text,
        diagnosisText: _diagnosis.text,
        icdCode: _icd,
        plan: _plan.text,
        recommendations: _recommendations.text,
      );
      final filled = _current;
      await repo.sign(filled, doctorName: me?.fullName);
      _enc = filled.copyWith(status: kEncounterSigned);
    }, 'Приём подписан');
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
