import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/clinic_types.dart';
import '../../../core/auth/module_access.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/confirm_dialog.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../analysis_types/data/analysis_types_repository.dart';
import '../../analysis_types/domain/analysis_type.dart';
import '../../auth/application/auth_controller.dart';
import '../../lab_refs/domain/lab_workflow_gate.dart';
import '../../payments/data/services_repository.dart';
import '../../payments/domain/service_item.dart';
import '../../service_costing/presentation/service_materials_sheet.dart';
import '../data/referral_kinds_repository.dart';
import '../domain/lab_price_list.dart';
import '../domain/referral_kind.dart';
import '../domain/service_lab_link.dart';
import 'direction_dialogs.dart';
import 'directions_logic.dart';
import 'lab_price_seed_dialog.dart';

/// Подпись «нет цены» — одна на экран и на тесты (общая с Регистратурой и
/// «Кассой»).
const String kNoPriceLabel = kServiceNoPriceLabel;

/// Пояснения в карточке направления, чьи услуги Регистратура не предлагает.
const String kHiddenDirectionServicesNote =
    'Направление скрыто — его услуги в Регистратуре не предлагаются.';
const String kTargetOffDirectionServicesNote =
    'Раздел направления выключен — его услуги в Регистратуре не '
    'предлагаются.';

/// Пояснение к «Без направления». Совпадает с тем, что делает Регистратура
/// (`servicesForReferral`): такие услуги видны там отдельной группой при
/// ЛЮБОМ направлении. Раньше здесь было написано, что Регистратура их не
/// предложит, — администратор верил экрану, а регистратор видел их у
/// каждого направления.
const String kUnassignedServicesNote =
    'Услуги, заведённые до направлений. В Регистратуре они видны отдельной '
    'группой «Без направления» при любом направлении — перенесите каждую в '
    'своё, чтобы её выбирали внутри направления.';

/// Пометка услуги, чей ключ направления в справочнике клиники не найден:
/// Регистратура не показывает её ни в одном направлении и не считает «без
/// направления».
const String kUnknownDirectionServiceNote = 'в Регистратуре не предлагается';

/// Полоса экрана у владельца платформы в чужой клинике
/// ([ClinicScope.isForeign]): направления и прайс правила пишут только в
/// своей клинике (`createSameClinic()`), поэтому кнопки правки скрыты.
const String kDirectionsForeignNote =
    'Вы смотрите чужую клинику как владелец платформы. Направления и цены '
    'ведёт сама клиника: сервер примет правку только от её сотрудников, '
    'поэтому кнопки правки скрыты.';

/// Показывать ли «Заполнить из прайса лаборатории»: только администратору
/// клиники (супер-админу — право `services.manage` есть и у Ресепшена, но
/// стартовый прайс клиники заводит тот, кто за неё отвечает), при включённой
/// «Кассе» (без неё правила не пишут услуги) и не в чужой клинике.
bool labPriceSeedAllowed({
  required bool isSuperuser,
  required bool paymentsOn,
  required bool foreign,
}) => isSuperuser && paymentsOn && !foreign;

/// «Направления и услуги» ('/directions') — справочник направлений клиники и
/// её прайс, разложенный по ним.
///
/// ЗАЧЕМ ОДИН ЭКРАН. В Регистратуре сначала выбирают направление, затем
/// услугу ЭТОГО направления с её фиксированной ценой. Раньше направления
/// были тремя константами в коде, а прайс — отдельным экраном, открывавшимся
/// только из шапки «Кассы»: связать услугу с направлением было негде, а
/// регистратор вписывал «свою услугу» с ценой от руки на каждом приёме.
///
/// Доступ — право `services.manage` (Ресепшен, супер-админ клиники): цену и
/// то, к чему она привязана, ведёт одна роль. Без модуля «Касса» правила не
/// дают записывать услуги — экран говорит это словами, направления при этом
/// настраиваются.
class DirectionsScreen extends ConsumerStatefulWidget {
  const DirectionsScreen({super.key});

  @override
  ConsumerState<DirectionsScreen> createState() => _DirectionsScreenState();
}

class _DirectionsScreenState extends ConsumerState<DirectionsScreen> {
  bool _busy = false;

  static const _title = 'Направления и услуги';

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authControllerProvider).user;
    if (!(user?.can('services.manage') ?? false)) {
      return Scaffold(
        backgroundColor: AppColors.bg,
        appBar: AppBar(title: const Text(_title)),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Нет доступа к направлениям и услугам. Их ведёт сотрудник с '
              'правом «Услуги: управление» (Ресепшен) или супер-админ '
              'клиники.',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.sub),
            ),
          ),
        ),
      );
    }

    final kinds = ref.watch(allReferralKindsProvider);
    final services = ref.watch(allServicesProvider);
    // Чужая клиника владельца платформы: правила дают только читать.
    final readOnly = ClinicScope.isForeign;
    // Правила пишут `services` только при модуле «Касса»: без него кнопки
    // услуг вели бы к отказу «недостаточно прав» без объяснения.
    final paymentsOn = ref.watch(moduleOnProvider(kModPayments));
    // Нормы расхода — модуль «Нормы расхода и себестоимость»: без него
    // коллекция норм закрыта правилами, и лист норм открывался бы ошибкой.
    final costingOn = ref.watch(moduleOnProvider(kModCosting));
    // Включены ли разделы, куда ведут направления. Здесь, в build экрана:
    // карточки строятся внутри AsyncValueWidget, где `ref.watch` экрана
    // звать нельзя.
    final targetsOn = <String, bool>{
      for (final k in kinds.valueOrNull?.kinds ?? const <ReferralKind>[])
        if (k.targetModule != null)
          k.targetModule!: ref.watch(moduleOnProvider(k.targetModule!)),
    };
    // Связь услуг с видами анализов — только у клиники с «Лабораторным
    // процессом» (фаза 3, P1). У «Цадмир» справочник анализов здесь не
    // читается вовсе, и строки услуг прежние.
    final labOn = ref.watch(labWorkflowOnProvider);
    final labTypes = labOn ? ref.watch(analysisTypesProvider) : null;
    final typesById = labTypes?.valueOrNull == null
        ? null
        : <String, AnalysisType>{
            for (final t in labTypes!.valueOrNull!) t.id: t,
          };

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(
        title: const Text(_title),
        actions: [
          if (labPriceSeedAllowed(
            isSuperuser: user?.isSuperuser ?? false,
            paymentsOn: paymentsOn,
            foreign: readOnly,
          ))
            IconButton(
              tooltip: 'Заполнить из прайса лаборатории',
              icon: const Icon(Icons.science_outlined, size: 20),
              onPressed: _busy ? null : _seedLabPrice,
            ),
          if (paymentsOn && !readOnly)
            IconButton(
              tooltip: 'Добавить стандартные услуги',
              icon: const Icon(Icons.playlist_add, size: 20),
              onPressed: _busy ? null : _seedServices,
            ),
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh, size: 20),
            onPressed: _busy ? null : _refresh,
          ),
        ],
        bottom: _busy
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2),
                child: LinearProgressIndicator(minHeight: 2),
              )
            : null,
      ),
      floatingActionButton: readOnly
          ? null
          : FloatingActionButton.extended(
              onPressed: _busy ? null : () => _addDirection(kinds.valueOrNull),
              icon: const Icon(Icons.add),
              label: const Text('Направление'),
            ),
      body: SafeArea(
        child: AsyncValueWidget<ReferralKindsLoad>(
          value: kinds,
          onRetry: () => ref.invalidate(allReferralKindsProvider),
          builder: (load) => _body(
            load,
            services,
            // Правки нет — кнопки услуг прячутся тем же путём, что без
            // «Кассы»; почему — говорит своя полоса.
            paymentsOn && !readOnly,
            costingOn,
            targetsOn,
            readOnly: readOnly,
            paymentsModuleOn: paymentsOn,
            labTypes: labTypes,
            typesById: typesById,
          ),
        ),
      ),
    );
  }

  Widget _body(
    ReferralKindsLoad load,
    AsyncValue<List<ServiceItem>> services,
    bool paymentsOn,
    bool costingOn,
    Map<String, bool> targetsOn, {
    bool readOnly = false,
    bool paymentsModuleOn = true,
    AsyncValue<List<AnalysisType>>? labTypes,
    Map<String, AnalysisType>? typesById,
  }) {
    final list = services.valueOrNull;
    final layout = layoutDirections(load.kinds, list ?? const <ServiceItem>[]);
    final ids = [for (final k in load.kinds) k.id];
    // Услуги неизвестны (грузятся или запрос упал) — карточки говорят это,
    // а не «услуг нет».
    final servicesState = list != null
        ? null
        : services.hasError
        ? 'услуги не загрузились'
        : 'загрузка услуг…';

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Padding(
                  padding: EdgeInsets.only(bottom: 12),
                  child: Text(
                    'При регистрации выбирают направление, затем — услугу '
                    'этого направления. Цена услуги фиксированная: '
                    'регистратор её не вводит.',
                    style: TextStyle(fontSize: 13, color: AppColors.sub),
                  ),
                ),
                if (readOnly)
                  const _Banner(
                    kind: BadgeKind.warning,
                    title: 'Только просмотр',
                    text: kDirectionsForeignNote,
                  ),
                if (load.standardFallback && !readOnly) _fallbackBanner(load),
                if (!paymentsModuleOn)
                  const _Banner(
                    kind: BadgeKind.info,
                    title: 'Модуль «Касса» у клиники выключен',
                    text:
                        'Услуги и цены не заводятся и не правятся: правила '
                        'доступа разрешают прайс только вместе с кассой. '
                        'Направления настраиваются как обычно.',
                  ),
                if (labTypes != null && labTypes.hasError && typesById == null)
                  _Banner(
                    kind: BadgeKind.warning,
                    title: 'Справочник анализов не загрузился',
                    text:
                        '${friendlyError(labTypes.error)} Связь услуг с '
                        'видами анализов сейчас не видна и не меняется — это '
                        'не значит, что связей нет.',
                    action: TextButton(
                      onPressed: () => ref.invalidate(analysisTypesProvider),
                      child: const Text('Повторить'),
                    ),
                  ),
                if (services.hasError && list == null)
                  _Banner(
                    kind: BadgeKind.danger,
                    title: 'Услуги не загрузились',
                    text:
                        '${friendlyError(services.error)} Это не значит, '
                        'что услуг нет.',
                    action: TextButton(
                      onPressed: () => ref.invalidate(allServicesProvider),
                      child: const Text('Повторить'),
                    ),
                  ),
                if (layout.sections.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 32),
                    child: Text(
                      'Направлений нет. Добавьте первое кнопкой '
                      '«Направление».',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: AppColors.sub),
                    ),
                  ),
                for (var i = 0; i < layout.sections.length; i++)
                  _DirectionCard(
                    section: layout.sections[i],
                    servicesState: servicesState,
                    busy: _busy,
                    readOnly: readOnly,
                    paymentsOn: paymentsOn,
                    costingOn: costingOn,
                    targetOn:
                        targetsOn[layout.sections[i].kind.targetModule] ?? true,
                    onUp: i == 0
                        ? null
                        : () => _run(
                            () => ref
                                .read(referralKindsRepositoryProvider)
                                .saveOrder(moveInOrder(ids, i, -1)),
                          ),
                    onDown: i == layout.sections.length - 1
                        ? null
                        : () => _run(
                            () => ref
                                .read(referralKindsRepositoryProvider)
                                .saveOrder(moveInOrder(ids, i, 1)),
                          ),
                    onEdit: () => _editDirection(load, layout.sections[i].kind),
                    onToggle: () => _toggleDirection(layout.sections[i].kind),
                    labLinks: typesById,
                    onAddService: () => _editService(
                      load,
                      null,
                      layout.sections[i].kind.key,
                      labTypes: labTypes,
                    ),
                    onEditService: (s) =>
                        _editService(load, s, null, labTypes: labTypes),
                    onToggleService: _toggleService,
                    onCosting: (s) => showServiceMaterialsSheet(context, s),
                  ),
                if (layout.unassigned.isNotEmpty)
                  _UnassignedCard(
                    services: layout.unassigned,
                    kinds: load.kinds,
                    busy: _busy,
                    paymentsOn: paymentsOn,
                    costingOn: costingOn,
                    labLinks: typesById,
                    onMove: (s) => _editService(load, s, null, move: true),
                    onEditService: (s) =>
                        _editService(load, s, null, labTypes: labTypes),
                    onToggleService: _toggleService,
                    onCosting: (s) => showServiceMaterialsSheet(context, s),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _fallbackBanner(ReferralKindsLoad load) => _Banner(
    kind: BadgeKind.warning,
    title: 'Стандартный список — ещё не сохранён для клиники',
    text: load.fromCache
        ? 'Нет связи с сервером: список направлений клиники проверить не '
              'удалось, ниже — стандартный из программы. Возможно, у клиники '
              'уже есть свой. Сохранить можно будет после связи — нажмите '
              '«Обновить».'
        : 'Регистратура сейчас предлагает стандартные направления из '
              'программы. Любая правка сначала сохранит этот список для '
              'клиники.',
    // Без связи кнопка выключена. Запрос из пустого кэша не знает, есть ли у
    // клиники свой список; «сохранить стандартный» поверх него на миг
    // показал бы переименованные и скрытые направления прежними, а сервер
    // всё равно отклонил бы запись (created_at не меняется) — сотрудник
    // увидел бы «недостаточно прав». Сначала связь и «Обновить».
    action: FilledButton.tonal(
      onPressed: _busy || load.fromCache
          ? null
          : () => _run(
              () => ref.read(referralKindsRepositoryProvider).seedStandard(),
              done: 'Стандартный список направлений сохранён для клиники',
            ),
      child: const Text('Сохранить стандартный список'),
    ),
  );

  // ── Запись ──────────────────────────────────────────────────────────────

  /// Сбрасывает кэши направлений и прайса. Контейнер, а не `ref`: он
  /// переживает экран — уйди сотрудник отсюда посреди записи, Регистратура
  /// иначе держала бы прайс без только что сохранённого.
  void _invalidate(ProviderContainer c) => c
    ..invalidate(allReferralKindsProvider)
    ..invalidate(activeReferralKindsProvider)
    ..invalidate(allServicesProvider)
    ..invalidate(activeServicesProvider);

  void _refresh() =>
      _invalidate(ProviderScope.containerOf(context, listen: false));

  /// Запись с последующим сбросом кэшей — и после сбоя на середине: то, что
  /// успело записаться (например, стандартный список перед новым
  /// направлением), уже в базе. Ошибку пробрасывает: диалог показывает её
  /// словами и остаётся открытым.
  Future<void> _guarded(Future<void> Function() body) async {
    final container = ProviderScope.containerOf(context, listen: false);
    try {
      await body();
    } finally {
      _invalidate(container);
    }
  }

  /// Действие без диалога: полоса прогресса, повторные нажатия гасятся,
  /// ошибка — снэкбаром.
  Future<void> _run(Future<void> Function() body, {String? done}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await _guarded(body);
      if (mounted && done != null) _snack(done);
    } catch (e) {
      if (mounted) _snack(friendlyError(e), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Любая правка прайса сначала сохраняет стандартный список направлений,
  /// если у клиники его ещё нет: услуга привязывается к направлению, которое
  /// должно быть в справочнике КЛИНИКИ, а не только в коде программы.
  /// Правки самих направлений делают это в репозитории.
  Future<void> _seedIfFallback(ReferralKindsRepository kindsRepo) async {
    final load = ref.read(allReferralKindsProvider).valueOrNull;
    if (load == null || load.standardFallback) await kindsRepo.seedStandard();
  }

  Future<void> _addDirection(ReferralKindsLoad? load) async {
    if (load == null) {
      // Раньше кнопка молча ничего не делала, пока список грузится или после
      // сбоя: нажатие без отклика выглядит поломкой. Проверить дубль
      // названия не по чему — поэтому не открываем диалог, а говорим.
      _snack(
        ref.read(allReferralKindsProvider).hasError
            ? 'Список направлений не загрузился — нажмите «Повторить», '
                  'затем добавьте направление'
            : 'Список направлений ещё загружается — подождите секунду',
      );
      return;
    }
    final repo = ref.read(referralKindsRepositoryProvider);
    final saved = await showDirectionDialog(
      context,
      all: load.kinds,
      onSave: (d) => _guarded(
        () => repo.create(name: d.name, targetModule: d.targetModule),
      ),
    );
    if (saved == true && mounted) _snack('Направление добавлено');
  }

  Future<void> _editDirection(ReferralKindsLoad load, ReferralKind k) async {
    final repo = ref.read(referralKindsRepositoryProvider);
    await showDirectionDialog(
      context,
      existing: k,
      all: load.kinds,
      onSave: (d) => _guarded(
        () => repo.update(
          k.copyWith(
            name: d.name,
            targetModule: d.targetModule,
            clearTargetModule: d.targetModule == null,
          ),
        ),
      ),
    );
  }

  Future<void> _toggleDirection(ReferralKind k) async {
    if (k.active) {
      final ok = await confirmDialog(
        context,
        title: 'Скрыть направление «${k.name}»?',
        message:
            'Его не будет в выборе при регистрации. Карты и приёмы, где оно '
            'уже записано, сохранят название. Услуги направления остаются в '
            'прайсе. Вернуть можно в любой момент.',
        confirmLabel: 'Скрыть',
        danger: false,
      );
      if (!ok || !mounted) return;
    }
    await _run(
      () =>
          ref.read(referralKindsRepositoryProvider).setActive(k.id, !k.active),
      done: k.active ? 'Направление скрыто' : 'Направление снова в выборе',
    );
  }

  Future<void> _editService(
    ReferralKindsLoad load,
    ServiceItem? existing,
    String? preset, {
    bool move = false,
    AsyncValue<List<AnalysisType>>? labTypes,
  }) async {
    final kindsRepo = ref.read(referralKindsRepositoryProvider);
    final repo = ref.read(servicesRepositoryProvider);
    await showServiceDialog(
      context,
      existing: existing,
      presetReferral: preset,
      requireDirection: move,
      kinds: load.kinds,
      labLink: serviceLabLinkSource(labTypes),
      onSave: (d) => _guarded(() async {
        await _seedIfFallback(kindsRepo);
        // Связь с видами анализов передаётся, только если диалог её менял
        // (`null` — не трогать): у «Цадмир» вызовы ровно прежние.
        if (existing == null) {
          await repo.add(
            name: d.name,
            price: d.price,
            category: d.category,
            referral: d.referral,
            kind: d.kind,
            analysisTypeIds: d.analysisTypeIds,
            priceFixed: d.priceFixed,
          );
        } else {
          await repo.update(
            existing.id,
            name: d.name,
            price: d.price,
            category: d.category,
            referral: d.referral,
            kind: d.kind,
            analysisTypeIds: d.analysisTypeIds,
            // Выключатель пишется, только если его меняли: правка цены
            // старой услуги не добавляет в документ поле, которого не было.
            priceFixed: d.priceFixed == existing.priceFixed
                ? null
                : d.priceFixed,
          );
        }
      }),
    );
  }

  Future<void> _toggleService(ServiceItem s) async {
    final kindsRepo = ref.read(referralKindsRepositoryProvider);
    final repo = ref.read(servicesRepositoryProvider);
    await _run(() async {
      await _seedIfFallback(kindsRepo);
      await repo.setActive(s.id, !s.active);
    }, done: s.active ? 'Услуга скрыта' : 'Услуга снова в прайсе');
  }

  /// «Добавить стандартные услуги»: недостающие услуги гепатологической
  /// клиники — каждая в своё направление; заведённым прежней кнопкой без
  /// направления направление проставляется (цена не меняется).
  Future<void> _seedServices() async {
    final ok = await confirmDialog(
      context,
      title: 'Добавить стандартные услуги?',
      message:
          'Будут добавлены недостающие услуги клиники с ориентировочными '
          'ценами, каждая — в своё направление: консультация гепатолога, '
          'фиброскан печени, анализы (в «Тест»). Такие же услуги, заведённые '
          'без направления, будут отнесены к нужному направлению, их цены не '
          'изменятся. Цены новых услуг поправите вручную.',
      confirmLabel: 'Добавить',
      danger: false,
    );
    if (!ok || !mounted) return;
    // Всё, что читается через `ref`, — ДО первого await: уйди сотрудник с
    // экрана посреди записи, `ref.read` в цикле бросил бы StateError, и
    // наполнение оборвалось бы молча (так уже было у прежнего прайс-листа).
    final kindsRepo = ref.read(referralKindsRepositoryProvider);
    final repo = ref.read(servicesRepositoryProvider);
    final moduleOn = <String, bool>{
      for (final s in kStandardServices)
        if (s.module != null) s.module!: ref.read(moduleOnProvider(s.module!)),
    };
    // Стандартный список направлений сохраняется, только если у клиники
    // своего ещё нет, — как при любой правке. Сохранённый список не
    // дополняется молча: направление, которое клиника не заводила, не должно
    // появиться в Регистратуре от нажатия «добавить услуги».
    final fallback =
        ref.read(allReferralKindsProvider).valueOrNull?.standardFallback ??
        true;
    String? summary;
    await _run(() async {
      if (fallback) await kindsRepo.seedStandard();
      final kinds = (await kindsRepo.load()).kinds;
      final plan = planStandardServices(
        existing: await repo.list(),
        activeDirections: {
          for (final k in kinds)
            if (k.active) k.key,
        },
        moduleOn: (m) => moduleOn[m] == true,
      );
      var added = 0;
      var assigned = 0;
      var complete = false;
      try {
        for (final s in plan.toAdd) {
          await repo.add(
            name: s.name,
            price: s.price,
            category: s.category,
            referral: s.referral,
          );
          added++;
        }
        for (final (item, std) in plan.toAssign) {
          await repo.update(
            item.id,
            name: item.name,
            price: item.price!,
            category: item.category,
            referral: std.referral,
          );
          assigned++;
        }
        complete = true;
      } finally {
        // Сбой на середине: сказать, сколько успело записаться, — а не
        // «все стандартные услуги уже есть», как вышло бы по нулевым
        // счётчикам. Саму ошибку покажет [_run].
        summary = complete
            ? _seedSummary(plan, added, assigned, kinds)
            : (added + assigned == 0
                  ? null
                  : 'Заполнение прервано: добавлено услуг $added из '
                        '${plan.toAdd.length}, отнесено к направлениям '
                        '$assigned из ${plan.toAssign.length}');
      }
    });
    if (mounted && summary != null) _snack(summary!);
  }

  /// «Заполнить из прайса лаборатории» (docs/ibn_sina/PLAN.md §4.7,
  /// решение владельца 3): администратор отмечает позиции и правит цены,
  /// система записывает только отмеченное — ОДНИМ пакетом, в направление
  /// «Лабораторные анализы» этой клиники (заводит его, если нет), с видом
  /// «Анализ». Дублей нет: позиция, чьё название уже есть в прайсе, не
  /// выбирается, а перед записью прайс перечитывается.
  Future<void> _seedLabPrice() async {
    final kindsRepo = ref.read(referralKindsRepositoryProvider);
    final repo = ref.read(servicesRepositoryProvider);
    List<ServiceItem> current;
    ReferralKindsLoad kinds;
    setState(() => _busy = true);
    try {
      // С сервера, а не из кэша экрана: другое рабочее место могло только
      // что завести те же услуги.
      current = await repo.list();
      kinds = await kindsRepo.load();
    } catch (e) {
      if (mounted) _snack(friendlyError(e), error: true);
      return;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    final direction = findLabDirection(kinds);
    final chosen = await showLabPriceSeedDialog(
      context,
      clinicServices: current,
      direction: direction,
    );
    if (chosen == null || chosen.isEmpty || !mounted) return;
    String? summary;
    await _run(() async {
      // Ещё раз — между открытием диалога и нажатием «Добавить» прошло
      // время.
      final fresh = await repo.list();
      final toAdd = labPriceToAdd(chosen, fresh);
      final skipped = chosen.length - toAdd.length;
      if (toAdd.isEmpty) {
        summary = 'Ничего не добавлено: отмеченные услуги уже есть в прайсе';
        return;
      }
      final dir =
          findLabDirection(await kindsRepo.load()) ??
          await kindsRepo.create(name: kLabDirectionName);
      await repo.addAll(<NewService>[
        for (final c in toAdd)
          NewService(
            name: c.item.name,
            price: c.price,
            category: c.item.group,
            referral: dir.key,
            kind: kServiceKindAnalysis,
          ),
      ], summary: labSeedAuditSummary(toAdd));
      summary =
          'Добавлено услуг из прайса лаборатории: ${toAdd.length}'
          '${skipped > 0 ? '; уже были в прайсе, пропущены: $skipped' : ''}';
    });
    if (mounted && summary != null) _snack(summary!);
  }

  static String _seedSummary(
    StandardServicesPlan plan,
    int added,
    int assigned,
    List<ReferralKind> kinds,
  ) {
    final parts = <String>[
      if (added > 0) 'Добавлено услуг: $added',
      if (assigned > 0) 'отнесено к направлениям: $assigned',
      if (plan.noPrice.isNotEmpty)
        'без цены, остались без направления: '
            '${plan.noPrice.map((s) => '«${s.name}»').join(', ')}',
      if (plan.hiddenDirection.isNotEmpty)
        'направление скрыто, не добавлены: '
            '${plan.hiddenDirection.map((s) => '«${s.name}» (${referralLabel(s.referral, kinds)})').join(', ')}',
    ];
    if (parts.isEmpty) return 'Все стандартные услуги уже есть в прайсе';
    final text = parts.join('; ');
    return text[0].toUpperCase() + text.substring(1);
  }

  void _snack(String msg, {bool error = false}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: error ? AppColors.red : null,
      ),
    );
  }
}

// ── Виджеты ───────────────────────────────────────────────────────────────

class _Banner extends StatelessWidget {
  const _Banner({
    required this.kind,
    required this.title,
    required this.text,
    this.action,
  });

  final BadgeKind kind;
  final String title;
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final (Color fg, Color bg) = switch (kind) {
      BadgeKind.warning => (AppColors.amber, AppColors.amberBg),
      BadgeKind.danger => (AppColors.red, AppColors.redBg),
      BadgeKind.info => (AppColors.blue, AppColors.blueBg),
      BadgeKind.success => (AppColors.green, AppColors.greenBg),
      BadgeKind.neutral => (AppColors.sub, AppColors.line2),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(AppColors.rField),
          border: Border.all(color: fg.withValues(alpha: 0.35)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: TextStyle(fontWeight: FontWeight.w700, color: fg),
            ),
            const SizedBox(height: 4),
            Text(
              text,
              style: const TextStyle(fontSize: 12.5, color: AppColors.ink),
            ),
            if (action != null) ...[const SizedBox(height: 8), action!],
          ],
        ),
      ),
    );
  }
}

class _DirectionCard extends StatelessWidget {
  const _DirectionCard({
    required this.section,
    required this.servicesState,
    required this.busy,
    this.readOnly = false,
    required this.paymentsOn,
    required this.costingOn,
    required this.targetOn,
    required this.onUp,
    required this.onDown,
    required this.onEdit,
    required this.onToggle,
    required this.onAddService,
    required this.onEditService,
    required this.onToggleService,
    required this.onCosting,
    this.labLinks,
  });

  final DirectionSection section;

  /// Справочник видов анализов по id — у клиники с «Лабораторным
  /// процессом»; `null` — строки услуг без связи с анализами (как раньше).
  final Map<String, AnalysisType>? labLinks;

  /// Подпись вместо списка услуг, когда прайс неизвестен; `null` — загружен.
  final String? servicesState;
  final bool busy;

  /// Чужая клиника владельца платформы: перестановка и правка направления
  /// скрыты — правила их не примут.
  final bool readOnly;
  final bool paymentsOn;
  final bool costingOn;

  /// Модуль раздела, куда ведёт направление, включён у клиники.
  final bool targetOn;
  final VoidCallback? onUp;
  final VoidCallback? onDown;
  final VoidCallback onEdit;
  final VoidCallback onToggle;
  final VoidCallback onAddService;
  final ValueChanged<ServiceItem> onEditService;
  final ValueChanged<ServiceItem> onToggleService;
  final ValueChanged<ServiceItem> onCosting;

  @override
  Widget build(BuildContext context) {
    final k = section.kind;
    final target = k.targetModule;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: AppCard(
        padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        k.name,
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 15.5,
                          color: k.active ? AppColors.ink : AppColors.muted,
                        ),
                      ),
                      if (!k.active || target != null) ...[
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            if (!k.active)
                              const Pill(
                                label: 'скрыто из Регистратуры',
                                color: AppColors.amber,
                                bg: AppColors.amberBg,
                              ),
                            if (target != null)
                              Pill(
                                // Регистратура не предлагает направление в
                                // выключенный раздел — так и сказано, а не
                                // только «модуль выключен».
                                label: targetOn
                                    ? 'ведёт в «${directionTargetLabel(target)}»'
                                    : 'ведёт в «${directionTargetLabel(target)}» '
                                          '— модуль выключен, в Регистратуре '
                                          'не предлагается',
                                color: targetOn
                                    ? AppColors.tealDark
                                    : AppColors.amber,
                                bg: targetOn
                                    ? AppColors.tealBg
                                    : AppColors.amberBg,
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                if (!readOnly) ...[
                  IconButton(
                    tooltip: 'Выше',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.arrow_upward, size: 18),
                    onPressed: busy ? null : onUp,
                  ),
                  IconButton(
                    tooltip: 'Ниже',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.arrow_downward, size: 18),
                    onPressed: busy ? null : onDown,
                  ),
                  PopupMenuButton<String>(
                    tooltip: 'Действия с направлением',
                    enabled: !busy,
                    icon: const Icon(Icons.more_vert, size: 20),
                    onSelected: (v) {
                      if (v == 'edit') {
                        onEdit();
                      } else {
                        onToggle();
                      }
                    },
                    itemBuilder: (_) => [
                      const PopupMenuItem(
                        value: 'edit',
                        child: Text('Переименовать / раздел'),
                      ),
                      PopupMenuItem(
                        value: 'toggle',
                        child: Text(
                          k.active
                              ? 'Скрыть направление'
                              : 'Показать направление',
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
            const SizedBox(height: 4),
            // Услуги скрытого направления (или направления в выключенный
            // раздел) Регистратура не предлагает: выбрать их можно только
            // внутри направления. Раньше «Добавить услугу» здесь ничем не
            // отличалось от обычного — и новая услуга «пропадала».
            if (!k.active || !targetOn)
              _muted(
                !k.active
                    ? kHiddenDirectionServicesNote
                    : kTargetOffDirectionServicesNote,
              ),
            if (servicesState != null)
              _muted(servicesState!)
            else if (section.services.isEmpty)
              _muted('Услуг пока нет')
            else
              for (final s in section.services)
                _ServiceRow(
                  service: s,
                  busy: busy,
                  paymentsOn: paymentsOn,
                  costingOn: costingOn,
                  labLinks: labLinks,
                  onEdit: () => onEditService(s),
                  onToggle: () => onToggleService(s),
                  onCosting: () => onCosting(s),
                ),
            if (paymentsOn && servicesState == null)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: busy ? null : onAddService,
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('Добавить услугу'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

Widget _muted(String text) => Padding(
  padding: const EdgeInsets.fromLTRB(0, 6, 8, 6),
  child: Text(text, style: const TextStyle(fontSize: 13, color: AppColors.sub)),
);

class _UnassignedCard extends StatelessWidget {
  const _UnassignedCard({
    required this.services,
    required this.kinds,
    required this.busy,
    required this.paymentsOn,
    required this.costingOn,
    required this.onMove,
    required this.onEditService,
    required this.onToggleService,
    required this.onCosting,
    this.labLinks,
  });

  final List<ServiceItem> services;
  final Map<String, AnalysisType>? labLinks;
  final List<ReferralKind> kinds;
  final bool busy;
  final bool paymentsOn;
  final bool costingOn;
  final ValueChanged<ServiceItem> onMove;
  final ValueChanged<ServiceItem> onEditService;
  final ValueChanged<ServiceItem> onToggleService;
  final ValueChanged<ServiceItem> onCosting;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: AppCard(
        padding: const EdgeInsets.fromLTRB(14, 12, 6, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Без направления',
              style: TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: 15.5,
                color: AppColors.ink,
              ),
            ),
            const SizedBox(height: 4),
            const Padding(
              padding: EdgeInsets.only(right: 8),
              child: Text(
                kUnassignedServicesNote,
                style: TextStyle(fontSize: 12.5, color: AppColors.sub),
              ),
            ),
            const SizedBox(height: 4),
            for (final s in services)
              _ServiceRow(
                service: s,
                busy: busy,
                paymentsOn: paymentsOn,
                costingOn: costingOn,
                labLinks: labLinks,
                // Ключ, которого нет в справочнике, — сказать, какой был и
                // что Регистратура такую услугу не покажет вовсе.
                note: s.referral == null
                    ? null
                    : 'было: ${referralLabel(s.referral, kinds)} — '
                          '$kUnknownDirectionServiceNote',
                onMove: () => onMove(s),
                onEdit: () => onEditService(s),
                onToggle: () => onToggleService(s),
                onCosting: () => onCosting(s),
              ),
          ],
        ),
      ),
    );
  }
}

class _ServiceRow extends StatelessWidget {
  const _ServiceRow({
    required this.service,
    required this.busy,
    required this.paymentsOn,
    required this.costingOn,
    required this.onEdit,
    required this.onToggle,
    required this.onCosting,
    this.onMove,
    this.note,
    this.labLinks,
  });

  final ServiceItem service;

  /// См. [_DirectionCard.labLinks].
  final Map<String, AnalysisType>? labLinks;
  final bool busy;
  final bool paymentsOn;
  final bool costingOn;
  final VoidCallback onEdit;
  final VoidCallback onToggle;
  final VoidCallback onCosting;
  final VoidCallback? onMove;
  final String? note;

  @override
  Widget build(BuildContext context) {
    final s = service;
    final sub = <String>[?s.category, if (!s.active) 'скрыта', ?note];
    final links = labLinks;
    final labLine = links == null ? null : serviceLabLinkLine(s, links);
    final canEdit = paymentsOn && !busy;
    final menu = <PopupMenuEntry<String>>[
      if (paymentsOn && onMove != null)
        const PopupMenuItem(
          value: 'move',
          child: Text('Перенести в направление'),
        ),
      if (paymentsOn)
        const PopupMenuItem(value: 'edit', child: Text('Изменить')),
      // Нормы расхода — рядом с ценой, а не в отдельном разделе:
      // себестоимость правят тогда же, когда смотрят на цену.
      if (costingOn)
        const PopupMenuItem(value: 'costing', child: Text('Нормы расхода')),
      if (paymentsOn)
        PopupMenuItem(
          value: 'toggle',
          child: Text(s.active ? 'Скрыть услугу' : 'Показать услугу'),
        ),
    ];
    return InkWell(
      onTap: canEdit ? onEdit : null,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    s.name,
                    style: TextStyle(
                      fontWeight: FontWeight.w600,
                      color: s.active ? AppColors.ink : AppColors.muted,
                    ),
                  ),
                  if (sub.isNotEmpty)
                    Text(
                      sub.join(' · '),
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppColors.sub,
                      ),
                    ),
                  if (labLine != null)
                    Text(
                      labLine,
                      key: Key('service-lab-line-${s.id}'),
                      style: TextStyle(
                        fontSize: 12,
                        color: serviceLabLinkNeedsAttention(s, labLinks!)
                            ? AppColors.amber
                            : AppColors.tealDark,
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            // Цены нет — словами и янтарём, а не «0 сом»: такую услугу
            // нельзя выбрать для приёма или добавить в платёж.
            s.hasPrice
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        formatMoney(s.price.toString()),
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: s.active ? AppColors.ink : AppColors.muted,
                        ),
                      ),
                      // Свободная цена — рядом с ценой: иначе в списке
                      // «Фиброскан · 1 200 сом» читался бы как цена, по
                      // которой его продают всегда.
                      if (!s.priceFixed)
                        Text(
                          kServicePriceAtRegistration,
                          key: Key('service-price-variable-${s.id}'),
                          style: const TextStyle(
                            fontSize: 11.5,
                            color: AppColors.amber,
                          ),
                        ),
                    ],
                  )
                : const Text(
                    kNoPriceLabel,
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: AppColors.amber,
                    ),
                  ),
            if (menu.isEmpty)
              const SizedBox(width: 12)
            else
              PopupMenuButton<String>(
                tooltip: 'Действия с услугой',
                enabled: !busy,
                icon: const Icon(Icons.more_vert, size: 18),
                onSelected: (v) {
                  switch (v) {
                    case 'move':
                      onMove?.call();
                    case 'edit':
                      onEdit();
                    case 'costing':
                      onCosting();
                    default:
                      onToggle();
                  }
                },
                itemBuilder: (_) => menu,
              ),
          ],
        ),
      ),
    );
  }
}

/// Справочник видов анализов для диалога услуги: `null` — клиника без
/// «Лабораторного процесса» (поля связи нет); иначе список или причина,
/// почему его нет.
ServiceLabLinkSource? serviceLabLinkSource(
  AsyncValue<List<AnalysisType>>? labTypes,
) {
  if (labTypes == null) return null;
  final list = labTypes.valueOrNull;
  if (list != null) return ServiceLabLinkSource.loaded(list);
  return ServiceLabLinkSource.unavailable(
    labTypes.hasError
        ? 'справочник анализов не загрузился.'
        : 'справочник анализов ещё загружается.',
  );
}
