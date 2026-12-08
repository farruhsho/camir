import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/auth/clinic_types.dart'
    show
        kModAnalyses,
        kModAttachments,
        kModEncounters,
        kModFibroscan,
        kModMessaging,
        kModReception,
        kModTherapy;
import '../../../core/auth/module_access.dart';
import '../../../core/navigation/patient_intents.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/input_formatters.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/detail_sheet.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../access_log/data/access_log_repository.dart';
import '../../access_log/domain/access_log_entry.dart' show kAccessView;
import '../../analyses/data/analyses_repository.dart';
import '../../analyses/domain/analysis_record.dart';
import '../../analyses/domain/analysis_result_view.dart';
import '../../lab_refs/domain/lab_workflow_gate.dart';
import '../../analyses/domain/analysis_value.dart';
import '../../analysis_types/domain/ref_rule.dart';
import '../../attachments/presentation/attachments_card.dart';
import '../../messaging/domain/patient_message.dart';
import '../../therapy/presentation/courses_card.dart';
import '../../messaging/presentation/send_message_dialog.dart';
import '../../analyses/domain/lab_revision.dart';
import '../../analyses/domain/result_status.dart';
import '../../analyses/domain/trend.dart';
import '../../auth/application/auth_controller.dart';
import '../../encounters/data/encounters_repository.dart';
import '../../encounters/domain/encounter.dart';
import '../../encounters/presentation/encounter_screen.dart';
import '../../fibroscan/data/fibroscan_repository.dart';
import '../../fibroscan/domain/fibroscan_record.dart';
import '../../fibroscan_refs/data/fibroscan_refs_repository.dart';
import '../../fibroscan_refs/domain/fibro_ref.dart';
import '../../icd/data/icd_repository.dart';
import '../../therapy/data/courses_repository.dart';
import '../application/search_index_healer.dart';
import '../domain/cohort.dart';
import '../../icd/domain/icd_code.dart';
import '../../reception/domain/reception_referrals.dart';
import '../../referrals/data/referral_kinds_repository.dart';
import '../../referrals/domain/referral_kind.dart';
import '../data/patients_repository.dart';
import '../domain/patient.dart';
import '../domain/patient_pin.dart';
import 'birth_date_field.dart';
import 'patient_history_cards.dart';
import 'patient_trend_card.dart';

/// Текущий поисковый запрос по картотеке (дебаунсится экраном).
final patientsQueryProvider = StateProvider.autoDispose<String>((ref) => '');

/// Сколько совпадений поиска показывает список «Пациенты».
const int kPatientsSearchShown = 50;

/// Сколько свежих карт показывает список «Пациенты» без запроса.
const int kPatientsRecentShown = 300;

/// Список пациентов под текущий запрос.
///
/// Пустой запрос — свежие карты сверху (`recent`, первые
/// [kPatientsRecentShown], с признаком «карт больше»). Непустой —
/// ОБЩИЙ серверный поиск по индексу префиксов, тот же, что в окне «Найти
/// пациента». Раньше здесь искали подстрокой среди последних 2000 карт: номер,
/// продиктованный как «0700 12 34 56», не находился, а экран уверенно писал
/// «Пациенты не найдены», хотя окно регистратуры ту же карту находило. Теперь
/// результат несёт признаки усечения и неполной проверки, и экран их говорит.
final patientsListProvider = FutureProvider.autoDispose<PatientSearchResult>((
  ref,
) async {
  final q = ref.watch(patientsQueryProvider);
  final repo = ref.watch(patientsRepositoryProvider);
  if (q.isEmpty) {
    // РАНЬШЕ здесь стояло `list(limit: 300)` с жёстким `truncated: false`:
    // карты старше трёхсот последних из списка выпадали молча.
    return repo.recent(limit: kPatientsRecentShown);
  }
  return repo.search(query: q, limit: kPatientsSearchShown);
});

/// Когортный регистр: серверные счётчики по нозологиям.
///
/// Считается агрегациями, а не длиной загруженного списка: «12 среди первых
/// трёхсот», выданное за «12 всего», — это цифра, на которую потом ссылаются.
///
/// `uncounted` — коды, которые посчитать не удалось: их когорт на полосе нет,
/// и экран обязан об этом сказать, а не выдать отсутствие чипа за ноль.
final cohortsProvider = FutureProvider.autoDispose<CohortRegistry>((ref) async {
  // Модуль «Противовирусная терапия» — до первого await: смена тарифа
  // клиники пересчитывает регистр.
  final therapyOn = ref.watch(moduleOnProvider(kModTherapy));
  final codes = await ref.watch(activeIcdCodesProvider.future);
  if (codes.isEmpty) {
    return (lines: const <CohortLine>[], uncounted: const <String>[]);
  }

  final counted = await ref
      .watch(patientsRepositoryProvider)
      .countByIcd(codes.map((c) => c.code).toList());

  // Курсы — необязательный разрез: без них регистр показывает размеры когорт,
  // а колонка «на терапии» честно молчит вместо того, чтобы показать ноль.
  //
  // У клиники без модуля терапии курсы НЕ запрашиваем вовсе: правила закрыли
  // бы коллекцию, и каждый пересчёт регистра писал бы в консоль отказ.
  // Колонка остаётся `null` — функции нет в тарифе, это не ноль и не сбой.
  Map<String, int>? courses;
  if (therapyOn) {
    try {
      courses = await ref.watch(coursesRepositoryProvider).activeCountByIcd();
    } catch (e) {
      debugPrint('cohorts: курсы недоступны: $e');
    }
  }

  final lines = buildCohorts(
    patientsByIcd: counted.counts,
    activeCoursesByIcd: courses,
    titleOf: (code) {
      final m = codes.where((c) => c.code == code);
      return m.isEmpty ? code : m.first.title;
    },
  );
  return (lines: lines, uncounted: counted.failed);
});

/// Регистр когорт: строки и коды, которые посчитать не удалось.
typedef CohortRegistry = ({List<CohortLine> lines, List<String> uncounted});

/// Сколько карт когорты показывается списком.
const int kCohortShown = 300;

/// Пациенты выбранной когорты — серверной выборкой.
final cohortPatientsProvider = FutureProvider.autoDispose
    .family<CohortPatients, String>(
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
  /// «сколько у нас пациентов с ВГС». Список когорты — отдельной серверной
  /// выборкой ([cohortPatientsProvider]), а не фильтром загруженной страницы:
  /// фильтр показал бы часть когорты как целую.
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

  /// Что известно о картах вне поискового индекса.
  ///
  /// `missing` — сколько их (0 — все карты видны поиску), `null` — неизвестно.
  /// `pending` — подсчёт ещё идёт: выводов о полноте не делаем ни в какую
  /// сторону. `missing == null && !pending` — посчитать НЕ удалось: без связи
  /// агрегатный `count()` не работает (офлайн-кэш его не обслуживает, хотя
  /// сам поиск из кэша отвечает «пусто» без ошибки), отказ правил, квота.
  /// Раньше и «считается», и «упало» читались как ноль — см. [_emptySearch].
  ({int? missing, bool pending}) _indexCheck() {
    final s = ref.watch(unindexedCountProvider);
    final n = s.valueOrNull;
    return (missing: n, pending: n == null && s.isLoading && !s.hasError);
  }

  /// Плашка «часть карт не в поиске».
  ///
  /// Пока она висит, поиск сам говорит о своей неполноте. Молчать здесь нельзя:
  /// регистратор, не нашедший карту, заведёт дубль — и не узнает, что карта
  /// была, просто не проиндексирована.
  Widget _reindexBanner() {
    final check = _indexCheck();
    final n = check.missing;
    // Подсчёт упал — это НЕ «все карты в индексе». Раньше плашка при сбое
    // просто исчезала, и поиск выглядел полным ровно тогда, когда его
    // полноту никто не проверил.
    if (n == null && !check.pending) {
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
              const Expanded(
                child: Text(
                  'Не удалось проверить, все ли карты видны поиску, — '
                  'поиск может найти не всех.',
                  style: TextStyle(fontSize: 12, color: AppColors.amber),
                ),
              ),
              TextButton(
                onPressed: () => ref.invalidate(unindexedCountProvider),
                child: const Text('Проверить снова'),
              ),
            ],
          ),
        ),
      );
    }
    if (n == null || n <= 0) return const SizedBox.shrink();
    // То же условие, что у самовосстановления индекса: в чужой клинике
    // платформенному владельцу правила запись карт не пропустят, и кнопка
    // давала бы только отказ.
    final canFix = canHealSearchIndex(ref.read(authControllerProvider).user);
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
                // После смены версии индекса сюда попадают и карты со
                // старой версией — «заведены до появления индекса» про них
                // было бы неправдой.
                '$n карт не в поисковом индексе текущей версии — поиск '
                'может их не найти. Индекс достраивается сам.',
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
    // Контейнер — ДО await. Переиндексация большой картотеки идёт десятки
    // секунд, и человек успевает уйти в другой раздел. РАНЬШЕ после await
    // звался `ref.invalidate` уже уничтоженного экрана: StateError уходил в
    // catch, поверх чужого экрана всплывало красное «Bad state…», хотя все
    // карты были перестроены. Контейнер живёт дольше экрана, и сброс через
    // него заодно обновляет счётчик в уже открытых Кассе и окне поиска.
    final container = ProviderScope.containerOf(context, listen: false);
    try {
      final total = await container
          .read(patientsRepositoryProvider)
          .reindexAll();
      container.invalidate(unindexedCountProvider);
      container.invalidate(patientsListProvider);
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
    // Подпись направления в строке списка — по справочнику клиники: своё
    // направление клиники («Свои услуги», переименованное) иначе
    // подписалось бы стандартным именем или «Направление «key»».
    _referralKinds =
        ref.watch(allReferralKindsProvider).valueOrNull?.kinds ??
        const <ReferralKind>[];
    // Не мигаем полноэкранным спиннером на каждый символ поиска: пока грузится
    // новый запрос, продолжаем показывать ранее загруженный список. Спиннер —
    // только на самую первую загрузку (когда прошлых данных ещё нет). Ошибки
    // по-прежнему поднимаются наверх и показываются.
    final stable = patients.isLoading && patients.valueOrNull != null
        ? AsyncData<PatientSearchResult>(patients.valueOrNull!)
        : patients;
    final query = ref.watch(patientsQueryProvider);
    // Новая карта заводится в Регистратуре: без её модуля кнопка вела бы на
    // скрытый раздел, без права — к отказу правил.
    final canRegister =
        (ref.watch(authControllerProvider).user?.can('visits.create') ??
            false) &&
        ref.watch(moduleOnProvider(kModReception));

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
                // На широком экране за этим разделом приходят искать — курсор
                // сразу в поле. На телефоне автофокус поднял бы клавиатуру
                // поверх списка, который человек, возможно, просто листает.
                autofocus: MediaQuery.sizeOf(context).width >= 840,
                onChanged: _onSearchChanged,
                decoration: InputDecoration(
                  hintText: 'Поиск по ФИО, № карты, телефону или ПИН',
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
              child: AsyncValueWidget<PatientSearchResult>(
                value: stable,
                onRetry: () => ref.invalidate(patientsListProvider),
                builder: (found) {
                  final all = found.items;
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
                  final cohortPage = cohortAsync?.valueOrNull;
                  final cohortAll = cohortPage?.items ?? const <Patient>[];
                  final cohortOffline = cohortPage?.fromCache ?? false;
                  final cohortCut = cohortAll.length > kCohortShown;
                  final items = _cohort == null
                      ? all
                      : (cohortCut
                            ? cohortAll.sublist(0, kCohortShown)
                            : cohortAll);
                  if (items.isEmpty) {
                    if (_cohort != null) {
                      return _emptyCohort(_cohort!, offline: cohortOffline);
                    }
                    return _emptySearch(found, query, canRegister);
                  }
                  final list = ListView.separated(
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
                  // Пояснения поиска — только для списка поиска или свежих
                  // карт: под чипом когорты показан её список, и слова
                  // «показаны первые 50» относились бы к чужой выборке. У
                  // когорты — свои: без связи и при расхождении с чипом.
                  final notice = _cohort == null
                      ? _searchNotice(found, query)
                      : _cohortNotice(
                          _cohort!,
                          shown: items.length,
                          offline: cohortOffline,
                          cut: cohortCut,
                        );
                  if (notice == null) return list;
                  return Column(
                    children: [
                      Expanded(child: list),
                      notice,
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Пояснение под списком поиска: прибита к низу области, чтобы её было
  /// видно, не долистывая пятьдесят карт. Возвращает `null`, когда сказать
  /// нечего: постоянно висящую плашку перестают читать ровно к тому моменту,
  /// когда она становится важной.
  Widget? _searchNotice(PatientSearchResult r, String query) {
    // Пустой список объясняет себя сам (см. [_emptySearch]).
    if (r.items.isEmpty) return null;
    // «Искали не везде» — первым: пустой или короткий список при неполной
    // проверке читается как «такого пациента нет», и заводится дубль карты.
    // Причину называем точно: при отсутствии связи совет «добавьте имя» не
    // поможет, а при сбое поиска по номеру — не про однофамильцев.
    final String? incomplete = !r.scanIncomplete
        ? null
        : r.offline
        ? 'Нет связи с сервером — показаны только карты, сохранённые на этом '
              'устройстве. Остальные появятся, когда связь вернётся.'
        : r.mrnUnchecked
        ? 'Поиск по номеру карты не выполнился — список может быть '
              'неполным. Повторите поиск.'
        : 'Однофамильцев слишком много — проверены не все. Список '
              'неполный: добавьте имя, отчество или последние цифры '
              'телефона.';
    final ({String text, Color fg, Color bg})? n = incomplete != null
        ? (text: incomplete, fg: AppColors.red, bg: AppColors.redBg)
        : r.truncated
        ? (
            // Без запроса это свежие карты: усечение — не «совпадений
            // больше», а «старые карты в список не вошли». РАНЬШЕ об этом
            // не говорилось вовсе.
            text: query.isEmpty
                ? 'Показаны $kPatientsRecentShown последних карт — '
                      'остальных ищите поиском.'
                : 'Показаны первые $kPatientsSearchShown — совпадений '
                      'больше. Уточните запрос.',
            fg: AppColors.amber,
            bg: AppColors.amberBg,
          )
        : null;
    if (n == null) return null;
    return _bottomNotice(n.text, fg: n.fg, bg: n.bg);
  }

  /// Плашка под списком, прибитая к низу области; [onRetry] — кнопка
  /// «Повторить» справа.
  Widget _bottomNotice(
    String text, {
    required Color fg,
    required Color bg,
    VoidCallback? onRetry,
  }) {
    final label = Text(text, style: TextStyle(fontSize: 12, color: fg));
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(AppColors.rField),
        ),
        child: onRetry == null
            ? label
            : Row(
                children: [
                  Expanded(child: label),
                  TextButton(
                    onPressed: onRetry,
                    child: const Text('Повторить'),
                  ),
                ],
              ),
      ),
    );
  }

  /// Пересчитать чип и перечитать список когорты [code] — вместе, иначе
  /// одно из двух чисел останется старым.
  void _reloadCohort(String code) {
    ref.invalidate(cohortsProvider);
    ref.invalidate(cohortPatientsProvider(code));
  }

  /// Число на чипе когорты [code] — серверный `count()`; `null`, если чипа
  /// нет (когорта опустела при пересчёте) или регистр не загружен.
  int? _cohortChipCount(String code) {
    final lines = ref.watch(cohortsProvider).valueOrNull?.lines;
    if (lines == null) return null;
    for (final l in lines) {
      if (l.icdCode == code) return l.patients;
    }
    return null;
  }

  /// Пояснение под непустым списком когорты; `null` — сказать нечего.
  ///
  /// Чип показывает серверное число, а список под ним может быть неполным:
  /// без связи `.get()` отвечает из кэша устройства. РАНЬШЕ три карты из
  /// кэша показывались под чипом «· 143» без единой оговорки, как вся
  /// когорта.
  Widget? _cohortNotice(
    String code, {
    required int shown,
    required bool offline,
    required bool cut,
  }) {
    final chip = _cohortChipCount(code);
    if (offline) {
      final tally = chip == null ? '' : ' ($shown из $chip)';
      return _bottomNotice(
        'Нет связи с сервером — показаны только карты когорты, сохранённые '
        'на этом устройстве$tally. Остальные появятся, когда связь вернётся.',
        fg: AppColors.red,
        bg: AppColors.redBg,
        onRetry: () => _reloadCohort(code),
      );
    }
    // Усечённую когорту объясняет плашка над списком. Иначе число на чипе
    // и длина списка обязаны совпасть; расхождение значит, что картотека
    // изменилась между подсчётом и выборкой, — молча показать оба числа
    // значит оставить врача гадать, какое из них верное.
    if (!cut && chip != null && chip != shown) {
      return _bottomNotice(
        'В списке $shown карт, а на чипе $chip — картотека изменилась '
        'после подсчёта. Обновите когорту.',
        fg: AppColors.amber,
        bg: AppColors.amberBg,
        onRetry: () => _reloadCohort(code),
      );
    }
    return null;
  }

  /// Пустой список когорты [code].
  ///
  /// «Пациентов нет» говорим только когда ответил сервер и чип с этим кодом
  /// с полосы ушёл. РАНЬШЕ эта фраза стояла и при ответе из пустого
  /// офлайн-кэша — под чипом «B18.2 · 143», посчитанным на сервере.
  Widget _emptyCohort(String code, {required bool offline}) {
    final chip = _cohortChipCount(code);
    final String text;
    if (offline) {
      text =
          'Нет связи с сервером — на этом устройстве карт этой когорты нет, '
          'картотека не проверена';
    } else if (chip != null && chip > 0) {
      text =
          'Сейчас карт с этим кодом не нашлось, хотя при подсчёте их было '
          '$chip, — картотека изменилась. Обновите когорту.';
    } else {
      text = 'В этой когорте пациентов нет';
    }
    final retry = offline || (chip != null && chip > 0);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              text,
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.sub),
            ),
            if (retry) ...[
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () => _reloadCohort(code),
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('Повторить'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Пустой результат списка без когорты.
  ///
  /// «Пациенты не найдены» — утверждение о ВСЕЙ картотеке, и право его
  /// сделать есть только тогда, когда искали везде. Раньше эта фраза стояла
  /// и на коротком запросе, и при неполной проверке однофамильцев, и
  /// регистратор, поверив ей, заводил дубль карты.
  Widget _emptySearch(PatientSearchResult r, String query, bool canRegister) {
    final String text;
    var offerNew = false;
    if (r.tooShort) {
      text = 'Введите не меньше 2 символов';
    } else if (r.byPin && !r.offline) {
      // Поиск по ПИН — точный запрос по полю карты, индекс префиксов в нём
      // не участвует, поэтому ответ полный. Но ПИН вписан не в каждую карту:
      // «пациента нет» здесь неправда — нет карты С ЭТИМ ПИН. Кнопки новой
      // карты нет: пациент без ПИН в карте мог быть заведён по ФИО.
      text =
          'Карты с этим ПИН нет. ПИН записан не во всех картах — поищите '
          'ещё по ФИО или телефону.';
    } else if (pinLooksPartial(query)) {
      text =
          'ПИН ищется только целиком — 14 цифр. Проверьте номер или ищите по '
          'ФИО.';
    } else if (r.offline) {
      // Без связи ответил кэш устройства: в нём только карты, которые здесь
      // уже открывались. «Не найдены» о картотеке тут сказать нельзя.
      text = query.isEmpty
          ? 'Нет связи с сервером — на этом устройстве сохранённых карт нет'
          : 'Нет связи с сервером — среди карт на этом устройстве '
                'совпадений нет, картотека не проверена';
    } else if (r.mrnUnchecked) {
      text =
          'Совпадений по ФИО и телефону нет, а поиск по номеру карты не '
          'выполнился — повторите поиск';
    } else if (r.scanIncomplete) {
      text = 'Среди проверенных совпадений нет — но проверены не все';
    } else if (query.isEmpty) {
      // Без запроса это свежие карты списком, индекс в нём не участвует.
      text = 'Пациенты не найдены';
      offerNew = canRegister;
    } else {
      // Карты вне поискового индекса поиску не видны (плашка выше говорит,
      // сколько их). Пока они есть — или пока неизвестно, есть ли, — «не
      // найдены» неправда, а «Зарегистрировать нового» ведёт к дублю. Раньше
      // здесь стояло `valueOrNull ?? 0`: без связи подсчёт падал в `null`,
      // `null` становился нулём, и экран уверенно писал «Пациенты не
      // найдены» с кнопкой новой карты.
      final check = _indexCheck();
      final unindexed = check.missing;
      if (unindexed == null) {
        text = check.pending
            ? 'Совпадений нет — проверяем, все ли карты видны поиску…'
            : 'Среди проверенных совпадений нет — но проверить полноту '
                  'поиска не удалось';
      } else if (unindexed > 0) {
        text =
            'Среди карт в поисковом индексе совпадений нет — '
            'часть карт поиску не видна';
      } else {
        text = 'Пациенты не найдены';
        offerNew = canRegister;
      }
    }
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              text,
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.sub),
            ),
            // Новая карта заводится в Регистратуре, вместе с записью на
            // приём, — там же поиск перед созданием.
            if (offerNew) ...[
              const SizedBox(height: 12),
              TextButton.icon(
                onPressed: () => context.go('/reception'),
                icon: const Icon(Icons.person_add_alt_1_outlined, size: 18),
                label: const Text('Зарегистрировать нового'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// Полоса когорт: диагнозы, которые РЕАЛЬНО встречаются в загруженной
  /// выборке, с числом пациентов. Показывать все коды справочника нельзя —
  /// половина кнопок вела бы в пустой список.
  Widget _cohortBar() {
    final registry = ref.watch(cohortsProvider);
    // Регистр не загрузился — сказать об этом. РАНЬШЕ полоса при сбое просто
    // исчезала, и экран выглядел так, будто диагнозов в картотеке нет.
    if (registry.hasError && !registry.isLoading) {
      return _cohortWarning('Когорты не удалось посчитать — это не ноль.');
    }
    final value = registry.valueOrNull;
    if (value == null) return const SizedBox.shrink();
    final cohorts = value.lines;
    final uncounted = value.uncounted;
    // Код, счётчик которого не прочитался, на полосе не появится. РАНЬШЕ он
    // пропадал молча, и когорта с пациентами выглядела пустой.
    final warning = uncounted.isEmpty
        ? null
        : _cohortWarning(
            uncounted.length <= 3
                ? 'По кодам ${uncounted.join(', ')} посчитать не удалось — '
                      'этих когорт нет на полосе, но пациенты с ними могут '
                      'быть.'
                : 'По ${uncounted.length} кодам МКБ посчитать не удалось — '
                      'этих когорт нет на полосе, но пациенты с ними могут '
                      'быть.',
          );
    if (cohorts.isEmpty) return warning ?? const SizedBox.shrink();
    final bar = _cohortChips(cohorts);
    if (warning == null) return bar;
    return Column(mainAxisSize: MainAxisSize.min, children: [bar, warning]);
  }

  /// Строка-предупреждение под полосой когорт, с повтором подсчёта.
  Widget _cohortWarning(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        color: AppColors.amberBg,
        borderRadius: BorderRadius.circular(AppColors.rField),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              text,
              style: const TextStyle(fontSize: 12, color: AppColors.amber),
            ),
          ),
          TextButton(
            onPressed: () => ref.invalidate(cohortsProvider),
            child: const Text('Повторить'),
          ),
        ],
      ),
    ),
  );

  Widget _cohortChips(List<CohortLine> cohorts) {
    final found = ref.watch(patientsListProvider).valueOrNull;
    final query = ref.watch(patientsQueryProvider);
    // Пока список не загрузился (или упал) — без числа: «Загружено · 0» под
    // пустым экраном читалось как «в картотеке никого». При поиске это
    // «Найдено», а «+» значит, что совпадений больше показанного или
    // проверены не все.
    final String allLabel;
    if (found == null) {
      allLabel = query.isEmpty ? 'Загружено' : 'Найдено';
    } else if (query.isEmpty) {
      // «+» — карт в картотеке больше загруженного (или ответил офлайн-кэш).
      final more = found.truncated || found.scanIncomplete ? '+' : '';
      allLabel = 'Загружено · ${found.items.length}$more';
    } else if (found.tooShort) {
      allLabel = 'Найдено';
    } else {
      final more = found.truncated || found.scanIncomplete ? '+' : '';
      allLabel = 'Найдено · ${found.items.length}$more';
    }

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
              label: Text(allLabel),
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

  /// Справочник направлений для подписей строк (обновляется в [build]).
  List<ReferralKind> _referralKinds = const <ReferralKind>[];

  Widget _patientTile(Patient p) {
    final age = p.age;
    final referral = p.referralLabelIn(_referralKinds);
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
          if (referral != null) ...[
            const SizedBox(width: 8),
            Pill(
              label: referral,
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

  @override
  void initState() {
    super.initState();
    // Журнал доступа к медданным (фаза 3, контракт P5): карта открыта.
    // Здесь, а не в каждом месте открытия, — карту открывают из списка,
    // из recall-листа, из проверки дублей. С фазы 5в (решение владельца
    // 06.12.2026, ТЗ §9, ответ 3) журнал доступа ведётся в КАЖДОЙ клинике,
    // и у «Цадмир» тоже; повтор той же карты тем же сотрудником за минуту
    // не пишется (AccessLogThrottle).
    unawaited(
      ref
          .read(accessLogRepositoryProvider)
          .log(patientId: widget.patient.id, action: kAccessView),
    );
  }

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

  /// Записать этого пациента на приём — в Регистратуре, с уже выбранной картой.
  ///
  /// Раньше из карты записать было нельзя: регистратор шёл в Регистратуру,
  /// жал «Существующий пациент» и искал того же человека заново. Карта
  /// открыта через `Navigator.push` поверх оболочки, поэтому её сначала
  /// закрываем — иначе после перехода она осталась бы поверх Регистратуры.
  /// Роутер берём ДО закрытия: после `pop` контекст карты уже не годится.
  void _bookVisit() {
    ref.read(receptionPrefillProvider.notifier).state = _patient;
    final router = GoRouter.of(context);
    final navigator = Navigator.of(context);
    if (navigator.canPop()) navigator.pop();
    router.go('/reception');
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
    // Для подписи направления в шапке карты (см. [_header]).
    _referralKinds =
        ref.watch(allReferralKindsProvider).valueOrNull?.kinds ??
        const <ReferralKind>[];
    // Запись идёт через Регистратуру — нужны и право, и её модуль.
    final canBook =
        (user?.can('visits.create') ?? false) &&
        ref.watch(moduleOnProvider(kModReception));
    final messagingOn = ref.watch(moduleOnProvider(kModMessaging));
    final attachmentsOn = ref.watch(moduleOnProvider(kModAttachments));
    // Журналы соседних модулей читаем, ТОЛЬКО если модуль подключён клинике.
    // Выключенный модуль закрыт в правилах: запрос дал бы отказ, и карта
    // показала бы красную ошибку там, где функции просто нет в тарифе.
    // `null` — модуль не подключён: ни секции, ни рядов динамики из него.
    final fibroscan = ref.watch(moduleOnProvider(kModFibroscan))
        ? ref.watch(_fibroscanForPatientProvider(_key))
        : null;
    final analyses = ref.watch(moduleOnProvider(kModAnalyses))
        ? ref.watch(_analysesForPatientProvider(_key))
        : null;

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text('Карта пациента'),
        actions: [
          if (canBook)
            IconButton(
              tooltip: 'Записать на приём',
              icon: const Icon(Icons.event_available_outlined),
              onPressed: _bookVisit,
            ),
          if (messagingOn && canMessage(_patient.phone))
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
            // пациента текущая ПВТ важнее истории отдельных анализов. Модуль
            // «Противовирусная терапия» карточка проверяет сама.
            CoursesCard(
              patientId: _patient.id,
              patientName: _patient.fullName,
              mrn: _patient.mrn,
            ),
            // Файлы — до журналов исследований: выписка из другой клиники часто
            // и есть то, ради чего карту открыли.
            if (attachmentsOn) AttachmentsCard(patientId: _patient.id),
            // История посещений и денег (фаза 1 «Ибн Сина»): каждый визит со
            // статусом, выведенным из платежа (возвращённый — не «Оплачено»),
            // и платежи с долгами. Разделы сами проверяют модуль и право и
            // без них не запрашивают ничего.
            PatientVisitsCard(patientId: _patient.id),
            PatientMoneyCard(patientId: _patient.id),
            if (fibroscan != null) ...[
              _fibroscanSection(fibroscan),
              const SizedBox(height: 16),
            ],
            if (analyses != null) _analysesSection(analyses),
          ],
        ),
      ),
    );
  }

  /// График динамики по объединённым данным анализов и фиброскана.
  ///
  /// Рисуется, только когда загружены ВСЕ подключённые источники: смешивать
  /// загруженное с ещё не пришедшим — значит показать врачу неполный ряд как
  /// полный.
  ///
  /// Источник `null` — его модуль клинике не подключён. Тогда его рядов нет
  /// вовсе, а график строится из оставшегося. РАНЬШЕ график ждал оба журнала,
  /// и у клиники без фиброскана пропала бы и динамика анализов.
  Widget _trendSection(
    AsyncValue<List<AnalysisRecord>>? analyses,
    AsyncValue<List<FibroscanRecord>>? fibroscan,
  ) {
    if (analyses == null && fibroscan == null) return const SizedBox.shrink();
    final a = analyses == null
        ? const <AnalysisRecord>[]
        : analyses.valueOrNull;
    final f = fibroscan == null
        ? const <FibroscanRecord>[]
        : fibroscan.valueOrNull;
    if (a == null || f == null) return const SizedBox.shrink();
    // Флаги точек — по тому же правилу, что у журнала и печати: запись без
    // утверждённых норм в лаборатории красилась бы по черновым нормам.
    final series = buildTrendSeries(
      analyses: a,
      fibroscans: f,
      labWorkflow: ref.watch(labWorkflowOnProvider),
    );
    if (series.every((s) => !s.hasDynamics)) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: PatientTrendCard(
        series: series,
        // Черновики и «готово» лаборатории в график не идут (ревью фазы
        // 3) — сказано, сколько их; у «Цадмир» статусов нет, строки нет.
        // Заменённые редакцией (фаза 4) — не «не вошедшие»: их место на
        // кривой заняла исправленная редакция, когда её утвердят.
        unapprovedLeftOut: a
            .where((r) => !r.outOfUse && r.unapprovedLabResult && r.hasResult)
            .length,
      ),
    );
  }

  /// Секция «Приёмы врача» — первая настоящая ЭМК в карте.
  ///
  /// До неё «историей» пациента были два плоских журнала: анализы и фиброскан.
  /// Осмотра, жалоб, анамнеза и диагноза не существовало вовсе.
  Widget _encountersSection() {
    // Модуль «Приёмы врача» не подключён — ни секции, ни запроса: коллекцию
    // приёмов правила тогда закрывают, и секция показала бы отказ.
    if (!ref.watch(moduleOnProvider(kModEncounters))) {
      return const SizedBox.shrink();
    }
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

  /// Справочник направлений для подписи в шапке (обновляется в [build]).
  List<ReferralKind> _referralKinds = const <ReferralKind>[];

  Widget _header() {
    final age = _patient.age;
    final referral = _patient.referralLabelIn(_referralKinds);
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
      if (referral != null) _infoChip(Icons.alt_route_outlined, referral),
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
    // Справочник порогов — для стадии у записей без снимка заключения.
    // `null` (грузится или упал) — живую стадию не выводим, см. [_fibroStage].
    final refs = ref.watch(fibroRefsProvider).valueOrNull;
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
              final broken = items is FibroscanRecordList
                  ? items.unreadable
                  : 0;
              if (items.isEmpty && broken == 0) return const _EmptyRow();
              // Сноска нужна, только если в списке есть стадия, выведенная
              // по сегодняшнему справочнику, а не взятая из снимка заключения.
              final anyLive = items.any(
                (r) =>
                    _fibroStage(r, refs)?.fromSnapshot == false ||
                    _fibroSteatosis(r, refs)?.fromSnapshot == false,
              );
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final r in items)
                    _historyRow(
                      date: _isoToDmy(r.date),
                      title: r.diagnosis,
                      subtitle: _fibroSummary(r, refs),
                      voided: r.voided,
                      badgeColor: AppColors.tealDark,
                      badgeBg: AppColors.tealBg,
                      onTap: () => _showFibroscanDetail(r),
                    ),
                  if (anyLive)
                    const Text(
                      '* стадия выведена по текущим порогам справочника — '
                      'снимка заключения в записи нет',
                      style: TextStyle(fontSize: 11.5, color: AppColors.sub),
                    ),
                  if (broken > 0) _UnreadableNote(broken),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  /// Число без лишнего `.0`: `8.0` → `8`, `8.2` → `8.2`.
  static String _numStr(num v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toString();

  /// Стадия фиброза записи для показа: снимок заключения, а без него — по
  /// текущему справочнику.
  ///
  /// `null` — сказать нечего. У погашенной записи стадию не выводим: «F2»
  /// рядом с аннулированным измерением читается как действующий диагноз.
  /// Пока справочник не загрузился (или упал), живую стадию тоже не выводим:
  /// [stageForLsm] подставил бы стандартные пороги, а у клиники они могут
  /// быть другими, — и это была бы догадка, выданная за заключение.
  ({String label, bool fromSnapshot})? _fibroStage(
    FibroscanRecord r,
    List<FibroRef>? refs,
  ) {
    final lsm = r.lsm;
    if (r.voided || lsm == null) return null;
    final v = r.stageForDisplay(refs == null ? '' : stageForLsm(lsm, refs));
    return v.label.isEmpty ? null : v;
  }

  /// Степень стеатоза по CAP — по тем же правилам, что [_fibroStage].
  ({String label, bool fromSnapshot})? _fibroSteatosis(
    FibroscanRecord r,
    List<FibroRef>? refs,
  ) {
    final cap = r.cap;
    if (r.voided || cap == null) return null;
    final v = r.steatosisForDisplay(refs == null ? '' : gradeForCap(cap, refs));
    return v.label.isEmpty ? null : v;
  }

  /// «8.2 кПа · F2» — значение, единица и подпись (звёздочка — подпись не из
  /// снимка, см. сноску под списком).
  String _measure(
    num v,
    String unit,
    ({String label, bool fromSnapshot})? tag,
  ) {
    final base = '${_numStr(v)} $unit';
    if (tag == null) return base;
    return '$base · ${tag.label}${tag.fromSnapshot ? '' : '*'}';
  }

  /// Строка под заголовком записи фиброскана: цифры, ради которых карту и
  /// открывают. Раньше здесь был только диагноз, и за кПа и стадией врач шёл
  /// в журнал и искал пациента заново.
  String _fibroSummary(FibroscanRecord r, List<FibroRef>? refs) {
    if (r.voided) return 'Причина: ${r.voidReason ?? 'не указана'}';
    final parts = <String>[
      if (r.lsm != null) 'LSM ${_measure(r.lsm!, 'кПа', _fibroStage(r, refs))}',
      if (r.cap != null)
        'CAP ${_measure(r.cap!, 'дБ/м', _fibroSteatosis(r, refs))}',
      // Ненадёжная серия — рядом с цифрой, а не только в детали: стадия по
      // такому LSM может быть завышена.
      if (r.iqrMed != null && !isFibroIqrReliable(r.iqrMed!))
        'IQR/Med ${_numStr(r.iqrMed!)} % — низкая надёжность',
    ];
    return parts.isEmpty ? 'Измерения не внесены' : parts.join('  ·  ');
  }

  /// Детальный просмотр записи фиброскана — все поля через [showDetailSheet].
  void _showFibroscanDetail(FibroscanRecord r) {
    final refs = ref.read(fibroRefsProvider).valueOrNull;
    final stage = _fibroStage(r, refs);
    final steatosis = _fibroSteatosis(r, refs);
    final hasMeasures =
        r.lsm != null ||
        r.cap != null ||
        r.iqrMed != null ||
        r.validMeasurements != null;
    showDetailSheet(
      context,
      title: 'Фиброскан',
      rows: [
        // Первым, до цифр: погашенное измерение нельзя прочитать как
        // действующее.
        if (r.voided) ...[
          const DetailRow.section('Запись погашена'),
          DetailRow('Причина', r.voidReason ?? 'не указана', strong: true),
          const DetailRow(
            'Учёт',
            'Не участвует в расчётах и графиках динамики',
          ),
        ],
        DetailRow('Дата', _isoToDmy(r.date)),
        DetailRow('Диагноз', r.diagnosis, strong: true),
        const DetailRow.section('Измерения'),
        if (!hasMeasures) const DetailRow('Измерения', 'не внесены'),
        if (r.lsm != null)
          DetailRow(
            'LSM (фиброз)',
            _measure(r.lsm!, 'кПа', stage),
            strong: !r.voided,
          ),
        if (r.cap != null)
          DetailRow('CAP (стеатоз)', _measure(r.cap!, 'дБ/м', steatosis)),
        if (r.iqrMed != null)
          DetailRow(
            'IQR/Med',
            '${_numStr(r.iqrMed!)} % · ${fibroReliabilityLabel(r.iqrMed!)}',
          ),
        if (r.validMeasurements != null)
          DetailRow('Валидных измерений', '${r.validMeasurements}'),
        if (stage?.fromSnapshot == false || steatosis?.fromSnapshot == false)
          const DetailRow(
            '* Примечание',
            'Стадия выведена по текущим порогам справочника — снимка '
                'заключения в записи нет',
          ),
        // Стадия не показана, хотя LSM есть, — сказать почему, а не молчать.
        if (!r.voided && r.lsm != null && stage == null)
          DetailRow(
            'Стадия',
            refs == null
                ? 'не определена — справочник порогов не загрузился'
                : 'не определена — значение вне диапазонов справочника',
          ),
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
              final broken = items is AnalysisRecordList ? items.unreadable : 0;
              if (items.isEmpty && broken == 0) return const _EmptyRow();
              // Чем кончается ряд редакций заменённых (ревью D3): врач в
              // карте должен видеть, что прежнее значение ряда «не этого
              // пациента» — тоже не его пациента.
              final chains = SupersededChains.of(items);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (broken > 0) _UnreadableNote(broken),
                  for (final r in items)
                    _historyRow(
                      date: _isoToDmy(r.date),
                      title: r.analysisType,
                      subtitle: <String>[
                        ?patientCardStatusLine(
                          r,
                          labWorkflow: ref.watch(labWorkflowOnProvider),
                        ),
                        // Редакция (фаза 4) — номером и причиной: история
                        // исправлений видна прямо в карте, рядом с заменённой.
                        if (!r.outOfUse) ?revisionLine(r),
                        _analysisSummary(r, chains),
                      ].join(' · '),
                      // Заменённая редакцией — перечёркнута, как погашенная.
                      voided: r.outOfUse,
                      voidedLabel: r.voided ? 'погашено' : 'заменён',
                      badgeColor: AppColors.blue,
                      badgeBg: AppColors.blueBg,
                      onTap: () => _showAnalysisDetail(r, chains),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  /// Сколько отклонений перечислять в строке записи; остальные — «и ещё N».
  static const int _kAbnormalShown = 4;

  /// Стрелка отклонения по флагу из снимка: ↑/↓, критическое — двойная.
  static String _flagArrow(String? flag) => switch (flag) {
    kFlagHigh => '↑',
    kFlagCriticalHigh => '↑↑',
    kFlagLow => '↓',
    kFlagCriticalLow => '↓↓',
    _ => '',
  };

  /// «АЛТ 84 ↑» — показатель, значение и стрелка отклонения.
  static String _abnormalText(AnalysisValue v) {
    // Квалификатор — часть значения: «<5» без «<» читалось бы как
    // измеренные 5 (предел прибора выдавался за результат).
    final value = v.value != null
        ? '${v.qualifier ?? ''}${_numStr(v.value!)}'
        : (v.text ?? '').trim();
    return [
      v.name,
      if (value.isNotEmpty) value,
      _flagArrow(v.flag),
    ].where((s) => s.isNotEmpty).join(' ');
  }

  /// Строка под заголовком записи анализа: цифры, а не только вид и дата.
  ///
  /// Раньше карта показывала «Биохимия печени · 12.03» без единого значения,
  /// и за АЛТ и АСТ врач шёл в журнал и искал пациента заново.
  ///
  /// «Все в норме» говорим, только когда у КАЖДОГО внесённого показателя
  /// есть флаг «норма». Показатель без флага (правило нормы задано по полу, а
  /// пол в карте не указан) не оценён — и молча записать его в норму значило
  /// бы выдать незнание за здоровый результат.
  String _analysisSummary(AnalysisRecord r, SupersededChains chains) {
    // Категория «результат не этого пациента» (D3) — рядом с причиной.
    if (r.voided) return voidReasonLine(r);
    // Заменённая редакцией (фаза 4): когда и кем — вместо значений, как у
    // погашенной причина вместо значений.
    if (r.isSuperseded) {
      final me = ref.watch(authControllerProvider).user;
      return '${labMomentLabel(r.supersededAt)} · '
          '${revisionWhoLabel(r, meId: me?.id, meName: me?.fullName)}'
          '${chains.note(r)}';
    }
    if (!r.hasResult) return 'Результат ожидается';
    // Ни одного внесённого показателя — значит, результат одной строкой
    // (`hasResult` выше гарантирует, что она есть). Без этой ветки панель со
    // строкой-результатом показала бы «Показателей: 0, все в норме».
    // Нормы не утверждены (клиника с «Лабораторным процессом») — ни
    // «все в норме», ни «отклонений не отмечено»: оценивать было не по чему,
    // и это сказано (analysisNormsUnapproved — то же правило, что у журнала
    // анализов и печати).
    final unapproved = analysisNormsUnapproved(
      r,
      labWorkflow: ref.watch(labWorkflowOnProvider),
    );
    final measured = r.results.where((v) => v.hasValue).toList();
    if (measured.isEmpty) {
      final line = 'Результат: ${(r.result ?? '').trim()}';
      return unapproved ? '$line — $kNormsNotApprovedText' : line;
    }
    if (unapproved) {
      return 'Показателей: ${measured.length}; $kNormsNotApprovedText';
    }

    final abnormal = r.abnormal;
    if (abnormal.isNotEmpty) {
      final shown = abnormal.take(_kAbnormalShown).map(_abnormalText);
      final rest = abnormal.length - _kAbnormalShown;
      return [shown.join(', '), if (rest > 0) 'и ещё $rest'].join(' ');
    }
    final unrated = measured.where((v) => v.flag == null).length;
    if (unrated == 0) return 'Показателей: ${measured.length}, все в норме';
    return 'Показателей: ${measured.length}, отклонений не отмечено; '
        'без оценки нормы: $unrated';
  }

  /// Детальный просмотр записи анализа — все поля через [showDetailSheet].
  void _showAnalysisDetail(AnalysisRecord record, SupersededChains chains) {
    final lab = ref.read(labWorkflowOnProvider);
    final unapproved = analysisNormsUnapproved(record, labWorkflow: lab);
    // Без утверждённых норм — без норм и флагов у значений, даже если их
    // кто-то записал (как в журнале анализов).
    final r = withoutUnapprovedNorms(record, labWorkflow: lab);
    showDetailSheet(
      context,
      title: 'Анализ',
      rows: [
        // Первыми строками, до всего остального: погашенный результат нельзя
        // читать как действующий, и узнать об этом надо ДО того, как глаз
        // зацепится за цифру.
        if (r.voided) ...[
          const DetailRow.section('Запись погашена'),
          // Результат ДРУГОГО пациента (D3): врач в этой карте должен
          // понять, что значение не про его пациента, а не просто
          // «ошибочное».
          if (r.wrongPatientVoid)
            const DetailRow('Категория', kWrongPatientCategory, strong: true),
          DetailRow('Причина', r.voidReason ?? 'не указана', strong: true),
          const DetailRow(
            'Учёт',
            'Не участвует в расчётах и графиках динамики',
          ),
        ] else if (r.isSuperseded) ...[
          // Заменённая редакцией (фаза 4) — так же первой строкой.
          DetailRow.section(
            'Заменён редакцией ${r.replacedByRevisionNo}${chains.note(r)}',
          ),
          DetailRow(
            'Замена',
            supersededLine(
                  r,
                  meId: ref.read(authControllerProvider).user?.id,
                  meName: ref.read(authControllerProvider).user?.fullName,
                ) ??
                '',
            strong: true,
          ),
          const DetailRow(
            'Учёт',
            'Не участвует в расчётах, графиках динамики, выгрузке и печати',
          ),
        ],
        if (revisionLine(r) != null)
          DetailRow('Редакция', revisionLine(r)!, strong: true),
        DetailRow('Дата', _isoToDmy(r.date)),
        DetailRow('Вид анализа', r.analysisType, strong: true),
        if (r.result != null && r.result!.isNotEmpty)
          DetailRow('Результат', r.result!),
        if (!r.hasResult) const DetailRow('Результат', 'ожидается'),
        if (unapproved && r.hasResult)
          const DetailRow(
            'Нормы',
            '$kNormsNotApprovedText — отклонения не отмечены',
            strong: true,
          )
        else if (r.templateVersion != null)
          DetailRow('Нормы', 'утверждённая версия № ${r.templateVersion}'),
        // Панель — построчно: значение, норма и отклонение из СНИМКА,
        // сделанного при выпуске результата (как в журнале анализов).
        if (r.isPanel) ...[
          const DetailRow.section('Показатели'),
          for (final v in r.results)
            DetailRow(
              v.name,
              [
                v.display,
                if (v.refLabel != null) '(норма ${v.refLabel})',
                if (v.isAbnormal) '— ${v.flagLabel}',
                // Почему без оценки — словами («пол не указан»).
                if (!v.isAbnormal && v.flagNote != null) '— ${v.flagNote}',
              ].join(' '),
              strong: v.isAbnormal && !r.outOfUse,
            ),
          if (r.abnormal.isNotEmpty)
            DetailRow(
              'Отклонений',
              '${r.abnormal.length} из ${r.results.length}',
              strong: !r.outOfUse,
            ),
          if (r.hasCritical && !r.outOfUse)
            const DetailRow(
              'Внимание',
              'Есть критические значения — срочная консультация врача',
              strong: true,
            ),
        ],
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
    bool voided = false,
    // Подпись плашки выбывшей записи: «погашено» или «заменён» (редакция
    // анализа, фаза 4).
    String voidedLabel = 'погашено',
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
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    // Погашенная запись в карте выглядела действующей: врач
                    // видел аннулированный результат наравне с настоящими.
                    // Перечёркнутый серый заголовок и плашка различимы
                    // боковым зрением при пролистывании.
                    color: voided ? AppColors.sub : AppColors.ink,
                    decoration: voided ? TextDecoration.lineThrough : null,
                  ),
                ),
              ),
              if (voided) ...[
                Pill(
                  label: voidedLabel,
                  color: AppColors.red,
                  bg: AppColors.redBg,
                ),
                const SizedBox(width: 6),
              ],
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
              // У погашенной записи под заголовком — причина гашения.
              style: TextStyle(
                fontSize: 12.5,
                color: voided ? AppColors.red : AppColors.sub,
              ),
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

/// Поле «Направление» в форме карты пациента.
///
/// Тот же справочник клиники, что в Регистратуре, и тот же отбор
/// ([selectableReferralKinds]): раньше карта «направление → модуль» была
/// продублирована здесь, в одной из копий фильтровался только «Фиброскан», и
/// клинике без «Лаборатории» форма карты предлагала «Анализы», хотя
/// регистратура их скрывала.
///
/// Поле необязательное. Записанное в карту значение [stored], которое выбрать
/// заново нельзя («Анализы» сняты, направление скрыто, раздел выключен),
/// показано как «Анализы (архив)» и остаётся как есть, пока не выберут другое.
/// Раньше такое поле было ПУСТЫМ на экране, а при сохранении молча
/// переписывало старое значение: на экране «не указано», в базе «Анализы».
class PatientReferralField extends ConsumerWidget {
  const PatientReferralField({
    super.key,
    required this.stored,
    required this.value,
    required this.onChanged,
  });

  /// Направление, записанное в карту (до правки).
  final String? stored;

  /// Выбранное сейчас.
  final String? value;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final load = ref.watch(allReferralKindsProvider);
    if (!load.hasValue) {
      // Справочник не пришёл — показываем записанное как есть и не даём
      // менять: выбор из неполного списка выглядел бы как «других нет».
      final err = load.error;
      final label = referralLabel(stored, const <ReferralKind>[]);
      return InputDecorator(
        decoration: InputDecoration(
          labelText: 'Направление',
          helperText: err == null ? 'Список направлений загружается…' : null,
          errorText: err == null
              ? null
              : 'Список направлений не загрузился — направление останется '
                    'прежним',
          errorMaxLines: 2,
        ),
        child: Text(
          label.isEmpty ? 'не указано' : label,
          style: const TextStyle(color: AppColors.sub),
        ),
      );
    }
    final all = load.requireValue.kinds;
    final unverified = referralsUnverified(load.requireValue);
    final choices = referralChoices(
      selectable: selectableReferralKinds(
        all.where((k) => k.active),
        (m) => ref.watch(moduleOnProvider(m)),
      ),
      all: all,
      keep: <String?>[stored, value],
    );
    final current = value?.trim() ?? '';
    return DropdownButtonFormField<String>(
      key: const Key('patient-edit-referral'),
      initialValue: current.isEmpty ? null : current,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: 'Направление',
        // Как в Регистратуре: стандартный список из пустого кэша — не
        // список клиники, и это сказано.
        helperText: unverified ? kReferralsUnverified : null,
        helperMaxLines: 2,
        helperStyle: unverified
            ? const TextStyle(color: AppColors.amber, fontSize: 12)
            : null,
      ),
      items: [
        for (final c in choices)
          DropdownMenuItem(
            value: c.key,
            child: Text(
              c.label,
              overflow: TextOverflow.ellipsis,
              style: c.retired ? const TextStyle(color: AppColors.sub) : null,
            ),
          ),
      ],
      onChanged: onChanged,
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
                PatientReferralField(
                  stored: widget.patient.referral,
                  value: _referral,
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

/// Записи истории, которые пришли с сервера, но не разобрались.
///
/// В списке их нет, и без этой строки секция выглядела бы полной: врач
/// решил бы, что анализа или исследования не было, хотя оно в базе есть.
class _UnreadableNote extends StatelessWidget {
  const _UnreadableNote(this.count);

  final int count;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 6),
    child: Text(
      'Не удалось прочитать записей: $count — их нет в этом списке. '
      'Сообщите администратору.',
      style: const TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w600,
        color: AppColors.red,
      ),
    ),
  );
}
