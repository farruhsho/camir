import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/widgets/facsimile_picker.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../auth/application/auth_controller.dart';
import '../data/staff_repository.dart';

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

  @override
  void initState() {
    super.initState();
    _position = TextEditingController();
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
