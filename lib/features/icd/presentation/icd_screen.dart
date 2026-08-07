import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../auth/application/auth_controller.dart';
import '../data/icd_repository.dart';
import '../domain/icd_code.dart';

/// Справочник МКБ-10 клиники.
///
/// Устроен как остальные каталоги («Виды анализов», «Референсы фиброскана»):
/// список + добавление + мягкое отключение. Удаления нет намеренно — код,
/// проставленный в картах, нельзя стереть из справочника, не осиротив диагнозы;
/// вместо этого код отключается и перестаёт предлагаться при выборе.
class IcdScreen extends ConsumerStatefulWidget {
  const IcdScreen({super.key});

  @override
  ConsumerState<IcdScreen> createState() => _IcdScreenState();
}

class _IcdScreenState extends ConsumerState<IcdScreen> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authControllerProvider).user;
    final canManage = user?.can('catalog.manage') ?? false;
    final codes = ref.watch(icdCodesProvider);

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('Справочник МКБ-10'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: () => ref.invalidate(icdCodesProvider),
          ),
        ],
      ),
      floatingActionButton: canManage
          ? FloatingActionButton.extended(
              onPressed: _busy ? null : _add,
              icon: const Icon(Icons.add),
              label: const Text('Добавить код'),
            )
          : null,
      body: SafeArea(
        child: AsyncValueWidget<List<IcdCode>>(
          value: codes,
          onRetry: () => ref.invalidate(icdCodesProvider),
          builder: (items) {
            if (items.isEmpty) {
              return _empty(canManage);
            }
            // Группируем по главам: врач ищет «вирусные гепатиты», а не
            // сканирует алфавитный список из тридцати кодов.
            final chapters = <String, List<IcdCode>>{};
            for (final c in items) {
              chapters.putIfAbsent(c.chapter ?? 'Прочее', () => []).add(c);
            }
            final names = chapters.keys.toList()..sort();

            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 820),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (canManage) ...[
                          _seedCard(items.length),
                          const SizedBox(height: 16),
                        ],
                        for (final name in names) ...[
                          Padding(
                            padding: const EdgeInsets.only(top: 8, bottom: 8),
                            child: Text(
                              name,
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                color: AppColors.ink,
                              ),
                            ),
                          ),
                          for (final c in chapters[name]!)
                            _tile(c, canManage: canManage),
                        ],
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _empty(bool canManage) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'Справочник пуст — диагноз в карте выбрать не из чего.',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.sub),
          ),
          if (canManage) ...[
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _busy ? null : _seed,
              icon: const Icon(Icons.playlist_add_check),
              label: const Text('Заполнить профильными кодами'),
            ),
          ],
        ],
      ),
    ),
  );

  Widget _seedCard(int total) => AppCard(
    child: Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Кодов в справочнике: $total',
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  color: AppColors.ink,
                ),
              ),
              const SizedBox(height: 2),
              const Text(
                'Профильный набор — гепатиты, болезни печени, ГЦК, обмен '
                'железа и меди. Повторное заполнение не создаёт дублей.',
                style: TextStyle(fontSize: 12, color: AppColors.sub),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        OutlinedButton(
          onPressed: _busy ? null : _seed,
          child: const Text('Дополнить'),
        ),
      ],
    ),
  );

  Widget _tile(IcdCode c, {required bool canManage}) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: AppCard(
      padding: const EdgeInsets.all(12),
      onTap: canManage ? () => _edit(c) : null,
      child: Row(
        children: [
          SizedBox(
            width: 70,
            child: Text(
              c.code,
              style: TextStyle(
                fontWeight: FontWeight.w700,
                color: c.active ? AppColors.tealDark : AppColors.sub,
              ),
            ),
          ),
          Expanded(
            child: Text(
              c.title,
              style: TextStyle(
                fontSize: 13,
                color: c.active ? AppColors.ink : AppColors.sub,
              ),
            ),
          ),
          if (!c.active) const Pill(label: 'отключён'),
          if (canManage)
            Switch(
              value: c.active,
              onChanged: _busy ? null : (v) => _toggle(c, v),
            ),
        ],
      ),
    ),
  );

  Future<void> _run(Future<void> Function() action, String okMessage) async {
    setState(() => _busy = true);
    try {
      await action();
      ref.invalidate(icdCodesProvider);
      ref.invalidate(activeIcdCodesProvider);
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(okMessage)));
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
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _seed() async {
    var added = 0;
    await _run(() async {
      added = await ref.read(icdRepositoryProvider).seedProfile();
    }, 'Добавлено кодов: $added');
  }

  Future<void> _toggle(IcdCode c, bool active) => _run(
    () => ref.read(icdRepositoryProvider).update(c.id, active: active),
    active ? 'Код включён' : 'Код отключён',
  );

  Future<void> _add() async {
    final result = await showDialog<_IcdDraft>(
      context: context,
      builder: (_) => const _IcdDialog(),
    );
    if (result == null) return;
    await _run(
      () => ref
          .read(icdRepositoryProvider)
          .add(code: result.code, title: result.title, chapter: result.chapter),
      'Код добавлен',
    );
  }

  Future<void> _edit(IcdCode c) async {
    final result = await showDialog<_IcdDraft>(
      context: context,
      builder: (_) => _IcdDialog(initial: c),
    );
    if (result == null) return;
    await _run(
      () => ref
          .read(icdRepositoryProvider)
          .update(
            c.id,
            code: result.code,
            title: result.title,
            chapter: result.chapter,
          ),
      'Код изменён',
    );
  }
}

class _IcdDraft {
  const _IcdDraft(this.code, this.title, this.chapter);
  final String code;
  final String title;
  final String chapter;
}

class _IcdDialog extends StatefulWidget {
  const _IcdDialog({this.initial});

  final IcdCode? initial;

  @override
  State<_IcdDialog> createState() => _IcdDialogState();
}

class _IcdDialogState extends State<_IcdDialog> {
  final _formKey = GlobalKey<FormState>();
  late final _code = TextEditingController(text: widget.initial?.code ?? '');
  late final _title = TextEditingController(text: widget.initial?.title ?? '');
  late final _chapter = TextEditingController(
    text: widget.initial?.chapter ?? '',
  );

  @override
  void dispose() {
    _code.dispose();
    _title.dispose();
    _chapter.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.initial == null ? 'Новый код' : 'Правка кода'),
      content: SizedBox(
        width: 380,
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextFormField(
                controller: _code,
                autofocus: true,
                textCapitalization: TextCapitalization.characters,
                decoration: const InputDecoration(
                  labelText: 'Код МКБ-10',
                  hintText: 'B18.2',
                ),
                validator: (v) {
                  final t = (v ?? '').trim().toUpperCase();
                  if (t.isEmpty) return 'Обязательное поле';
                  // Формат буква + две цифры (+ .цифра): опечатка в коде
                  // ломает когортный подсчёт молча, поэтому проверяем сразу.
                  return RegExp(r'^[A-Z]\d{2}(\.\d)?$').hasMatch(t)
                      ? null
                      : 'Формат: B18 или B18.2';
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _title,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(labelText: 'Название'),
                validator: (v) =>
                    (v ?? '').trim().isEmpty ? 'Обязательное поле' : null,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _chapter,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                  labelText: 'Группа',
                  hintText: 'Вирусные гепатиты',
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: () {
            if (!_formKey.currentState!.validate()) return;
            Navigator.pop(
              context,
              _IcdDraft(
                _code.text.trim().toUpperCase(),
                _title.text.trim(),
                _chapter.text.trim(),
              ),
            );
          },
          child: const Text('Сохранить'),
        ),
      ],
    );
  }
}
