import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/widgets/reason_dialog.dart';
import '../data/patients_repository.dart';
import '../domain/patient.dart';
import '../domain/patient_duplicates.dart';
import 'birth_date_field.dart' show yearsWord;
import 'patients_screen.dart' show PatientCardPage;

/// Проверка дублей перед созданием карты и решение регистратора.
///
/// Возвращает:
///  * [DuplicateDecision.useExisting] — это тот же человек, записать на его
///    карту;
///  * [DuplicateDecision.createNew] — завести новую; [DuplicateDecision.
///    auditNote] уходит в журнал рядом с созданием
///    (`PatientsRepository.create(duplicateNote: …)`);
///  * `null` — регистрацию отменили.
///
/// Окно не появляется, только если проверка прошла ЦЕЛИКОМ и совпадений
/// нет ([DuplicateCheck.clear]). Совпадения есть — их список с «Открыть
/// карту», «Это он» и «Всё равно создать новую» (с причиной). Проверка
/// неполная — окно говорит, ЧТО не проверено, и не делает вид, будто
/// «дублей нет».
///
/// Сбой самой проверки (исключение мимо пробелов — например, правила
/// отказали в подсчёте индекса) тоже не превращается в «дублей нет»: окно
/// с текстом ошибки и выбором «Всё равно создать» / «Отмена».
Future<DuplicateDecision?> resolvePatientDuplicates(
  BuildContext context,
  WidgetRef ref,
  PatientDraft draft,
) async {
  final repo = ref.read(patientsRepositoryProvider);
  Future<DuplicateCheck> run() => repo.checkDuplicates(draft);
  DuplicateCheck? check;
  Object? error;
  try {
    check = await run();
  } catch (e) {
    error = e;
  }
  if (check != null && check.clear) return const DuplicateDecision.createNew();
  if (!context.mounted) return null;
  return showDialog<DuplicateDecision>(
    context: context,
    barrierDismissible: false,
    builder: (_) => PatientDuplicatesDialog(
      draft: draft,
      initial: check,
      initialError: error,
      recheck: run,
    ),
  );
}

/// Окно похожих карт. Публичное — ради теста виджета.
class PatientDuplicatesDialog extends StatefulWidget {
  const PatientDuplicatesDialog({
    super.key,
    required this.draft,
    required this.initial,
    this.initialError,
    required this.recheck,
    this.openCard,
  });

  final PatientDraft draft;

  /// Итог проверки; `null` — проверка упала целиком ([initialError]).
  final DuplicateCheck? initial;
  final Object? initialError;

  /// Повторить проверку (кнопка «Повторить проверку»).
  final Future<DuplicateCheck> Function() recheck;

  /// Открыть карту для сверки; `null` — открыть [PatientCardPage] поверх.
  final void Function(BuildContext context, Patient p)? openCard;

  @override
  State<PatientDuplicatesDialog> createState() =>
      _PatientDuplicatesDialogState();
}

class _PatientDuplicatesDialogState extends State<PatientDuplicatesDialog> {
  late DuplicateCheck? _check = widget.initial;
  late Object? _error = widget.initialError;
  bool _rechecking = false;

  Future<void> _recheck() async {
    setState(() => _rechecking = true);
    try {
      final c = await widget.recheck();
      if (!mounted) return;
      // Повтор дал чистый ответ — решать больше нечего, но и молча закрыть
      // окно нельзя: человек нажал кнопку и ждёт ответа. Говорим словами.
      setState(() {
        _check = c;
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _rechecking = false);
    }
  }

  void _open(Patient p) {
    final open = widget.openCard;
    if (open != null) {
      open(context, p);
      return;
    }
    // Поверх окна: закрыв карту, регистратор возвращается к этому же выбору,
    // а не к пустой форме.
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => PatientCardPage(patient: p)),
    );
  }

  Future<void> _createAnyway() async {
    final check = _check;
    String? reason;
    if (check != null && check.matches.isNotEmpty) {
      // Причина обязательна, когда похожие карты БЫЛИ: «завёл вторую» без
      // причины не отличить от «не заметил первую».
      reason = await askReason(
        context,
        title: 'Почему новая карта?',
        message:
            'Похожие карты: '
            '${check.matches.map((m) => '№${m.patient.mrn}').join(', ')}. '
            'Причина попадёт в журнал действий рядом с созданием карты.',
        hint: 'другой человек: однофамилец, другая дата рождения…',
        confirmText: 'Создать новую карту',
        minLength: 3,
      );
      if (reason == null || !mounted) return;
    }
    final note = check == null
        ? 'проверка дублей не выполнилась: ${friendlyError(_error)}'
        : duplicateAuditNote(check, reason: reason);
    Navigator.of(
      context,
    ).pop(DuplicateDecision.createNew(createReason: reason, auditNote: note));
  }

  @override
  Widget build(BuildContext context) {
    final check = _check;
    final matches = check?.matches ?? const <DuplicateMatch>[];
    final String title;
    final String lead;
    if (check == null) {
      title = 'Проверка дублей не выполнилась';
      lead =
          'Не удалось проверить, есть ли уже карта этого пациента: '
          '${friendlyError(_error)}. Это НЕ значит, что карты нет.';
    } else if (matches.isNotEmpty) {
      title = matches.length == 1
          ? 'Похожая карта уже есть'
          : 'Похожих карт: ${matches.length}';
      lead =
          'Проверьте, не тот ли это человек. Если это он — выберите его '
          'карту: вторая карта разнесёт анализы и платежи по двум картам, а '
          'объединить их потом нельзя.';
    } else if (check.complete) {
      title = 'Похожих карт нет';
      lead = 'Повторная проверка прошла целиком — похожих карт нет.';
    } else {
      title = 'Проверка дублей неполная';
      lead =
          'Среди проверенных карт похожих нет — но проверены не все. Найти '
          'пациента можно поиском в «Пациентах», прежде чем заводить карту.';
    }
    final gaps = check?.gapTexts ?? const <String>[];

    return AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                lead,
                style: const TextStyle(fontSize: 13, color: AppColors.sub),
              ),
              const SizedBox(height: 8),
              Text(
                'Новая карта: ${_draftLine(widget.draft)}',
                style: const TextStyle(fontSize: 12.5, color: AppColors.ink),
              ),
              if (matches.isNotEmpty) const SizedBox(height: 12),
              for (final m in matches) _matchTile(m),
              if (gaps.isNotEmpty) ...[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppColors.amberBg,
                    borderRadius: BorderRadius.circular(AppColors.rField),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Проверено не всё:',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                          color: AppColors.amber,
                        ),
                      ),
                      for (final g in gaps)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            '• $g',
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppColors.amber,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        if (check == null || !check.complete)
          TextButton(
            onPressed: _rechecking ? null : _recheck,
            child: Text(_rechecking ? 'Проверяем…' : 'Повторить проверку'),
          ),
        TextButton(
          onPressed: _rechecking ? null : _createAnyway,
          child: Text(
            check != null && check.clear
                ? 'Создать карту'
                : 'Всё равно создать новую',
          ),
        ),
      ],
    );
  }

  Widget _matchTile(DuplicateMatch m) {
    final p = m.patient;
    final reasons = m.reasons.map((r) => kDuplicateReasonLabels[r]!).join('; ');
    final middleHint = middleNameOnlyInOne(p, widget.draft)
        ? 'Отчество указано только в одной из двух записей.'
        : null;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        border: Border.all(color: AppColors.line),
        borderRadius: BorderRadius.circular(AppColors.rField),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            p.fullName.isEmpty ? 'ФИО не записано' : p.fullName,
            style: const TextStyle(
              fontWeight: FontWeight.w700,
              color: AppColors.ink,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            _patientLine(p),
            style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
          ),
          const SizedBox(height: 2),
          Text(
            'Совпадение: $reasons',
            style: const TextStyle(fontSize: 12, color: AppColors.amber),
          ),
          if (middleHint != null)
            Text(
              middleHint,
              style: const TextStyle(fontSize: 12, color: AppColors.amber),
            ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: () => _open(p),
                icon: const Icon(Icons.open_in_new, size: 16),
                label: const Text('Открыть карту'),
              ),
              FilledButton.tonal(
                onPressed: () =>
                    Navigator.of(context).pop(DuplicateDecision.useExisting(p)),
                child: const Text('Это он — записать на эту карту'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

String _draftLine(PatientDraft d) {
  final parts = <String>[
    [
      d.lastName,
      d.firstName,
      d.middleName ?? '',
    ].map((s) => s.trim()).where((s) => s.isNotEmpty).join(' '),
    _dmy(d.birthDate),
    if ((d.phone ?? '').trim().isNotEmpty) d.phone!.trim(),
  ];
  return parts.join(' · ');
}

String _patientLine(Patient p) {
  final age = p.age;
  final birth = p.birthDisplay.isEmpty
      ? 'дата рождения не записана'
      : (age != null
            ? '${p.birthDisplay} · $age ${yearsWord(age)}'
            : p.birthDisplay);
  return <String>[
    '№ ${p.mrn.isEmpty ? '—' : p.mrn}',
    birth,
    p.phone ?? 'телефон не записан',
    if (p.registeredAt != null) 'заведена ${_dmy(p.registeredAt!)}',
  ].join(' · ');
}

String _dmy(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}.'
    '${d.month.toString().padLeft(2, '0')}.'
    '${d.year}';
