import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/patients/data/patients_repository.dart';
import '../../features/patients/domain/patient.dart';
import '../theme/app_colors.dart';
import 'koz_widgets.dart';

/// Единый переиспользуемый выбор пациента из картотеки — «поиск перед созданием».
///
/// Открывает модальный диалог, который ищет по коллекции `patients`
/// (`patientsRepository.list(q, limit: 8)`) с дебаунсом 350 мс по ФИО / № карты
/// / телефону и возвращает выбранного [Patient] либо `null`, если пользователь
/// закрыл окно без выбора.
///
/// Пример:
/// ```dart
/// final p = await pickPatient(context);
/// if (p != null) { /* подставить ФИО, дату рождения, телефон */ }
/// ```
Future<Patient?> pickPatient(BuildContext context) {
  return showDialog<Patient>(
    context: context,
    builder: (_) => const _PatientSearchDialog(),
  );
}

class _PatientSearchDialog extends ConsumerStatefulWidget {
  const _PatientSearchDialog();

  @override
  ConsumerState<_PatientSearchDialog> createState() =>
      _PatientSearchDialogState();
}

class _PatientSearchDialogState extends ConsumerState<_PatientSearchDialog> {
  final _q = TextEditingController();
  List<Patient> _results = const <Patient>[];
  bool _loading = false;
  bool _searched = false;
  Timer? _debounce;

  @override
  void dispose() {
    _debounce?.cancel();
    _q.dispose();
    super.dispose();
  }

  // Дебаунс: поиск бьёт по картотеке широким запросом, поэтому не на каждый
  // символ, а через 350 мс после остановки ввода.
  void _onChanged(String q) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () => _search(q));
  }

  Future<void> _search(String q) async {
    final needle = q.trim();
    if (needle.isEmpty) {
      setState(() {
        _results = const <Patient>[];
        _searched = false;
        _loading = false;
      });
      return;
    }
    setState(() => _loading = true);
    try {
      // Серверный поиск по индексу префиксов: находит по ВСЕЙ картотеке
      // независимо от возраста карты. Прежний `list()` тянул последние 2000
      // карт и молча резал совпадения до восьми.
      final res = await ref
          .read(patientsRepositoryProvider)
          .search(query: needle, limit: 8);
      if (mounted) {
        setState(() {
          _results = res.items;
          _truncated = res.truncated;
          _tooShort = res.tooShort;
          _scanIncomplete = res.scanIncomplete;
          _searched = true;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _results = const <Patient>[];
          _truncated = false;
          _tooShort = false;
          _scanIncomplete = false;
          _searched = true;
        });
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// Совпадений больше, чем показано.
  bool _truncated = false;

  /// Запрос короче минимума — это НЕ «не найдено».
  bool _tooShort = false;

  /// Проверены не все однофамильцы — совпадение могло остаться за границей
  /// выгрузки. Пустой список при этом НЕ означает «такого пациента нет».
  bool _scanIncomplete = false;

  /// Пояснение под списком. Показывается ТОЛЬКО когда есть что сказать: если
  /// печатать его всегда, его перестанут читать ровно к тому моменту, когда
  /// оно станет важным.
  Widget _notice() {
    if (_tooShort) {
      return const Padding(
        padding: EdgeInsets.only(top: 8),
        child: Text(
          'Введите не менее двух символов.',
          style: TextStyle(fontSize: 12, color: AppColors.sub),
        ),
      );
    }
    // Идёт ПЕРВЫМ: «искали не везде» важнее, чем «показали не всё», и
    // особенно когда список пуст — иначе пустой список читается как «такого
    // пациента в клинике нет», и заводится дубль карты.
    if (_scanIncomplete) {
      return const Padding(
        padding: EdgeInsets.only(top: 8),
        child: Text(
          'Однофамильцев слишком много — проверены не все. Этот список '
          'неполный: добавьте отчество или последние цифры телефона.',
          style: TextStyle(
            fontSize: 12,
            color: AppColors.red,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
    }
    if (_truncated) {
      return const Padding(
        padding: EdgeInsets.only(top: 8),
        child: Text(
          'Показаны первые 8 — совпадений больше. Уточните фамилию, добавьте '
          'имя или введите последние цифры телефона.',
          style: TextStyle(fontSize: 12, color: AppColors.amber),
        ),
      );
    }
    return const SizedBox.shrink();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Найти пациента'),
      content: SizedBox(
        width: 380,
        height: 380,
        child: Column(
          children: [
            TextField(
              controller: _q,
              autofocus: true,
              textInputAction: TextInputAction.search,
              decoration: const InputDecoration(
                labelText: 'ФИО / № карты / телефон',
                isDense: true,
                prefixIcon: Icon(Icons.search),
              ),
              onChanged: _onChanged,
              onSubmitted: _search,
            ),
            const SizedBox(height: 8),
            Expanded(child: _body()),
            _notice(),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }

  Widget _body() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_results.isEmpty) {
      return Center(
        child: Text(
          // «Ничего не найдено» — утверждение о картотеке. Право его сделать
          // есть только тогда, когда картотека действительно просмотрена.
          !_searched
              ? 'Введите запрос для поиска'
              : _scanIncomplete
              ? 'Среди проверенных совпадений нет — но проверены не все'
              : 'Ничего не найдено',
          textAlign: TextAlign.center,
          style: const TextStyle(color: AppColors.sub),
        ),
      );
    }
    return ListView.separated(
      itemCount: _results.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (_, i) {
        final p = _results[i];
        final sub = <String>[
          '№ ${p.mrn}',
          if (p.birthDisplay.isNotEmpty) p.birthDisplay,
          if (p.phone != null && p.phone!.isNotEmpty) p.phone!,
        ].join('  ·  ');
        return ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          leading: InitialsAvatar(p.initials, size: 34),
          title: Text(p.fullName),
          subtitle: Text(sub),
          onTap: () => Navigator.pop(context, p),
        );
      },
    );
  }
}
