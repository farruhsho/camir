import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/patients/data/patients_repository.dart';
import '../../features/patients/domain/patient.dart';
import '../../features/patients/domain/patient_pin.dart';
import '../theme/app_colors.dart';
import '../utils/error_reporter.dart';
import 'koz_widgets.dart';

/// Единый переиспользуемый выбор пациента из картотеки — «поиск перед созданием».
///
/// Открывает модальный диалог, который ищет по коллекции `patients`
/// серверным поиском (`patientsRepository.search(query: q, limit: 8)`) с
/// дебаунсом 350 мс по ФИО / № карты / телефону / ПИН и возвращает выбранного
/// [Patient] либо `null`, если пользователь закрыл окно без выбора.
/// Enter при единственном найденном выбирает его.
///
/// Пример:
/// ```dart
/// final p = await pickPatient(context);
/// if (p != null) { /* подставить ФИО, дату рождения, телефон */ }
/// ```
Future<Patient?> pickPatient(BuildContext context) async {
  final pick = await showDialog<PatientPick>(
    context: context,
    builder: (_) => const _PatientSearchDialog(offerNew: false),
  );
  return pick?.patient;
}

/// Итог окна поиска: выбранная карта ЛИБО запрос, с которым заводить новую.
typedef PatientPick = ({Patient? patient, String? newQuery});

/// То же окно, но когда пациента действительно нет, предлагает «Новый
/// пациент» и возвращает введённый запрос.
///
/// ЗАЧЕМ. Раньше на «Ничего не найдено» оставалось только «Закрыть», и
/// фамилию, которую регистратор только что набрал, он набирал второй раз — уже
/// в форме. Кнопка появляется ТОЛЬКО когда искали везде и не нашли: при сбое
/// связи или неполной проверке однофамильцев она завела бы дубль карты.
Future<PatientPick?> pickPatientOrNew(BuildContext context) {
  return showDialog<PatientPick>(
    context: context,
    builder: (_) => const _PatientSearchDialog(offerNew: true),
  );
}

class _PatientSearchDialog extends ConsumerStatefulWidget {
  const _PatientSearchDialog({required this.offerNew});

  /// Показывать ли «Новый пациент» при честном «не найдено».
  final bool offerNew;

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
    // Перерисовка — чтобы «Новый пациент» погас сразу, как только текст
    // разошёлся с тем, что искали: иначе кнопка завела бы карту по запросу,
    // который ещё не проверен.
    if (widget.offerNew) setState(() {});
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () => _search(q));
  }

  Future<void> _search(String q) async {
    final needle = q.trim();
    // Номер запроса: ответы приходят не по порядку (дебаунс + Enter + сеть), и
    // запоздавший ответ на «Ив» не должен затереть свежий на «Иванов».
    final seq = ++_seq;
    if (needle.isEmpty) {
      setState(() {
        _results = const <Patient>[];
        _resultsFor = null;
        _searched = false;
        _failed = false;
        _offline = false;
        _mrnUnchecked = false;
        _byPin = false;
        _loading = false;
      });
      return;
    }
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      // Серверный поиск по индексу префиксов: находит по ВСЕЙ картотеке
      // независимо от возраста карты. Прежний `list()` тянул последние 2000
      // карт и молча резал совпадения до восьми.
      final res = await ref
          .read(patientsRepositoryProvider)
          .search(query: needle, limit: 8);
      if (mounted && seq == _seq) {
        setState(() {
          _results = res.items;
          _resultsFor = needle;
          _truncated = res.truncated;
          _tooShort = res.tooShort;
          _scanIncomplete = res.scanIncomplete;
          _offline = res.offline;
          _mrnUnchecked = res.mrnUnchecked;
          _byPin = res.byPin;
          _searched = true;
        });
      }
    } catch (e, st) {
      // Сбой — это НЕ «ничего не найдено». Раньше обе ситуации печатали одно
      // и то же, и регистратор при пропавшей связи уверенно заводил дубль
      // карты пациента, который в картотеке есть.
      unawaited(
        reportError(e, module: 'patients', operation: 'pick_search', stack: st),
      );
      if (mounted && seq == _seq) {
        setState(() {
          _results = const <Patient>[];
          _resultsFor = null;
          _truncated = false;
          _tooShort = false;
          _scanIncomplete = false;
          _offline = false;
          _mrnUnchecked = false;
          _byPin = false;
          _searched = true;
          _failed = true;
        });
      }
    } finally {
      if (mounted && seq == _seq) setState(() => _loading = false);
    }
  }

  /// Enter в поле поиска.
  ///
  /// Единственный найденный выбирается сразу — но только если список
  /// относится ИМЕННО к тексту в поле: пока дебаунс не отработал, на экране
  /// ещё ответ на прежний запрос, и Enter выбрал бы не того. При неполной
  /// проверке однофамильцев единственный показанный — не обязательно
  /// единственный подходящий, поэтому тогда Enter просто ищет заново.
  void _onSubmitted(String q) {
    final fresh =
        !_loading &&
        !_failed &&
        !_scanIncomplete &&
        _resultsFor != null &&
        _resultsFor == q.trim();
    if (fresh && _results.length == 1) {
      Navigator.pop(context, (patient: _results.first, newQuery: null));
      return;
    }
    _debounce?.cancel();
    _search(q);
  }

  /// Счётчик запросов — см. [_search].
  int _seq = 0;

  /// Для какого запроса получен текущий [_results] (`null` — ни для какого).
  String? _resultsFor;

  /// Последний поиск упал (нет связи, отказ сервера). Результата нет —
  /// и сказать «не найдено» права тоже нет.
  bool _failed = false;

  /// Совпадений больше, чем показано.
  bool _truncated = false;

  /// Запрос короче минимума — это НЕ «не найдено».
  bool _tooShort = false;

  /// Проверены не все однофамильцы — совпадение могло остаться за границей
  /// выгрузки. Пустой список при этом НЕ означает «такого пациента нет».
  bool _scanIncomplete = false;

  /// Ответил офлайн-кэш устройства, а не сервер (всегда вместе с
  /// [_scanIncomplete]). Хранится отдельно, чтобы назвать причину: РАНЬШЕ
  /// окно без связи писало «однофамильцев слишком много — добавьте
  /// отчество», регистратор уточнял запрос, и это не помогало ничем.
  bool _offline = false;

  /// Точный поиск по номеру карты не выполнился (всегда вместе с
  /// [_scanIncomplete]) — помогает повтор, а не уточнение ФИО.
  bool _mrnUnchecked = false;

  /// Искали ТОЧНО по ПИН (14 цифр): только среди карт, где ПИН записан.
  /// Пустой ответ здесь — не «пациента нет»: у многих карт ПИН не вписан,
  /// и по ФИО или телефону тот же человек может найтись.
  bool _byPin = false;

  /// Честное «не найдено»: искали по всей картотеке ИМЕННО то, что сейчас в
  /// поле, и ничего нет. Только тогда можно предлагать новую карту.
  /// Именно `== 0`, а не «не больше нуля»: `null` (подсчёт идёт или не
  /// удался) — это незнание, и кнопку оно не открывает.
  ///
  /// Не после поиска по ПИН ([_byPin]) и не по ПИН с ошибкой в длине: там
  /// искали в одном поле, а не по картотеке, и «новый пациент» по такому
  /// «не найдено» завёл бы дубль карты, у которой ПИН просто не вписан.
  bool get _canOfferNew =>
      widget.offerNew &&
      _unindexed == 0 &&
      _searched &&
      !_loading &&
      !_failed &&
      !_tooShort &&
      !_scanIncomplete &&
      !_byPin &&
      !pinLooksPartial(_resultsFor ?? '') &&
      _results.isEmpty &&
      _resultsFor != null &&
      _resultsFor == _q.text.trim();

  /// Сколько карт картотеки ещё вне поискового индекса (`null` — неизвестно:
  /// подсчёт ещё идёт или не удался). Такие карты серверный поиск не находит,
  /// поэтому пока они есть, пустой список не означает «пациента нет».
  int? get _unindexed => ref.watch(unindexedCountProvider).valueOrNull;

  /// Подсчёт [_unindexed] ещё идёт — выводов о полноте пока не делаем ни в
  /// какую сторону.
  bool get _indexCheckPending {
    final s = ref.watch(unindexedCountProvider);
    return s.valueOrNull == null && s.isLoading && !s.hasError;
  }

  /// Подсчёт [_unindexed] НЕ удался: без связи агрегатный `count()` не
  /// работает (офлайн-кэш его не обслуживает, хотя сам поиск из кэша
  /// отвечает «пусто» без ошибки), отказ правил, квота. Раньше это читалось
  /// как ноль, и окно писало «Ничего не найдено», не зная, видит ли поиск
  /// всю картотеку.
  bool get _indexCheckFailed => _unindexed == null && !_indexCheckPending;

  /// Пояснение под списком. Показывается ТОЛЬКО когда есть что сказать: если
  /// печатать его всегда, его перестанут читать ровно к тому моменту, когда
  /// оно станет важным.
  Widget _notice() {
    // Короткий запрос и сбой поиска объясняет сам список (см. [_body]):
    // повторять то же под ним — шум.
    if (_tooShort || _failed) return const SizedBox.shrink();
    // Без связи — раньше всего остального: ответил кэш устройства, и любое
    // другое объяснение (индекс, однофамильцы) назвало бы не ту причину и не
    // то действие. Помогает только связь. Пустой список говорит это сам
    // (см. [_emptyText]).
    if (_offline) {
      if (_results.isEmpty) return const SizedBox.shrink();
      return const Padding(
        padding: EdgeInsets.only(top: 8),
        child: Text(
          'Нет связи с сервером — показаны только карты, сохранённые на этом '
          'устройстве. Остальные появятся, когда связь вернётся.',
          style: TextStyle(
            fontSize: 12,
            color: AppColors.red,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
    }
    final unindexed = _unindexed;
    if (unindexed != null && unindexed > 0) {
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(
          'Ещё $unindexed карт не в поисковом индексе — поиск их пока не '
          'находит. Индекс достраивается сам, когда в программу входит '
          'регистратор.',
          style: const TextStyle(
            fontSize: 12,
            color: AppColors.red,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
    }
    // Идёт ПЕРВЫМ: «искали не везде» важнее, чем «показали не всё», и
    // особенно когда список пуст — иначе пустой список читается как «такого
    // пациента в клинике нет», и заводится дубль карты.
    // Причину называем точно, как и экран «Пациенты»: при сбое поиска по
    // номеру карты совет «добавьте отчество» не поможет. Пустой список при
    // этом сбое объясняет себя сам (см. [_emptyText]).
    if (_scanIncomplete) {
      if (_mrnUnchecked && _results.isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Text(
          _mrnUnchecked
              ? 'Поиск по номеру карты не выполнился — список может быть '
                    'неполным. Повторите поиск.'
              : 'Однофамильцев слишком много — проверены не все. Этот список '
                    'неполный: добавьте отчество или последние цифры телефона.',
          style: const TextStyle(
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
    // Подсчёт не удался, а список не пуст: показанные карты настоящие, но
    // совпадение среди непроиндексированных могло остаться за кадром.
    // Пустой список объясняет это сам (см. [_emptyText]).
    if (_indexCheckFailed && _results.isNotEmpty) {
      return const Padding(
        padding: EdgeInsets.only(top: 8),
        child: Text(
          'Не удалось проверить, все ли карты видны поиску, — список может '
          'быть неполным.',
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
                labelText: 'ФИО / № карты / телефон / ПИН',
                isDense: true,
                prefixIcon: Icon(Icons.search),
              ),
              onChanged: _onChanged,
              onSubmitted: _onSubmitted,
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
        if (_canOfferNew)
          FilledButton.icon(
            onPressed: () => Navigator.pop(context, (
              patient: null,
              newQuery: _q.text.trim(),
            )),
            icon: const Icon(Icons.person_add_alt_1, size: 18),
            label: const Text('Новый пациент'),
          ),
      ],
    );
  }

  Widget _body() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_failed) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Поиск не выполнен — нет связи. '
              'Это не значит, что пациента нет.',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: AppColors.red,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () => _search(_q.text),
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('Повторить'),
            ),
          ],
        ),
      );
    }
    if (_results.isEmpty) {
      final checkFailed =
          _searched && !_tooShort && !_scanIncomplete && _indexCheckFailed;
      // Без связи и при сбое поиска по номеру помогает повтор поиска, а не
      // уточнение запроса — кнопка та же, что при упавшем поиске.
      final canRetry = _searched && (_offline || _mrnUnchecked);
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _emptyText(),
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.sub),
            ),
            // Без повтора окно застревало бы на «проверить не удалось» до
            // закрытия, даже когда связь уже вернулась.
            if (checkFailed) ...[
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () => ref.invalidate(unindexedCountProvider),
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('Проверить снова'),
              ),
            ],
            if (canRetry) ...[
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () => _search(_q.text),
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('Повторить'),
              ),
            ],
          ],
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
          onTap: () => Navigator.pop(context, (patient: p, newQuery: null)),
        );
      },
    );
  }

  /// Текст пустого списка.
  ///
  /// «Ничего не найдено» — утверждение о картотеке. Право его сделать есть
  /// только тогда, когда картотека действительно просмотрена. Короткий запрос
  /// не искали вовсе — раньше он тоже давал «Ничего не найдено» в середине
  /// окна. А `(_unindexed ?? 0) > 0` превращал незнание о непроиндексированных
  /// картах в «их нет»: без связи окно писало «Ничего не найдено», хотя
  /// полноту поиска никто не проверил.
  String _emptyText() {
    if (!_searched) return 'Введите запрос для поиска';
    if (_tooShort) return 'Введите не менее двух символов';
    // Причина неполноты — раньше общей фразы «проверены не все»: без связи
    // проверены лишь карты этого устройства, и уточнение запроса тут не
    // поможет.
    if (_offline) {
      return 'Нет связи с сервером — среди карт на этом устройстве совпадений '
          'нет, картотека не проверена';
    }
    if (_mrnUnchecked) {
      return 'Совпадений по ФИО и телефону нет, а поиск по номеру карты не '
          'выполнился — повторите поиск';
    }
    // По ПИН искали в ОДНОМ поле — среди карт, где он вписан. Сказать
    // «ничего не найдено» значило бы утверждать о картотеке то, чего не
    // проверяли (так же говорит экран «Пациенты»).
    if (_byPin) {
      return 'Карты с этим ПИН нет. ПИН записан не во всех картах — поищите '
          'ещё по ФИО или телефону';
    }
    if (pinLooksPartial(_resultsFor ?? '')) {
      return 'Похоже на ПИН с ошибкой в длине — ПИН ищется целиком, '
          '14 цифр. Проверьте номер или ищите по ФИО';
    }
    final unindexed = _unindexed;
    if (_scanIncomplete || (unindexed != null && unindexed > 0)) {
      return 'Среди проверенных совпадений нет — но проверены не все';
    }
    if (unindexed == null) {
      // Пока считается — коротко и без вывода; упало — так и сказать.
      return _indexCheckPending
          ? 'Совпадений нет — проверяем полноту поиска…'
          : 'Среди проверенных совпадений нет — но проверить полноту поиска '
                'не удалось';
    }
    return 'Ничего не найдено';
  }
}
