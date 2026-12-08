import 'package:flutter/material.dart';

import '../theme/app_colors.dart';

/// Подсказка под полем причины: сколько ещё не хватает до [minLength]
/// символов. Длина — по `trim()`, как в правилах Firestore: «          » из
/// пробелов причиной не считается. `null` — причина достаточной длины
/// (или порог не задан).
String? reasonLengthHint(String text, int minLength) {
  if (minLength <= 1) return null;
  final n = text.trim().length;
  if (n >= minLength) return null;
  return 'Не короче $minLength символов (сейчас $n)';
}

/// Причина годится: не пустая и не короче [minLength] символов по `trim()`.
bool reasonIsEnough(String text, int minLength) {
  final n = text.trim().length;
  return n > 0 && n >= minLength;
}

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
///
/// [minLength] — нижний порог длины причины (по `trim()`), если его требуют
/// правила: аннулирование счёта, списание долга, сторно (3 или 10 символов).
/// Раньше диалог проверял только «не пусто», и причину «ош» сервер отклонял
/// уже после нажатия — с текстом «недостаточно прав». Теперь под полем
/// написано «не короче N символов (сейчас M)», а кнопка неактивна, пока
/// причина короче.
Future<String?> askReason(
  BuildContext context, {
  required String title,
  required String message,
  String label = 'Причина',
  String hint = 'заведено по ошибке, дубликат…',
  String confirmText = 'Подтвердить',
  int maxLength = 160,
  int minLength = 1,
}) async {
  final r = await showDialog<({String reason, bool option})>(
    context: context,
    builder: (_) => _ReasonDialog(
      title: title,
      message: message,
      label: label,
      hint: hint,
      confirmText: confirmText,
      maxLength: maxLength,
      minLength: minLength,
    ),
  );
  final trimmed = r?.reason.trim();
  if (trimmed == null || !reasonIsEnough(trimmed, minLength)) return null;
  return trimmed;
}

/// То же окно причины с ГАЛОЧКОЙ [optionLabel] под полем (выключена по
/// умолчанию). Возвращает причину и состояние галочки или `null` при отмене.
///
/// Появилось в 5в (ТЗ 5.5): «Восстановить доступ» — разблокировка с
/// причиной и по галочке письмо сброса пароля.
Future<({String reason, bool option})?> askReasonWithOption(
  BuildContext context, {
  required String title,
  required String message,
  required String optionLabel,
  String label = 'Причина',
  String hint = 'заведено по ошибке, дубликат…',
  String confirmText = 'Подтвердить',
  int maxLength = 160,
  int minLength = 1,
}) async {
  final r = await showDialog<({String reason, bool option})>(
    context: context,
    builder: (_) => _ReasonDialog(
      title: title,
      message: message,
      label: label,
      hint: hint,
      confirmText: confirmText,
      maxLength: maxLength,
      minLength: minLength,
      optionLabel: optionLabel,
    ),
  );
  if (r == null) return null;
  final trimmed = r.reason.trim();
  if (!reasonIsEnough(trimmed, minLength)) return null;
  return (reason: trimmed, option: r.option);
}

/// Окно причины. Поле живёт в состоянии окна и освобождается вместе с ним:
/// раньше контроллер освобождался сразу после `showDialog`, пока окно ещё
/// доигрывало анимацию закрытия, и перестроение поля на последнем кадре
/// падало «controller was used after being disposed».
class _ReasonDialog extends StatefulWidget {
  const _ReasonDialog({
    required this.title,
    required this.message,
    required this.label,
    required this.hint,
    required this.confirmText,
    required this.maxLength,
    required this.minLength,
    this.optionLabel,
  });

  final String title;
  final String message;
  final String label;
  final String hint;
  final String confirmText;
  final int maxLength;
  final int minLength;

  /// Галочка под полем; `null` — галочки нет.
  final String? optionLabel;

  @override
  State<_ReasonDialog> createState() => _ReasonDialogState();
}

class _ReasonDialogState extends State<_ReasonDialog> {
  final _controller = TextEditingController();
  bool _option = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final text = _controller.text;
    final enough = reasonIsEnough(text, widget.minLength);
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.message,
              style: const TextStyle(fontSize: 13, color: AppColors.sub),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('reason-dialog-field'),
              controller: _controller,
              autofocus: true,
              maxLength: widget.maxLength,
              // Подсказка о длине и кнопка следят за полем.
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                labelText: widget.label,
                hintText: widget.hint,
                helperText: reasonLengthHint(text, widget.minLength),
                helperStyle: const TextStyle(color: AppColors.amber),
                isDense: true,
              ),
            ),
            if (widget.optionLabel != null)
              CheckboxListTile(
                key: const Key('reason-dialog-option'),
                value: _option,
                onChanged: (v) => setState(() => _option = v ?? false),
                title: Text(
                  widget.optionLabel!,
                  style: const TextStyle(fontSize: 13),
                ),
                controlAffinity: ListTileControlAffinity.leading,
                contentPadding: EdgeInsets.zero,
                dense: true,
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        // Без причины нужной длины подтвердить нельзя.
        FilledButton(
          key: const Key('reason-dialog-confirm'),
          onPressed: enough
              ? () => Navigator.of(
                  context,
                ).pop((reason: text.trim(), option: _option))
              : null,
          child: Text(widget.confirmText),
        ),
      ],
    );
  }
}
