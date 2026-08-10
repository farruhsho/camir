import 'package:flutter/material.dart';

import '../theme/app_colors.dart';

/// Диалог необратимого действия, требующий ПРИЧИНУ.
///
/// Появился потому, что такой диалог понадобился в третий раз: скрыть
/// вложение, погасить анализ, погасить фиброскан. Причина здесь не
/// формальность — именно она отличает «запись убрали, потому что завели
/// дважды» от «запись убрали, потому что результат кому-то не понравился», и
/// именно она уходит в журнал аудита.
///
/// Возвращает причину или `null`, если отменили. Пустую строку не вернёт
/// никогда: кнопка подтверждения неактивна, пока поле пустое, — иначе
/// «обязательная причина» проверялась бы только правилами Firestore, и человек
/// узнавал бы о требовании из отказа сервера.
Future<String?> askReason(
  BuildContext context, {
  required String title,
  required String message,
  String label = 'Причина',
  String hint = 'заведено по ошибке, дубликат…',
  String confirmText = 'Подтвердить',
  int maxLength = 160,
}) async {
  final controller = TextEditingController();
  final reason = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              message,
              style: const TextStyle(fontSize: 13, color: AppColors.sub),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              autofocus: true,
              maxLength: maxLength,
              decoration: InputDecoration(
                labelText: label,
                hintText: hint,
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
        // Кнопка следит за полем: без причины подтвердить нельзя.
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: controller,
          builder: (_, value, _) => FilledButton(
            onPressed: value.text.trim().isEmpty
                ? null
                : () => Navigator.of(ctx).pop(value.text.trim()),
            child: Text(confirmText),
          ),
        ),
      ],
    ),
  );
  controller.dispose();
  final trimmed = reason?.trim();
  return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
}
