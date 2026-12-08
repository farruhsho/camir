import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/url_opener.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../access_log/data/access_log_repository.dart';
import '../../access_log/domain/access_log_entry.dart';
import '../../auth/application/auth_controller.dart';
import '../data/attachments_repository.dart';
import '../domain/attachment.dart';
import '../../../core/constants/features.dart';

/// Секция «Файлы» — прикреплённые сканы, выписки и снимки.
///
/// Один и тот же виджет вставляется в карту пациента, в приём врача и в
/// результат исследования: меняются только [ownerKind]/[ownerId]. Список
/// вложений пациента грузится один раз на карту, поэтому вложения приёма
/// фильтруются в памяти, без второго запроса.
class AttachmentsCard extends ConsumerWidget {
  const AttachmentsCard({
    super.key,
    required this.patientId,
    this.ownerKind = Attachment.kOwnerPatient,
    String? ownerId,
    this.title = 'Файлы',
    this.dense = false,
  }) : _ownerId = ownerId;

  final String patientId;
  final String ownerKind;
  final String? _ownerId;

  /// Владелец вложения. Для карты пациента это сам пациент.
  String get ownerId => _ownerId ?? patientId;

  final String title;

  /// Компактный вид — для вставки внутрь чужой карточки (приём врача).
  final bool dense;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Storage на проекте не подключён — блок не показываем вовсе. Кнопка
    // загрузки, которая заведомо падает, хуже отсутствующей.
    if (!kStorageEnabled) return const SizedBox.shrink();
    final user = ref.watch(authControllerProvider).user;
    if (!(user?.can('attachments.read') ?? false)) {
      return const SizedBox.shrink();
    }
    final canWrite = user?.can('attachments.write') ?? false;
    final async = ref.watch(patientAttachmentsProvider(patientId));

    final body = async.when(
      loading: () => const Padding(
        padding: EdgeInsets.symmetric(vertical: 12),
        child: Center(
          child: SizedBox(
            height: 18,
            width: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      ),
      // Сбой файлового хранилища не должен ронять карту пациента: показываем
      // причину в самой секции, всё остальное остаётся рабочим.
      error: (e, _) => Text(
        friendlyError(e),
        style: const TextStyle(fontSize: 12, color: AppColors.red),
      ),
      data: (all) {
        final items = AttachmentsRepository.ownedBy(all, ownerKind, ownerId);
        if (items.isEmpty) {
          return const Text(
            'нет вложений',
            style: TextStyle(fontSize: 12.5, color: AppColors.sub),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final a in items)
              _AttachmentRow(attachment: a, canHide: canWrite),
          ],
        );
      },
    );

    return Padding(
      padding: EdgeInsets.only(bottom: dense ? 0 : 16),
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.attach_file,
                  size: 18,
                  color: AppColors.accent,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: AppColors.ink,
                    ),
                  ),
                ),
                if (canWrite)
                  TextButton.icon(
                    icon: const Icon(Icons.upload_file_outlined, size: 18),
                    label: const Text('Загрузить'),
                    onPressed: () => _pick(context, ref),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            body,
          ],
        ),
      ),
    );
  }

  Future<void> _pick(BuildContext context, WidgetRef ref) async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: kAttachmentExtensions,
      // withData обязателен: на web пути к файлу нет вовсе, нужны байты.
      withData: true,
    );
    final file = result?.files.singleOrNull;
    final bytes = file?.bytes;
    if (file == null || bytes == null) return;
    if (!context.mounted) return;

    final messenger = ScaffoldMessenger.of(context);
    final me = ref.read(authControllerProvider).user;
    try {
      await ref
          .read(attachmentsRepositoryProvider)
          .upload(
            patientId: patientId,
            ownerKind: ownerKind,
            ownerId: ownerId,
            fileName: file.name,
            bytes: bytes,
            uploadedByName: me?.fullName,
          );
      ref.invalidate(patientAttachmentsProvider(patientId));
      messenger.showSnackBar(
        SnackBar(content: Text('Файл «${file.name}» загружен')),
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
}

class _AttachmentRow extends ConsumerWidget {
  const _AttachmentRow({required this.attachment, required this.canHide});

  final Attachment attachment;
  final bool canHide;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final a = attachment;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Icon(
            a.isImage
                ? Icons.image_outlined
                : a.isPdf
                ? Icons.picture_as_pdf_outlined
                : Icons.description_outlined,
            size: 18,
            color: AppColors.sub,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  a.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13, color: AppColors.ink),
                ),
                Text(
                  [
                    a.sizeLabel,
                    _dmy(a.day),
                    if (a.uploadedByName != null) a.uploadedByName!,
                  ].join('  ·  '),
                  style: const TextStyle(fontSize: 11.5, color: AppColors.sub),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Открыть',
            icon: const Icon(Icons.open_in_new, size: 18),
            onPressed: () => _open(context, ref),
          ),
          if (canHide)
            IconButton(
              tooltip: 'Скрыть',
              icon: const Icon(Icons.visibility_off_outlined, size: 18),
              onPressed: () => _hide(context, ref),
            ),
        ],
      ),
    );
  }

  Future<void> _open(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    final accessLog = ref.read(accessLogRepositoryProvider);
    try {
      final url = await ref
          .read(attachmentsRepositoryProvider)
          .downloadUrl(attachment);
      // Журнал доступа (фаза 5в, ТЗ 7): файл пациента открыт. Повтор того
      // же файла за минуту не пишется.
      await accessLog.log(
        patientId: attachment.patientId,
        action: kAccessView,
        objectId: '$kAccessObjAttachment${attachment.id}',
      );
      // На web открываем вкладку; на десктопе/мобильном платформа этого не
      // умеет — тогда даём скопировать ссылку, а не молча ничего не делаем.
      if (!openInNewTab(url)) {
        await Clipboard.setData(ClipboardData(text: url));
        messenger.showSnackBar(
          const SnackBar(
            content: Text('Ссылка на файл скопирована в буфер обмена'),
          ),
        );
      }
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(friendlyError(e)),
          backgroundColor: AppColors.red,
        ),
      );
    }
  }

  /// Скрыть вложение. Причина обязательна и уходит в аудит: сам файл остаётся —
  /// он мог быть основанием для решения врача, и стереть его бесследно значит
  /// переписать историю.
  Future<void> _hide(BuildContext context, WidgetRef ref) async {
    final controller = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Скрыть файл?'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Файл «${attachment.name}» перестанет показываться в карте. '
                'Сам файл сохранится, а причина попадёт в журнал — медицинское '
                'вложение не удаляется бесследно.',
                style: const TextStyle(fontSize: 13, color: AppColors.sub),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: controller,
                autofocus: true,
                maxLength: 160,
                decoration: const InputDecoration(
                  labelText: 'Причина',
                  hintText: 'загружен по ошибке, дубликат…',
                  isDense: true,
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text.trim()),
            child: const Text('Скрыть'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (reason == null || reason.isEmpty || !context.mounted) return;

    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref
          .read(attachmentsRepositoryProvider)
          .hide(attachment, reason: reason);
      ref.invalidate(patientAttachmentsProvider(attachment.patientId));
      messenger.showSnackBar(const SnackBar(content: Text('Файл скрыт')));
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(friendlyError(e)),
          backgroundColor: AppColors.red,
        ),
      );
    }
  }

  static String _dmy(String iso) {
    final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(iso);
    return m == null ? iso : '${m.group(3)}.${m.group(2)}.${m.group(1)}';
  }
}
