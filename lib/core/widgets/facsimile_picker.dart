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
  });

  final String label;

  /// Подсказка под превью — что именно ожидается на картинке.
  final String hint;

  /// Текущее значение (base64 PNG) либо `null`.
  final String? value;

  final ValueChanged<String?> onChanged;
  final double previewHeight;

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
    if (encoded.length > kFacsimileMaxBase64) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Файл слишком большой (${(bytes.length / 1024).round()} КБ). '
              'Нужен PNG до ${(kFacsimileMaxBase64 * 3 ~/ 4 ~/ 1024)} КБ — '
              'обрежьте по краям и уменьшите до ~600×200.',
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
