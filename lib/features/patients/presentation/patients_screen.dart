import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/input_formatters.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/detail_sheet.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../analyses/data/analyses_repository.dart';
import '../../analyses/domain/analysis_record.dart';
import '../../attachments/presentation/attachments_card.dart';
import '../../messaging/domain/patient_message.dart';
import '../../therapy/presentation/courses_card.dart';
import '../../messaging/presentation/send_message_dialog.dart';
import '../../analyses/domain/trend.dart';
import '../../auth/application/auth_controller.dart';
import '../../encounters/data/encounters_repository.dart';
import '../../encounters/domain/encounter.dart';
import '../../encounters/presentation/encounter_screen.dart';
import '../../fibroscan/data/fibroscan_repository.dart';
import '../../fibroscan/domain/fibroscan_record.dart';
import '../../icd/data/icd_repository.dart';
import '../../therapy/data/courses_repository.dart';
import '../domain/cohort.dart';
import '../../icd/domain/icd_code.dart';
import '../data/patients_repository.dart';
import '../domain/patient.dart';
import 'birth_date_field.dart';
import 'patient_trend_card.dart';

/// Текущий поисковый запрос по картотеке (дебаунсится экраном).
final patientsQueryProvider = StateProvider.autoDispose<String>((ref) => '');

/// Список пациентов под текущий запрос (свежие сверху).
final patientsListProvider = FutureProvider.autoDispose<List<Patient>>((
  ref,
) async {
  final q = ref.watch(patientsQueryProvider);
  final page = await ref
      .watch(patientsRepositoryProvider)
      .list(q: q, limit: 300);
  return page.items;
});

/// Сколько карт ещё не попало в поисковый индекс.
///
/// Сторож против НОВОЙ тихой лжи: после перехода на серверный поиск старые
/// карты перестают находиться, и без этой плашки поиск выглядел бы полным,
/// будучи слепым к части картотеки.
final unindexedCountProvider = FutureProvider.autoDispose<int?>(
  (ref) => ref.watch(patientsRepositoryProvider).unindexedCount(),
);

/// Когортный регистр: серверные счётчики по нозологиям.
///
/// Считается агрегациями, а не длиной загруженного списка: «12 среди первых
/// трёхсот», выданное за «12 всего», — это цифра, на которую потом ссылаются.
final cohortsProvider = FutureProvider.autoDispose<List<CohortLine>>((
  ref,
) async {
  final codes = await ref.watch(activeIcdCodesProvider.future);
  if (codes.isEmpty) return const <CohortLine>[];

  final byIcd = await ref
      .watch(patientsRepositoryProvider)
      .countByIcd(codes.map((c) => c.code).toList());

  // Курсы — необязательный разрез: без них регистр показывает размеры когорт,
  // а колонка «на терапии» честно молчит вместо того, чтобы показать ноль.
  Map<String, int>? courses;
  try {
    courses = await ref.watch(coursesRepositoryProvider).activeCountByIcd();
  } catch (e) {
    debugPrint('cohorts: курсы недоступны: $e');
  }

  return buildCohorts(
    patientsByIcd: byIcd,
    activeCoursesByIcd: courses,
    titleOf: (code) {
      final m = codes.where((c) => c.code == code);
      return m.isEmpty ? code : m.first.title;
    },
  );
});

/// Сколько карт когорты показывается списком.
const int kCohortShown = 300;

/// Пациенты выбранной когорты — серверной выборкой.
final cohortPatientsProvider = FutureProvider.autoDispose
    .family<List<Patient>, String>(
      // На одну больше показываемого: так видно, что когорта больше, и экран
      // говорит об этом, а не обрывает список молча под чипом с полным числом.
      (ref, code) => ref
          .watch(patientsRepositoryProvider)
          .byIcd(code, limit: kCohortShown + 1),
    );

/// Ключ семейства историй пациента: id карты + ФИО (записи Фиброскана/Анализов
/// могут быть привязаны к карте по `patient_id` либо только по совпадению ФИО).
typedef _PatientKey = ({String id, String fullName});

/// Записи фиброскана этого пациента. Запрос делает репозиторий Фиброскана
/// (agent D): точный матч по `patient_id`, плюс — для исторических записей БЕЗ
/// `patient_id` — fallback по точному ФИО. Так мы не тянем и не фильтруем весь
/// журнал на клиенте и не «подхватываем» карточки однофамильцев.
final _fibroscanForPatientProvider = FutureProvider.autoDispose
    .family<List<FibroscanRecord>, _PatientKey>((ref, key) {
      return ref
          .watch(fibroscanRepositoryProvider)
          .listForPatient(key.id, fullName: key.fullName);
    });

/// Записи анализов этого пациента. Запрос делает репозиторий Анализов (agent C):
/// по `patient_id`, с fallback по точному ФИО только для записей без
/// `patient_id` (устраняет утечку записей однофамильца и обрезание по общему
/// «свежие 500»).
final _analysesForPatientProvider = FutureProvider.autoDispose
    .family<List<AnalysisRecord>, _PatientKey>((ref, key) {
      return ref
          .watch(analysesRepositoryProvider)
          .listForPatient(key.id, fullName: key.fullName);
    });

/// ISO-дата (`ГГГГ-ММ-ДД…`) → `ДД.ММ.ГГГГ`; иначе строка как есть.
String _isoToDmy(String raw) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(raw);
  return m == null ? raw : '${m.group(3)}.${m.group(2)}.${m.group(1)}';
}

/// [DateTime] → `ДД.ММ.ГГГГ`.
String _dmy(DateTime d) =>
    '${d.day.toString().padLeft(2, '0')}.'
    '${d.month.toString().padLeft(2, '0')}.'
    '${d.year}';

/// Валидатор необязательного ФИО-поля (отчество): пусто — допустимо, цифры —
/// нет. Ввод и так фильтруется [nameFormatters], это защита от вставки.
String? _optionalName(String? v) {
  final t = (v ?? '').trim();
  if (t.isEmpty) return null;
  return RegExp(r'[0-9]').hasMatch(t) ? 'Без цифр' : null;
}

/// База пациентов «Цадмир»: поиск + список. Тап по пациенту открывает карту с
/// историей (Фиброскан · Анализы). Данные — из Firestore.
class PatientsScreen extends ConsumerStatefulWidget {
  const PatientsScreen({super.key});

  @override
  ConsumerState<PatientsScreen> createState() => _PatientsScreenState();
}

class _PatientsScreenState extends ConsumerState<PatientsScreen> {
  final _searchController = TextEditingController();

  /// Когортный фильтр: код МКБ-10 или `null` — все пациенты.
  ///
  /// Отвечает на вопрос, который до появления кода был неотвечаем в принципе:
  /// «сколько у нас пациентов с ВГС». Фильтр применяется НА КЛИЕНТЕ поверх уже
  /// загруженной выборки — отдельный индекс и запрос под каждую когорту не
  /// нужны, а картотека центра в такую выборку укладывается.
  String? _cohort;
  Timer? _debounce;

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _onSearchChanged(String value) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      ref.read(patientsQueryProvider.notifier).state = value.trim();
    });
  }

  void _openCard(Patient p) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => PatientCardPage(patient: p)),
    );
  }

  /// Плашка «часть карт не в поиске».
  ///
  /// Пока она висит, поиск сам говорит о своей неполноте. Молчать здесь нельзя:
  /// регистратор, не нашедший карту, заведёт дубль — и не узнает, что карта
  /// была, просто не проиндексирована.
  Widget _reindexBanner() {
    final n = ref.watch(unindexedCountProvider).valueOrNull;
    if (n == null || n <= 0) return const SizedBox.shrink();
    final canFix =
        ref.read(authControllerProvider).user?.can('patients.update') ?? false;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.amberBg,
          borderRadius: BorderRadius.circular(AppColors.rField),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                '$n карт не попали в поисковый индекс — поиск их не найдёт. '
                'Это карты, заведённые до появления индекса.',
                style: const TextStyle(fontSize: 12, color: AppColors.amber),
              ),
            ),
            if (canFix)
              TextButton(
                onPressed: _reindexing ? null : _reindex,
                child: Text(_reindexing ? 'Идёт…' : 'Переиндексировать'),
              ),
          ],
        ),
      ),
    );
  }

  bool _reindexing = false;

  /// Переиндексация пачками, пока не кончатся непроиндексированные карты.
  Future<void> _reindex() async {
    setState(() => _reindexing = true);
    final messenger = ScaffoldMessenger.of(context);
    var total = 0;
    try {
      // Цикл по КУРСОРУ, а не до первой пустой пачки. Остановка по
      // «пачка ничего не изменила» выдыхалась на первой же странице, где все
      // карты уже проиндексированы, и остальная картотека оставалась вне
      // поиска навсегда. Признак завершения — неполная страница.
      String? cursor;
      var pages = 0;
      while (true) {
        final page = await ref
            .read(patientsRepositoryProvider)
            .reindex(startAfterId: cursor);
        total += page.done;
        pages++;
        if (page.exhausted || page.lastId == null) break;
        cursor = page.lastId;
        // Предохранитель от бесконечного цикла, если курсор перестанет
        // двигаться: 200 страниц по 200 карт — это 40 000 карт, больше любой
        // реальной картотеки центра.
        if (pages >= 200) break;
      }
      ref.invalidate(unindexedCountProvider);
      ref.invalidate(patientsListProvider);
      messenger.showSnackBar(
        SnackBar(content: Text('Переиндексировано карт: $total')),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(friendlyError(e)),
          backgroundColor: AppColors.red,
        ),
      );
    } finally {
      if (mounted) setState(() => _reindexing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final patients = ref.watch(patientsListProvider);
    // Не мигаем полноэкранным спиннером на каждый символ поиска: пока грузится
    // новый запрос, продолжаем показывать ранее загруженный список. Спиннер —
    // только на самую первую загрузку (когда прошлых данных ещё нет). Ошибки
    // по-прежнему поднимаются наверх и показываются.
    final stable = patients.isLoading && patients.valueOrNull != null
        ? AsyncData<List<Patient>>(patients.valueOrNull!)
        : patients;

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(title: const Text('Пациенты')),
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
              child: TextField(
                controller: _searchController,
                onChanged: _onSearchChanged,
                decoration: InputDecoration(
                  hintText: 'Поиск по ФИО, № карты или телефону',
                  prefixIcon: const Icon(Icons.search),
                  filled: true,
                  fillColor: AppColors.card,
                  suffixIcon: _searchController.text.isEmpty
                      ? null
                      : IconButton(
                          icon: const Icon(Icons.clear),
                          onPressed: () {
                            _searchController.clear();
                            _onSearchChanged('');
                          },
                        ),
                ),
              ),
            ),
            _cohortBar(),
            _reindexBanner(),
            Expanded(
              child: AsyncValueWidget<List<Patient>>(
                value: stable,
                onRetry: () => ref.invalidate(patientsListProvider),
                builder: (all) {
                  // Когорту тянем ОТДЕЛЬНЫМ серверным запросом: фильтр по
                  // загруженной странице показал бы часть когорты как целую.
                  // Состояние когорты берём ЦЕЛИКОМ, а не через valueOrNull:
                  // пока запрос идёт (или если он упал), `valueOrNull` даёт
                  // null, из null получался пустой список, и экран писал
                  // «Пациенты не найдены» под чипом «B18.2 · 143». Врач делал
                  // вывод, что регистр пуст или сломан, и вёл учёт хронических
                  // гепатитов мимо системы.
                  final cohortAsync = _cohort == null
                      ? null
                      : ref.watch(cohortPatientsProvider(_cohort!));
                  if (cohortAsync != null) {
                    if (cohortAsync.isLoading) {
                      return const Center(child: CircularProgressIndicator());
                    }
                    if (cohortAsync.hasError) {
                      return Center(
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Text(
                                'Когорту не удалось загрузить: '
                                '${friendlyError(cohortAsync.error)}',
                                textAlign: TextAlign.center,
                                style: const TextStyle(color: AppColors.red),
                              ),
                              const SizedBox(height: 12),
                              OutlinedButton(
                                onPressed: () => ref.invalidate(
                                  cohortPatientsProvider(_cohort!),
                                ),
                                child: const Text('Повторить'),
                              ),
                            ],
                          ),
                        ),
                      );
                    }
                  }
                  final cohortAll =
                      cohortAsync?.valueOrNull ?? const <Patient>[];
                  final cohortCut = cohortAll.length > kCohortShown;
                  final items = _cohort == null
                      ? all
                      : (cohortCut
                            ? cohortAll.sublist(0, kCohortShown)
                            : cohortAll);
                  if (items.isEmpty) {
                    return Center(
                      child: Text(
                        _cohort == null
                            ? 'Пациенты не найдены'
                            : 'В этой когорте пациентов нет',
                        style: const TextStyle(color: AppColors.sub),
                      ),
                    );
                  }
                  return ListView.separated(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                    itemCount: items.length + (cohortCut ? 1 : 0),
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (context, i) {
                      if (cohortCut && i == 0) {
                        return Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: AppColors.amberBg,
                            borderRadius: BorderRadius.circular(
                              AppColors.rField,
                            ),
                          ),
                          child: const Text(
                            'Показаны первые $kCohortShown карт когорты — в ней '
                            'больше. Найдите нужного пациента поиском.',
                            style: TextStyle(
                              fontSize: 12,
                              color: AppColors.amber,
                            ),
                          ),
                        );
                      }
                      return _patientTile(items[cohortCut ? i - 1 : i]);
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Полоса когорт: диагнозы, которые РЕАЛЬНО встречаются в загруженной
  /// выборке, с числом пациентов. Показывать все коды справочника нельзя —
  /// половина кнопок вела бы в пустой список.
  Widget _cohortBar() {
    final cohorts = ref.watch(cohortsProvider).valueOrNull;
    if (cohorts == null || cohorts.isEmpty) return const SizedBox.shrink();
    final all = ref.watch(patientsListProvider).valueOrNull;

    String titleFor(String code) {
      final m = cohorts.where((c) => c.icdCode == code);
      return m.isEmpty ? code : m.first.title;
    }

    final ordered = cohorts.map((c) => c.icdCode).toList();
    final counts = <String, int>{
      for (final c in cohorts) c.icdCode: c.patients,
    };
    return SizedBox(
      height: 48,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ChoiceChip(
              // «Загружено N», а не «Все N»: экран тянет первые 300 карт, и
              // называть это «всеми» — врать при большей картотеке. Числа же
              // у КОГОРТ ниже — серверные и полные.
              label: Text('Загружено · ${all?.length ?? 0}'),
              selected: _cohort == null,
              onSelected: (_) => setState(() => _cohort = null),
            ),
          ),
          for (final code in ordered)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Tooltip(
                message: titleFor(code),
                child: ChoiceChip(
                  label: Text('$code · ${counts[code]}'),
                  selected: _cohort == code,
                  onSelected: (_) =>
                      setState(() => _cohort = _cohort == code ? null : code),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _patientTile(Patient p) {
    final age = p.age;
    final line = <String>[
      '№ ${p.mrn}',
      if (p.birthDisplay.isNotEmpty)
        age != null
            ? '${p.birthDisplay} · $age ${yearsWord(age)}'
            : p.birthDisplay,
      if (p.phone != null) p.phone!,
    ].join('  ·  ');
    return AppCard(
      padding: const EdgeInsets.all(12),
      onTap: () => _openCard(p),
      child: Row(
        children: [
          InitialsAvatar(p.initials, size: 40),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  p.fullName,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    color: AppColors.ink,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  line,
                  style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
                ),
              ],
            ),
          ),
          if (p.referralLabel != null) ...[
            const SizedBox(width: 8),
            Pill(
              label: p.referralLabel!,
              color: AppColors.tealDark,
              bg: AppColors.tealBg,
            ),
          ],
          const SizedBox(width: 4),
          const Icon(Icons.chevron_right, color: AppColors.muted),
        ],
      ),
    );
  }
}

/// Карта пациента: шапка + история (Фиброскан · Анализы). Читает Firestore-
/// репозитории соседних модулей по id карты / ФИО.
class PatientCardPage extends ConsumerStatefulWidget {
  const PatientCardPage({super.key, required this.patient});

  final Patient patient;

  @override
  ConsumerState<PatientCardPage> createState() => PatientCardPageState();
}

class PatientCardPageState extends ConsumerState<PatientCardPage> {
  late Patient _patient = widget.patient;

  _PatientKey get _key => (id: _patient.id, fullName: _patient.fullName);

  Future<void> _edit() async {
    final updated = await showDialog<Patient>(
      context: context,
      builder: (_) => _PatientEditDialog(patient: _patient),
    );
    if (updated != null && mounted) {
      setState(() => _patient = updated);
      ref.invalidate(patientsListProvider);
    }
  }

  /// Написать пациенту. Повод выбирает сотрудник: система не угадывает, зачем
  /// звонят — «результат готов» и «напоминание о визите» это разные события,
  /// и подставить не тот текст хуже, чем спросить.
  Future<void> _message() async {
    final template = await showDialog<MessageTemplate>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('О чём написать?'),
        children: [
          for (final t in MessageTemplate.values)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, t),
              child: Text(t.label),
            ),
        ],
      ),
    );
    if (template == null || !mounted) return;
    await showSendMessageDialog(
      context,
      ref,
      patientId: _patient.id,
      patientName: _patient.fullName,
      phone: _patient.phone,
      consent: _patient.messagingConsent,
      template: template,
    );
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authControllerProvider).user;
    final canEdit = user?.can('patients.update') ?? false;
    final fibroscan = ref.watch(_fibroscanForPatientProvider(_key));
    final analyses = ref.watch(_analysesForPatientProvider(_key));

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('Карта пациента'),
        actions: [
          if (canMessage(_patient.phone))
            IconButton(
              tooltip: 'Написать в WhatsApp',
              icon: const Icon(Icons.chat_outlined),
              onPressed: _message,
            ),
          if (canEdit)
            IconButton(
              tooltip: 'Редактировать',
              icon: const Icon(Icons.edit_outlined),
              onPressed: _edit,
            ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            _header(),
            const SizedBox(height: 16),
            // Динамика — ВЫШЕ журналов: врач сначала смотрит, куда движется
            // пациент, и лишь потом разбирает отдельные записи.
            _trendSection(analyses, fibroscan),
            _encountersSection(),
            // Курсы терапии — над файлами и журналами: у гепатологического
            // пациента текущая ПВТ важнее истории отдельных анализов.
            CoursesCard(
              patientId: _patient.id,
              patientName: _patient.fullName,
              mrn: _patient.mrn,
            ),
            // Файлы — до журналов исследований: выписка из другой клиники часто
            // и есть то, ради чего карту открыли.
            AttachmentsCard(patientId: _patient.id),
            _fibroscanSection(fibroscan),
            const SizedBox(height: 16),
            _analysesSection(analyses),
          ],
        ),
      ),
    );
  }

  /// График динамики по объединённым данным анализов и фиброскана.
  ///
  /// Рисуется, только когда ОБА источника загружены: смешивать загруженное с
  /// ещё не пришедшим — значит показать врачу неполный ряд как полный.
  Widget _trendSection(
    AsyncValue<List<AnalysisRecord>> analyses,
    AsyncValue<List<FibroscanRecord>> fibroscan,
  ) {
    final a = analyses.valueOrNull;
    final f = fibroscan.valueOrNull;
    if (a == null || f == null) return const SizedBox.shrink();
    final series = buildTrendSeries(analyses: a, fibroscans: f);
    if (series.every((s) => !s.hasDynamics)) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: PatientTrendCard(series: series),
    );
  }

  /// Секция «Приёмы врача» — первая настоящая ЭМК в карте.
  ///
  /// До неё «историей» пациента были два плоских журнала: анализы и фиброскан.
  /// Осмотра, жалоб, анамнеза и диагноза не существовало вовсе.
  Widget _encountersSection() {
    final user = ref.watch(authControllerProvider).user;
    if (!(user?.can('encounters.read') ?? false)) {
      return const SizedBox.shrink();
    }
    final canWrite = user?.can('encounters.write') ?? false;
    final encounters = ref.watch(patientEncountersProvider(_patient.id));

    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: AppCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.medical_services_outlined,
                  size: 20,
                  color: AppColors.accent,
                ),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Приёмы врача',
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                      color: AppColors.ink,
                    ),
                  ),
                ),
                if (canWrite)
                  TextButton.icon(
                    onPressed: _startEncounter,
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('Начать приём'),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            encounters.when(
              loading: () => const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Center(child: CircularProgressIndicator()),
              ),
              error: (e, _) => Text(
                friendlyError(e),
                style: const TextStyle(fontSize: 12, color: AppColors.red),
              ),
              data: (items) => items.isEmpty
                  ? const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Text(
                        'Приёмов ещё не было',
                        style: TextStyle(color: AppColors.sub),
                      ),
                    )
                  : Column(
                      children: [for (final e in items) _encounterTile(e)],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _encounterTile(Encounter e) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: AppCard(
      padding: const EdgeInsets.all(12),
      onTap: () => _openEncounter(e),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  e.summary,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    color: AppColors.ink,
                  ),
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    Pill(
                      label: _dmy(DateTime.tryParse(e.day) ?? DateTime.now()),
                    ),
                    if (e.icdCode != null) Pill(label: e.icdCode!),
                    if (e.doctorName != null) Pill(label: e.doctorName!),
                  ],
                ),
              ],
            ),
          ),
          StatusBadge(e.statusLabel, kind: e.statusKind),
        ],
      ),
    ),
  );

  Future<void> _startEncounter() async {
    final me = ref.read(authControllerProvider).user;
    try {
      final created = await ref
          .read(encountersRepositoryProvider)
          .create(
            patientId: _patient.id,
            patientName: _patient.fullName,
            mrn: _patient.mrn,
            doctorName: me?.fullName,
          );
      ref.invalidate(patientEncountersProvider(_patient.id));
      if (mounted) await _openEncounter(created);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(friendlyError(e)),
            backgroundColor: AppColors.red,
          ),
        );
      }
    }
  }

  Future<void> _openEncounter(Encounter e) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => EncounterScreen(encounter: e)),
    );
    ref.invalidate(patientEncountersProvider(_patient.id));
  }

  Widget _header() {
    final age = _patient.age;
    final chips = <Widget>[
      _infoChip(Icons.badge_outlined, '№ карты ${_patient.mrn}'),
      if (_patient.birthDisplay.isNotEmpty)
        _infoChip(
          Icons.cake_outlined,
          age != null
              ? '${_patient.birthDisplay} · $age ${yearsWord(age)}'
              : _patient.birthDisplay,
        ),
      // Пол показываем ТОЛЬКО когда он заполнен: у карт, заведённых до
      // появления поля, «Не указан» был бы шумом на каждой карточке.
      if (_patient.sex != null) _infoChip(Icons.wc_outlined, _patient.sexLabel),
      if (_patient.icdCode != null)
        _infoChip(Icons.medical_information_outlined, _patient.icdCode!),
      if (_patient.bloodDisplay != null)
        _infoChip(Icons.bloodtype_outlined, _patient.bloodDisplay!),
      if (_patient.address != null)
        _infoChip(Icons.home_outlined, _patient.address!),
      if (_patient.pin != null)
        _infoChip(Icons.badge_outlined, 'ПИН ${_patient.pin}'),
      if (_patient.email != null)
        _infoChip(Icons.mail_outline, _patient.email!),
      if (_patient.phone != null)
        _infoChip(Icons.phone_outlined, _patient.phone!),
      if (_patient.referralLabel != null)
        _infoChip(Icons.alt_route_outlined, _patient.referralLabel!),
      if (_patient.registeredAt != null)
        _infoChip(
          Icons.event_available_outlined,
          'Регистрация: ${_dmy(_patient.registeredAt!)}',
        ),
    ];
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              InitialsAvatar(_patient.initials, size: 52, fontSize: 18),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _patient.fullName,
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: AppColors.ink,
                      ),
                    ),
                    if (_patient.disease != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        _patient.disease!,
                        style: const TextStyle(
                          fontSize: 13,
                          color: AppColors.accent,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          // Аллергии — не «ещё одно поле», а то, что обязано попасться врачу
          // на глаза ДО назначения, поэтому это плашка над чипами, а не чип
          // среди прочих.
          if (_patient.hasAllergies) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.redBg,
                borderRadius: BorderRadius.circular(AppColors.rField),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(
                    Icons.warning_amber_rounded,
                    size: 18,
                    color: AppColors.red,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Аллергия: ${_patient.allergies}',
                      style: const TextStyle(
                        fontSize: 13,
                        color: AppColors.red,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: chips),
          if (_patient.consultation != null) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.line2,
                borderRadius: BorderRadius.circular(AppColors.rField),
              ),
              child: Text(
                'Консультация: ${_patient.consultation}',
                style: const TextStyle(fontSize: 13, color: AppColors.ink),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _infoChip(IconData icon, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: AppColors.line2,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: AppColors.sub),
          const SizedBox(width: 6),
          Text(
            label,
            style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
          ),
        ],
      ),
    );
  }

  Widget _fibroscanSection(AsyncValue<List<FibroscanRecord>> value) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _SectionTitle(
            icon: Icons.monitor_heart_outlined,
            text: 'Фиброскан',
          ),
          const SizedBox(height: 10),
          AsyncValueWidget<List<FibroscanRecord>>(
            value: value,
            onRetry: () => ref.invalidate(_fibroscanForPatientProvider(_key)),
            builder: (items) {
              if (items.isEmpty) return const _EmptyRow();
              return Column(
                children: [
                  for (final r in items)
                    _historyRow(
                      date: _isoToDmy(r.date),
                      title: r.diagnosis,
                      badgeColor: AppColors.tealDark,
                      badgeBg: AppColors.tealBg,
                      onTap: () => _showFibroscanDetail(r),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  /// Детальный просмотр записи фиброскана — все поля через [showDetailSheet].
  void _showFibroscanDetail(FibroscanRecord r) {
    showDetailSheet(
      context,
      title: 'Фиброскан',
      rows: [
        DetailRow('Дата', _isoToDmy(r.date)),
        DetailRow('Диагноз', r.diagnosis, strong: true),
        const DetailRow.section('Пациент'),
        DetailRow('ФИО', r.fullName),
        DetailRow(
          'Год рождения',
          r.birthYear > 0 ? r.birthYear.toString() : '',
        ),
        DetailRow(
          'Привязка к карте',
          r.patientId != null ? 'да' : 'нет (ручная запись)',
        ),
      ],
    );
  }

  Widget _analysesSection(AsyncValue<List<AnalysisRecord>> value) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const _SectionTitle(icon: Icons.bloodtype_outlined, text: 'Анализы'),
          const SizedBox(height: 10),
          AsyncValueWidget<List<AnalysisRecord>>(
            value: value,
            onRetry: () => ref.invalidate(_analysesForPatientProvider(_key)),
            builder: (items) {
              if (items.isEmpty) return const _EmptyRow();
              return Column(
                children: [
                  for (final r in items)
                    _historyRow(
                      date: _isoToDmy(r.date),
                      title: r.analysisType,
                      subtitle: (r.result != null && r.result!.isNotEmpty)
                          ? 'Результат: ${r.result}'
                          : null,
                      badgeColor: AppColors.blue,
                      badgeBg: AppColors.blueBg,
                      onTap: () => _showAnalysisDetail(r),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  /// Детальный просмотр записи анализа — все поля через [showDetailSheet].
  void _showAnalysisDetail(AnalysisRecord r) {
    showDetailSheet(
      context,
      title: 'Анализ',
      rows: [
        DetailRow('Дата', _isoToDmy(r.date)),
        DetailRow('Вид анализа', r.analysisType, strong: true),
        if (r.result != null && r.result!.isNotEmpty)
          DetailRow('Результат', r.result!),
        const DetailRow.section('Пациент'),
        DetailRow('ФИО', r.fullName),
        DetailRow(
          'Год рождения',
          r.birthYear > 0 ? r.birthYear.toString() : '',
        ),
        if (r.phone != null) DetailRow('Телефон', r.phone!),
        DetailRow(
          'Привязка к карте',
          r.patientId != null ? 'да' : 'нет (ручная запись)',
        ),
      ],
    );
  }

  Widget _historyRow({
    required String date,
    required String title,
    String? subtitle,
    required Color badgeColor,
    required Color badgeBg,
    VoidCallback? onTap,
  }) {
    final row = Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(AppColors.rField),
        border: Border.all(color: AppColors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    color: AppColors.ink,
                  ),
                ),
              ),
              Pill(label: date, color: badgeColor, bg: badgeBg),
              if (onTap != null) ...[
                const SizedBox(width: 6),
                const Icon(
                  Icons.chevron_right,
                  size: 18,
                  color: AppColors.muted,
                ),
              ],
            ],
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 4),
            Text(
              subtitle,
              style: const TextStyle(fontSize: 12.5, color: AppColors.sub),
            ),
          ],
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: onTap == null
          ? row
          : Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(AppColors.rField),
                onTap: onTap,
                child: row,
              ),
            ),
    );
  }
}

class _EmptyRow extends StatelessWidget {
  const _EmptyRow();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: 12),
      child: Text('Записей нет', style: TextStyle(color: AppColors.muted)),
    );
  }
}

/// Диалог редактирования карты пациента (гейтинг — `patients.update`).
/// Использует [PatientsRepository.update] и возвращает обновлённого [Patient].
class _PatientEditDialog extends ConsumerStatefulWidget {
  const _PatientEditDialog({required this.patient});

  final Patient patient;

  @override
  ConsumerState<_PatientEditDialog> createState() => _PatientEditDialogState();
}

class _PatientEditDialogState extends ConsumerState<_PatientEditDialog> {
  final _formKey = GlobalKey<FormState>();
  late final _lastName = TextEditingController(text: widget.patient.lastName);
  late final _firstName = TextEditingController(text: widget.patient.firstName);
  late final _middleName = TextEditingController(
    text: widget.patient.middleName ?? '',
  );
  late DateTime? _birthDate = widget.patient.birthDate;
  String? _birthDateError;
  late final _phone = TextEditingController(
    text: extractUzPhoneLocal(widget.patient.phone),
  );

  /// Согласие на сообщения: три состояния, `null` — не спрашивали.
  late bool? _messagingConsent = widget.patient.messagingConsent;
  late final _disease = TextEditingController(
    text: widget.patient.disease ?? '',
  );
  late final _consultation = TextEditingController(
    text: widget.patient.consultation ?? '',
  );
  late final _address = TextEditingController(
    text: widget.patient.address ?? '',
  );
  late final _pin = TextEditingController(text: widget.patient.pin ?? '');
  late final _email = TextEditingController(text: widget.patient.email ?? '');
  late final _allergies = TextEditingController(
    text: widget.patient.allergies ?? '',
  );
  late String? _referral = widget.patient.referral;
  late String? _sex = widget.patient.sex;
  late String? _icdCode = widget.patient.icdCode;
  late String? _bloodGroup = widget.patient.bloodGroup;
  late String? _rhFactor = widget.patient.rhFactor;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    for (final c in [
      _lastName,
      _firstName,
      _middleName,
      _phone,
      _disease,
      _consultation,
      _address,
      _pin,
      _email,
      _allergies,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final formOk = _formKey.currentState!.validate();
    // Дата рождения обязательна, если у карты не сохранён даже устаревший год
    // (не заставляем «выдумывать» день/месяц для старых карт с одним годом).
    final legacyYear = widget.patient.birthYear;
    if (_birthDate == null && legacyYear <= 0) {
      setState(() => _birthDateError = 'Укажите дату рождения');
    }
    if (!formOk || (_birthDate == null && legacyYear <= 0)) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final updated = await ref
          .read(patientsRepositoryProvider)
          .update(
            widget.patient.id,
            lastName: _lastName.text.trim(),
            firstName: _firstName.text.trim(),
            middleName: _middleName.text.trim(),
            sex: _sex,
            address: _address.text.trim(),
            pin: _pin.text.trim(),
            email: _email.text.trim(),
            bloodGroup: _bloodGroup,
            rhFactor: _rhFactor,
            allergies: _allergies.text.trim(),
            icdCode: _icdCode,
            birthYear: _birthDate?.year ?? legacyYear,
            birthDate: _birthDate,
            phone: assembleUzPhone(_phone.text),
            disease: _disease.text.trim(),
            referral: _referral,
            consultation: _consultation.text.trim(),
            messagingConsent: _messagingConsent,
          );
      if (mounted) Navigator.of(context).pop(updated);
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Согласие на сообщения в мессенджеры.
  ///
  /// Три состояния, а не галочка: «не спрашивали» — это пробел в карте, а
  /// «отказался» — решение пациента. Галочка свела бы их в одно «нет» и
  /// приписала бы пациенту отказ, которого он не давал.
  Widget _consentField() => InputDecorator(
    decoration: const InputDecoration(
      labelText: 'Сообщения в мессенджеры',
      isDense: true,
      border: InputBorder.none,
    ),
    child: Wrap(
      spacing: 8,
      children: [
        ChoiceChip(
          label: const Text('не спрашивали'),
          selected: _messagingConsent == null,
          onSelected: (_) => setState(() => _messagingConsent = null),
        ),
        ChoiceChip(
          label: const Text('согласен'),
          selected: _messagingConsent == true,
          onSelected: (_) => setState(() => _messagingConsent = true),
        ),
        ChoiceChip(
          label: const Text('отказался'),
          selected: _messagingConsent == false,
          onSelected: (_) => setState(() => _messagingConsent = false),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Редактирование карты'),
      content: SizedBox(
        width: 440,
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextFormField(
                  controller: _lastName,
                  textCapitalization: TextCapitalization.words,
                  inputFormatters: nameFormatters,
                  decoration: const InputDecoration(labelText: 'Фамилия'),
                  validator: validateName,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _firstName,
                  textCapitalization: TextCapitalization.words,
                  inputFormatters: nameFormatters,
                  decoration: const InputDecoration(labelText: 'Имя'),
                  validator: validateName,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _middleName,
                  textCapitalization: TextCapitalization.words,
                  inputFormatters: nameFormatters,
                  decoration: const InputDecoration(labelText: 'Отчество'),
                  validator: _optionalName,
                ),
                const SizedBox(height: 12),
                // Пол — необязателен (у старых карт его нет), но от него зависят
                // референсы анализов по полу: гемоглобин, гематокрит,
                // эритроциты, ферритин, креатинин, СОЭ.
                DropdownButtonFormField<String?>(
                  initialValue: _sex,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Пол'),
                  items: [
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('Не указан'),
                    ),
                    for (final v in kSexValues)
                      DropdownMenuItem<String?>(
                        value: v,
                        child: Text(kSexLabels[v] ?? v),
                      ),
                  ],
                  onChanged: (v) => setState(() => _sex = v),
                ),
                const SizedBox(height: 12),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: BirthDateField(
                        value: _birthDate,
                        errorText: _birthDateError,
                        onChanged: (v) => setState(() {
                          _birthDate = v;
                          _birthDateError = null;
                        }),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextFormField(
                        controller: _phone,
                        keyboardType: TextInputType.phone,
                        inputFormatters: uzPhoneLocal,
                        decoration: const InputDecoration(
                          labelText: 'Телефон',
                          prefixText: '+996 ',
                          hintText: '700 12 34 56',
                        ),
                        validator: (v) {
                          final digits = (v ?? '').replaceAll(
                            RegExp(r'[^0-9]'),
                            '',
                          );
                          if (digits.isEmpty) return null;
                          return digits.length == kUzPhoneLocalLength
                              ? null
                              : 'Введите 9 цифр номера';
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                _consentField(),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _address,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(labelText: 'Адрес'),
                ),
                const SizedBox(height: 12),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: TextFormField(
                        controller: _pin,
                        keyboardType: TextInputType.number,
                        inputFormatters: digitsOnly(kPinLength),
                        decoration: const InputDecoration(
                          labelText: 'ПИН',
                          helperText: '14 цифр',
                        ),
                        // Незаполненный ПИН допустим (его вводят не всегда),
                        // но заполненный обязан быть полным — иначе он не
                        // годится ни для одной государственной формы.
                        validator: (v) {
                          final t = (v ?? '').trim();
                          if (t.isEmpty) return null;
                          return t.length == kPinLength
                              ? null
                              : 'Должно быть $kPinLength цифр';
                        },
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextFormField(
                        controller: _email,
                        keyboardType: TextInputType.emailAddress,
                        decoration: const InputDecoration(labelText: 'Email'),
                        validator: (v) {
                          final t = (v ?? '').trim();
                          if (t.isEmpty) return null;
                          return RegExp(
                                r'^[^@\s]+@[^@\s]+\.[^@\s]+$',
                              ).hasMatch(t)
                              ? null
                              : 'Проверьте адрес';
                        },
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String?>(
                        initialValue: _bloodGroup,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Группа крови',
                        ),
                        items: [
                          const DropdownMenuItem<String?>(
                            value: null,
                            child: Text('Не указана'),
                          ),
                          for (final e in kBloodGroupLabels.entries)
                            DropdownMenuItem<String?>(
                              value: e.key,
                              child: Text(e.value),
                            ),
                        ],
                        onChanged: (v) => setState(() => _bloodGroup = v),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: DropdownButtonFormField<String?>(
                        initialValue: _rhFactor,
                        isExpanded: true,
                        decoration: const InputDecoration(labelText: 'Резус'),
                        items: [
                          const DropdownMenuItem<String?>(
                            value: null,
                            child: Text('Не указан'),
                          ),
                          for (final e in kRhLabels.entries)
                            DropdownMenuItem<String?>(
                              value: e.key,
                              child: Text(e.value),
                            ),
                        ],
                        onChanged: (v) => setState(() => _rhFactor = v),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _allergies,
                  textCapitalization: TextCapitalization.sentences,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: 'Аллергии',
                    helperText: 'Показывается в карте предупреждением',
                  ),
                ),
                const SizedBox(height: 12),
                // Диагноз кодом МКБ-10 — именно он делает картотеку регистром:
                // по нему считаются когорты. Свободная строка ниже остаётся для
                // уточнений и для старых карт, где кода нет.
                Consumer(
                  builder: (context, ref, _) {
                    final codes =
                        ref.watch(activeIcdCodesProvider).valueOrNull ??
                        const <IcdCode>[];
                    // Код из карты, которого уже нет в активном справочнике,
                    // подмешиваем отдельным пунктом — иначе сохранение молча
                    // стёрло бы диагноз.
                    final current = _icdCode;
                    final missing =
                        current != null && !codes.any((c) => c.code == current);
                    return DropdownButtonFormField<String?>(
                      initialValue: current,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Диагноз (МКБ-10)',
                      ),
                      items: [
                        const DropdownMenuItem<String?>(
                          value: null,
                          child: Text('Не указан'),
                        ),
                        if (missing)
                          DropdownMenuItem<String?>(
                            value: current,
                            child: Text('$current — (нет в справочнике)'),
                          ),
                        for (final c in codes)
                          DropdownMenuItem<String?>(
                            value: c.code,
                            child: Text(
                              c.display,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: (v) => setState(() => _icdCode = v),
                    );
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _disease,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Вид болезни (уточнение)',
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  // Защита от краша: если у карты направление вне справочника
                  // (старые/чужие данные), не передаём его как initialValue.
                  initialValue: kReferralLabels.containsKey(_referral)
                      ? _referral
                      : null,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Направление'),
                  items: [
                    for (final e in kReferralLabels.entries)
                      DropdownMenuItem(value: e.key, child: Text(e.value)),
                  ],
                  onChanged: (v) => setState(() => _referral = v),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _consultation,
                  maxLines: 2,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Консультация (заметка)',
                  ),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(_error!, style: const TextStyle(color: AppColors.red)),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: _saving
              ? const SizedBox(
                  height: 18,
                  width: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Сохранить'),
        ),
      ],
    );
  }
}

/// Заголовок секции карточки: иконка бренда + текст.
class _SectionTitle extends StatelessWidget {
  const _SectionTitle({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 20, color: AppColors.accent),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: AppColors.ink,
            ),
          ),
        ),
      ],
    );
  }
}
