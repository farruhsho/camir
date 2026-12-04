/// Рабочий список «На утверждение» (фаза 3 «Ибн Сина», контракт P3/P6):
/// результаты «Готово» и «Проверено» клиники, САМЫЕ ДАВНИЕ сверху, — для
/// держателей явных прав `analyses.verify` / `analyses.approve`.
///
/// У каждого результата — значения с нормами и флагами из снимка
/// утверждённой версии (не из справочника), исполнитель, комментарий
/// лаборанта, кнопки «Проверить», «Утвердить», «Проверить и утвердить» и
/// заключение (только у утверждающего). Кнопки нет — сказано почему
/// («утверждает не тот, кто вносил…»).
///
/// «Утверждено» на экране — только после подтверждения СЕРВЕРОМ
/// (транзакция утверждения, `AnalysesRepository.applyResultStep`); до него
/// — «ждём подтверждения сервера», и печать бланка не предлагается. С
/// офлайн-кэшем запись «утверждена» локально раньше, чем её увидели
/// правила, и бланк пациенту ушёл бы по утверждению, которого нет.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/role_catalog.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/server_ack.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../auth/application/auth_controller.dart';
import '../../auth/domain/auth_user.dart';
import '../../lab_docs/presentation/lab_blank_print.dart';
import '../data/analyses_repository.dart';
import '../domain/analysis_record.dart';
import '../domain/analysis_result_view.dart';
import '../domain/lab_revision.dart';
import '../domain/result_status.dart';
import '../domain/result_writes.dart';
import 'lab_results_providers.dart';

/// Состояние шага проверки/утверждения на экране.
enum ResultStepUi {
  /// Ничего не отправлено.
  idle,

  /// Отправлено, сервер ещё не ответил. НЕ «утверждено».
  sending,

  /// Сервер подтвердил запись.
  confirmed,

  /// Сервер не ответил за отведённое время: запись в очереди, но
  /// утверждённой результат НЕ считается.
  notConfirmed,

  /// Отказ (правила, изменившийся статус, «четыре глаза») — с причиной.
  rejected,
}

/// Что сказать человеку в состоянии [ui] шага [step] ([error] — причина
/// отказа). `null` — сказать нечего ([ResultStepUi.idle]).
///
/// Слово «утверждено» звучит ТОЛЬКО в [ResultStepUi.confirmed]: в
/// остальных состояниях утверждения ещё нет, и бланк по нему не выдаётся.
///
/// [templateApproved] — у записи есть утверждённая версия норм
/// (`template_version`). Без неё номерного бланка пациенту нет и после
/// утверждения: печатается предварительный без номера. Прежний текст
/// «бланк пациенту можно печатать» противоречил красной пометке той же
/// карточки (интеграция фазы 3).
///
/// «Не подтверждено» — про транзакцию, а не про очередь: транзакция без
/// связи не копится в кэше, она либо записана сервером, либо нет. Прежний
/// текст обещал «уйдёт сама».
String? resultStepUiText(
  ResultStepUi ui,
  ResultStep step, {
  String? error,
  bool templateApproved = true,
}) {
  final approving = step != ResultStep.verify;
  return switch (ui) {
    ResultStepUi.idle => null,
    ResultStepUi.sending =>
      approving
          ? 'Отправлено на сервер — ждём подтверждения. Пока сервер не '
                'ответил, результат не считается утверждённым.'
          : 'Отправлено на сервер — ждём подтверждения проверки.',
    ResultStepUi.confirmed =>
      !approving
          ? 'Проверено — сервер подтвердил. Ждёт утверждения.'
          : templateApproved
          ? 'Утверждено — сервер подтвердил. Бланк пациенту можно печатать.'
          : 'Утверждено — сервер подтвердил. Нормы этого бланка не '
                'утверждены: печатается только предварительный бланк без '
                'номера.',
    ResultStepUi.notConfirmed =>
      'Сервер не подтвердил ${approving ? 'утверждение' : 'проверку'} за '
          'отведённое время — похоже, пропала связь. Результат НЕ считается '
          '${approving ? 'утверждённым, бланк не печатается' : 'проверенным'}. '
          'Ответ сервера мог прийти позже: не нажимайте повторно — обновите '
          'список и посмотрите статус записи.',
    ResultStepUi.rejected => error ?? 'Не выполнено.',
  };
}

/// Предлагать ли печать бланка: только когда сервер ПОДТВЕРДИЛ утверждение.
bool resultStepOffersPrint(ResultStepUi ui, ResultStep step) =>
    ui == ResultStepUi.confirmed && step != ResultStep.verify;

/// Есть ли у [user] хоть одно из прав этого списка (явные коды).
bool approvalWorklistAllowed(AuthUser? user) =>
    hasExplicitPermission(user, kAnalysesVerifyPermission) ||
    hasExplicitPermission(user, kAnalysesApprovePermission);

/// Нет прав — что сказать вместо списка.
const String kApprovalNoRightsText =
    'Проверять и утверждать результаты может сотрудник с правом «Проверка '
    'результатов анализов» или «Утверждение результатов анализов» (роль '
    '«Заведующий лабораторией»). Супер-админу эти права не даются '
    'автоматически.';

/// Рабочий список «На утверждение».
class ApprovalWorklist extends ConsumerStatefulWidget {
  const ApprovalWorklist({super.key});

  @override
  ConsumerState<ApprovalWorklist> createState() => _ApprovalWorklistState();
}

class _ApprovalWorklistState extends ConsumerState<ApprovalWorklist> {
  /// Результаты, которые утвердили на этом экране и сервер подтвердил: они
  /// уходят из списка («утверждено» в нём не живёт), но печать их бланка
  /// должна остаться под рукой.
  final List<AnalysisRecord> _approvedHere = <AnalysisRecord>[];

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authControllerProvider).user;
    if (!approvalWorklistAllowed(user)) {
      return const _Notice(
        kApprovalNoRightsText,
        key: ValueKey('approval_no_rights'),
      );
    }
    final list = ref.watch(approvalWorklistProvider);
    final fourEyes = ref.watch(resultFourEyesProvider);
    return RefreshIndicator(
      onRefresh: () async => ref.invalidate(approvalWorklistProvider),
      child: ListView(
        padding: const EdgeInsets.all(12),
        children: [
          // Плашки — ОДНИМ элементом на постоянном месте: новая плашка не
          // сдвигает список ниже, и карточки не теряют состояние (текст
          // «утверждено», заключение, которое печатают в соседней).
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final r in _approvedHere)
                _ApprovedBanner(
                  record: r,
                  onDismiss: () => setState(() => _approvedHere.remove(r)),
                ),
            ],
          ),
          list.when(
            loading: () => const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator()),
            ),
            // Не загрузилось — это не «утверждать нечего».
            error: (e, _) => _Notice(
              'Список не загрузился: ${friendlyError(e)} Это не значит, '
              'что утверждать нечего.',
              color: AppColors.red,
              action: TextButton(
                onPressed: () => ref.invalidate(approvalWorklistProvider),
                child: const Text('Повторить'),
              ),
            ),
            data: (items) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (items.unreadable > 0)
                  _Notice(
                    'Не удалось прочитать записей: ${items.unreadable} — их '
                    'нет в списке, хотя они могут ждать утверждения. Сообщите '
                    'администратору.',
                    color: AppColors.red,
                  ),
                if (items.truncated)
                  const _Notice(
                    'Показаны ${AnalysesRepository.kLabWorklistCeiling} самых '
                    'давних — в списке есть ещё результаты, ждущие '
                    'утверждения.',
                    color: AppColors.amber,
                  ),
                if (items.isEmpty)
                  _Notice(
                    items.unreadable > 0 || items.truncated
                        ? 'Среди прочитанного ждущих утверждения нет — но '
                              'прочитано не всё (см. выше).'
                        : 'Результатов, ждущих проверки или утверждения, нет.',
                    key: const ValueKey('approval_empty'),
                  ),
                // Порядок — здесь, а не только в выборке: самый давний
                // результат, ждущий подписи, всегда сверху, откуда бы ни
                // пришёл список.
                for (final r in [...items]..sort(compareForApproval))
                  ResultApprovalCard(
                    key: ValueKey('approval_${r.id}'),
                    record: r,
                    user: user,
                    fourEyes: fourEyes,
                    onApproved: (approved) {
                      setState(() => _approvedHere.insert(0, approved));
                    },
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Карточка результата в списке «На утверждение».
class ResultApprovalCard extends ConsumerStatefulWidget {
  const ResultApprovalCard({
    super.key,
    required this.record,
    required this.user,
    required this.fourEyes,
    this.onApproved,
  });

  final AnalysisRecord record;
  final AuthUser? user;
  final bool fourEyes;

  /// Сервер подтвердил утверждение (не просто «отправлено»).
  final ValueChanged<AnalysisRecord>? onApproved;

  @override
  ConsumerState<ResultApprovalCard> createState() => _ResultApprovalCardState();
}

class _ResultApprovalCardState extends ConsumerState<ResultApprovalCard> {
  final _conclusion = TextEditingController();
  ResultStepUi _ui = ResultStepUi.idle;
  ResultStep _step = ResultStep.verify;
  String? _error;

  @override
  void dispose() {
    _conclusion.dispose();
    super.dispose();
  }

  Future<void> _run(ResultStep step) async {
    if (_ui == ResultStepUi.sending) return;
    setState(() {
      _step = step;
      _ui = ResultStepUi.sending;
      _error = null;
    });
    final r = widget.record;
    try {
      await ref
          .read(analysesRepositoryProvider)
          .applyResultStep(
            r,
            step,
            user: widget.user,
            conclusion: step == ResultStep.verify ? null : _conclusion.text,
          );
      if (!mounted) return;
      setState(() => _ui = ResultStepUi.confirmed);
      if (step != ResultStep.verify) widget.onApproved?.call(r);
      // Список перечитывается: проверенный остаётся в нём со статусом
      // «Проверено», утверждённый уходит (печать — в плашке сверху).
      ref.invalidate(approvalWorklistProvider);
      ref.invalidate(labResultsWorklistProvider);
      ref.invalidate(analysesListProvider);
    } on WriteNotConfirmed {
      if (mounted) setState(() => _ui = ResultStepUi.notConfirmed);
    } on LabResultRefused catch (e) {
      if (mounted) {
        setState(() {
          _ui = ResultStepUi.rejected;
          _error = e.message;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _ui = ResultStepUi.rejected;
          _error = friendlyError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.record;
    final user = widget.user;
    final fourEyes = widget.fourEyes;
    final shortCode = ref.watch(studyNoShortCodeProvider);
    final verifyOk = canVerify(r, user);
    final approveStep = approvalStepFor(r, user, fourEyes: fourEyes);
    final holdsApprove = hasExplicitPermission(
      user,
      kAnalysesApprovePermission,
    );
    final block = holdsApprove
        ? approvalBlock(r, user, fourEyes: fourEyes)
        : null;
    final busy = _ui == ResultStepUi.sending;
    final finished = _ui == ResultStepUi.confirmed;
    // Нормы и флаги — только снимок утверждённой версии в самой записи;
    // запись без версии показывается без них (как в журнале и на печати).
    final shown = withoutUnapprovedNorms(r, labWorkflow: true);
    final normsMissing = analysisNormsUnapproved(r, labWorkflow: true);
    final single = singleResultView(r, null, labWorkflow: true);
    final message = resultStepUiText(
      _ui,
      _step,
      error: _error,
      templateApproved: r.templateVersion != null,
    );
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${r.fullName} · ${r.analysisType}',
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      color: AppColors.ink,
                    ),
                  ),
                ),
                StatusBadge(
                  resultStatusLabel(r),
                  kind: r.status == kResultVerified
                      ? BadgeKind.info
                      : BadgeKind.warning,
                ),
              ],
            ),
            const SizedBox(height: 4),
            // Редакция (фаза 4): утверждающий видит, что это исправление уже
            // выданного результата, и почему его исправили.
            if (revisionLine(r) != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Text(
                  revisionLine(r)!,
                  key: ValueKey('approval_revision_${r.id}'),
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.amber,
                  ),
                ),
              ),
            Text(
              [
                'Исследование: ${studyNoLabel(shortCode, year: r.studyYear, seq: r.studyNo)}',
                'дата: ${_dmy(r.date)}',
              ].join(' · '),
              style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
            ),
            Text(
              'Выполнил(а): ${r.performedByName ?? 'не записано'} · '
              '${labMomentLabel(r.performedAt)}',
              style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
            ),
            if (r.verifiedByName != null)
              Text(
                'Проверил(а): ${r.verifiedByName} · '
                '${labMomentLabel(r.verifiedAt)}',
                style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
              ),
            const SizedBox(height: 8),
            if (normsMissing)
              const Padding(
                padding: EdgeInsets.only(bottom: 6),
                child: Text(
                  'Референсные значения не утверждены — отклонения не '
                  'отмечены. После утверждения результата бланк пациенту '
                  'выдаётся только предварительным, без номера.',
                  style: TextStyle(fontSize: 12, color: AppColors.red),
                ),
              ),
            if (r.isPanel)
              for (final v in shown.results.where((v) => v.hasValue))
                _ValueRow(
                  name: v.name,
                  value: v.display,
                  norm: v.refLabel,
                  flag: v.isAbnormal
                      ? v.flagLabel
                      : (v.flagNote ?? v.unevaluatedNote),
                  abnormal: v.isAbnormal,
                )
            else
              _ValueRow(
                name: 'Результат',
                value: r.hasResult ? single.text : 'не внесён',
                norm: single.reference.isEmpty ? null : single.reference,
                flag: single.flag.isNotEmpty ? single.flag : single.note,
                abnormal: single.flag.isNotEmpty && single.flag != 'норма',
              ),
            if (r.labComment != null) ...[
              const SizedBox(height: 6),
              Text(
                'Комментарий лаборанта: ${r.labComment}',
                style: const TextStyle(fontSize: 12.5, color: AppColors.ink),
              ),
            ],
            const SizedBox(height: 8),
            if (block != null &&
                holdsApprove &&
                !finished &&
                (r.status == kResultVerified || r.status == kResultDone))
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  block,
                  key: ValueKey('approval_block_${r.id}'),
                  style: const TextStyle(fontSize: 12, color: AppColors.amber),
                ),
              ),
            if (approveStep != null && !finished) ...[
              TextField(
                key: ValueKey('approval_conclusion_${r.id}'),
                controller: _conclusion,
                enabled: !busy,
                minLines: 1,
                maxLines: 4,
                maxLength: 2000,
                decoration: const InputDecoration(
                  labelText: 'Заключение специалиста',
                  hintText: 'необязательно; пишет только утверждающий',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 6),
            ],
            if (message != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  message,
                  key: ValueKey('approval_state_${r.id}'),
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: switch (_ui) {
                      ResultStepUi.confirmed => AppColors.tealDark,
                      ResultStepUi.sending => AppColors.sub,
                      _ => AppColors.red,
                    },
                  ),
                ),
              ),
            if (!finished)
              Wrap(
                spacing: 8,
                runSpacing: 6,
                alignment: WrapAlignment.end,
                children: [
                  if (verifyOk)
                    OutlinedButton(
                      key: ValueKey('approval_verify_${r.id}'),
                      onPressed: busy ? null : () => _run(ResultStep.verify),
                      child: const Text('Проверить'),
                    ),
                  if (approveStep == ResultStep.approve)
                    FilledButton(
                      key: ValueKey('approval_approve_${r.id}'),
                      onPressed: busy ? null : () => _run(ResultStep.approve),
                      child: const Text('Утвердить'),
                    ),
                  if (approveStep == ResultStep.verifyAndApprove)
                    FilledButton(
                      key: ValueKey('approval_verify_approve_${r.id}'),
                      onPressed: busy
                          ? null
                          : () => _run(ResultStep.verifyAndApprove),
                      child: const Text('Проверить и утвердить'),
                    ),
                ],
              ),
            if (resultStepOffersPrint(_ui, _step))
              Align(
                alignment: Alignment.centerRight,
                child: _PrintApprovedButton(recordId: r.id),
              ),
          ],
        ),
      ),
    );
  }
}

/// Плашка «утверждено» над списком — с печатью бланка.
class _ApprovedBanner extends StatelessWidget {
  const _ApprovedBanner({required this.record, required this.onDismiss});

  final AnalysisRecord record;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return Card(
      color: AppColors.tealBg,
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        child: Row(
          children: [
            Expanded(
              child: Text(
                'Утверждено (сервер подтвердил): ${record.fullName} · '
                '${record.analysisType}',
                style: const TextStyle(fontSize: 13, color: AppColors.ink),
              ),
            ),
            _PrintApprovedButton(recordId: record.id),
            IconButton(
              tooltip: 'Убрать',
              icon: const Icon(Icons.close, size: 18),
              onPressed: onDismiss,
            ),
          ],
        ),
      ),
    );
  }
}

/// «Печать бланка» утверждённого результата — по записи, ПЕРЕЧИТАННОЙ с
/// сервера в момент нажатия: бланк выдаётся по тому, что лежит в базе, а не
/// по карточке списка (`printLabBlank` решает: номерной бланк или
/// предварительный).
class _PrintApprovedButton extends ConsumerWidget {
  const _PrintApprovedButton({required this.recordId});

  final String recordId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return TextButton.icon(
      key: ValueKey('approval_print_$recordId'),
      icon: const Icon(Icons.print_outlined, size: 18),
      label: const Text('Печать бланка'),
      onPressed: () async {
        final printer = labBlankPrinter(context, ref);
        final messenger = ScaffoldMessenger.of(context);
        try {
          final fresh = await ref
              .read(analysesRepositoryProvider)
              .byId(recordId);
          if (fresh == null) {
            messenger.showSnackBar(
              const SnackBar(
                content: Text('Запись не найдена — бланк не напечатан.'),
              ),
            );
            return;
          }
          // Пока плашка «утверждено» висела, результат могли исправить
          // новой редакцией (фаза 4): новый бланк по заменённому значению
          // выдал бы ошибку пациенту второй раз.
          if (fresh.outOfUse) {
            messenger.showSnackBar(
              SnackBar(
                content: Text(
                  fresh.voided
                      ? 'Результат погашен — бланк по нему не выдаётся.'
                      : 'Результат заменён редакцией '
                            '${fresh.replacedByRevisionNo} — бланк по нему '
                            'не выдаётся; печатается действующая редакция.',
                ),
              ),
            );
            return;
          }
          await printer.print(fresh);
        } catch (e) {
          messenger.showSnackBar(SnackBar(content: Text(friendlyError(e))));
        }
      },
    );
  }
}

class _ValueRow extends StatelessWidget {
  const _ValueRow({
    required this.name,
    required this.value,
    this.norm,
    this.flag,
    this.abnormal = false,
  });

  final String name;
  final String value;
  final String? norm;
  final String? flag;
  final bool abnormal;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 4,
            child: Text(name, style: const TextStyle(fontSize: 12.5)),
          ),
          Expanded(
            flex: 3,
            child: Text(
              value,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: abnormal ? FontWeight.w700 : FontWeight.w500,
                color: abnormal ? AppColors.red : AppColors.ink,
              ),
            ),
          ),
          Expanded(
            flex: 4,
            child: Text(
              [
                if (norm != null && norm!.isNotEmpty) 'норма $norm',
                if (flag != null && flag!.isNotEmpty) flag!,
              ].join(' · '),
              style: const TextStyle(fontSize: 11.5, color: AppColors.sub),
            ),
          ),
        ],
      ),
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice(
    this.text, {
    super.key,
    this.color = AppColors.sub,
    this.action,
  });

  final String text;
  final Color color;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            text,
            style: TextStyle(
              fontSize: 12.5,
              color: color,
              fontWeight: FontWeight.w600,
            ),
          ),
          ?action,
        ],
      ),
    );
  }
}

String _dmy(String iso) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(iso);
  return m == null ? iso : '${m.group(3)}.${m.group(2)}.${m.group(1)}';
}
