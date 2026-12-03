import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/auth_repository.dart';
import '../domain/password_reset.dart';

/// Открывает «Сброс пароля» с адресом [initialEmail] из поля входа.
Future<void> showPasswordResetDialog(
  BuildContext context, {
  String initialEmail = '',
}) => showDialog<void>(
  context: context,
  builder: (_) => PasswordResetDialog(initialEmail: initialEmail),
);

/// Диалог «Забыли пароль?»: адрес → письмо со ссылкой для нового пароля.
///
/// Ответ сервера показывается словами и НЕ выдаёт, есть ли такой сотрудник
/// (см. `password_reset.dart`). Репозиторий читается только по нажатию
/// «Отправить письмо», а не при построении: экран входа и этот диалог не
/// создают FirebaseAuth, пока человек ничего не отправляет.
class PasswordResetDialog extends ConsumerStatefulWidget {
  const PasswordResetDialog({super.key, this.initialEmail = ''});

  final String initialEmail;

  @override
  ConsumerState<PasswordResetDialog> createState() =>
      _PasswordResetDialogState();
}

class _PasswordResetDialogState extends ConsumerState<PasswordResetDialog> {
  late final TextEditingController _email = TextEditingController(
    text: widget.initialEmail.trim(),
  );
  final _formKey = GlobalKey<FormState>();
  bool _sending = false;
  PasswordResetResult? _result;

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_sending) return; // второе нажатие не шлёт второе письмо
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _sending = true;
      _result = null;
    });
    final result = await ref
        .read(authRepositoryProvider)
        .requestPasswordReset(_email.text);
    if (!mounted) return;
    setState(() {
      _sending = false;
      _result = result;
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final result = _result;
    final sent = result?.sent ?? false;
    return AlertDialog(
      title: const Text('Сброс пароля'),
      content: SizedBox(
        width: 380,
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Введите e-mail, с которым входите в «Цадмир». На него придёт '
                'письмо со ссылкой, по которой можно задать новый пароль.',
              ),
              const SizedBox(height: 16),
              TextFormField(
                key: const Key('password-reset-email'),
                controller: _email,
                autofocus: true,
                enabled: !_sending && !sent,
                keyboardType: TextInputType.emailAddress,
                textInputAction: TextInputAction.send,
                onFieldSubmitted: (_) => _send(),
                decoration: const InputDecoration(
                  labelText: 'Email',
                  prefixIcon: Icon(Icons.mail_outline),
                ),
                validator: validateResetEmail,
              ),
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.info_outline, size: 18, color: scheme.outline),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      kPasswordResetMailboxNote,
                      key: const Key('password-reset-mailbox-note'),
                      style: textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
              if (result != null) ...[
                const SizedBox(height: 16),
                Text(
                  result.message,
                  key: const Key('password-reset-result'),
                  style: TextStyle(color: sent ? scheme.primary : scheme.error),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        if (sent)
          FilledButton(
            key: const Key('password-reset-done'),
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Готово'),
          )
        else ...[
          TextButton(
            onPressed: _sending ? null : () => Navigator.of(context).pop(),
            child: const Text('Отмена'),
          ),
          FilledButton(
            key: const Key('password-reset-send'),
            onPressed: _sending ? null : _send,
            child: _sending
                ? const SizedBox(
                    height: 20,
                    width: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('Отправить письмо'),
          ),
        ],
      ],
    );
  }
}
