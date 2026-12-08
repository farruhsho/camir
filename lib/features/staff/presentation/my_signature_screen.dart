import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/widgets/facsimile_picker.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../auth/application/auth_controller.dart';
import '../../auth/data/auth_repository.dart';
import '../../auth/domain/staff_profile.dart';
import '../data/staff_repository.dart';
import '../domain/staff_member.dart';
import 'staff_card_extras.dart'
    show LoginHistoryBlock, editStaffPhoto, myLoginHistoryProvider;
import 'staff_sessions.dart';

/// «Моя подпись» — реквизиты СОБСТВЕННОГО профиля для печатных бланков.
///
/// Отдельный экран, доступный любому вошедшему, а не пункт в «Сотрудниках»:
/// «Сотрудники» видит только супер-админ, а подпись за врача не ставит никто.
/// Правила Firestore разрешают сотруднику менять у себя ровно два поля —
/// факсимиле и должность, — поэтому этот экран не даёт обойти ролевую модель.
class MySignatureScreen extends ConsumerStatefulWidget {
  const MySignatureScreen({super.key});

  @override
  ConsumerState<MySignatureScreen> createState() => _MySignatureScreenState();
}

class _MySignatureScreenState extends ConsumerState<MySignatureScreen> {
  String? _signature;
  late final TextEditingController _position;
  bool _loaded = false;
  bool _saving = false;

  // Сведения о текущем входе (ТЗ фазы 5, 5.2, проверка V1).
  bool _signInLoading = true;
  int? _signInSec;
  String? _signInError;

  @override
  void initState() {
    super.initState();
    _position = TextEditingController();
    _loadSignIn(refresh: false);
  }

  /// Время текущего входа из токена; [refresh] — сначала обновить токен.
  ///
  /// ЗАЧЕМ НА ЭТОМ ЭКРАНЕ. «Завершить все сеансы» (подэтап 5г) опирается на
  /// время входа, которое видят правила. Меняется ли оно у старого сеанса,
  /// когда тот же человек входит на другом компьютере, эмулятор не
  /// показывает — это проверяет владелец на проде (проверка V1, ТЗ раздел
  /// 6): строка здесь, вход на втором компьютере, «Обновить сведения о
  /// входе» здесь же. Экран открыт любому вошедшему и ничего не пишет.
  Future<void> _loadSignIn({required bool refresh}) async {
    // Из initState состояние уже «читаю» (setState там нельзя); кнопка
    // обновления во время чтения выключена.
    if (!_signInLoading) {
      setState(() {
        _signInLoading = true;
        _signInError = null;
      });
    }
    try {
      final sec = await ref
          .read(authRepositoryProvider)
          .currentAuthTimeSec(refresh: refresh);
      if (!mounted) return;
      setState(() {
        _signInSec = sec;
        _signInLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _signInSec = null;
        _signInError = friendlyError(e);
        _signInLoading = false;
      });
    }
  }

  /// Строка «Текущий вход: …». Нет времени — так и сказано, без даты-заглушки.
  String _signInLine() {
    if (_signInLoading) return 'Текущий вход: читаю сведения о входе…';
    final err = _signInError;
    if (err != null) return 'Текущий вход: не удалось прочитать ($err)';
    final sec = _signInSec;
    if (sec == null) {
      return 'Текущий вход: время неизвестно — в сведениях о входе его нет';
    }
    return 'Текущий вход: ${formatAuthTime(sec)}';
  }

  @override
  void dispose() {
    _position.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authControllerProvider).user;
    // Инициализируем один раз: иначе перерисовка после сохранения затирала бы
    // то, что пользователь успел ввести.
    if (!_loaded && user != null) {
      _signature = user.signaturePng;
      _position.text = user.position ?? '';
      _loaded = true;
    }

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(title: const Text('Моя подпись')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 620),
                child: AppCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text(
                        'Эти реквизиты печатаются на бланках, которые пациент '
                        'уносит с собой: результат анализа и заключение '
                        'эластометрии.',
                        style: TextStyle(fontSize: 13, color: AppColors.sub),
                      ),
                      const SizedBox(height: 16),
                      TextField(
                        controller: _position,
                        textCapitalization: TextCapitalization.sentences,
                        decoration: const InputDecoration(
                          labelText: 'Должность для бланка',
                          hintText: 'врач-гепатолог',
                        ),
                      ),
                      const SizedBox(height: 16),
                      FacsimilePicker(
                        label: 'Факсимиле подписи',
                        hint:
                            'PNG на прозрачном фоне, примерно 600×200. Если не '
                            'загружено — на бланке печатается линия для подписи '
                            'от руки.',
                        value: _signature,
                        onChanged: (v) => setState(() => _signature = v),
                      ),
                      const SizedBox(height: 16),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: AppColors.amberBg,
                          borderRadius: BorderRadius.circular(AppColors.rField),
                        ),
                        child: const Text(
                          'Факсимиле — это реквизит бумажного документа, а не '
                          'электронная подпись. Юридической силы ЭЦП оно не '
                          'даёт.',
                          style: TextStyle(
                            fontSize: 12,
                            color: AppColors.amber,
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      // Своё фото (фаза 5в): staff_media, видно в карточке
                      // сотрудника. Отдельным окном — сохраняется сразу.
                      Align(
                        alignment: Alignment.centerLeft,
                        child: OutlinedButton.icon(
                          icon: const Icon(Icons.portrait_outlined, size: 18),
                          label: const Text('Моё фото…'),
                          onPressed: user == null
                              ? null
                              : () => editStaffPhoto(
                                  context,
                                  ref,
                                  StaffMember(
                                    uid: user.id,
                                    email: user.email,
                                    fullName: user.fullName,
                                    role: '',
                                    clinicId:
                                        ClinicScope.homeClinic ??
                                        user.clinicId ??
                                        '',
                                  ),
                                ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      GradientButton(
                        label: _saving ? 'Сохранение…' : 'Сохранить',
                        icon: Icons.check,
                        onPressed: _saving ? null : _save,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 620),
                child: AppCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        _signInLine(),
                        key: const Key('sign-in-line'),
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          color: AppColors.ink,
                        ),
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        'Время входа в этом браузере по данным сервера входа. '
                        'Ничего не меняет и никуда не записывается.',
                        style: TextStyle(fontSize: 12, color: AppColors.sub),
                      ),
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: OutlinedButton.icon(
                          onPressed: _signInLoading
                              ? null
                              : () => _loadSignIn(refresh: true),
                          icon: const Icon(Icons.refresh, size: 18),
                          label: const Text('Обновить сведения о входе'),
                        ),
                      ),
                      // Фаза 5г (ТЗ 4.4, 5.7): своя метка — «на всех
                      // устройствах, включая это»; «только этот» вход
                      // оставить в живых своей меткой нельзя.
                      if (user != null) ...[
                        const SizedBox(height: 16),
                        const Text(
                          kActiveLoginsTitle,
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 12.5,
                            color: AppColors.sub,
                          ),
                        ),
                        const SizedBox(height: 4),
                        _MyActiveLogins(uid: user.id),
                        const SizedBox(height: 8),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: OutlinedButton.icon(
                            key: const Key('end-my-sessions'),
                            onPressed: () => endMySessionsFlow(context, ref),
                            icon: const Icon(Icons.logout, size: 18),
                            label: const Text(kEndMySessionsAction),
                          ),
                        ),
                      ],
                      // Свои входы (фаза 5в, ТЗ 5.7). Первая запись «вход»
                      // на проде — проверка V0 владельца (ТЗ раздел 6).
                      if (user != null) ...[
                        const SizedBox(height: 16),
                        const Text(
                          'Мои входы',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 12.5,
                            color: AppColors.sub,
                          ),
                        ),
                        const SizedBox(height: 4),
                        LoginHistoryBlock(
                          key: const Key('my-login-history'),
                          history: ref.watch(myLoginHistoryProvider(user.id)),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      await ref
          .read(staffRepositoryProvider)
          .setOwnSignature(
            // Пустая строка = очистить: у репозитория null означает
            // «не трогать поле».
            signaturePng: _signature ?? '',
            position: _position.text,
          );
      // Перечитываем профиль, чтобы печать сразу увидела новые реквизиты.
      await ref.read(authControllerProvider.notifier).refresh();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Реквизиты сохранены')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(friendlyError(e)),
            backgroundColor: AppColors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }
}

/// Свои «входы, которые ещё могут действовать» (5г): своя история входов,
/// своя метка — из живой подписки на свой профиль, срок — своей клиники.
class _MyActiveLogins extends ConsumerWidget {
  const _MyActiveLogins({required this.uid});

  final String uid;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final event = ref.watch(ownStaffProvider).valueOrNull;
    final data = event is OwnProfileSnapshot && event.uid == uid
        ? event.data
        : null;
    final raw = data?['sessions_valid_after'];
    final home = ClinicScope.homeClinic ?? ClinicScope.current ?? '';
    return ActiveLoginsBlock(
      history: ref.watch(myLoginHistoryProvider(uid)),
      markSec: raw is num ? raw.toInt() : null,
      markBroken:
          (data?.containsKey('sessions_valid_after') ?? false) && raw is! num,
      maxHours: knownSessionMaxHours(ref, home),
      platformAdmin: data?['is_platform_admin'] == true,
    );
  }
}
