import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/constants/search.dart';
import '../../../core/utils/input_formatters.dart';
import '../../audit/data/audit_repository.dart';
import '../../../core/search/patient_search_index.dart';
import '../domain/patient.dart';
import '../domain/patient_duplicates.dart';
import '../domain/patient_pin.dart';
import '../../../core/utils/error_reporter.dart';
import '../../../core/auth/platform_med_access.dart';

/// Результат поиска по картотеке.
class PatientSearchResult {
  const PatientSearchResult({
    required this.items,
    required this.truncated,
    required this.tooShort,
    this.scanIncomplete = false,
    this.offline = false,
    this.mrnUnchecked = false,
    this.byPin = false,
  });

  final List<Patient> items;

  /// Совпадений больше, чем показано. Экран ОБЯЗАН это сказать: молчаливое
  /// усечение — то, из-за чего заводят дубли карт.
  final bool truncated;

  /// Запрос короче минимума. Это НЕ «не найдено», и ответ должен быть другим.
  final bool tooShort;

  /// Искали НЕ ВЕЗДЕ — пустой список не даёт права сказать «такого пациента
  /// нет». Общий признак для всех причин: однофамильцев больше потолка
  /// выгрузки, не выполнился поиск по номеру карты ([mrnUnchecked]), ответ
  /// пришёл из офлайн-кэша ([offline]). Экран, который не различает причины,
  /// всё равно обязан не утверждать полноту по одному этому флагу.
  ///
  /// Отдельно от [truncated] — «показали не всё найденное» и «искали не
  /// везде» требуют разных действий от человека.
  final bool scanIncomplete;

  /// Сервер недоступен, ответ собран из кэша ЭТОГО устройства. В кэше лежат
  /// только карты, которые здесь уже открывались, поэтому пустой ответ —
  /// «на этом устройстве нет», а не «в картотеке нет». Всегда вместе со
  /// [scanIncomplete]. Отдельный флаг — чтобы экран мог назвать причину:
  /// «уточните запрос» тут не поможет, поможет связь.
  final bool offline;

  /// Точный поиск по номеру карты не выполнился (сбой запроса). Всегда
  /// вместе со [scanIncomplete].
  final bool mrnUnchecked;

  /// Искали ТОЧНО по ПИН ([pinFromQuery]): ни индекс префиксов, ни телефон,
  /// ни номер карты в этом поиске не участвуют. Экран говорит «карты с этим
  /// ПИН нет», а не «пациенты не найдены»: у карт без ПИН его просто нет, и
  /// человека надо направить искать по ФИО.
  final bool byPin;

  bool get isEmpty => items.isEmpty && !tooShort;
}

/// Счётчики пациентов по кодам МКБ.
///
/// [failed] — коды, которые посчитать НЕ удалось. Их нет в [counts], и это
/// не ноль: экран обязан назвать их, а не молча убрать когорту.
typedef IcdCounts = ({Map<String, int> counts, List<String> failed});

/// Карты одной когорты; `fromCache` — ответил офлайн-кэш устройства, а не
/// сервер, и список тогда неполный (см. [PatientsRepository.byIcd]).
typedef CohortPatients = ({List<Patient> items, bool fromCache});

/// Результат одной пачки переиндексации.
class ReindexPage {
  const ReindexPage({
    required this.done,
    required this.lastId,
    required this.exhausted,
  });

  /// Сколько карт в этой пачке реально переиндексировано.
  final int done;

  /// Идентификатор последнего документа пачки — курсор для следующей.
  final String? lastId;

  /// Картотека кончилась (страница пришла неполной).
  final bool exhausted;
}

/// Совпадения точного поиска по номеру карты; `fromCache` — ответ из
/// офлайн-кэша, а не с сервера.
typedef _MrnHits = ({List<Patient> items, bool fromCache});

/// Потолки выборок проверки дублей. Упёрлась выборка в потолок — проверка
/// говорит «проверены не все», а не «дублей нет».
///
/// По фамилии — с запасом на распространённые фамилии (одна выборка на
/// регистрацию новой карты, не на каждый символ). По дате рождения в одной
/// клинике совпадений единицы. По телефону — как прежний `findAllByPhone`:
/// номер, под которым больше десяти карт, — телефон регистратуры или ошибка.
const int kDuplicateNameScan = 300;
const int kDuplicateBirthScan = 100;
const int kDuplicatePhoneScan = 10;

final patientsRepositoryProvider = Provider<PatientsRepository>(
  (ref) => PatientsRepository(FirebaseFirestore.instance),
);

/// Сколько карт ещё не попало в поисковый индекс (`null` — посчитать не
/// удалось).
///
/// Сторож против тихой лжи: карта без индекса серверным поиском не находится,
/// и без этого счётчика поиск выглядел бы полным, будучи слепым к части
/// картотеки. Читают плашка на экране «Пациенты» и окно поиска пациента.
final unindexedCountProvider = FutureProvider.autoDispose<int?>(
  (ref) => ref.watch(patientsRepositoryProvider).unindexedCount(),
);

/// Картотека пациентов в **Firestore** (коллекция `patients`) — без бэкенда,
/// клиент пишет/читает напрямую (по образцу `analyses_repository`). Записи
/// отдаются свежими сверху (по `created_at`). Ключи документов — snake_case,
/// как ждёт [Patient]. № карты (`mrn`) выдаётся последовательно из счётчика
/// `counters/{clinic_id}__patients` в транзакции (счётчик — свой на клинику).
///
/// Мульти-клиничность: каждая запись штампуется `clinic_id` активной сессии
/// ([ClinicScope.current]), а все чтения фильтруются по нему — карты одной
/// клиники не видны другой.
class PatientsRepository {
  PatientsRepository(this._db);

  final FirebaseFirestore _db;

  CollectionReference<Map<String, dynamic>> get _col =>
      platformMedDb(_db).collection('patients');

  /// Список пациентов, свежие сверху. [q] — необязательный поиск по ФИО / №
  /// карты / телефону (фильтр на клиенте, т.к. Firestore не умеет подстроку).
  ///
  /// Важно: при активном поиске нельзя ограничивать выборку только свежими
  /// [limit] записями — иначе `.contains(...)` «видит» лишь последних N карт и
  /// старые пациенты не находятся. Поэтому под поиск берём широкий рабочий набор
  /// ([kSearchScanCeiling]), фильтруем его и лишь потом отдаём первые [limit]
  /// совпадений. Тот же приём применён в журналах анализов и фиброскана — см.
  /// `lib/core/constants/search.dart`.
  /// Результат поиска вместе с признаком «показано не всё».
  ///
  /// Раньше `list()` резал совпадения `.take(limit)` и молчал: при двенадцати
  /// однофамильцах регистратор видел восемь и заводил дубль. Теперь количество
  /// сверх лимита возвращается явно, и экран обязан о нём сказать.
  Future<PatientSearchResult> search({
    required String query,
    int limit = 8,
  }) async {
    // Полный ПИН — точный запрос по полю `pin`, и только он: четырнадцать
    // цифр не телефон и не номер карты. РАНЬШЕ они уходили в поиск по
    // телефону (последние девять цифр) и не находили ничего.
    final pin = pinFromQuery(query);
    if (pin != null) return _searchByPin(pin, limit);

    final needle = searchNeedle(query);

    // Номер карты в индекс префиксов не кладётся (см.
    // [buildPatientSearchPrefixes]) и ищется ТОЧНЫМ запросом по полю `mrn`.
    // Раньше этого запроса не было вовсе, хотя поле поиска обещало «№ карты»:
    // карта находилась по номеру лишь случайно, если цифры совпадали с
    // телефоном. Запрос идёт параллельно с поиском по индексу.
    final candidates = mrnCandidates(query);
    final mrnFuture = candidates.isEmpty
        ? Future<_MrnHits?>.value((items: const <Patient>[], fromCache: false))
        : _byMrn(candidates);

    if (needle == null) {
      final byMrn = await mrnFuture;
      // «5» — коротко для поиска по ФИО и телефону, но номер карты 00005
      // по нему найти можно и нужно.
      if (byMrn != null && byMrn.items.isNotEmpty) {
        return PatientSearchResult(
          items: byMrn.items,
          truncated: false,
          tooShort: false,
          scanIncomplete: byMrn.fromCache,
          offline: byMrn.fromCache,
        );
      }
      return const PatientSearchResult(
        items: <Patient>[],
        truncated: false,
        tooShort: true,
      );
    }

    // Сколько запрашивать — решает [searchFetchLimit]. Однословный запрос
    // индекс отбирает точно, и хватает `limit + 1`. Многословный сервер сузить
    // не может, поэтому под него берётся рабочий набор: РАНЬШЕ здесь тоже
    // стоял `limit + 1`, и среди двадцати Ивановых запрос «Иванов Иван»
    // разбирал девять и отвечал «не найдено», утверждая при этом, что показал
    // всё. Регистратор заводил дубль карты.
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('search_prefixes', arrayContains: needle)
        .limit(searchFetchLimit(query, limit))
        .get();

    final batch = refineSearchBatch<Patient>(
      fetched: snap.docs
          .map((d) => Patient.fromMap({...d.data(), 'id': d.id}))
          .toList(),
      query: query,
      limit: limit,
      fullNameOf: (p) => p.fullName,
      phoneOf: (p) => p.phone,
    );

    final byMrn = await mrnFuture;
    // Совпадение по номеру карты — точное, поэтому идёт первым.
    final seen = <String>{};
    final merged = <Patient>[
      for (final p in [...?byMrn?.items, ...batch.items])
        if (seen.add(p.id)) p,
    ];
    // Без связи `.get()` НЕ падает, а молча отвечает из офлайн-кэша
    // (persistenceEnabled), где лежат только карты, открывавшиеся на этом
    // устройстве. РАНЬШЕ такой ответ выдавался за поиск по всей картотеке:
    // пустой список при scanIncomplete=false, и Касса писала «Карта не
    // найдена», а окно поиска спасал лишь побочный эффект — офлайн падал
    // count() в стороже индекса.
    final offline = snap.metadata.isFromCache || (byMrn?.fromCache ?? false);
    final mrnUnchecked = byMrn == null;
    return PatientSearchResult(
      items: merged.take(limit).toList(),
      truncated: batch.truncated || merged.length > limit,
      tooShort: false,
      // Не удалось проверить номер карты или ответил кэш — значит, искали не
      // везде, и пустой список не даёт права сказать «такого пациента нет».
      scanIncomplete: batch.scanIncomplete || mrnUnchecked || offline,
      offline: offline,
      mrnUnchecked: mrnUnchecked,
    );
  }

  /// Поиск по ПИН — точное совпадение поля `pin`.
  ///
  /// Сбой запроса НЕ глотается: другого пути у этого поиска нет, и пустой
  /// список при сбое читался бы как «карты с этим ПИН нет». Вызывающие экраны
  /// уже отличают сбой поиска от «не найдено». Ответ из офлайн-кэша — «на
  /// этом устройстве нет», а не «в картотеке нет» ([offline]).
  Future<PatientSearchResult> _searchByPin(String pin, int limit) async {
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('pin', isEqualTo: pin)
        .limit(limit + 1)
        .get();
    final all = snap.docs
        .map((d) => Patient.fromMap({...d.data(), 'id': d.id}))
        .toList();
    final offline = snap.metadata.isFromCache;
    return PatientSearchResult(
      items: all.length > limit ? all.sublist(0, limit) : all,
      truncated: all.length > limit,
      tooShort: false,
      scanIncomplete: offline,
      offline: offline,
      byPin: true,
    );
  }

  /// Свежие карты для списка «Пациенты» без запроса — первые [limit] по дате
  /// регистрации, с честными признаками неполноты.
  ///
  /// РАНЬШЕ экран брал `list(limit: 300)` и сам ставил `truncated: false`:
  /// при картотеке больше трёхсот регистратор листал список и не узнавал,
  /// что старых карт в нём нет. Подпись «Загружено · N» жила только в полосе
  /// когорт, а полосы нет, пока нет ни одной когорты.
  Future<PatientSearchResult> recent({int limit = 300}) async {
    // На одну больше показываемого: лишний документ — единственный дешёвый
    // способ узнать, что карт больше.
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .orderBy('created_at', descending: true)
        .limit(limit + 1)
        .get();
    final all = snap.docs
        .map((d) => Patient.fromMap({...d.data(), 'id': d.id}))
        .toList();
    final offline = snap.metadata.isFromCache;
    return PatientSearchResult(
      items: all.length > limit ? all.sublist(0, limit) : all,
      truncated: all.length > limit,
      tooShort: false,
      // Из кэша — только то, что открывалось на этом устройстве.
      scanIncomplete: offline,
      offline: offline,
    );
  }

  /// Карты с номером из [candidates] или `null`, если запрос не удался.
  ///
  /// Сбой здесь не роняет весь поиск: по ФИО и телефону искать всё ещё можно,
  /// а неполноту поиска вызывающий код честно показывает. `fromCache` — ответ
  /// из офлайн-кэша: пустой список тогда значит «на этом устройстве нет».
  Future<_MrnHits?> _byMrn(List<String> candidates) async {
    try {
      final snap = await _col
          .where('clinic_id', isEqualTo: ClinicScope.current)
          .where('mrn', whereIn: candidates)
          .limit(5)
          .get();
      return (
        items: snap.docs
            .map((d) => Patient.fromMap({...d.data(), 'id': d.id}))
            .toList(),
        fromCache: snap.metadata.isFromCache,
      );
    } catch (e, st) {
      await reportError(
        e,
        module: 'patients',
        operation: 'search_mrn',
        stack: st,
      );
      return null;
    }
  }

  /// Сколько пациентов с каждым кодом МКБ.
  ///
  /// Считается АГРЕГАЦИЕЙ на сервере, по одному `count()` на код: длина
  /// загруженного списка в качестве «размера когорты» — это ответ «12 среди
  /// первых трёхсот», выданный за «12 всего». На такую цифру ссылаются в
  /// разговоре с минздравом, и врать в ней нельзя.
  ///
  /// Кодов в профильном справочнике десятки, запрос на каждый — это десятки
  /// дешёвых агрегаций раз в открытие экрана. Полный скан картотеки ради того
  /// же результата обошёлся бы дороже и рос бы с каждой новой картой.
  Future<IcdCounts> countByIcd(List<String> codes) async {
    final out = <String, int>{};
    final failed = <String>[];
    for (final code in codes) {
      try {
        final agg = await _col
            .where('clinic_id', isEqualTo: ClinicScope.current)
            .where('icd_code', isEqualTo: code)
            .count()
            .get();
        final n = agg.count;
        // Агрегат без числа — тоже «не посчитали», а не ноль.
        if (n == null) {
          failed.add(code);
        } else if (n > 0) {
          out[code] = n;
        }
      } catch (e) {
        // Один недоступный код не должен обнулять весь регистр: остальные
        // считаются. Но и пропадать молча он не должен — РАНЬШЕ код просто
        // пропускался, чип строился только для n > 0, и когорта с
        // пациентами исчезала с экрана, будто их нет.
        failed.add(code);
        await reportError(e, module: 'patients', operation: 'cohort_count');
      }
    }
    return (counts: out, failed: failed);
  }

  /// Пациенты одной когорты — серверной выборкой, а не фильтром загруженного.
  ///
  /// `fromCache` — ответ собран из офлайн-кэша устройства. Без связи `.get()`
  /// не падает, а отдаёт только карты, которые здесь уже открывались, вплоть
  /// до пустого списка. РАНЬШЕ возвращался голый список, и экран без связи
  /// показывал три карты как всю когорту или писал «В этой когорте
  /// пациентов нет» под чипом «B18.2 · 143», посчитанным на сервере.
  Future<CohortPatients> byIcd(String code, {int limit = 300}) async {
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('icd_code', isEqualTo: code)
        .limit(limit)
        .get();
    return (
      items:
          snap.docs
              .map((d) => Patient.fromMap({...d.data(), 'id': d.id}))
              .toList()
            ..sort((a, b) => a.fullName.compareTo(b.fullName)),
      fromCache: snap.metadata.isFromCache,
    );
  }

  /// Сколько карт ещё не проиндексировано.
  ///
  /// Сторож против НОВОЙ тихой лжи: после перехода на индекс старые карты
  /// перестают находиться, и без этой проверки поиск выглядел бы полным, будучи
  /// слепым к половине картотеки. Возвращает `null`, если посчитать не вышло —
  /// тогда экран молчит, а не выдумывает ноль.
  Future<int?> unindexedCount() async {
    try {
      final all = await _col
          .where('clinic_id', isEqualTo: ClinicScope.current)
          .count()
          .get();
      final indexed = await _col
          .where('clinic_id', isEqualTo: ClinicScope.current)
          .where('search_v', isEqualTo: kSearchIndexVersion)
          .count()
          .get();
      final total = all.count ?? 0;
      final ok = indexed.count ?? 0;
      return total - ok;
    } catch (e) {
      await reportError(e, module: 'patients', operation: 'index_count');
      return null;
    }
  }

  /// Переиндексирует ВСЮ картотеку клиники, пачка за пачкой, до конца.
  /// Возвращает, сколько карт обновлено.
  ///
  /// Цикл по КУРСОРУ, а не до первой пустой пачки: остановка по «пачка
  /// ничего не изменила» выдыхалась на первой же странице, где все карты уже
  /// проиндексированы, и остальная картотека оставалась вне поиска навсегда.
  /// Признак завершения — неполная страница.
  Future<int> reindexAll() async {
    var total = 0;
    String? cursor;
    // Предохранитель от бесконечного цикла, если курсор перестанет двигаться:
    // 200 страниц по 200 карт — 40 000 карт, больше любой картотеки центра.
    for (var pages = 0; pages < 200; pages++) {
      final page = await reindex(startAfterId: cursor);
      total += page.done;
      if (page.exhausted || page.lastId == null) break;
      cursor = page.lastId;
    }
    return total;
  }

  /// Переиндексирует одну ПАЧКУ карт и отдаёт курсор на следующую.
  ///
  /// РАНЬШЕ ЗДЕСЬ НЕ БЫЛО КУРСОРА: запрос брал первые `batchSize` документов
  /// без сортировки и без фильтра, а Firestore применяет неявный порядок по
  /// `__name__` — то есть каждый вызов возвращал ОДНИ И ТЕ ЖЕ 200 карт. Цикл
  /// на экране останавливается, когда пачка ничего не изменила, поэтому
  /// переиндексация выдыхалась на первой же странице: карты после двухсотой не
  /// индексировались никогда и поиском не находились, а плашка «N карт не
  /// попали в индекс» висела вечно. Регистратор, не нашедший карту, заводил
  /// дубль.
  ///
  /// Фильтровать по `search_v` в запросе нельзя: `!=` и `<` в Firestore
  /// ИСКЛЮЧАЮТ документы, у которых поля нет вовсе, — а это ровно те карты,
  /// которые и надо переиндексировать. Поэтому идём курсором по всем и
  /// пропускаем уже проиндексированные на клиенте.
  Future<ReindexPage> reindex({
    int batchSize = 200,
    String? startAfterId,
  }) async {
    var q = _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .orderBy(FieldPath.documentId);
    if (startAfterId != null) q = q.startAfter(<Object?>[startAfterId]);
    final snap = await q.limit(batchSize).get();

    var done = 0;
    final batch = _db.batch();
    for (final d in snap.docs) {
      final data = d.data();
      if (data['search_v'] == kSearchIndexVersion) continue;
      final p = Patient.fromMap({...data, 'id': d.id});
      batch.update(d.reference, <String, dynamic>{
        'search_prefixes': buildPatientSearchPrefixes(
          fullName: p.fullName,
          phone: p.phone,
        ).toList(),
        'search_v': kSearchIndexVersion,
      });
      done++;
    }
    if (done > 0) await batch.commit();

    return ReindexPage(
      done: done,
      lastId: snap.docs.isEmpty ? null : snap.docs.last.id,
      // Неполная страница означает, что картотека кончилась. Это единственный
      // честный признак завершения: `done == 0` означает лишь «в этой пачке
      // всё уже проиндексировано», и останавливаться по нему — как раз та
      // ошибка, из-за которой переиндексация не доходила до конца.
      exhausted: snap.docs.length < batchSize,
    );
  }

  /// ВСЕ карты с этим номером `+996XXXXXXXXX` — для выявления дублей при
  /// регистрации.
  ///
  /// РАНЬШЕ ЗДЕСЬ БЫЛ `findByPhone` с `.limit(1)` без сортировки, то есть
  /// Firestore отдавал ПРОИЗВОЛЬНУЮ из подходящих карт. В Кыргызстане один
  /// номер на семью — обычное дело, и регистратору показывали «карта уже есть:
  /// Иванова Мария» при регистрации её сына. Нажатие «Использовать» вешало
  /// приём, а потом и результаты анализов, на чужую карту.
  ///
  /// Теперь возвращаются все совпадения, и решение «которая из них» принимает
  /// человек, а не порядок документов в индексе. Сортировка по дате создания
  /// задаёт устойчивый порядок: список не должен перетасовываться между
  /// открытиями.
  ///
  /// Потолок намеренно низкий: номер, под которым заведено больше десяти карт,
  /// — это либо телефон регистратуры, вписанный всем подряд, либо ошибка ввода,
  /// и тогда дедуп по телефону смысла не имеет.
  Future<List<Patient>> findAllByPhone(String phone, {int limit = 10}) async {
    final normalized = assembleUzPhone(extractUzPhoneLocal(phone));
    if (normalized == null) return const <Patient>[];
    final snap = await _col
        .where('clinic_id', isEqualTo: ClinicScope.current)
        .where('phone', isEqualTo: normalized)
        .orderBy('created_at')
        .limit(limit)
        .get();
    return snap.docs
        .map((d) => Patient.fromMap({...d.data(), 'id': d.id}))
        .toList();
  }

  /// Проверка дублей перед созданием карты: ФИО + дата рождения и телефон.
  ///
  /// Три выборки и подсчёт индекса, каждая — со своим признаком неполноты:
  ///  * по ФИО — индекс префиксов по самому длинному слову фамилии и имени
  ///    (находит карты с полной датой и со старым одним годом рождения, но
  ///    только проиндексированные);
  ///  * по дате рождения — точное `birth_date` (находит и карты вне индекса,
  ///    если у них есть полная дата);
  ///  * по телефону — как раньше: один номер на семью, решает человек;
  ///  * сколько карт вне индекса — без этого «по ФИО не нашлось» могло
  ///    значить «не нашлось среди видимых поиску».
  ///
  /// Сбой выборки НЕ роняет проверку: остальные выборки всё равно полезны, а
  /// пробел возвращается в [DuplicateCheck.gaps] и экран называет его
  /// словами. «Дублей нет» допустимо только при [DuplicateCheck.complete].
  Future<DuplicateCheck> checkDuplicates(PatientDraft draft) async {
    final needle = duplicateNameNeedle(draft.lastName, draft.firstName);
    final phone = assembleUzPhone(extractUzPhoneLocal(draft.phone));

    // Каждый запрос — отдельным оператором (сторож индексов разбирает
    // цепочку до `;` и склеил бы соседние запросы в один несуществующий).
    final nameF = needle == null
        ? Future<QuerySnapshot<Map<String, dynamic>>?>.value()
        : _tryGet(
            () => _col
                .where('clinic_id', isEqualTo: ClinicScope.current)
                .where('search_prefixes', arrayContains: needle)
                .limit(kDuplicateNameScan + 1)
                .get(),
            'duplicates_name',
          );
    final birthF = _tryGet(
      () => _col
          .where('clinic_id', isEqualTo: ClinicScope.current)
          .where('birth_date', isEqualTo: draft.birthIso)
          .limit(kDuplicateBirthScan + 1)
          .get(),
      'duplicates_birth',
    );
    final phoneF = phone == null
        ? Future<QuerySnapshot<Map<String, dynamic>>?>.value()
        : _tryGet(
            () => _col
                .where('clinic_id', isEqualTo: ClinicScope.current)
                .where('phone', isEqualTo: phone)
                .orderBy('created_at')
                .limit(kDuplicatePhoneScan + 1)
                .get(),
            'duplicates_phone',
          );
    final unindexedF = unindexedCount();

    final nameSnap = await nameF;
    final birthSnap = await birthF;
    final phoneSnap = await phoneF;
    final unindexed = await unindexedF;

    List<Patient>? parse(QuerySnapshot<Map<String, dynamic>>? s, int cap) {
      if (s == null) return null;
      final all = s.docs
          .map((d) => Patient.fromMap({...d.data(), 'id': d.id}))
          .toList();
      return all.length > cap ? all.sublist(0, cap) : all;
    }

    bool capped(QuerySnapshot<Map<String, dynamic>>? s, int cap) =>
        s != null && s.docs.length > cap;

    final offline = <QuerySnapshot<Map<String, dynamic>>?>[
      nameSnap,
      birthSnap,
      phoneSnap,
    ].any((s) => s?.metadata.isFromCache ?? false);

    return buildDuplicateCheck(
      draft: draft,
      byName: parse(nameSnap, kDuplicateNameScan),
      nameCapped: capped(nameSnap, kDuplicateNameScan),
      nameSkipped: needle == null,
      byBirth: parse(birthSnap, kDuplicateBirthScan),
      birthCapped: capped(birthSnap, kDuplicateBirthScan),
      byPhone: parse(phoneSnap, kDuplicatePhoneScan),
      phoneCapped: capped(phoneSnap, kDuplicatePhoneScan),
      phoneSkipped: phone == null,
      offline: offline,
      unindexed: unindexed,
    );
  }

  /// Запрос проверки дублей; `null` — не выполнился (причина — в журнал
  /// ошибок, без ФИО и телефона).
  Future<QuerySnapshot<Map<String, dynamic>>?> _tryGet(
    Future<QuerySnapshot<Map<String, dynamic>>> Function() run,
    String operation,
  ) async {
    try {
      return await run();
    } catch (e, st) {
      await reportError(e, module: 'patients', operation: operation, stack: st);
      return null;
    }
  }

  /// Одна карта по id документа. Изоляция по клинике: карта чужой клиники
  /// (или отсутствующая) «не существует» для этой сессии — возвращается пустая
  /// карта с одним лишь id (как и раньше при отсутствии документа), чтобы не
  /// менять контракт вызова.
  Future<Patient> byId(String id) async {
    final doc = await _col.doc(id).get();
    final data = doc.data();
    if (data == null || data['clinic_id'] != ClinicScope.current) {
      return Patient.fromMap({'id': doc.id});
    }
    return Patient.fromMap({...data, 'id': doc.id});
  }

  /// Следующий № карты из счётчика `counters/{clinic_id}__patients` (атомарно,
  /// транзакцией). Счётчик — свой на каждую клинику, поэтому нумерация карт не
  /// пересекается между клиниками.
  Future<String> _nextMrn() async {
    final counter = _db
        .collection('counters')
        .doc('${ClinicScope.current}__patients');
    final seq = await _db.runTransaction<int>((tx) async {
      final snap = await tx.get(counter);
      final current = (snap.data()?['seq'] as num?)?.toInt() ?? 0;
      final next = current + 1;
      tx.set(counter, <String, dynamic>{'seq': next}, SetOptions(merge: true));
      return next;
    });
    return seq.toString().padLeft(5, '0');
  }

  /// Регистрирует пациента. Пустые необязательные поля не пишутся.
  ///
  /// [birthDate] — полная дата рождения (когда известна): пишется как ISO
  /// `birth_date` (`ГГГГ-ММ-ДД`), а [birthYear] всегда сохраняется отдельно
  /// (обратная совместимость с денормализацией визитов и поиском фиброскана).
  /// Если [birthDate] задана — год берётся из неё.
  Future<Patient> create({
    required String lastName,
    required String firstName,
    String? middleName,
    String? sex,
    String? address,
    String? pin,
    String? email,
    String? bloodGroup,
    String? rhFactor,
    String? allergies,
    String? icdCode,
    required int birthYear,
    DateTime? birthDate,
    String? phone,
    String? disease,
    String? referral,
    String? consultation,
    bool? messagingConsent,
    String? duplicateNote,
  }) async {
    final mrn = await _nextMrn();
    final year = birthDate?.year ?? birthYear;
    final ref = await _col.add(<String, dynamic>{
      'mrn': mrn,
      'last_name': lastName.trim(),
      'first_name': firstName.trim(),
      if (_clean(middleName) != null) 'middle_name': _clean(middleName),
      // Пол — необязательный, но от него зависят референсы анализов по полу.
      if (_clean(sex) != null) 'sex': _clean(sex),
      if (_clean(address) != null) 'address': _clean(address),
      if (_clean(pin) != null) 'pin': _clean(pin),
      if (_clean(email) != null) 'email': _clean(email),
      if (_clean(bloodGroup) != null) 'blood_group': _clean(bloodGroup),
      if (_clean(rhFactor) != null) 'rh_factor': _clean(rhFactor),
      if (_clean(allergies) != null) 'allergies': _clean(allergies),
      if (_clean(icdCode) != null) 'icd_code': _clean(icdCode),
      'birth_year': year,
      if (birthDate != null) 'birth_date': _isoDate(birthDate),
      if (_clean(phone) != null) 'phone': _clean(phone),
      // Поисковый индекс. Пишется в ОБОИХ путях записи карты — пропуск хотя бы
      // одного сделал бы карту невидимой для поиска молча.
      'search_prefixes': buildPatientSearchPrefixes(
        fullName:
            '${lastName.trim()} ${firstName.trim()} '
            '${_clean(middleName) ?? ''}',
        phone: _clean(phone),
      ).toList(),
      'search_v': kSearchIndexVersion,
      // Согласие на сообщения: null не пишем — «не спрашивали» это
      // отсутствие поля, а не сохранённое «нет».
      'messaging_consent': ?messagingConsent,
      if (_clean(disease) != null) 'disease': _clean(disease),
      if (_clean(referral) != null) 'referral': _clean(referral),
      if (_clean(consultation) != null) 'consultation': _clean(consultation),
      'clinic_id': ClinicScope.current,
      'created_at': FieldValue.serverTimestamp(),
      'created_by': FirebaseAuth.instance.currentUser?.uid,
    });
    final doc = await ref.get();
    final patient = Patient.fromMap({...?doc.data(), 'id': doc.id});
    // [duplicateNote] — решение регистратора в окне дублей (см.
    // [duplicateAuditNote]): «создана при похожих картах №… : причина» или
    // «проверка дублей неполная: …». Без этой строки вторая карта человека
    // в журнале ничем не отличалась бы от первой, и разбирать дубль было бы
    // не по чему.
    final note = duplicateNote?.trim();
    await logAudit(
      module: 'patients',
      entity: 'patient',
      entityId: patient.id,
      action: 'create',
      summary: note == null || note.isEmpty
          ? '№ ${patient.mrn} · ${patient.fullName}'
          : '№ ${patient.mrn} · ${patient.fullName} · $note',
      changes: note == null || note.isEmpty
          ? null
          : <String, dynamic>{'duplicate_note': note},
    );
    return patient;
  }

  /// Обновляет карту (форма редактирования отдаёт полный набор полей; пустые
  /// значения очищают поле). № карты и дата регистрации не меняются.
  ///
  /// [birthDate] пишется только когда задана (ISO `birth_date`); если она
  /// `null` (у старой карты известен лишь год) — поле `birth_date` не трогаем,
  /// чтобы не терять и не фабриковать день/месяц. [birthYear] пишется всегда.
  Future<Patient> update(
    String id, {
    required String lastName,
    required String firstName,
    String? middleName,
    String? sex,
    String? address,
    String? pin,
    String? email,
    String? bloodGroup,
    String? rhFactor,
    String? allergies,
    String? icdCode,
    required int birthYear,
    DateTime? birthDate,
    String? phone,
    String? disease,
    String? referral,
    String? consultation,
    bool? messagingConsent,
  }) async {
    final year = birthDate?.year ?? birthYear;
    // Карта ДО правки — для «было/стало» в журнале (фаза 5б, [auditDiff]).
    // Правка идёт на месте: после update() прежних значений нет нигде.
    // Не прочиталась (нет связи и нет в кэше) — журнал без разницы, а
    // правка карты от этого не зависит.
    Map<String, dynamic>? prev;
    try {
      prev = (await _col.doc(id).get()).data();
    } catch (_) {
      prev = null;
    }
    final data = <String, dynamic>{
      'last_name': lastName.trim(),
      'first_name': firstName.trim(),
      'middle_name': _clean(middleName),
      'sex': _clean(sex),
      'address': _clean(address),
      'pin': _clean(pin),
      'email': _clean(email),
      'blood_group': _clean(bloodGroup),
      'rh_factor': _clean(rhFactor),
      'allergies': _clean(allergies),
      'icd_code': _clean(icdCode),
      'birth_year': year,
      if (birthDate != null) 'birth_date': _isoDate(birthDate),
      'phone': _clean(phone),
      'search_prefixes': buildPatientSearchPrefixes(
        fullName:
            '${lastName.trim()} ${firstName.trim()} '
            '${_clean(middleName) ?? ''}',
        phone: _clean(phone),
      ).toList(),
      'search_v': kSearchIndexVersion,
      // На правке карты согласие пишем всегда, включая явное «нет»:
      // отказ пациента — это факт, который должен сохраниться.
      'messaging_consent': messagingConsent ?? FieldValue.delete(),
      'disease': _clean(disease),
      'referral': _clean(referral),
      'consultation': _clean(consultation),
      'clinic_id': ClinicScope.current,
      'updated_by': FirebaseAuth.instance.currentUser?.uid,
      'updated_at': FieldValue.serverTimestamp(),
    };
    await _col.doc(id).update(data);
    final patient = await byId(id);
    await logAudit(
      module: 'patients',
      entity: 'patient',
      entityId: id,
      action: 'update',
      summary: '№ ${patient.mrn} · ${patient.fullName}',
      changes: prev == null ? null : patientAuditChanges(prev, data),
    );
    return patient;
  }

  /// `ГГГГ-ММ-ДД` из [d] (календарная дата, как ждёт [Patient.fromMap]).
  static String _isoDate(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  static String? _clean(String? v) {
    final t = v?.trim();
    return (t == null || t.isEmpty) ? null : t;
  }
}

/// Одна карта пациента по id (используется карточкой врача и историей визитов).
final patientByIdProvider = FutureProvider.autoDispose.family<Patient, String>(
  (ref, id) => ref.watch(patientsRepositoryProvider).byId(id),
);

/// «Было/стало» правки карты для журнала (фаза 5б): только изменённые поля
/// карты, без поискового индекса и служебных меток. Удаление поля
/// (`FieldValue.delete()`) — это `to: null`.
Map<String, dynamic> patientAuditChanges(
  Map<String, dynamic> prev,
  Map<String, dynamic> data,
) => auditDiff(prev, <String, Object?>{
  for (final e in data.entries)
    if (e.key != 'search_prefixes' &&
        e.key != 'search_v' &&
        e.key != 'clinic_id')
      e.key: e.value is FieldValue ? null : e.value,
});
