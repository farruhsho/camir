import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/storage/ui_prefs.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/widgets/cadmir_logo.dart';
import '../../desktop/desktop_install.dart';
import '../application/auth_controller.dart';
import 'password_reset_dialog.dart';
import '../../../core/utils/unconfirmed_money.dart';

/// Экран входа «Цадмир». Только вход по email + паролю — аккаунты создаёт
/// владелец платформы через «Сотрудники»/«Клиники»; саморегистрации и
/// тестовых кнопок быстрого входа нет (продакшен).
///
/// «Забыли пароль?» — письмо со ссылкой для нового пароля
/// ([showPasswordResetDialog]). Раньше сброса не было вовсе, и забытый
/// пароль означал новую учётную запись от владельца платформы.
class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _emailFocus = FocusNode();
  final _passwordFocus = FocusNode();
  final _formKey = GlobalKey<FormState>();
  bool _loading = false;
  bool _obscurePassword = true;
  bool _remember = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _prefillRememberedEmail();
  }

  /// Restores the last remembered email (if «Запомнить логин» was on) and
  /// jumps the cursor straight to the password — one field away from working.
  Future<void> _prefillRememberedEmail() async {
    final saved = await ref.read(uiPrefsProvider).readRememberedEmail();
    if (!mounted || saved == null || saved.isEmpty) return;
    if (_email.text.isNotEmpty) return; // user already started typing
    setState(() => _email.text = saved);
    _passwordFocus.requestFocus();
  }

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _emailFocus.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    // Captured before any await: on success the router disposes this screen.
    final prefs = ref.read(uiPrefsProvider);
    final auth = ref.read(authControllerProvider.notifier);
    final email = _email.text.trim();
    try {
      await auth.login(email, _password.text);
      // Persist (or clear) the remembered email only after a successful login.
      await prefs.writeRememberedEmail(_remember ? email : null);
      // Router redirect handles navigation on success.
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    // Почему сессия закрылась не по кнопке «Выйти» (ТЗ фазы 5, 5.2, 5.12):
    // доступ закрыт администратором, вход закончился в другой вкладке,
    // профиль не пускает. Раньше человека молча возвращало на вход, и он
    // шёл выяснять, что сломалось. Пока идёт новая попытка — не мешает.
    final exitReason = ref.watch(
      authControllerProvider.select((s) => s.exitReason),
    );
    // Неотправленные записи на этом компьютере (решение владельца
    // 07.12.2026): «Выйти» без связи их больше не стирает, а запоминает uid
    // — и этот экран говорит, что записи остались, что войти нужно снова при
    // связи и что вводить их повторно нельзя. Из запомненного на компьютере,
    // поэтому и после перезапуска; пропадает, когда очередь ушла. Видна и
    // во время ошибки входа: это не про попытку входа, а про данные.
    final unsentNote = ref.watch(unsentWritesNoteProvider).valueOrNull;
    // Денежные записи, которые сервер не подтвердил, — суммой и пациентом
    // (фаза 5г, ТЗ 5.12): сеанс мог закончиться посреди очереди. Из реестра
    // этой вкладки; после перезагрузки его нет — тогда говорит заметка выше.
    final money = UnconfirmedMoneyWrites.entries;
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Form(
                  key: _formKey,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const CadmirLogo(size: 56),
                      const SizedBox(height: 12),
                      Text(
                        'Цадмир',
                        textAlign: TextAlign.center,
                        style: textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.bold,
                          color: scheme.primary,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Гематологический центр',
                        textAlign: TextAlign.center,
                        style: textTheme.bodySmall,
                      ),
                      const SizedBox(height: 28),
                      if (exitReason != null && _error == null) ...[
                        Container(
                          key: const Key('login-exit-reason'),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: scheme.errorContainer,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            exitReason,
                            style: TextStyle(color: scheme.onErrorContainer),
                          ),
                        ),
                        const SizedBox(height: 16),
                      ],
                      if (unsentNote != null) ...[
                        Container(
                          key: const Key('login-unsent-writes'),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: scheme.tertiaryContainer,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            unsentNote,
                            style: TextStyle(color: scheme.onTertiaryContainer),
                          ),
                        ),
                        const SizedBox(height: 16),
                      ],
                      if (money.isNotEmpty) ...[
                        Container(
                          key: const Key('login-unconfirmed-money'),
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: scheme.errorContainer,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                kUnconfirmedMoneyTitle,
                                style: TextStyle(
                                  color: scheme.onErrorContainer,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              for (final e in money) ...[
                                const SizedBox(height: 6),
                                Text(
                                  unconfirmedMoneyLine(e),
                                  style: TextStyle(
                                    color: scheme.onErrorContainer,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(height: 16),
                      ],
                      TextFormField(
                        controller: _email,
                        focusNode: _emailFocus,
                        autofocus: true,
                        keyboardType: TextInputType.emailAddress,
                        textInputAction: TextInputAction.next,
                        onFieldSubmitted: (_) => _passwordFocus.requestFocus(),
                        decoration: const InputDecoration(
                          labelText: 'Email',
                          prefixIcon: Icon(Icons.person_outline),
                        ),
                        validator: (v) => (v == null || !v.contains('@'))
                            ? 'Введите email'
                            : null,
                      ),
                      const SizedBox(height: 16),
                      TextFormField(
                        controller: _password,
                        focusNode: _passwordFocus,
                        obscureText: _obscurePassword,
                        textInputAction: TextInputAction.done,
                        onFieldSubmitted: (_) => _submit(),
                        decoration: InputDecoration(
                          labelText: 'Пароль',
                          prefixIcon: const Icon(Icons.lock_outline),
                          suffixIcon: IconButton(
                            tooltip: _obscurePassword
                                ? 'Показать пароль'
                                : 'Скрыть пароль',
                            icon: Icon(
                              _obscurePassword
                                  ? Icons.visibility_outlined
                                  : Icons.visibility_off_outlined,
                            ),
                            onPressed: () => setState(
                              () => _obscurePassword = !_obscurePassword,
                            ),
                          ),
                        ),
                        validator: (v) =>
                            (v == null || v.isEmpty) ? 'Введите пароль' : null,
                      ),
                      const SizedBox(height: 8),
                      CheckboxListTile(
                        value: _remember,
                        onChanged: _loading
                            ? null
                            : (v) => setState(() => _remember = v ?? true),
                        title: const Text('Запомнить логин'),
                        controlAffinity: ListTileControlAffinity.leading,
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                      ),
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton(
                          key: const Key('forgot-password'),
                          onPressed: _loading
                              ? null
                              : () => showPasswordResetDialog(
                                  context,
                                  initialEmail: _email.text,
                                ),
                          child: const Text('Забыли пароль?'),
                        ),
                      ),
                      if (_error != null) ...[
                        const SizedBox(height: 16),
                        Text(_error!, style: TextStyle(color: scheme.error)),
                      ],
                      const SizedBox(height: 16),
                      FilledButton(
                        onPressed: _loading ? null : _submit,
                        child: _loading
                            ? const SizedBox(
                                height: 22,
                                width: 22,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Text('Войти'),
                      ),
                      // «Цадмир на рабочем столе»: видна только в браузере
                      // на Windows, пока программа открыта вкладкой.
                      const DesktopInstallLink(),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
