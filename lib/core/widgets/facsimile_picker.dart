import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../pdf/pdf_signature.dart';
import '../theme/app_colors.dart';

/// Выбор картинки-факсимиле (подпись специалиста, штамп клиники).
///
/// Хранится PNG в base64 прямо в документе Firestore — Storage ради одной
/// картинки не подключаем. Отсюда и жёсткий лимит размера: документ ограничен
/// 1 MiB, и профиль сотрудника не должен превращаться в файловое хранилище.
///
/// Показывает превью, кнопку выбора и кнопку очистки. `null` в [onChanged]
/// означает «удалить», пустая строка не используется.
class FacsimilePicker extends StatelessWidget {
  const FacsimilePicker({
    super.key,
    required this.label,
    required this.hint,
    required this.value,
    required this.onChanged,
    this.previewHeight = 56,
    this.maxBase64 = kFacsimileMaxBase64,
    this.sizeAdvice = 'обрежьте по краям и уменьшите до ~600×200',
  });

  final String label;

  /// Подсказка под превью — что именно ожидается на картинке.
  final String hint;

  /// Текущее значение (base64 PNG) либо `null`.
  final String? value;

  final ValueChanged<String?> onChanged;
  final double previewHeight;

  /// Предел картинки в base64 — тот же, что проверяют правила для поля, в
  /// которое она ляжет (подпись — [kFacsimileMaxBase64], логотип клиники —
  /// свой). Больше — отказ словами ДО записи, а не «Недостаточно прав» от
  /// сервера.
  final int maxBase64;

  /// Что сделать с файлом, который не влез, — в тексте отказа.
  final String sizeAdvice;

  Future<void> _pick(BuildContext context) async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['png', 'jpg', 'jpeg'],
      // withData обязателен: на web пути к файлу нет вовсе, а нам нужны байты.
      withData: true,
    );
    final bytes = result?.files.singleOrNull?.bytes;
    if (bytes == null) return;

    final encoded = base64Encode(bytes);
    if (encoded.length > maxBase64) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Файл слишком большой (${(bytes.length / 1024).round()} КБ). '
              'Нужна картинка до ${(maxBase64 * 3 ~/ 4 ~/ 1024)} КБ — '
              '$sizeAdvice.',
            ),
            backgroundColor: AppColors.red,
          ),
        );
      }
      return;
    }
    onChanged(encoded);
  }

  @override
  Widget build(BuildContext context) {
    final bytes = decodeFacsimile(value);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: AppColors.sub,
          ),
        ),
        const SizedBox(height: 8),
        Container(
          height: previewHeight + 16,
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: AppColors.line2,
            borderRadius: BorderRadius.circular(AppColors.rField),
          ),
          child: bytes == null
              ? const Center(
                  child: Text(
                    'не загружено',
                    style: TextStyle(fontSize: 12, color: AppColors.sub),
                  ),
                )
              : Image.memory(bytes, height: previewHeight, fit: BoxFit.contain),
        ),
        const SizedBox(height: 6),
        Text(hint, style: const TextStyle(fontSize: 11, color: AppColors.sub)),
        const SizedBox(height: 8),
        Row(
          children: [
            OutlinedButton.icon(
              onPressed: () => _pick(context),
              icon: const Icon(Icons.upload_outlined, size: 18),
              label: Text(bytes == null ? 'Загрузить' : 'Заменить'),
            ),
            if (bytes != null) ...[
              const SizedBox(width: 8),
              TextButton(
                onPressed: () => onChanged(null),
                child: const Text('Удалить'),
              ),
            ],
          ],
        ),
      ],
    );
  }
}
