import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_types.dart' show kModMessaging;
import '../../../core/auth/module_access.dart';
import '../../../core/pdf/pdf_brand.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/url_opener.dart';
import '../../audit/data/audit_repository.dart';
import '../domain/patient_message.dart';

/// Диалог «написать пациенту».
///
/// Отправку выполняет ЧЕЛОВЕК: приложение лишь открывает мессенджер с набранным
/// текстом. Это не ограничение обходного пути, а нужное свойство — сотрудник
/// перед нажатием «отправить» видит в чате и номер, и имя собеседника, и потому
/// сообщение о медицинском факте не уедет постороннему из-за опечатки в номере.
Future<void> showSendMessageDialog(
  BuildContext context,
  WidgetRef ref, {
  required String patientId,
  required String patientName,
  required String? phone,
  required bool? consent,
  required MessageTemplate template,
  String? visitDate,
}) async {
  // Модуль «Сообщения пациентам» не подключён — окно не открываем. Своей
  // коллекции у модуля нет, правилам закрывать нечего, поэтому проверка
  // здесь, у единственного входа: кнопку, забывшую про модуль, она не
  // пропустит.
  if (!ref.read(moduleOnProvider(kModMessaging))) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Сообщения пациентам не подключены вашей клинике.'),
        ),
      );
    }
    return;
  }
  final brand = ref.read(pdfBrandProvider);
  final text = buildMessageText(
    template: template,
    // В подпись идёт ТОЛЬКО название клиники: brand.subtitle — это профиль
    // («гепатологический центр»), и в мессенджере он равносилен разглашению
    // диагноза.
    clinicName: brand.title,
    clinicPhone: brand.phone,
    visitDate: visitDate,
  );

  final caution = messagingCaution(phone: phone, consent: consent);
  if (!canMessage(phone)) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(caution ?? 'В карте не указан телефон.'),
          backgroundColor: AppColors.red,
        ),
      );
    }
    return;
  }

  final go = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(template.label),
      content: SizedBox(
        width: 460,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Имя и номер — крупно и рядом: это последняя точка, где ошибку в
            // номере ещё можно заметить.
            Text(
              patientName,
              style: const TextStyle(
                fontWeight: FontWeight.w800,
                color: AppColors.ink,
              ),
            ),
            Text(
              phone ?? '',
              style: const TextStyle(fontSize: 13, color: AppColors.sub),
            ),
            if (caution != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppColors.amberBg,
                  borderRadius: BorderRadius.circular(AppColors.rField),
                ),
                child: Text(
                  caution,
                  style: const TextStyle(fontSize: 12, color: AppColors.amber),
                ),
              ),
            ],
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.line2,
                borderRadius: BorderRadius.circular(AppColors.rField),
              ),
              child: Text(
                text,
                style: const TextStyle(fontSize: 13, color: AppColors.ink),
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'В сообщении намеренно нет диагноза, названия исследования и '
              'результатов: мессенджер читают не только пациенты.',
              style: TextStyle(fontSize: 11.5, color: AppColors.sub),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, false),
          child: const Text('Отмена'),
        ),
        FilledButton.icon(
          onPressed: () => Navigator.pop(ctx, true),
          icon: const Icon(Icons.chat_outlined, size: 18),
          label: const Text('Открыть WhatsApp'),
        ),
      ],
    ),
  );
  if (go != true || !context.mounted) return;

  final message = PatientMessage(phone: phone!, text: text, template: template);
  final messenger = ScaffoldMessenger.of(context);

  // На десктопе/мобильном платформа новую вкладку не открывает — тогда даём
  // скопировать ссылку, а не делаем вид, что всё получилось.
  if (!openInNewTab(message.url)) {
    await Clipboard.setData(ClipboardData(text: message.url));
    messenger.showSnackBar(
      const SnackBar(
        content: Text('Ссылка на чат скопирована — вставьте её в браузер'),
      ),
    );
  }

  // В журнале фиксируем ровно то, что произошло: мы ОТКРЫЛИ окно мессенджера.
  // Отправил сотрудник сообщение или передумал — система не знает и знать не
  // может, поэтому писать «отправлено» было бы враньём в аудите.
  await logAudit(
    module: 'messaging',
    entity: 'patient',
    entityId: patientId,
    action: 'contact_opened',
    summary: 'Открыт ${message.channel.label} для пациента: ${template.label}',
    changes: <String, dynamic>{
      'template': template.name,
      'channel': message.channel.name,
      'consent': ?consent,
    },
  );
}
