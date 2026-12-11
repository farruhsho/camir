import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FilteringTextInputFormatter;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../../core/auth/clinic_types.dart';
import '../../../core/auth/module_access.dart';
import '../../../core/navigation/patient_intents.dart';
import '../../../core/search/patient_search_index.dart' show normalizeForSearch;
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/server_ack.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/input_formatters.dart';
import '../../../core/widgets/app_shell.dart'
    show allowedDestinations, kRouteModule;
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/confirm_dialog.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../../core/widgets/patient_search.dart';
import '../../../core/widgets/pay_method_selector.dart';
import '../../auth/application/auth_controller.dart';
import '../../auth/domain/auth_user.dart';
import '../../clinics/data/clinics_repository.dart';
import '../../clinics/domain/clinic.dart';
import '../../lab_refs/domain/lab_workflow_gate.dart'
    show labWorkflowOnProvider;
import '../../lab_work/domain/lab_queue.dart' show LabVisitGroup;
import '../../lab_work/presentation/lab_direction_print.dart';
import '../../orders/domain/visit_lab_orders.dart';
import '../../orders/presentation/reception_lab_orders.dart';
import '../../patients/data/patients_repository.dart';
import '../../patients/domain/patient.dart';
import '../../patients/domain/patient_duplicates.dart';
import '../../patients/domain/patient_pin.dart';
import '../../patients/presentation/patient_duplicates_dialog.dart';
import '../../patients/presentation/birth_date_field.dart';
import '../../patients/presentation/open_patient_card.dart';
import '../../payments/application/cash_providers.dart'
    show
        CashAvailability,
        CashStatus,
        cashAvailabilityProvider,
        staleOpenShiftsProvider;
import '../../payments/application/visit_payment_controller.dart';
import '../../payments/data/cash_register_repository.dart'
    show cashRegisterRepositoryProvider;
import '../../payments/data/payments_repository.dart';
import '../../payments/data/pending_payment_attempts.dart'
    show pendingPaymentAttemptsStoreProvider;
import '../../staff/data/staff_repository.dart';
import '../../staff/domain/staff_member.dart';
import '../../payments/data/services_repository.dart';
import '../../payments/domain/payment.dart';
import '../../payments/presentation/payment_receipt_dialog.dart';
import '../../payments/presentation/pending_payments_banner.dart'
    show PendingPaymentsBanner;
import '../../payments/presentation/receipt_print.dart';
import '../../payments/presentation/visit_payment_dialog.dart';
import '../../payments/domain/service_item.dart';
import '../../visits/data/visit_repository.dart';
import '../../cabinets/data/cabinets_repository.dart';
import '../../cabinets/domain/cabinet.dart';
import '../../visits/domain/visit.dart';
import '../../visits/domain/visit_payment_lines.dart';
import '../../visits/domain/visit_queue_money.dart';
import '../../visits/presentation/visit_tile.dart';
import '../../referrals/data/referral_kinds_repository.dart';
import '../../referrals/domain/referral_kind.dart';
import '../../../core/utils/error_reporter.dart';
import '../domain/payment_attempts.dart';
import '../domain/reception_auto_pay.dart';
import '../domain/reception_cash.dart';
import '../domain/reception_lines.dart';
import '../domain/reception_pay_options.dart';
import '../domain/reception_referrals.dart';
import 'reception_cash_notice.dart';
import 'reception_lines_field.dart';
import 'reception_pay_options.dart';

// «+ Своя услуга» (название и цена, набранные руками на каждого пациента)
// из Регистратуры УБРАНА — решение владельца. Цена приёма — только из прайса:
// свободная цена у стойки давала разные суммы за одно и то же, а в отчётах
// такие строки шли «не разложено по прайсу». Редкие разовые случаи остались
// в Кассе («Своя» строка платежа). «Свои услуги» — это направление, услуги
// которого клиника заводит заранее с фиксированной ценой.
//
// Исключение — услуга с выключенной «Фиксированной ценой»
// ([ServiceItem.priceFixed], решение владельца: у фиброскана сумма меняется).
// Для неё под услугой поле «Стоимость услуги, сом» с ценой прайса
// подсказкой; название, направление и ссылка на услугу — по-прежнему из
// прайса, так что выручка по направлениям её не теряет.

/// Значение неактивного пункта-пояснения «в прайсе нет …» (см.
/// `_filterServices`). Выбрать его нельзя.
const String _kNoServiceMatch = '__no_match__';

/// Значение неактивного заголовка группы «Без направления» в меню услуг.
const String _kGroupUnassigned = '__group_unassigned__';

/// Экран кассы — туда ведёт «касса закрыта»: там открывают смену.
const String _kCashRoute = '/payments';

/// Регистратура «Цадмир» — единый гид приёма: **регистрация → оплата →
/// направление**.
///
/// Форма заводит пациента (проверка дублей по ФИО с датой рождения и по
/// телефону — [resolvePatientDuplicates]) и создаёт приём в статусе
/// `awaiting_payment`: сначала направление (справочник клиники
/// [activeReferralKindsProvider]), потом услуга ЭТОГО направления с
/// фиксированной ценой из прайса [activeServicesProvider]. У клиники с
/// настройкой «Оплата при регистрации» ([payAtRegistrationProvider]) платный
/// приём оплачивается тем же нажатием — без окна подтверждения (см.
/// [_payAtRegistration]). Список «Сегодня» ([todayVisitsProvider]) показывает приёмы со
/// статусом и действиями по стадии: «Оплатить» (инкассация прямо здесь —
/// платёж и отметка «оплачен» ОДНИМ пакетом [PaymentsRepository.create] с
/// `visitId`; после оплаты снэк предлагает перейти на профильный экран
/// специалиста, но не уводит туда сам) и «Завершить»
/// ([VisitRepository.markDone]). Сразу после регистрации, если есть право
/// оплаты и в очереди в этот момент не открыто другое окно, открывается окно
/// оплаты нового приёма.
///
/// Касса ([cashAvailabilityProvider]): платный приём записывается и
/// оплачивается только при открытой смене — иначе понятная плашка у кнопки и
/// переход в кассу; у права `cash.override` — исключение с подтверждением и
/// причиной. Бесплатный приём и медицинская работа от кассы не зависят;
/// приём, записанный до закрытия кассы, ждёт в очереди и оплачивается после
/// открытия смены. Граница — правила (`visitCashOk`, оплата пакетом).
///
/// Встроенные функции других модулей клиники видны, только пока модуль
/// подключён: оплата, окно оплаты после регистрации и чек — «Касса»;
/// «Вызвать» — «Кабинеты»; направление с разделом
/// ([ReferralKind.targetModule], например «Фиброскан») — его раздел.
/// Выключенный модуль закрыт и в firestore.rules: кнопка, оставленная на
/// экране, падала бы на отказе правил. Без кассы регистратура только
/// регистрирует и вызывает — см. [VisitTile.paymentsOn].
class ReceptionScreen extends ConsumerStatefulWidget {
  const ReceptionScreen({super.key});

  @override
  ConsumerState<ReceptionScreen> createState() => _ReceptionScreenState();
}

/// Фильтры списка «Приёмы сегодня».
const String _kFilterAwaiting = 'awaiting';
const String _kFilterActive = 'active';
const String _kFilterAll = 'all';

/// Ширина ОБЛАСТИ экрана (без бокового меню), с которой форма и очередь
/// встают в две колонки.
const double _kTwoColumnWidth = 1000;

/// Ширина окна, с которой считаем, что за стойкой компьютер с клавиатурой:
/// на телефоне автофокус выдвигал бы экранную клавиатуру поверх очереди.
const double _kKeyboardDeskWidth = 840;

class _ReceptionScreenState extends ConsumerState<ReceptionScreen>
    with SingleTickerProviderStateMixin {
  final _formKey = GlobalKey<FormState>();
  final _lastName = TextEditingController();
  final _firstName = TextEditingController();
  final _middleName = TextEditingController();
  final _phone = TextEditingController();
  final _note = TextEditingController();

  /// Фокусы полей формы: регистрация идёт с клавиатуры, Enter ведёт по полям
  /// по порядку, а Enter в «Телефоне» регистрирует. Раньше цепочка обрывалась
  /// на «Отчестве», и на стойке каждый раз приходилось брать мышь.
  final _lastNameFocus = FocusNode();
  final _firstNameFocus = FocusNode();
  final _middleNameFocus = FocusNode();
  final _birthFocus = FocusNode();
  final _phoneFocus = FocusNode();

  /// Текст поля «Услуга» с фильтром — чтобы при регистрации сверить, что в
  /// поле стоит именно выбранная услуга, а не недописанный поисковый запрос.
  final _serviceText = TextEditingController();

  /// Ошибка поля «Услуга». У [DropdownMenu] нет валидатора формы, поэтому
  /// проверка «выбрана ли услуга» живёт в [_save].
  String? _serviceError;

  /// «Стоимость услуги, сом» — сумма для услуги с нефиксированной ценой
  /// ([ServiceItem.priceFixed] = false). При выборе услуги в поле ставится
  /// цена прайса ([_prefillPrice]); у фиксированной поля нет.
  final _servicePrice = TextEditingController();

  /// Строки посещения из нескольких услуг — форма модуля «Несколько услуг в
  /// посещении» ([_multiOn]). В форме одной услуги не используются.
  List<ReceptionLine> _lines = const <ReceptionLine>[];

  /// Ошибка поля «Услуги» формы нескольких услуг (проверка — в [_save]).
  String? _linesError;

  /// Проведение оплаты приёмов — общий путь Регистратуры и «К оплате»
  /// «Кассы» ([VisitPaymentController], K3): строки, id попытки (повтор
  /// оплаты того же приёма после сбоя идёт с тем же id и не создаёт второй
  /// платёж, см. [VisitPaymentAttempts]), ответ сервера. `late` —
  /// генератору нужен `ref`, а он доступен только после создания состояния.
  ///
  /// Незавершённые попытки держатся в хранилище рабочего места (K6) только
  /// у клиники с «Несколькими услугами» ([_multiOn]); у «Цадмир» — только в
  /// памяти экрана, как было.
  late final VisitPaymentController _payController = VisitPaymentController(
    newPaymentId: () => ref.read(paymentsRepositoryProvider).newPaymentId(),
    store: ref.read(pendingPaymentAttemptsStoreProvider),
    persist: _multiOn,
    clinicId: () => ClinicScope.current,
  );

  /// Вкладки «Регистрация | Очередь» на узкой области. Свой контроллер, а не
  /// DefaultTabController: когда из карты пациента просят «Записать на
  /// приём», форму надо показать, даже если открыта вкладка очереди.
  ///
  /// Создаётся ЯВНО в [initState]. Раньше это был ленивый `late final`: в
  /// широкой раскладке (две колонки) вкладки не строились, к контроллеру
  /// никто не обращался — и первым обращением оказывался `_tabs.dispose()`.
  /// Контроллер создавался прямо в dispose, тикер искал предка уже снятого
  /// виджета, и при каждом уходе с регистратуры на широком экране отладочная
  /// сборка и тесты падали «Looking up a deactivated widget's ancestor is
  /// unsafe» (поэтому тест регистратуры проходил только на 375 px).
  late final TabController _tabs;

  /// Выбранный фильтр очереди. По умолчанию — активные: к обеду завершённые,
  /// отменённые и неявки занимали весь верх списка, а ждущие оплаты
  /// оказывались внизу.
  String _queueFilter = _kFilterActive;

  /// Полная дата рождения из [BirthDateField] (обязательна при регистрации).
  DateTime? _birthDate;

  /// Текст ошибки под полем даты рождения (показывается при пустом значении).
  String? _birthDateError;

  /// Ключ выбранного направления ([ReferralKind.key]).
  String? _referral;

  /// id выбранной услуги прайса.
  String? _serviceId;

  /// Способ оплаты в форме «Оплата при регистрации». `null` — последний
  /// способ этой сессии ([lastPayMethodProvider]), как в окне оплаты.
  String? _payMethod;

  /// Исполнитель услуги в форме «Оплата при регистрации» (необязателен —
  /// то же поле «Кто оказал услугу», что в окне оплаты).
  String? _payPerformerId;

  /// «Скидка или несколько способов» в форме «Оплата при регистрации»
  /// (только `lab_reception`, K5): после записи — окно оплаты, а не оплата
  /// тем же нажатием (см. [registrationPayModeFor]).
  bool _payInWindow = false;

  /// Счётчик сбросов формы: меняет ключ выпадашек (направление, услуга), чтобы
  /// после регистрации они визуально очистились (DropdownButtonFormField хранит
  /// своё значение и не реагирует на обнуление зеркальной переменной без
  /// пересоздания).
  int _formGen = 0;

  bool _saving = false;
  String? _error;

  /// Что ушло (и что НЕ ушло) в лабораторию последней регистрацией — только
  /// клиника с «Лабораторным процессом» (фаза 3 «Ибн Сина»). Держится до
  /// следующей регистрации: снэк пропадает за секунды, а «услуга не связана
  /// с анализами — назначения нет» регистратор должен успеть прочитать.
  String? _labNote;
  bool _labNoteWarn = false;

  /// Общий слот: id приёма, по которому сейчас открыто окно (оплата, выбор
  /// кабинета, причина отмены) или идёт платёж. Пока он занят, [_save] не
  /// открывает поверх своё окно оплаты.
  String? _busyId;

  /// Приёмы, по которым идёт запись вызова, завершения или отмены — см.
  /// [_writeVisit]. Блокирует кнопки только своей плитки, а не всю очередь.
  final Set<String> _writing = <String>{};

  /// Приёмы, платёж по которым ушёл в офлайн-очередь и сервером не подтверждён.
  ///
  /// Набор, а не один флаг: раньше один обрыв связи выключал оплату ДЛЯ ВСЕХ
  /// приёмов до перезапуска приложения. Распространять блокировку на чужие
  /// приёмы незачем.
  ///
  /// Это подстраховка на время, пока экран открыт: платёж и отметка «оплачен»
  /// лежат в очереди ОДНИМ пакетом, а второй платёж за тот же приём правила
  /// отклонят целиком (приём уже несёт `payment_id` первого). Повторное
  /// нажатие лишь показало бы кассиру отказ там, где деньги уже взяты.
  final Set<String> _queuedOffline = <String>{};

  /// Причина записи платного приёма при закрытой кассе (исключение по праву
  /// `cash.override`). Поле видно только в этом состоянии кассы.
  final _overrideReason = TextEditingController();

  /// Сколько окон (диалогов и страниц поверх Регистратуры) открыто из этого
  /// экрана прямо сейчас — см. [_modal].
  ///
  /// Нужен [_save]: по окончании сохранения он сам открывает окно оплаты
  /// нового приёма. Пока шло сохранение (несколько обращений к серверу
  /// подряд), очередь справа доступна, и регистратор мог открыть у другого
  /// приёма «Отменить», «Вызвать» или карту. Окно, открытое кодом, а не
  /// нажатием, модальный барьер не останавливает: окно оплаты вставало
  /// поверх, забирало фокус, и пробел в набираемой причине отмены нажимал
  /// «Оплатить» чужого приёма. `ModalRoute.isCurrent` здесь не годится:
  /// экран живёт во вложенном навигаторе оболочки, а окна ложатся в
  /// корневой, и для экрана маршрут так и остаётся «текущим».
  int _modalDepth = 0;

  /// Открывает окно через [open] и учитывает его в [_modalDepth] до закрытия.
  Future<T> _modal<T>(Future<T> Function() open) async {
    _modalDepth++;
    try {
      return await open();
    } finally {
      _modalDepth--;
    }
  }

  /// Выбранный из картотеки пациент — режим «приём для уже зарегистрированного».
  /// `null` — обычный режим регистрации нового пациента (идентичность вводится
  /// вручную). Когда задан, поля ФИО/дата/телефон не монтируются, а идентичность
  /// берётся напрямую из выбранной карты.
  Patient? _existingPatient;

  @override
  void initState() {
    super.initState();
    _tabs = TabController(length: 2, vsync: this);
    _serviceText.addListener(_onServiceTextChanged);
    // Намерение «записать этого пациента» из карты пациента. Через microtask:
    // в initState менять провайдер (обнулять намерение) Riverpod не даёт.
    Future.microtask(_consumePrefill);
    // «Оплатить» из Журнала посещений — то же намерение, только для оплаты.
    Future.microtask(_consumePayVisit);
  }

  /// Забирает посещение из [receptionPayVisitProvider] (один раз) и
  /// открывает его окно оплаты — то же, что «Оплатить» на плитке очереди.
  ///
  /// ЗАЧЕМ. Журнал посещений денег сам не пишет: у оплаты одно окно, с id
  /// попытки, офлайн-очередью и чеком, и второй путь разошёлся бы с ним.
  /// Журнал кладёт посещение сюда и переходит в Регистратуру. Раньше это
  /// намерение никто не забирал: «Оплатить» в журнале открывал Регистратуру,
  /// и окно оплаты не появлялось — вчерашний неоплаченный визит оплатить
  /// было по-прежнему неоткуда.
  ///
  /// Посещение — снимок журнала: если его оплатили тем временем, второй
  /// платёж отклонят правила (у посещения уже есть `payment_id`), а
  /// [_pay] у приёмов старого потока сначала ищет проведённый платёж.
  void _consumePayVisit() {
    if (!mounted) return;
    final v = ref.read(receptionPayVisitProvider);
    if (v == null) return;
    ref.read(receptionPayVisitProvider.notifier).state = null;
    // Те же условия, что у «Оплатить» в очереди: касса у клиники и право на
    // обе половины оплаты (платёж и отметка посещения).
    if (!ref.read(moduleOnProvider(kModPayments)) ||
        !_canPayFor(ref.read(authControllerProvider).user)) {
      return;
    }
    if (!v.isAwaitingPayment) {
      _snack('Посещение уже не ждёт оплаты — обновите журнал');
      return;
    }
    _pay(v);
  }

  /// Стёртое поле «Услуга» — услуга не выбрана.
  ///
  /// Выпадашка о стирании не сообщает (onSelected молчит), и прежний выбор
  /// оставался бы висеть невидимым. Без кассы, где услуга необязательна (см.
  /// [_validateService]), приём ушёл бы с услугой, которую регистратор только
  /// что стёр.
  void _onServiceTextChanged() {
    if (mounted && _serviceId != null && _serviceText.text.trim().isEmpty) {
      setState(() => _serviceId = null);
      _servicePrice.clear();
    }
  }

  /// Забирает пациента из [receptionPrefillProvider] (один раз) и переводит
  /// форму в режим «существующий пациент» — так же, как ручной выбор из
  /// картотеки. Раньше из карты записать на приём было нельзя: регистратор
  /// шёл сюда и искал того же человека заново.
  ///
  /// Направление НЕ подставляем из карты: там направление первой
  /// регистрации, а сегодня человек мог прийти за другим. Молча
  /// подставленное прошлое направление — догадка, которую легко не заметить.
  void _consumePrefill() {
    if (!mounted) return;
    final p = ref.read(receptionPrefillProvider);
    if (p == null) return;
    ref.read(receptionPrefillProvider.notifier).state = null;
    // Без права регистрации формы на экране нет — подставлять некуда.
    if (!(ref.read(authControllerProvider).user?.can('visits.create') ??
        false)) {
      return;
    }
    _useExisting(p);
    if (_tabs.index != 0) _tabs.animateTo(0);
  }

  /// Переводит форму в режим «приём для уже зарегистрированного пациента».
  void _useExisting(Patient p) {
    setState(() {
      _existingPatient = p;
      _error = null;
      _birthDateError = null;
    });
  }

  @override
  void dispose() {
    for (final c in [
      _lastName,
      _firstName,
      _middleName,
      _phone,
      _note,
      _serviceText,
      _servicePrice,
      _overrideReason,
    ]) {
      c.dispose();
    }
    for (final f in [
      _lastNameFocus,
      _firstNameFocus,
      _middleNameFocus,
      _birthFocus,
      _phoneFocus,
    ]) {
      f.dispose();
    }
    _tabs.dispose();
    super.dispose();
  }

  /// Слова о назначениях последней регистрации (см. [_labNote]).
  Widget? _labNoteView() {
    final note = _labNote;
    if (note == null) return null;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Text(
        note,
        key: const Key('reception-lab-note'),
        style: TextStyle(
          fontSize: 12.5,
          color: _labNoteWarn ? AppColors.amber : AppColors.tealDark,
        ),
      ),
    );
  }

  /// Право провести оплату приёма прямо в регистратуре.
  ///
  /// Оплата приёма — это платёж И перевод приёма в «оплачен». Проверять
  /// только payments.create значило бы показать кнопку тому, у кого вторая
  /// половина операции упадёт на правилах уже после списания денег.
  static bool _canPayFor(AuthUser? user) =>
      (user?.can('payments.create') ?? false) &&
      (user?.can('visits.update') ?? false);

  /// За стойкой компьютер с клавиатурой (см. [_kKeyboardDeskWidth]).
  bool get _keyboardDesk =>
      MediaQuery.sizeOf(context).width >= _kKeyboardDeskWidth;

  /// Форма нескольких услуг у клиники СЕССИИ — закрыто, пока клиника
  /// неизвестна (см. [labReceptionEnabled]): у «Цадмир (основная)» модуля
  /// нет, и её Регистратура не должна мелькнуть чужой формой.
  bool _multiOn() => labReceptionEnabled(
    clinic: ref.read(currentClinicProvider).valueOrNull,
    sessionClinicId: ClinicScope.current,
    moduleOn: ref.read(moduleOnProvider(kModLabReception)),
  );

  /// Клиника сессии разрешила платную запись при закрытой кассе (C6).
  bool _registerPriced() => registerPricedWhenCashClosedFor(
    clinic: ref.read(currentClinicProvider).valueOrNull,
    sessionClinicId: ClinicScope.current,
  );

  /// «Оплата без подтверждений» у клиники СЕССИИ (см.
  /// [receptionAutoPayFor]) с «Кассой». Окно «Чек» она убирает только у
  /// того, кто сам принимает оплату ([_canPayFor]); остальным — говорит,
  /// почему смена сама не откроется ([_autoShiftFor]).
  bool _autoPayClinic({required Clinic? clinic, required bool paymentsOn}) =>
      paymentsOn &&
      receptionAutoPayFor(clinic: clinic, sessionClinicId: ClinicScope.current);

  /// Откроется ли закрытая смена сама (см. [receptionAutoShift]).
  ///
  /// Незакрытые смены прошлых дней читаются только здесь — то есть только
  /// у клиники с настройкой и только при закрытой кассе: остальным
  /// Регистратурам лишняя подписка ни к чему. [watch] — из build.
  ReceptionAutoShift _autoShiftFor(
    CashAvailability cash,
    AuthUser? user, {
    required bool watch,
  }) {
    if (cash.status != CashStatus.closed &&
        cash.status != CashStatus.closedWithOverride) {
      return ReceptionAutoShift.notNeeded;
    }
    final older = watch
        ? ref.watch(staleOpenShiftsProvider)
        : ref.read(staleOpenShiftsProvider);
    return receptionAutoShift(
      cash: cash,
      // Ошибка или ещё не прочитано — «неизвестно», а не «смен нет».
      olderShifts: older.hasError || !older.hasValue ? null : older.value,
      olderShiftsLoading: !older.hasError && !older.hasValue,
      // Смену открывает `payments.create` (правило cash_shifts), но сама
      // она открывается только ради оплаты при регистрации — значит, у
      // того, кто эту оплату проводит.
      canOpenShift: _canPayFor(user),
    );
  }

  /// Открывает смену кассы с остатком последнего пересчёта [opening] — тем
  /// же методом, что кнопка «Открыть смену» в Кассе (та же проверка кассы с
  /// сервера, тот же пакет «смена + замок», та же строка журнала).
  ///
  /// Не открылась — запись останавливается, и в форме сказано почему:
  /// приём без смены правила не примут, а придумывать остаток или уходить
  /// в исключение «без смены» настройка не вправе.
  Future<bool> _autoOpenShift(num opening) async {
    final repo = ref.read(cashRegisterRepositoryProvider);
    try {
      await repo.openShift(opening: opening);
      return true;
    } on WriteNotConfirmed {
      if (mounted) {
        setState(
          () => _error = autoShiftFailedText(
            'сервер не подтвердил открытие смены — похоже, пропала связь. '
            'Открытие уже в очереди и уйдёт само, когда связь вернётся.',
          ),
        );
      }
    } on PaymentException catch (e) {
      if (mounted) setState(() => _error = autoShiftFailedText(e.message));
    } catch (e) {
      if (mounted) {
        setState(() => _error = autoShiftFailedText(friendlyError(e)));
      }
    }
    return false;
  }

  /// Выбранная услуга прайса или `null` (не выбрана / пропала из прайса).
  ServiceItem? _selectedService(List<ServiceItem> catalog) {
    final id = _serviceId;
    if (id == null) return null;
    for (final s in catalog) {
      if (s.id == id) return s;
    }
    return null;
  }

  /// Определяет выбранную услугу (id прайса + имя + цену) из состояния формы.
  ///
  /// Возвращает `(null, null, null)`, если услуга не выбрана. Цена — из
  /// прайса; у услуги с нефиксированной ценой — введённая в «Стоимость
  /// услуги» (`null`, если введена неверно), см. начало файла.
  (String?, String?, num?) _resolveService(List<ServiceItem> catalog) {
    final s = _selectedService(catalog);
    if (s == null) return (null, null, null);
    return (s.id, s.name, registrationPriceOf(s, _servicePrice.text));
  }

  /// Выбранная услуга, если цену её вводят при записи (поле «Стоимость
  /// услуги» на экране), иначе `null`.
  ServiceItem? _variablePriceService(List<ServiceItem> catalog) {
    final s = _selectedService(catalog);
    return (s != null && s.hasPrice && !s.priceFixed) ? s : null;
  }

  /// Выбор услуги [id]: у нефиксированной цены в «Стоимость услуги» встаёт
  /// цена прайса — и при СМЕНЕ услуги тоже. Иначе сумма, набранная для
  /// фиброскана, ушла бы с другой услугой, которую выбрали следом.
  void _prefillPrice(List<ServiceItem> catalog, String? id) {
    ServiceItem? s;
    for (final x in catalog) {
      if (x.id == id) s = x;
    }
    final p = s?.price;
    if (s != null && !s.priceFixed && p != null) {
      _servicePrice.text = servicePriceInput(p);
    } else {
      _servicePrice.clear();
    }
  }

  /// Как поступить с оплатой приёма с ценой [price] — по настройке клиники,
  /// модулю «Касса» и праву сотрудника (см. [registrationPayment]).
  RegistrationPayment _paymentModeFor(num? price) => registrationPayment(
    payAtRegistration: ref.read(payAtRegistrationProvider),
    paymentsOn: ref.read(moduleOnProvider(kModPayments)),
    canPay: _canPayFor(ref.read(authControllerProvider).user),
    servicePrice: price,
  );

  /// Проверка направления перед регистрацией: `null` — всё в порядке.
  ///
  /// Обязательность самого поля проверяет валидатор выпадашки (оно
  /// обязательно, пока у клиники есть хоть одно направление). Здесь — то,
  /// чего валидатор не видит: справочник не загрузился. Регистрировать «без
  /// направления» по догадке нельзя: пустой список и незагруженный — разные
  /// вещи, и во втором случае направление у клиники, скорее всего, есть.
  /// Есть ли у клиники направление, которое можно выбрать в этой форме
  /// (тот же расчёт, что строит поле «Направление» в [_formCard]).
  bool _referralsSelectable() => selectableReferralKinds(
    ref.read(activeReferralKindsProvider).valueOrNull ?? const <ReferralKind>[],
    (m) => ref.read(moduleOnProvider(m)),
  ).isNotEmpty;

  String? _validateReferralCatalog({bool multi = false}) {
    final kinds = ref.read(activeReferralKindsProvider);
    if (kinds.hasValue) return null;
    if (kinds.hasError) {
      // В форме нескольких услуг поля «Направление» нет: «Повторить» — в
      // поле «Услуги».
      return multi
          ? 'Список направлений не загрузился — нажмите «Повторить» в поле '
                '«Услуги»'
          : 'Список направлений не загрузился — нажмите «Повторить» у поля '
                '«Направление»';
    }
    return 'Список направлений ещё загружается — подождите секунду';
  }

  Future<void> _save() async {
    // Enter в «Телефоне» тоже регистрирует — повторный Enter во время
    // сохранения не должен завести второй приём.
    if (_saving) return;
    final form = _formKey.currentState;
    if (form == null) return;
    final existing = _existingPatient;
    final formOk = form.validate();
    // Форма нескольких услуг решается в момент нажатия, как и касса: модуль
    // могли выключить, пока форма была открыта, — тогда на экране уже
    // прежняя форма, и записываем по ней.
    final multi = _multiOn();
    final paymentsOn = ref.read(moduleOnProvider(kModPayments));
    final referralErr = _validateReferralCatalog(multi: multi);
    if (referralErr != null) {
      setState(() => _error = referralErr);
      return;
    }
    // Дата рождения — обязательна ТОЛЬКО при регистрации нового пациента; для
    // существующей карты идентичность (и дата) уже есть. Диапазон пикера
    // гарантирует реализм (не в будущем, возраст ~120), поэтому в новой ветке
    // проверяем лишь «выбрана ли она вообще».
    if (existing == null && _birthDate == null) {
      setState(() => _birthDateError = 'Укажите дату рождения');
    }
    final catalog =
        ref.read(activeServicesProvider).valueOrNull ?? const <ServiceItem>[];
    // Несколько услуг: строки обязательны там же, где обязательна одна
    // услуга, — у клиники с «Кассой» (это то, за что платят). Без кассы
    // пустой список — запись без услуг, как пустое поле «Услуга».
    final linesErr = multi && (paymentsOn || _lines.isNotEmpty)
        ? receptionLinesProblem(_lines, catalog)
        : null;
    final serviceErr = multi
        ? null
        : _validateService(catalog, required: paymentsOn);
    setState(() {
      _serviceError = serviceErr;
      _linesError = linesErr;
    });
    if (!formOk ||
        serviceErr != null ||
        linesErr != null ||
        (existing == null && _birthDate == null)) {
      return;
    }

    // Снимок направлений для приёма и строк: то, что регистратор видел
    // (активный список), затем полный справочник — переименование потом не
    // переписывает историю.
    final allKinds = <ReferralKind>[
      ...?ref.read(activeReferralKindsProvider).valueOrNull,
      ...?ref.read(allReferralKindsProvider).valueOrNull?.kinds,
    ];
    String? serviceId;
    String? serviceName;
    num? servicePrice;
    List<VisitItem>? items;
    if (multi) {
      if (_lines.isNotEmpty) {
        // Цены и названия — по НЫНЕШНЕМУ прайсу (его могли поправить, пока
        // форма была открыта): на кнопке был этот же итог.
        items = buildVisitItems(_lines, catalog, allKinds);
        servicePrice = visitItemsTotal(items);
      }
    } else {
      (serviceId, serviceName, servicePrice) = _resolveService(catalog);
      // Услугу могли не выбрать только без кассы (см. [_validateService]).
      // Выбранная же обязана определиться целиком: полуопределённая ушла бы
      // в приём названием без цены или ценой без названия.
      if (_serviceId != null && (serviceName == null || servicePrice == null)) {
        // Неверную сумму обычно ловит поле «Стоимость услуги»; сюда — если
        // цену сделали свободной, пока форма была открыта, и поля на экране
        // ещё не было. Говорим, что ввести, а не «не удалось».
        final variable = _variablePriceService(catalog);
        setState(
          () => _error = variable == null
              ? 'Не удалось определить услугу'
              : 'Стоимость услуги: '
                    '${validateRegistrationPrice(_servicePrice.text) ?? 'введите сумму'}',
        );
        return;
      }
    }

    // Касса для ПЛАТНОГО приёма. Раньше регистратура о ней не знала: приём
    // записывался при закрытой кассе, пациент шёл к окну, где оплату принять
    // некому, а правила теперь такую запись и вовсе отклоняют — с текстом
    // «недостаточно прав». Говорим заранее и словами. Состояние берём в
    // момент нажатия: смену могли открыть или закрыть, пока форма
    // заполнялась.
    //
    // «Оплата без подтверждений» (настройка владельца платформы): закрытую
    // смену с известным остатком последнего пересчёта Регистратура
    // откроет сама — ДО записи приёма, иначе правила платную запись не
    // примут. Решается по той же кассе и в тот же момент, что и запрет.
    final cashNow = ref.read(cashAvailabilityProvider);
    final me = ref.read(authControllerProvider).user;
    final autoClinic = _autoPayClinic(
      clinic: ref.read(currentClinicProvider).valueOrNull,
      paymentsOn: paymentsOn,
    );
    final autoPay = autoClinic && _canPayFor(me);
    final autoShift = autoClinic
        ? _autoShiftFor(cashNow, me, watch: false)
        : ReceptionAutoShift.notNeeded;
    final openShiftFirst =
        autoShift.willOpen &&
        _paymentModeFor(servicePrice) == RegistrationPayment.payNow;
    final gate = openShiftFirst
        ? ReceptionCashGate.allowed
        : registrationGate(
            paymentsOn: paymentsOn,
            servicePrice: servicePrice,
            cash: cashNow,
            registerPricedWhenCashClosed: _registerPriced(),
          );
    if (gate == ReceptionCashGate.blocked) {
      setState(() => _error = kReceptionRegistrationClosed);
      return;
    }
    // Касса закрыта, а клиника разрешила записать без оплаты (C6): денег
    // этим нажатием не берём НИКОГДА — ни сразу, ни окном исключения после
    // записи. Посещение ждёт оплаты, её проведут в открытую смену.
    final registerOnly = gate == ReceptionCashGate.registerOnly;
    // Оплата при регистрации решается В МОМЕНТ НАЖАТИЯ, вместе с выбором
    // способа: форма уже показала способ и кнопку «Зарегистрировать и
    // оплатить», и проводим ровно то, что регистратор видел.
    final payMode = registerOnly
        ? RegistrationPayment.viaQueue
        : registrationPayModeFor(
            _paymentModeFor(servicePrice),
            viaWindow: _payInWindow && _multiOn(),
          );
    final payChoice = payMode == RegistrationPayment.payNow
        ? _formPayChoice()
        : null;
    if (payMode == RegistrationPayment.payNow && _busyId != null) {
      // С другим приёмом очереди сейчас идёт оплата или открыто его окно.
      // Записать и сразу оплатить этот значило бы вести два платежа через
      // один слот [_busyId] — поэтому ждём, а не заводим приём, который
      // «оплатится» мимо слота.
      _slotBusy();
      return;
    }
    String? overrideReason;
    if (gate == ReceptionCashGate.needsOverride) {
      final reasonError = validateCashOverrideReason(_overrideReason.text);
      if (reasonError != null) {
        setState(() => _error = reasonError);
        return;
      }
      final reason = _overrideReason.text.trim();
      // Подтверждение — отдельным окном: исключение попадает в журнал, его
      // разбирает руководитель, и случайный Enter в форме не должен его
      // проводить. При оплате при регистрации это то же окно (запись при
      // закрытой кассе спрашивалась и раньше), а не второе — подтверждения
      // самой оплаты нет.
      final payNow = payMode == RegistrationPayment.payNow;
      final ok = await _modal(
        () => confirmDialog(
          context,
          title: payNow
              ? 'Записать и оплатить при закрытой кассе?'
              : 'Записать при закрытой кассе?',
          message: payNow
              ? 'Смена кассы не открыта. Приём будет записан и оплачен как '
                    'исключение с причиной «$reason» — она попадёт в приём, '
                    'в платёж и в журнал действий.'
              : 'Смена кассы не открыта. Приём будет записан как исключение '
                    'с причиной «$reason» — она попадёт в приём и в журнал '
                    'действий. Оплатить его можно будет после открытия смены '
                    'или тоже исключением.',
          confirmLabel: payNow
              ? 'Записать и оплатить исключением'
              : 'Записать исключением',
          danger: false,
        ),
      );
      if (!ok || !mounted) return;
      overrideReason = reason;
    }
    // Направление приёма. В форме одной услуги — выбранное в выпадашке. В
    // форме нескольких — общее у всех строк, иначе нет (у каждой строки
    // своё, оно записано в ней; подставить первое значило бы выдать
    // догадку за факт).
    final visitReferral = multi ? commonReferral(_lines) : _referral;
    // Снимок названия направления — то, что регистратор видел в выпадашке
    // (активный список), затем полный справочник: переименование
    // направления потом не переписывает этот приём.
    final referralName = referralNameFor(visitReferral, allKinds);

    // Строки, из которых могут родиться назначения в лабораторию (P1).
    final labSources = multi
        ? <LabOrderSource>[
            for (final it in items ?? const <VisitItem>[])
              LabOrderSource.fromItem(it, catalog),
          ]
        : <LabOrderSource>[
            if (_selectedService(catalog) case final s?)
              LabOrderSource.fromService(s),
          ];

    setState(() {
      _saving = true;
      _error = null;
      _labNote = null;
    });
    Visit? created;
    var wasExisting = false;
    try {
      // Решение о назначениях — ДО карты и посещения: отказ (справочник
      // анализов не прочитан, модуль ещё неизвестен) не должен оставить
      // новую карту без посещения. У клиники без «Лабораторного процесса»
      // здесь ни одного чтения и `labOrders` не передаётся.
      final lab = await receptionLabOrdersFor(ref, labSources);
      if (lab.blocked != null) {
        if (mounted) setState(() => _error = lab.blocked);
        return;
      }
      final Patient patient;
      if (existing != null) {
        // Смена — до записи приёма: при закрытой кассе правила его не
        // примут. Не открылась — причина уже в форме.
        if (openShiftFirst && !await _autoOpenShift(autoShift.opening!)) {
          return;
        }
        // Приём для уже зарегистрированного пациента: создание карты и дедуп по
        // телефону пропускаем — идентичность берём из выбранной картотеки.
        patient = existing;
      } else {
        final phone = assembleUzPhone(_phone.text);
        final patientsRepo = ref.read(patientsRepositoryProvider);

        // Проверка дублей: ФИО с датой рождения И телефон. Раньше — только
        // телефон: пациент без телефона, с новым номером или записанный с
        // номером родственника проходил мимо, и на одного человека
        // заводилась вторая карта (анализы и платежи расходились по двум,
        // а слить их нельзя — patient_id закреплён правилами). Окна нет,
        // только если проверка прошла целиком и совпадений нет; неполная
        // проверка сказана словами, «Всё равно создать» при совпадениях —
        // с причиной в журнал. Один телефон на семью — по-прежнему повод
        // спросить, выбор делает регистратор.
        final decision = await _modal(
          () => resolvePatientDuplicates(
            context,
            ref,
            PatientDraft(
              lastName: _lastName.text.trim(),
              firstName: _firstName.text.trim(),
              middleName: _middleName.text.trim(),
              birthDate: _birthDate!,
              phone: phone,
            ),
          ),
        );
        if (decision == null || !mounted) return; // отмена — прервать

        // Смена — ПОСЛЕ окна дублей (его закрывают «Отменой», и смена
        // открылась бы зря) и ДО новой карты: не открылась — карты без
        // приёма не остаётся.
        if (openShiftFirst && !await _autoOpenShift(autoShift.opening!)) {
          return;
        }

        // Новая карта, если не переиспользуем существующую.
        patient =
            decision.existing ??
            await patientsRepo.create(
              lastName: _lastName.text.trim(),
              firstName: _firstName.text.trim(),
              middleName: _middleName.text.trim(),
              birthYear: _birthDate!.year,
              birthDate: _birthDate,
              phone: phone,
              referral: visitReferral,
              consultation: _note.text.trim(),
              duplicateNote: decision.auditNote,
            );
      }

      // Приём в статусе awaiting_payment с денормализованными полями пациента
      // и выбранной услугой.
      created = await ref
          .read(visitRepositoryProvider)
          .create(
            patientId: patient.id,
            mrn: patient.mrn,
            patientName: patient.fullName,
            birthYear: patient.birthYear,
            phone: patient.phone,
            referral: visitReferral,
            referralName: referralName,
            serviceId: serviceId,
            serviceName: serviceName,
            // У посещения со строками цену и сводку считает репозиторий.
            servicePrice: items == null ? servicePrice : null,
            note: _note.text.trim(),
            overrideReason: overrideReason,
            items: items,
            labOrders: lab.drafts,
          );

      ref.invalidate(todayVisitsProvider);
      wasExisting = existing != null;
      if (mounted) _resetForm();
      if (mounted && lab.note != null) {
        setState(() {
          _labNote = '${patient.fullName}: ${lab.note}';
          _labNoteWarn = lab.warn;
        });
      }
    } on VisitException catch (e) {
      // Отказ правил по кассе приходит сюда, когда экран о кассе не знал (у
      // регистратора нет права её видеть) или кассу закрыли, пока шла
      // запись. Текст — по ПРИЧИНЕ отказа (VisitFailure), а не по началу
      // сообщения: раньше переформулировка в слое данных молча ломала
      // подмену.
      if (mounted) setState(() => _error = receptionVisitError(e));
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
    if (created == null || !mounted) return;

    // Пациент стоит у стойки с деньгами — окно оплаты открываем сразу. Раньше
    // форма просто очищалась, и новый приём приходилось искать в самом низу
    // «Приёмов сегодня» (на телефоне — ещё и под всей формой).
    final ticket = created.queueNumber > 0
        ? 'Приём № ${created.queueNumber}'
        : 'Приём';
    if (!ref.read(moduleOnProvider(kModPayments))) {
      // Кассы у клиники нет: окна оплаты не будет, а «ждёт оплаты в кассе»
      // отправило бы регистратора к кассе, которой в системе нет.
      _snack(
        wasExisting
            ? '$ticket создан'
            : 'Пациент зарегистрирован. $ticket создан',
      );
    } else if (registerOnly) {
      // Записано без оплаты при закрытой кассе (C6): окна оплаты нет —
      // принять деньги сейчас некому.
      _snack(
        wasExisting
            ? '$ticket создан — ждёт оплаты. $kReceptionCashClosed'
            : 'Пациент зарегистрирован. $ticket создан — ждёт оплаты. '
                  '$kReceptionCashClosed',
      );
    } else if (payMode == RegistrationPayment.payNow && payChoice != null) {
      await _payAtRegistration(
        created,
        payChoice,
        overrideReason: overrideReason,
        ticket: ticket,
        quiet: autoPay,
        shiftOpened: openShiftFirst,
      );
    } else if (payMode == RegistrationPayment.byCashier) {
      // Клиника работает «оплата при регистрации», но у этого сотрудника нет
      // права принимать деньги: приём записан, оплату проведёт кассир.
      _snack(
        wasExisting
            ? '$ticket создан — ждёт оплаты, $kPaymentByCashier'
            : 'Пациент зарегистрирован. $ticket создан — ждёт оплаты, '
                  '$kPaymentByCashier',
      );
    } else if (!_canPayFor(ref.read(authControllerProvider).user)) {
      _snack(
        wasExisting
            ? '$ticket создан — ждёт оплаты в кассе'
            : 'Пациент зарегистрирован. $ticket создан — ждёт оплаты в кассе',
      );
    } else if (_busyId != null || _modalDepth > 0) {
      // Пока сохранялись, в очереди открыли окно или проводят другой приём.
      // Своё окно оплаты поверх не открываем: оно встало бы над чужим окном
      // с той же кнопкой «Оплатить» под курсором и провело бы не тот платёж.
      // Приём ждёт в очереди, его оплатят оттуда.
      _snack('$ticket создан — ждёт оплаты');
    } else if (paymentGate(ref.read(cashAvailabilityProvider)) ==
        ReceptionCashGate.blocked) {
      // Касса закрылась, пока шла запись: окно оплаты не открываем —
      // оплатить всё равно нельзя, а приём ждёт в очереди.
      _snack('$ticket создан — ждёт оплаты. $kReceptionCashClosed');
    } else {
      // Приём записан исключением — причина подставляется и в оплату: это
      // то же решение того же сотрудника, а не второе, которое надо
      // придумывать заново. Её можно поправить в окне.
      final attempted = await _pay(created, overrideHint: overrideReason);
      // «Отмена» в окне оплаты оставляет приём ждать оплаты — скажем это,
      // чтобы закрытое окно не выглядело как проведённая оплата.
      if (!attempted && mounted) _snack('$ticket создан — ждёт оплаты');
    }
    _focusLastName();
  }

  /// Курсор — обратно в «Фамилию» для следующего пациента (только за
  /// компьютером).
  ///
  /// Вызывается после окна оплаты, а не в [_resetForm]: экран под диалогом
  /// не теряет права на фокус, и ранний запрос увёл бы курсор из окна оплаты
  /// в форму за ним — Enter ушёл бы не туда. После кадра — потому что поле
  /// могло быть снято (режим существующего пациента) и вернётся только при
  /// перестройке.
  ///
  /// Пока поверх открыто другое окно экрана ([_modalDepth]), фокус не
  /// трогаем: курсор ушёл бы из набираемой там причины в форму за окном.
  void _focusLastName() {
    if (!mounted || !_keyboardDesk || _modalDepth > 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _modalDepth == 0) _lastNameFocus.requestFocus();
    });
  }

  /// Проверка поля «Услуга» перед регистрацией: `null` — всё в порядке.
  ///
  /// Сверяем ещё и текст: в поле с поиском можно выбрать услугу, а потом
  /// дописать в него что-то другое — тогда на экране одно, а в приём ушло бы
  /// другое.
  ///
  /// [required] — есть ли у клиники «Касса». Услуга в приёме — то, за что
  /// пациент платит здесь же; без кассы платить в системе не за что.
  /// Обязательное поле заставляло бы без кассы заводить прайс ради одной
  /// регистрации.
  ///
  /// Услуга без цены ([ServiceItem.price] == `null`) в меню неактивна, но
  /// могла остаться выбранной, если цену стёрли, пока форма открыта: такой
  /// приём ушёл бы бесплатным мимо кассы — «цены нет» не значит «0 сом».
  String? _validateService(
    List<ServiceItem> catalog, {
    required bool required,
  }) {
    final id = _serviceId;
    if (id == null) {
      if (required) return 'Выберите услугу';
      // Необязательная — не значит «молча без неё»: начатый и не выбранный
      // поиск говорит, что услугу хотели указать.
      return _serviceText.text.trim().isEmpty
          ? null
          : 'Выберите услугу из списка или очистите поле';
    }
    final s = _selectedService(catalog);
    if (s == null) return 'Услуги нет в прайсе — выберите заново';
    if (!s.hasPrice) {
      return 'У услуги $kServiceNoPrice — выберите другую или задайте цену '
          'в «Направления и услуги»';
    }
    // Без выбираемых направлений список показывает весь прайс — и услуга с
    // направлением тоже годится: раньше проверка отвергала её, а поля
    // «Направление», чтобы это исправить, на экране нет — запись вставала.
    if ((_referral != null || _referralsSelectable()) &&
        !serviceFitsReferral(s, _referral)) {
      return 'Услуга не относится к выбранному направлению — выберите заново';
    }
    if (_serviceText.text.trim() != _serviceLabel(s).trim()) {
      return 'Выберите услугу из списка';
    }
    return null;
  }

  /// Открывает поиск по картотеке и переводит форму в режим «приём для уже
  /// зарегистрированного пациента» (идентичность берётся из выбранной карты).
  ///
  /// Если пациента в картотеке нет и регистратор нажал «Новый пациент»,
  /// набранный запрос переносится в форму: цифры — в телефон, слова — в
  /// фамилию, имя и отчество. Набирать второй раз то же самое незачем.
  Future<void> _pickExisting() async {
    final pick = await _modal(() => pickPatientOrNew(context));
    if (pick == null || !mounted) return;
    final p = pick.patient;
    if (p != null) {
      _useExisting(p);
      return;
    }
    final q = pick.newQuery?.trim() ?? '';
    if (q.isEmpty) return;
    setState(() {
      _existingPatient = null;
      final digits = q.replaceAll(RegExp(r'[^0-9]'), '');
      // ПИН (14 цифр) — не телефон: раньше в «Телефон» уходили его последние
      // девять цифр, и карта заводилась с чужим номером. Окно поиска «Новый
      // пациент» после поиска по ПИН не предлагает; это страховка.
      // Ни в одно поле формы ПИН не переносим: поля ПИН в форме нет.
      final looksLikePin = pinFromQuery(q) != null || pinLooksPartial(q);
      if (looksLikePin) return;
      if (digits.isNotEmpty && RegExp(r'^[0-9 +()\-]+$').hasMatch(q)) {
        // В форме — локальная часть без +996, ровно как её вводят руками.
        _phone.text = digits.length > kUzPhoneLocalLength
            ? digits.substring(digits.length - kUzPhoneLocalLength)
            : digits;
      } else {
        final words = _unifyApostrophes(q)
            .replaceAll(RegExp(r"[^A-Za-zЀ-ӿ \-'ʼ’]"), ' ')
            .split(RegExp(r'\s+'))
            .where((w) => w.isNotEmpty)
            .map(_capitalize)
            .toList();
        if (words.isNotEmpty) _lastName.text = words[0];
        if (words.length > 1) _firstName.text = words[1];
        if (words.length > 2) _middleName.text = words.sublist(2).join(' ');
      }
    });
    if (_tabs.index != 0) _tabs.animateTo(0);
    // Курсор — в первое ещё пустое поле: дальше регистратор просто печатает.
    final next = _lastName.text.isEmpty
        ? _lastNameFocus
        : _firstName.text.isEmpty
        ? _firstNameFocus
        : _phone.text.isEmpty
        ? _phoneFocus
        : _birthFocus;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) next.requestFocus();
    });
  }

  /// Все апострофы запроса — к прямому `'`, чтобы перенос в ФИО не рвал по
  /// ним слово.
  ///
  /// Раньше сюда пропускались только ' ʼ ’, а ʻ, ‘ и обратный апостроф `
  /// (им на обычной клавиатуре пишут «O`zbek») становились пробелом:
  /// «Gʻaniyev Bobur» раскладывалось в Фамилию «G», Имя «Aniyev», Отчество
  /// «Bobur», а курсор прыгал мимо искажённого ФИО в «Телефон».
  ///
  /// Что считать апострофом, спрашиваем у самого [normalizeForSearch]: он
  /// удаляет апостроф внутри слова, не разрывая его (`a?a` → `aa`), а
  /// разделитель превращает в пробел. Так форма и поиск понимают слово
  /// одинаково, а набор апострофов не дублируется и не разойдётся с поиском.
  ///
  /// Удалять апостроф, как поиск, здесь нельзя: Gʻ в узбекской латинице —
  /// отдельная буква, и «Ganiyev» в карте — уже другое ФИО. Прямой `'`, а не
  /// исходный символ: значение ставится в поле через .text, мимо
  /// [nameFormatters], которые ʻ не пропускают и выкинули бы его при первой
  /// же правке; `'` есть в любой раскладке и в любом шрифте печати.
  static String _unifyApostrophes(String q) {
    final b = StringBuffer();
    for (final r in q.runes) {
      final ch = String.fromCharCode(r);
      b.write(normalizeForSearch('a${ch}a') == 'aa' ? "'" : ch);
    }
    return b.toString();
  }

  static String _capitalize(String w) =>
      w.isEmpty ? w : w[0].toUpperCase() + w.substring(1).toLowerCase();

  /// Инкассация приёма: спрашивает способ оплаты и проводит платёж — ОДНИМ
  /// пакетом с отметкой приёма «оплачен» ([PaymentsRepository.create] с
  /// `visitId`).
  ///
  /// Раньше это были две записи: платёж, затем `markPaid`. Сбой между ними
  /// давал «деньги взяты, приём ждёт оплаты», и кассир брал деньги второй
  /// раз. Теперь половинок нет: правила пропускают платёж за приём только
  /// вместе с отметкой, а второй платёж за оплаченный приём отклоняют
  /// целиком.
  ///
  /// [overrideHint] — причина, с которой приём только что записали при
  /// закрытой кассе: подставляется в окно, если оплата тоже пойдёт
  /// исключением.
  ///
  /// Возвращает `true`, если оплату подтвердили в окне (дальше она прошла,
  /// ушла в офлайн-очередь или упала с сообщением), и `false`, если до
  /// проведения не дошло: окно закрыли «Отменой», у приёма нет цены или
  /// касса закрыта.
  Future<bool> _pay(Visit v, {String? overrideHint}) async {
    if (_slotBusy()) return false;
    // Решение «можно ли» — общее с «К оплате» ([planVisitPayment]): нет
    // цены или строки посещения не сходятся — окно не открываем и говорим,
    // что делать. Касса закрыта и исключения нет — тоже: в окне нечего
    // подтвердить. Кнопки «Оплатить» в этом состоянии в очереди нет; сюда
    // попадаем, если смену закрыли, пока экран перестраивался.
    final plan = planVisitPayment(v, ref.read(cashAvailabilityProvider));
    if (plan.problem != null) {
      _snack(plan.problem!, error: true);
      return false;
    }
    if (plan.cashClosed) {
      _cashClosedSnack();
      return false;
    }
    // Слот занимаем ДО окна выбора способа, а не после него. Раньше _busyId
    // ставился только по закрытии окна: окно оплаты, которое [_save]
    // открывает сам, проходило проверку выше и вставало поверх уже открытого
    // окна оплаты другого приёма, а два _pay затирали один _busyId — первый
    // finally снимал блокировку, пока платёж второго ещё шёл, и «Оплатить»
    // у него снова нажималось.
    setState(() => _busyId = v.id);
    // Деньги по этому приёму, возможно, уже взяли: до перевода оплаты на
    // один пакет платёж и отметка «оплачен» были двумя записями, и сбой
    // между ними оставлял «деньги взяты, приём ждёт оплаты». Правила второй
    // платёж приняли бы — поэтому у приёмов старого потока сначала
    // спрашиваем сервер и предлагаем привязать проведённый. Проверить не
    // удалось (нет связи) — оплата идёт как обычно: «платежей нет» мы при
    // этом не утверждаем.
    final found = visitMayHavePaidPayment(v)
        ? await ProviderScope.containerOf(
            context,
            listen: false,
          ).read(visitRepositoryProvider).findPaidPayments(v.id)
        : const VisitPaidPayments(<Payment>[]);
    if (!mounted) return false;
    if (found.found) {
      try {
        return await _linkExistingPayment(v, found);
      } finally {
        if (mounted) setState(() => _busyId = null);
      }
    }
    _PayChoice? choice;
    try {
      choice = await _modal(
        () => _askPaymentMethod(
          v,
          needsReason: plan.needsReason,
          initialReason: overrideHint,
        ),
      );
    } finally {
      // «Отмена» в окне — до проведения не дошло, слот освобождаем сразу.
      if (choice == null && mounted) setState(() => _busyId = null);
    }
    if (choice == null || !mounted) return false;
    await _charge(v, choice);
    return true;
  }

  /// Способ и исполнитель из формы «Оплата при регистрации» — то же, что
  /// окно оплаты спросило бы у плитки.
  _PayChoice _formPayChoice() {
    final last = ref.read(lastPayMethodProvider);
    final picked = _payMethod ?? last;
    final method = kPayMethods.contains(picked) ? picked : kPayCash;
    final specialists =
        ref.read(specialistsProvider).valueOrNull ?? const <StaffMember>[];
    final performer = specialists
        .where((sp) => sp.uid == _payPerformerId)
        .firstOrNull;
    return _PayChoice(
      method: method,
      performerId: performer?.uid,
      performerName: performer?.fullName,
    );
  }

  /// «Зарегистрировать и оплатить»: оплата только что записанного приёма
  /// [v] — тем же путём, что «Оплатить» на плитке ([_charge]: тот же вызов
  /// репозитория, тот же id попытки, те же ветки «подтверждено / в очереди
  /// без связи / отклонено позже»), но БЕЗ окна подтверждения: способ и
  /// исполнитель уже выбраны в форме, сумма — на кнопке.
  ///
  /// Если оплата не прошла, приём НЕ теряется: он записан и ждёт оплаты в
  /// очереди — так и говорим (см. [registrationPaymentFailedText]), чтобы
  /// регистратор не завёл пациента второй раз, а принял оплату с плитки.
  ///
  /// Проверки «нет ли уже оплаты» (приёмы старого потока) здесь нет: приём
  /// создан этим же нажатием, платежей у него быть не может.
  ///
  /// [quiet] — «Оплата без подтверждений»: после оплаты окна «Чек» нет (см.
  /// [_charge]). [shiftOpened] — смену открыли этим же нажатием, и сервер
  /// это подтвердил.
  Future<void> _payAtRegistration(
    Visit v,
    _PayChoice choice, {
    required String? overrideReason,
    required String ticket,
    bool quiet = false,
    bool shiftOpened = false,
  }) async {
    void waiting(String reason) => setState(
      () => _error = registrationPaymentFailedText(
        queueNumber: v.queueNumber,
        reason: reason,
      ),
    );
    if (!mounted) return;
    if (_busyId != null || _modalDepth > 0) {
      // Пока записывали, в очереди открыли окно или начали другой платёж:
      // проводить этот поверх значило бы вести два платежа через один слот.
      waiting('в это время шла операция с другим приёмом очереди');
      return;
    }
    final price = v.servicePrice ?? 0;
    if (price <= 0) {
      waiting('у приёма не указана цена услуги');
      return;
    }
    final linesProblem = visitLinesProblem(v);
    if (linesProblem != null) {
      waiting(linesProblem);
      return;
    }
    // Смену открыли этим же нажатием: подписка на кассу могла ещё не
    // догнать запись, и её «закрыта» здесь — устаревшая. Если смену уже
    // успели закрыть, платёж откажет словами (kNoShiftMessage ниже).
    final gate = shiftOpened
        ? ReceptionCashGate.allowed
        : paymentGate(ref.read(cashAvailabilityProvider));
    if (gate == ReceptionCashGate.blocked) {
      waiting('касса закрылась, пока шла запись');
      return;
    }
    if (gate == ReceptionCashGate.needsOverride && overrideReason == null) {
      // Касса закрылась между проверкой формы и оплатой: исключение требует
      // причины, а её регистратор не давал — придумывать за него нельзя.
      waiting(
        'касса закрылась, пока шла запись; оплата теперь возможна только '
        'исключением с причиной',
      );
      return;
    }
    setState(() {
      _busyId = v.id;
      _saving = true;
    });
    try {
      await _charge(
        v,
        _PayChoice(
          method: choice.method,
          performerId: choice.performerId,
          performerName: choice.performerName,
          overrideReason: gate == ReceptionCashGate.needsOverride
              ? overrideReason
              : null,
        ),
        registeredTicket: ticket,
        quiet: quiet,
        // Индикатор на кнопке — только пока идёт запись платежа: окно «Чек»
        // поверх крутящейся кнопки выглядело бы как недоделанная оплата.
        onSettled: () {
          if (mounted) setState(() => _saving = false);
        },
      );
    } finally {
      if (mounted && _saving) setState(() => _saving = false);
    }
  }

  /// Проводит оплату приёма [v] выбранным [choice] — ОДНИМ пакетом с
  /// отметкой «оплачен» — и сообщает итог. Слот [_busyId] уже занят
  /// вызывающим; здесь он освобождается.
  ///
  /// Общий путь кнопки «Оплатить» плитки и «Зарегистрировать и оплатить».
  /// Раньше путь был один, внутри [_pay]; оплата при регистрации, написанная
  /// отдельной копией, разошлась бы с ним в первой же правке (id попытки,
  /// офлайн-очередь, отказ сервера позже).
  ///
  /// [registeredTicket] — «Приём № N», если оплата идёт сразу после
  /// регистрации: тогда сбой сказан в форме словами «приём записан и ждёт
  /// оплаты», а не всплывашкой, которая уедет раньше, чем её прочтут.
  /// [onSettled] — запись платежа закончилась (принята, ушла в очередь или
  /// отклонена), до любых окон.
  ///
  /// [quiet] — «Оплата без подтверждений» (только «Зарегистрировать и
  /// оплатить»): вместо окна «Чек» — снэк «Оплачено: … · талон № …» с
  /// кнопкой «Чек» ([_autoPaidSnack]). Сбои и «в очереди без связи» — как
  /// всегда: о них молчать нельзя.
  Future<void> _charge(
    Visit v,
    _PayChoice choice, {
    String? registeredTicket,
    VoidCallback? onSettled,
    bool quiet = false,
  }) async {
    void failed(String reason) {
      if (!mounted) return;
      if (registeredTicket != null) {
        setState(
          () => _error = registrationPaymentFailedText(
            queueNumber: v.queueNumber,
            reason: reason,
          ),
        );
      } else {
        _snack(reason, error: true);
      }
    }

    // Всё, что понадобится после ожидания записи, берём ДО него. Пока платёж
    // уходит, кассир может открыть другой раздел, и `ref` закрытого экрана
    // бросает исключение.
    final container = ProviderScope.containerOf(context, listen: false);
    final payments = container.read(paymentsRepositoryProvider);
    try {
      // Строки, id попытки и ТОТ ЖЕ пакет «платёж + отметка приёма» — общим
      // путём [VisitPaymentController.charge] (K3): вкладка «К оплате»
      // «Кассы» проводит оплату им же, второй копии этого кода нет. Окна —
      // здесь: они встроены в слот занятости и счётчик окон экрана.
      final outcome = await _payController.charge(
        payments: payments,
        visit: v,
        choice: choice,
        // Платёж из очереди сервер ПОЗЖЕ отклонил: снять «в очереди» с
        // плитки и сказать, что деньги уже взяты (см. _queuedPaymentRejected).
        // Сумма — взятая (после скидки), а не цена приёма.
        onRejectedLater: (taken) => _queuedPaymentRejected(v, taken),
      );
      onSettled?.call();
      switch (outcome) {
        case VisitCharged(:final payment):
          // Способ запоминаем, как только платёж принят: кассир, который
          // весь день берёт картой, не должен каждый раз переключать
          // «Наличные».
          container.read(lastPayMethodProvider.notifier).state = choice.method;
          // Очередь и касса — живые подписки и обновятся сами; перезапуск
          // очереди лишь ускоряет смену плитки на «Оплачен» у медленной
          // связи.
          container.invalidate(todayVisitsProvider);
          // Окно «Чек» — после КАЖДОЙ оплаты, то же, что в Кассе: в нём
          // печатается чек пациенту (Enter), а у клиники с модулем «ККМ» для
          // наличных и карты ещё и вводится номер чека ККМ. Раньше окно
          // открывалось только ради номера ККМ: при оплате переводом и в
          // клинике без аппарата пациент уходил вовсе без бумаги.
          //
          // Через [_modal], как и все окна экрана. Раньше «Чек» в
          // [_modalDepth] не учитывался: если в это время заканчивалась
          // регистрация, [_save] вызывал [_focusLastName], и курсор уходил
          // из «Номера чека ККМ» в «Фамилию» за окном — цифры чека
          // отсекались фильтром ФИО, а Enter уводил дальше по форме.
          //
          // «Оплата без подтверждений» — окна нет (просьба владельца: «Чек →
          // Готово» на каждого пациента у живой очереди). Бумагу, которую
          // рабочее место просило печатать сразу после оплаты, при этом не
          // теряем: печать идёт сама, без окна. Чек — кнопкой в снэке или
          // «Печать чека» у приёма в очереди.
          if (quiet) {
            final printed = await autoPrintJustPaid(container, payment);
            if (mounted) _autoPaidSnack(v, payment, printed: printed);
            return;
          }
          if (mounted) {
            await _modal(
              () => showPaymentReceipt(context, payment, afterPayment: true),
            );
          }
          // Кассир остаётся в Регистратуре. Раньше после каждой оплаты с
          // направлением программа сама уводила его на Анализы/Фиброскан:
          // очередь пропадала из виду, наполовину введённый следующий
          // пациент терялся, а на новом экране пациент даже не был
          // подставлен. Теперь переход — по кнопке в снэке, и пациент
          // передаётся туда намерением.
          if (mounted) {
            _paidSnack(
              v,
              registeredTicket: registeredTicket,
              debtNote: payment.leftVisitDebt ? payment.note : null,
            );
          }
        case VisitChargeQueued(:final error):
          // Третий путь оплаты. В кассе и в задолженностях это
          // предупреждение уже показывается диалогом, а здесь оставалось
          // всплывашкой — она уедет раньше, чем кассир прочтёт главное:
          // повторять НЕЛЬЗЯ, платёж уже в очереди и уйдёт сам.
          //
          // Отметку приёма отдельно больше не ставим: она в ТОМ ЖЕ пакете,
          // что и платёж, и уйдёт вместе с ним. Раньше её приходилось
          // досылать вслед отдельной записью, и без неё приём навсегда
          // оставался «ждёт оплаты».
          container.invalidate(todayVisitsProvider);
          // Платёж уже в очереди и уйдёт сам — способ выбран осознанно,
          // запоминаем его так же, как при подтверждённой оплате.
          container.read(lastPayMethodProvider.notifier).state = choice.method;
          if (!mounted) return;
          // Блокируем ЭТОТ приём, а не кассу целиком: раньше один обрыв
          // связи выключал оплату для всех приёмов до перезапуска
          // приложения.
          setState(() => _queuedOffline.add(v.id));
          // Через [_modal] — по той же причине, что и «Чек» выше: иначе
          // законченная в это время регистрация уводила фокус из окна в
          // форму.
          await _modal(
            () => showDialog<void>(
              context: context,
              barrierDismissible: false,
              builder: (ctx) => AlertDialog(
                title: const Text('Оплата не подтверждена'),
                content: Text(error.toString()),
                actions: [
                  FilledButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('Понятно'),
                  ),
                ],
              ),
            ),
          );
        case VisitChargeNoShift():
          // Смену закрыли между открытием окна и проведением — тот же ответ,
          // что и у кнопки: куда идти, а не «ошибка».
          if (!mounted) return;
          if (registeredTicket != null) {
            failed(kReceptionCashClosed);
          } else {
            _cashClosedSnack();
          }
        case VisitChargeFailed(:final message):
          failed(message);
      }
    } catch (e) {
      // Сбой уже после ответа сервера (окно «Чек», печать) — словами, как
      // и раньше, когда эти окна жили в одном try с записью.
      onSettled?.call();
      failed(friendlyError(e));
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  /// Платёж приёма [v], ушедший в очередь без связи, сервер ПОЗЖЕ отклонил.
  ///
  /// Раньше об этом не узнавал никто: SDK откатывал и платёж, и отметку
  /// «оплачен» (они в одном пакете), приём снова «ждал оплаты», а плитка
  /// оставалась «в очереди» с выключенной «Оплатить» — за платёж, которого
  /// больше нет. Теперь отметка снимается, очередь перечитывается, и
  /// кассир видит главное: деньги уже взяты, второй раз не брать. Запись в
  /// журнал действий делает слой данных, даже если экран уже закрыт.
  void _queuedPaymentRejected(Visit v, num amount) {
    if (!mounted) return;
    setState(() => _queuedOffline.remove(v.id));
    ref.invalidate(todayVisitsProvider);
    unawaited(
      _modal(
        () => showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (ctx) => AlertDialog(
            title: const Text('Оплата не принята'),
            content: Text(
              receptionPaymentRejectedText(
                queueNumber: v.queueNumber,
                patientName: v.patientName,
                amount: amount,
              ),
            ),
            actions: [
              FilledButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Понятно'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Приём «ждёт оплаты», а платёж по нему уже проведён (старый поток
  /// оплаты двумя записями): предложить привязать его вместо второго
  /// платежа. Кнопки «всё равно принять» нет НАМЕРЕННО: если найденный
  /// платёж ошибочный, его сначала возвращают в Кассе — тогда проверка его не
  /// найдёт, и оплата пойдёт обычным путём.
  ///
  /// Возвращает `true`, если привязку подтвердили (дальше она прошла или
  /// упала с сообщением), `false` — окно закрыли «Отменой».
  Future<bool> _linkExistingPayment(
    Visit visit,
    VisitPaidPayments found,
  ) async {
    final payment = found.toLink!;
    final ok = await _modal(
      () => confirmDialog(
        context,
        title: 'Оплата уже проведена',
        message: visitLinkOfferText(found),
        confirmLabel: 'Привязать оплату',
        danger: false,
      ),
    );
    if (!ok || !mounted) return false;
    final container = ProviderScope.containerOf(context, listen: false);
    try {
      await container
          .read(visitRepositoryProvider)
          .linkExistingPayment(visit, payment);
      // Приём оплачен — следующая попытка оплаты (после возврата) будет уже
      // новой, с новым id.
      _payController.finish(visit.id);
      container.invalidate(todayVisitsProvider);
      if (mounted) {
        _snack(
          'Приём${visitNoSuffix(visit.queueNumber)} отмечен оплаченным: привязана '
          'оплата ${formatMoney(payment.total.toString())}, деньги второй раз '
          'не брались.',
        );
      }
    } on WriteNotConfirmed catch (e) {
      container.invalidate(todayVisitsProvider);
      if (mounted) _snack(e.toString(), error: true);
    } on VisitException catch (e) {
      if (mounted) _snack(e.message, error: true);
    } catch (e) {
      if (mounted) _snack(friendlyError(e), error: true);
    }
    return true;
  }

  /// Можно ли сотруднику перейти в «Кассу» (права ∧ модули — тот же список,
  /// что в меню): иначе кнопка вела бы на экран, откуда роутер выкинет.
  bool _cashReachable() {
    final user = ref.read(authControllerProvider).user;
    final modules = ref.read(currentClinicProvider).valueOrNull?.modules;
    return allowedDestinations(
      user,
      modules,
    ).any((d) => d.route == _kCashRoute);
  }

  /// Снэк «касса закрыта» с переходом в кассу, если она сотруднику доступна.
  void _cashClosedSnack() {
    SnackBarAction? action;
    if (_cashReachable()) {
      // Роутер берём сейчас: к нажатию экран мог смениться.
      final router = GoRouter.of(context);
      action = SnackBarAction(
        label: 'В кассу',
        onPressed: () => router.go(_kCashRoute),
      );
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text(
          '$kReceptionCashClosed Приём ждёт в очереди — оплатить его можно '
          'после открытия смены.',
        ),
        duration: const Duration(seconds: 6),
        persist: false,
        action: action,
      ),
    );
  }

  /// Снэк «Оплата проведена» с переходом на профильный экран — по желанию.
  ///
  /// Раздел — из справочника направлений клиники
  /// ([ReferralKind.targetModule], см. [referralTargetRoute]). Раньше это был
  /// `switch` по двум зашитым ключам, и направление, заведённое клиникой,
  /// не могло вести никуда.
  ///
  /// Кнопка «К анализам»/«К фиброскану» есть, только если этот экран
  /// пользователю доступен (права ∧ модули клиники — тот же список, что в
  /// меню): иначе кнопка вела бы на экран, откуда роутер выкинет обратно.
  /// Пациент передаётся через [analysesPrefillProvider] /
  /// [fibroscanPrefillProvider], а не параметром адреса.
  ///
  /// [registeredTicket] — оплата прошла сразу при регистрации: снэк говорит
  /// и о записи, и об оплате.
  void _paidSnack(Visit v, {String? registeredTicket, String? debtNote}) {
    final go = _profileRoute(v);
    final action = go == null
        ? null
        : SnackBarAction(label: go.label, onPressed: go.open);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          // Часть посещения (K2): остаток — счётом в «Долгах». Сказать это
          // регистратору, а не только напечатать в чеке.
          '${registeredTicket == null ? 'Оплата проведена' : '$registeredTicket записан и оплачен'}'
          '${debtNote == null ? '' : '. $debtNote'}',
        ),
        duration: Duration(seconds: action == null ? 4 : 6),
        // Снэк с кнопкой по умолчанию висит до закрытия руками — здесь он
        // должен уйти сам и не заслонять очередь.
        persist: false,
        action: action,
      ),
    );
  }

  /// Переход на профильный экран направления приёма [v] (подпись кнопки и
  /// действие) или `null` — экрана у направления нет или он сотруднику
  /// недоступен. Общий для обоих снэков оплаты (см. [_paidSnack]).
  ({String label, VoidCallback open})? _profileRoute(Visit v) {
    final route = referralTargetRoute(
      v.referral,
      ref.read(allReferralKindsProvider).valueOrNull?.kinds ??
          ref.read(activeReferralKindsProvider).valueOrNull ??
          const <ReferralKind>[],
      routeModules: kRouteModule,
    );
    final user = ref.read(authControllerProvider).user;
    final modules = ref.read(currentClinicProvider).valueOrNull?.modules;
    final reachable =
        route != null &&
        allowedDestinations(user, modules).any((d) => d.route == route);
    if (!reachable) return null;
    // Роутер и намерение берём сейчас: снэк живёт несколько секунд, и к
    // нажатию экран мог уже смениться — ни context, ни ref этого State
    // тогда трогать нельзя.
    final router = GoRouter.of(context);
    // Принять пациента «по намерению» умеют только эти два экрана; на
    // любой другой раздел — просто переход, без подстановки.
    final intent = switch (route) {
      '/analyses' => ref.read(analysesPrefillProvider.notifier),
      '/fibroscan' => ref.read(fibroscanPrefillProvider.notifier),
      _ => null,
    };
    final patientId = v.patientId;
    return (
      label: switch (route) {
        '/analyses' => 'К анализам',
        '/fibroscan' => 'К фиброскану',
        _ => 'В раздел',
      },
      open: () {
        // Этот экран уже открыт: кассир успел перейти по меню, пока снэк
        // висел. go() на тот же адрес экран не пересоздаёт, и записанное
        // сюда намерение оставалось несъеденным — а при следующем заходе,
        // через минуты или часы, молча подставляло этого пациента в пустую
        // форму, возможно уже для чужой пробы. Поэтому намерение не трогаем;
        // снэк закрывается сам.
        if (router.routerDelegate.currentConfiguration.uri.path == route) {
          return;
        }
        if (intent != null && patientId != null && patientId.isNotEmpty) {
          intent.state = patientId;
        }
        router.go(route);
      },
    );
  }

  /// Снэк «Оплачено: 800 сом · талон № 7» с кнопкой «Чек» — вместо окна
  /// «Чек» у клиники с «Оплатой без подтверждений».
  ///
  /// «Чек» открывает то же окно, что и после обычной оплаты, но как
  /// повторное (`afterPayment: false`): автопечать рабочего места уже
  /// отработала ([printed]), и окно не должно напечатать второй экземпляр
  /// само; печать из окна перечитывает платёж с сервера, как любая
  /// повторная. Переход на профильный экран — кнопкой в тексте снэка:
  /// кнопка действия у снэка одна, и она — «Чек».
  ///
  /// [printed] — итог автопечати (`null` — на рабочем месте она
  /// выключена). Чек не вышел — это сказано в снэке словами: деньги
  /// проведены, не напечаталась только бумага.
  void _autoPaidSnack(Visit v, Payment p, {ReceiptPrintResult? printed}) {
    final messenger = ScaffoldMessenger.of(context);
    // Корневой навигатор — на случай, если к нажатию «Чек» Регистратуру
    // уже закрыли (снэк живёт у приложения, а не у экрана).
    final nav = Navigator.of(context, rootNavigator: true);
    final go = _profileRoute(v);
    final text = StringBuffer(
      autoPaidText(amount: p.total, queueNumber: v.queueNumber),
    );
    if (printed != null) {
      text.write(
        printed.sent ? ' · чек отправлен на печать' : '. ${printed.message}',
      );
    }
    final failedPrint = printed != null && !printed.sent;
    void openReceipt() {
      if (mounted) {
        unawaited(_modal(() => showPaymentReceipt(context, p)));
      } else if (nav.mounted) {
        unawaited(showPaymentReceipt(nav.context, p));
      }
    }

    messenger.showSnackBar(
      SnackBar(
        key: const Key('reception-auto-paid'),
        content: Row(
          children: [
            Expanded(child: Text(text.toString())),
            if (go != null)
              Builder(
                builder: (context) => TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor:
                        Theme.of(context).snackBarTheme.actionTextColor ??
                        Theme.of(context).colorScheme.inversePrimary,
                  ),
                  onPressed: () {
                    messenger.hideCurrentSnackBar();
                    go.open();
                  },
                  child: Text(go.label),
                ),
              ),
          ],
        ),
        // Снэк с кнопкой по умолчанию висит до закрытия руками — здесь он
        // уходит сам и не заслоняет очередь; несработавшая печать — дольше.
        duration: Duration(seconds: failedPrint ? 12 : 8),
        persist: false,
        action: SnackBarAction(label: 'Чек', onPressed: openReceipt),
      ),
    );
  }

  /// Оплата приёма: способ и ИСПОЛНИТЕЛЬ.
  ///
  /// Исполнитель спрашивается здесь, потому что раньше его не записывал никто:
  /// `PaymentItem.performerId` читался расчётом выработки, но не заполнялся, а
  /// `doctor_id` у приёма тоже нигде не писался — цепочка была разорвана от
  /// начала до конца, и процент врачу считать было нечем.
  ///
  /// Поле необязательное: касса не должна останавливаться из-за того, что
  /// специалист не выбран. Но выручка без исполнителя потом видна отдельной
  /// строкой на экране «Выработка» — она не растворяется в нуле.
  ///
  /// [needsReason] — касса закрыта, и оплата пойдёт исключением по праву
  /// `cash.override`: окно требует причину (от 10 символов), и кнопка
  /// «Оплатить» неактивна, пока её нет. Без поля здесь исключение падало бы
  /// уже в репозитории — после того как кассир «подтвердил» оплату.
  /// [initialReason] — причина, с которой приём только что записали.
  Future<_PayChoice?> _askPaymentMethod(
    Visit v, {
    bool needsReason = false,
    String? initialReason,
  }) {
    // Окно — общее с вкладкой «К оплате» «Кассы» ([askVisitPayChoice]):
    // при интеграции фазы 4б у двух копий нашёлся один и тот же дефект
    // (исполнитель «первый в списке»), а третья правка разошлась бы снова.
    // Заголовок — прежний «Оплата приёма».
    //
    // Скидка и оплата несколькими способами (K5) — только у клиники СЕССИИ
    // с `lab_reception`, закрыто при неизвестности ([_multiOn]). У «Цадмир
    // (основная)» опций нет: окно и платёж — прежние, строка в строку.
    // Часть сейчас, остаток в долг (K2) — там же и только с «Долгами» по
    // документу клиники (не `moduleOnProvider` с его «пока не знаем — да»:
    // долг — это счёт) и картой пациента.
    final multi = _multiOn();
    final clinicDoc = ref.read(currentClinicProvider).valueOrNull;
    return askVisitPayChoice(
      context,
      ref,
      v,
      needsReason: needsReason,
      initialReason: initialReason,
      withOptions: multi,
      partialAllowed:
          multi &&
          visitPartialPaymentAvailable(
            enabled: kVisitPartialPaymentEnabled,
            multi: multi,
            debtsOn: clinicDoc?.has(kModDebts) ?? false,
            patientId: v.patientId,
          ),
      title: 'Оплата приёма',
    );
  }

  /// Общий слот [_busyId] занят окном или платежом другого приёма: говорим
  /// об этом и возвращаем `true`.
  ///
  /// Раньше «Оплатить», «Завершить», «Отменить» и «Вызвать» в этом случае
  /// молча ничего не делали: занятой показана только плитка того приёма, и
  /// кнопки остальных выглядели рабочими, но не отвечали.
  bool _slotBusy() {
    final id = _busyId;
    if (id == null) return false;
    final no = ref
        .read(todayVisitsProvider)
        .valueOrNull
        ?.where((x) => x.id == id)
        .firstOrNull
        ?.queueNumber;
    _snack(
      no != null && no > 0
          ? 'Дождитесь окончания операции с приёмом №$no'
          : 'Дождитесь окончания операции с другим приёмом',
    );
    return true;
  }

  /// Ведёт запись [write] по приёму [v] (вызов, завершение, отмена) БЕЗ
  /// общего слота [_busyId] и сообщает итог. Возвращает `true`, только если
  /// сервер запись подтвердил.
  ///
  /// Future от `update()` завершается по ответу сервера и без связи не
  /// завершается вовсе (см. [awaitWriteConfirmed]). Раньше запись держала
  /// общий слот: один обрыв связи на «Вызвать» молча выключал «Оплатить»,
  /// «Завершить» и «Отменить» у всей очереди, пока связь не вернётся, — хотя
  /// оплата без связи нарочно сделана рабочей. Теперь занята только плитка
  /// этого приёма и не дольше [kServerAckTimeout]. Дальше запись лежит в
  /// локальной очереди и уйдёт сама — так и говорим, а не «готово».
  ///
  /// [what] — что записываем, для сообщений; [done] — снэк об успехе
  /// (`null` — без снэка: итог и так виден по плитке).
  Future<bool> _writeVisit(
    Visit v,
    Future<void> Function() write, {
    required String what,
    String? done,
    required String operation,
  }) async {
    // Мессенджер берём до ожидания: к ответу сервера экран могли закрыть.
    final messenger = ScaffoldMessenger.of(context);
    void show(String text, {bool error = false}) {
      if (!messenger.mounted) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text(text),
          backgroundColor: error ? AppColors.red : null,
        ),
      );
    }

    setState(() => _writing.add(v.id));
    try {
      await awaitWriteConfirmed(write(), 'запись', kServerAckTimeout, (e) {
        // Сервер отверг запись позже, когда связь вернулась. На экране она
        // успела выглядеть сделанной — значит, сказать, что нет, обязательно.
        unawaited(reportError(e, module: 'reception', operation: operation));
        show('Сервер не принял: $what — ${friendlyError(e)}', error: true);
      });
      if (done != null) show(done);
      return true;
    } on WriteNotConfirmed {
      show(
        '$what: сервер пока не подтвердил — похоже, пропала связь. Запись '
        'уже в очереди и уйдёт сама, когда связь вернётся; повторять не нужно.',
      );
      return false;
    } catch (e) {
      show(friendlyError(e), error: true);
      return false;
    } finally {
      if (mounted) setState(() => _writing.remove(v.id));
    }
  }

  /// Вызвать пациента: выбрать кабинет и зажечь номер на табло.
  Future<void> _callToCabinet(Visit v) async {
    if (_slotBusy()) return;
    // Слот — до окна, как в [_pay]: иначе окно оплаты, открытое [_save] по
    // окончании сохранения, вставало поверх выбора кабинета. Но ТОЛЬКО на
    // время окна: саму запись слот не держит (см. [_writeVisit]).
    setState(() => _busyId = v.id);
    Cabinet? picked;
    try {
      picked = await _modal(
        () => showDialog<Cabinet>(
          context: context,
          builder: (_) => const _CabinetPicker(),
        ),
      );
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
    final cabinet = picked;
    if (cabinet == null || !mounted) return;
    final repo = ref.read(cabinetsRepositoryProvider);
    final call = v.queueNumber > 0
        ? '№ ${v.queueNumber} → ${cabinet.name}'
        : '${v.patientName} → ${cabinet.name}';
    await _writeVisit(
      v,
      () => repo.call(v, cabinet),
      what: 'Вызов $call',
      done: call,
      operation: 'call_visit',
    );
  }

  /// Завершает приём (`paid` → `done`).
  ///
  /// Общий слот не берёт: окна здесь нет, а запись ведёт [_writeVisit].
  /// Раньше слот держался на всё время записи, и без связи одно «Завершить»
  /// выключало кнопки всей очереди.
  Future<void> _markDone(Visit v) async {
    final repo = ref.read(visitRepositoryProvider);
    final ok = await _writeVisit(
      v,
      () => repo.markDone(v.id),
      what: 'Завершение приёма${visitNoSuffix(v.queueNumber)}',
      operation: 'mark_done',
    );
    if (ok && mounted) ref.invalidate(todayVisitsProvider);
  }

  /// Закрывает приём отменой или неявкой (только до оплаты).
  ///
  /// Для отмены обязательна причина — иначе «отмена» становится способом тихо
  /// убрать приём из отчётности; причина уходит в аудит вместе со статусом.
  Future<void> _closeVisit(Visit v, {required String status}) async {
    if (_slotBusy()) return;
    // Слот — до окна, как в [_pay]: иначе окно оплаты, открытое [_save] по
    // окончании сохранения, вставало поверх окна причины отмены и забирало
    // фокус — пробел в набираемой причине проводил чужой платёж. Но ТОЛЬКО на
    // время окна: саму запись слот не держит (см. [_writeVisit]).
    setState(() => _busyId = v.id);
    final isCancel = status == kVisitCancelled;
    String? reason;
    var confirmed = false;
    try {
      if (isCancel) {
        reason = await _modal(
          () => showDialog<String>(
            context: context,
            builder: (_) => const _CancelVisitDialog(),
          ),
        );
        confirmed = reason != null;
      } else {
        confirmed = await _modal(
          () => confirmDialog(
            context,
            title: 'Отметить неявку?',
            message:
                'Приём${visitNoSuffix(v.queueNumber)} · ${v.patientName} будет закрыт как '
                '«Не явился». Отменить это действие нельзя.',
            confirmLabel: 'Отметить неявку',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
    if (!confirmed || !mounted) return;
    final repo = ref.read(visitRepositoryProvider);
    final ok = await _writeVisit(
      v,
      () => repo.close(v, status: status, reason: reason),
      what: isCancel
          ? 'Отмена приёма${visitNoSuffix(v.queueNumber)}'
          : 'Неявка по приёму${visitNoSuffix(v.queueNumber)}',
      done: isCancel ? 'Приём отменён' : 'Отмечена неявка',
      operation: 'close_visit',
    );
    if (ok && mounted) ref.invalidate(todayVisitsProvider);
  }

  void _resetForm() {
    setState(() {
      _referral = null;
      _serviceId = null;
      // Способ оплаты — снова «последний в сессии» ([lastPayMethodProvider]
      // его уже запомнил), исполнитель — заново для следующего пациента.
      _payMethod = null;
      _payPerformerId = null;
      // Скидка — решение о ЭТОМ пациенте: следующего платим как обычно.
      _payInWindow = false;
      _error = null;
      _birthDate = null;
      _birthDateError = null;
      _serviceError = null;
      _lines = const <ReceptionLine>[];
      _linesError = null;
      _existingPatient = null;
      _formGen++;
    });
    for (final c in [
      _lastName,
      _firstName,
      _middleName,
      _phone,
      _note,
      _serviceText,
      _servicePrice,
      // Причина исключения — решение про ЭТОТ приём; следующему пациенту
      // она не переходит.
      _overrideReason,
    ]) {
      c.clear();
    }
  }

  void _snack(String message, {bool error = false}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: error ? AppColors.red : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authControllerProvider).user;
    final canCreate = user?.can('visits.create') ?? false;
    // Модули клиники — здесь, в build, а не в построителях ниже: форма и
    // очередь строятся внутри LayoutBuilder, уже после build.
    final paymentsOn = ref.watch(moduleOnProvider(kModPayments));
    final cabinetsOn = ref.watch(moduleOnProvider(kModCabinets));
    final canPay = paymentsOn && _canPayFor(user);
    // Повторная печать чека оплаченного приёма: платёж читается с сервера,
    // а читать платежи правила дают по `payments.read`.
    final canPrintReceipt = paymentsOn && (user?.can('payments.read') ?? false);
    // Закрыть, отменить, отметить неявку, позвать в кабинет — правки приёма,
    // а не заведение нового. Раньше все они висели на visits.create, и кассир
    // не мог закрыть приём, который сам же оплатил.
    final canUpdate = user?.can('visits.update') ?? false;
    final canOpenCard = user?.can('patients.read') ?? false;
    final queue = ref.watch(todayVisitsProvider);
    // Состояние кассы — ОДНО на все экраны ([cashAvailabilityProvider]).
    // Без «Кассы» или без права её видеть провайдер ничего не запрашивает и
    // отвечает «не ведётся» / «неизвестно» — тогда здесь нет ни плашек, ни
    // запретов: решают правила.
    final cash = paymentsOn
        ? ref.watch(cashAvailabilityProvider)
        : const CashAvailability.notUsed();
    // Переход в кассу — только тому, кому она видна в меню (права ∧ модули).
    final modules = ref.watch(currentClinicProvider).valueOrNull?.modules;
    final openCash =
        allowedDestinations(user, modules).any((d) => d.route == _kCashRoute)
        ? () => context.go(_kCashRoute)
        : null;

    // Намерение «записать на приём» может прийти, когда экран уже открыт
    // (карта открыта поверх очереди кнопкой «Карта»): initState тогда не
    // повторится, и без подписки пациент подставился бы невпопад — при
    // следующем заходе в Регистратуру.
    ref.listen<Patient?>(receptionPrefillProvider, (_, p) {
      if (p != null) Future.microtask(_consumePrefill);
    });
    ref.listen<Visit?>(receptionPayVisitProvider, (_, v) {
      if (v != null) Future.microtask(_consumePayVisit);
    });

    final list = _queueCard(
      queue,
      paymentsOn: paymentsOn,
      canPay: canPay,
      canUpdate: canUpdate,
      canCall: canUpdate && cabinetsOn,
      canOpenCard: canOpenCard,
      canPrintReceipt: canPrintReceipt,
      cash: cash,
      onOpenCash: openCash,
    );

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(title: const Text('Регистратура')),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, c) {
            // Без права регистрации — только очередь во всю ширину. Раньше
            // половину экрана занимала выключенная форма с подписью
            // «Недостаточно прав…», и кассир на телефоне каждый раз
            // пролистывал её до кнопки «Оплатить».
            if (!canCreate) return _scrollPage(list);
            final submit = _submitState(paymentsOn: paymentsOn, cash: cash);
            final form = _formCard(
              paymentsOn: paymentsOn,
              cash: cash,
              onOpenCash: openCash,
              submit: submit,
            );
            // Форма нескольких услуг: кнопка записи — внизу экрана, всегда
            // на виду (см. [_stickySubmit]). Прежняя форма — как была.
            final footer = submit.multi ? _stickySubmit(submit) : null;
            // Две колонки — по ширине ОБЛАСТИ экрана, а не окна: 248 px
            // занимает боковое меню, и на ноутбуке с окном 1000–1200 px
            // очередь сжималась до ~280 px, а фамилия рядом с бейджем
            // статуса рвалась по 3–4 буквы на строку.
            if (c.maxWidth >= _kTwoColumnWidth) {
              if (footer != null) {
                // Колонки прокручиваются каждая своя: кнопка формы стоит
                // под формой, а не под очередью.
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      flex: 3,
                      child: _formPane(
                        form,
                        footer,
                        padding: const EdgeInsets.fromLTRB(16, 16, 8, 16),
                      ),
                    ),
                    Expanded(
                      flex: 2,
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(8, 16, 16, 16),
                        child: list,
                      ),
                    ),
                  ],
                );
              }
              return _scrollPage(
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 3, child: form),
                    const SizedBox(width: 16),
                    Expanded(flex: 2, child: list),
                  ],
                ),
              );
            }
            return _narrowTabs(
              footer == null ? _scrollPage(form) : _formPane(form, footer),
              list,
              queue,
            );
          },
        ),
      ),
    );
  }

  /// Прокручиваемая страница с отступами экрана.
  Widget _scrollPage(Widget child) =>
      SingleChildScrollView(padding: const EdgeInsets.all(16), child: child);

  /// Форма с кнопкой записи, прижатой к низу: форма прокручивается, кнопка
  /// — нет.
  Widget _formPane(
    Widget form,
    Widget footer, {
    EdgeInsets padding = const EdgeInsets.all(16),
  }) => Column(
    children: [
      Expanded(
        child: SingleChildScrollView(padding: padding, child: form),
      ),
      footer,
    ],
  );

  /// Нижняя полоса формы нескольких услуг: итог выбранного и кнопка записи.
  ///
  /// ЗАЧЕМ. Приёмка владельца — пять анализов и оплата за шесть действий
  /// после выбора пациента. На настоящем экране (1366×768, 1920×969) список
  /// прайса и пять выбранных строк уводили кнопку «Зарегистрировать и
  /// оплатить» ниже края: седьмым действием была прокрутка. Здесь кнопка на
  /// виду всегда, а ошибка записи — рядом с ней, а не в прокрученной форме.
  Widget _stickySubmit(_SubmitState st) {
    final n = _lines.length;
    return Material(
      color: AppColors.card,
      elevation: 6,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (n > 0)
                Text(
                  st.price == null
                      ? 'Услуг: $n · итог неизвестен'
                      : 'Услуг: $n · итого ${formatMoney(st.price.toString())}',
                  key: const Key('reception-sticky-summary'),
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: AppColors.ink,
                  ),
                ),
              if (_error != null) ...[
                const SizedBox(height: 6),
                Text(_error!, style: const TextStyle(color: AppColors.red)),
              ],
              ?_labNoteView(),
              const SizedBox(height: 8),
              _submitButton(st),
            ],
          ),
        ),
      ),
    );
  }

  /// Что решает кнопка записи сейчас — ОДИН расчёт для формы и для нижней
  /// полосы (раньше он жил внутри [_formCard]).
  _SubmitState _submitState({
    required bool paymentsOn,
    required CashAvailability cash,
  }) {
    final clinic = ref.watch(currentClinicProvider).valueOrNull;
    final user = ref.watch(authControllerProvider).user;
    // Клиника разрешила платную запись при закрытой кассе (C6) — тогда
    // закрытая касса даёт «Записать без оплаты», а не запрет.
    final registerPriced = registerPricedWhenCashClosedFor(
      clinic: clinic,
      sessionClinicId: ClinicScope.current,
    );
    // «Оплата без подтверждений»: закрытая смена с известным остатком
    // последнего пересчёта откроется сама при нажатии — кнопка тогда не
    // «Касса закрыта», а обычная (см. [_save]). Не откроется — прежний
    // запрет, и форма говорит почему ([ReceptionAutoShift.text]).
    final autoClinic = _autoPayClinic(clinic: clinic, paymentsOn: paymentsOn);
    final autoPay = autoClinic && _canPayFor(user);
    final autoShift = autoClinic
        ? _autoShiftFor(cash, user, watch: true)
        : ReceptionAutoShift.notNeeded;
    // В клинике с «Кассой» услуга обязательна и в прайсе всегда дороже нуля,
    // поэтому любая запись здесь — платная: состояние кассы касается каждой.
    final gate = autoShift.willOpen
        ? ReceptionCashGate.allowed
        : registrationFormGate(
            paymentsOn: paymentsOn,
            cash: cash,
            registerPricedWhenCashClosed: registerPriced,
          );
    // Форма нескольких услуг — только у клиники с модулем; пока клиника
    // неизвестна — прежняя форма (см. [labReceptionEnabled]).
    final multi = labReceptionEnabled(
      clinic: clinic,
      sessionClinicId: ClinicScope.current,
      moduleOn: ref.watch(moduleOnProvider(kModLabReception)),
    );
    final catalog =
        ref.watch(activeServicesProvider).valueOrNull ?? const <ServiceItem>[];
    // Цена записи: выбранной услуги (у нефиксированной — введённая) или
    // итог строк. Итог неизвестен (у строки нет цены) — `null`: «оплатить
    // N сом» на кнопке не будет.
    final selected = multi ? null : _selectedService(catalog);
    final price = multi
        ? receptionLinesTotal(_lines, catalog)
        : (selected == null
              ? null
              : registrationPriceOf(selected, _servicePrice.text));
    // То же по ценам прайса, без набранных сумм.
    final listPrice = multi
        ? receptionLinesTotal(_lines, catalog, listPrices: true)
        : selected?.price;
    // Сумму нефиксированной услуги ещё набирают (или набрали неверно):
    // услуга всё равно платная, и режим оплаты решается по цене прайса —
    // иначе кнопка и блок оплаты мигали бы на каждой стёртой цифре. Саму
    // сумму проверит поле стоимости при нажатии.
    final entryPending = price == null && listPrice != null;
    // Оплата при регистрации — по настройке клиники, праву и цене ВЫБРАННОЙ
    // услуги: пока услуга не выбрана, кнопка — обычное «Зарегистрировать».
    // Запись без оплаты при закрытой кассе (C6) денег не берёт вовсе.
    final payMode = gate == ReceptionCashGate.registerOnly
        ? RegistrationPayment.viaQueue
        : registrationPayment(
            payAtRegistration: ref.watch(payAtRegistrationProvider),
            paymentsOn: paymentsOn,
            canPay: _canPayFor(user),
            servicePrice: price ?? listPrice,
          );
    return _SubmitState(
      multi: multi,
      registerPriced: registerPriced,
      gate: gate,
      payMode: payMode,
      price: price,
      priceEntryPending: entryPending,
      autoPay: autoPay,
      autoShift: autoShift,
    );
  }

  /// Кнопка записи — в форме (прежняя форма) или в нижней полосе (форма
  /// нескольких услуг), одна и та же.
  Widget _submitButton(_SubmitState st) {
    final gate = st.gate;
    final payNow = st.payNow;
    return GradientButton(
      // При закрытой кассе — короткая подпись: объяснение и переход в
      // кассу уже в плашке над кнопкой. Длинная фраза на телефоне
      // 375 px не помещалась в кнопку и уходила за край.
      label: gate == ReceptionCashGate.blocked
          ? kReceptionButtonCashClosed
          : gate == ReceptionCashGate.registerOnly
          ? kReceptionRegisterWithoutPayment
          : payNow
          // Оплата окном после записи (отметка K5) — кнопка не обещает
          // «оплатить» этим нажатием.
          ? (_payInWindow && _multiOn()
                ? kRegisterThenPayWindowLabel
                : kRegisterAndPayLabel)
          : _existingPatient == null
          ? 'Зарегистрировать'
          : 'Зарегистрировать приём',
      icon: gate == ReceptionCashGate.blocked
          ? Icons.lock_outline
          : gate == ReceptionCashGate.registerOnly
          ? Icons.schedule_outlined
          : payNow
          ? Icons.payments_outlined
          : Icons.save_outlined,
      loading: _saving,
      // Форма строится только при праве visits.create (см. build).
      // Касса закрыта без права исключения — кнопка неактивна:
      // правила такую запись всё равно отклонят, а причина и
      // переход в кассу написаны прямо над кнопкой.
      onPressed: (_saving || gate == ReceptionCashGate.blocked) ? null : _save,
    );
  }

  /// Узкая область: «Регистрация» и «Очередь» — вкладками.
  ///
  /// Раньше очередь стояла под всей формой, и до «Оплатить» на телефоне
  /// приходилось прокручивать форму и полсписка. По умолчанию открыта
  /// регистрация: это основная работа того, у кого есть право регистрировать.
  Widget _narrowTabs(
    Widget formTab,
    Widget list,
    AsyncValue<List<Visit>> queue,
  ) {
    // Пока очередь не загрузилась (или упала) — без числа: «Очередь · 0»
    // соврал бы, что никого нет.
    final items = queue.hasError ? null : queue.valueOrNull;
    final active = items?.where(_isActive).length;
    return Column(
      children: [
        TabBar(
          controller: _tabs,
          labelColor: AppColors.tealDark,
          unselectedLabelColor: AppColors.sub,
          indicatorColor: AppColors.accent,
          tabs: [
            const Tab(text: 'Регистрация'),
            Tab(text: active == null ? 'Очередь' : 'Очередь · $active'),
          ],
        ),
        Expanded(
          child: TabBarView(
            controller: _tabs,
            children: [
              // Держим обе вкладки живыми: иначе при переключении терялись
              // бы недонабранная дата рождения и прокрутка очереди.
              _KeepAlive(child: formTab),
              _KeepAlive(child: _scrollPage(list)),
            ],
          ),
        ),
      ],
    );
  }

  /// Приём ещё в работе: ждёт оплаты или оплачен и ждёт специалиста.
  static bool _isActive(Visit v) => v.isAwaitingPayment || v.isPaid;

  /// Направления — справочник клиники ([activeReferralKindsProvider]);
  /// направление с разделом, выключенным у клиники, не предлагается (см.
  /// [selectableReferralKinds]).
  ///
  /// [cash] — состояние кассы: при закрытой кассе платную запись не
  /// проводим (плашка у кнопки и переход [onOpenCash]), при праве
  /// исключения — спрашиваем причину прямо в форме.
  Widget _formCard({
    required bool paymentsOn,
    required CashAvailability cash,
    required VoidCallback? onOpenCash,
    required _SubmitState submit,
  }) {
    final existing = _existingPatient;
    final registerPriced = submit.registerPriced;
    final gate = submit.gate;
    final multi = submit.multi;
    final referralKinds = ref.watch(activeReferralKindsProvider);
    final selectable = selectableReferralKinds(
      referralKinds.valueOrNull ?? const <ReferralKind>[],
      (m) => ref.watch(moduleOnProvider(m)),
    );
    final catalog =
        ref.watch(activeServicesProvider).valueOrNull ?? const <ServiceItem>[];
    final price = submit.price;
    final payMode = submit.payMode;
    final payNow = submit.payNow;
    final autoShift = submit.autoShift;
    // В форме нескольких услуг при закрытой кассе блока оплаты нет:
    // «оплата тем же нажатием» обещала бы то, что не случится (кнопка
    // выключена). В прежней форме — как было.
    final payBoxShown =
        payNow &&
        (price != null || submit.priceEntryPending) &&
        !(multi && gate == ReceptionCashGate.blocked);
    return AppCard(
      child: Form(
        key: _formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: _SectionTitle(
                    icon: existing == null
                        ? Icons.person_add_alt_1
                        : Icons.assignment_ind_outlined,
                    text: existing == null
                        ? 'Регистрация приёма'
                        : 'Приём: существующий пациент',
                  ),
                ),
                if (existing == null)
                  TextButton.icon(
                    onPressed: _pickExisting,
                    icon: const Icon(Icons.person_search, size: 18),
                    label: const Text('Существующий пациент'),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            // Идентичность: для существующего пациента — read-only баннер карты
            // (без ввода ФИО/даты/телефона); для нового — обычные поля ввода.
            if (existing != null)
              _patientBanner(existing)
            else ...[
              TextFormField(
                controller: _lastName,
                focusNode: _lastNameFocus,
                // На компьютере курсор сразу в «Фамилии» — без мыши. На
                // телефоне нет: клавиатура закрыла бы полэкрана.
                //
                // Только при первом показе формы (_formGen == 0). После
                // регистрации существующего пациента поле монтируется заново,
                // и autofocus срабатывал повторно — уже под открытым окном
                // оплаты: забирал фокус у «Оплатить», Enter гонял курсор по
                // скрытой форме, а набранное уходило в «Фамилию» за окном.
                // Дальше фокус ставит [_focusLastName] — после окна.
                autofocus: _keyboardDesk && _formGen == 0,
                textCapitalization: TextCapitalization.words,
                textInputAction: TextInputAction.next,
                inputFormatters: nameFormatters,
                onFieldSubmitted: (_) => _firstNameFocus.requestFocus(),
                decoration: const InputDecoration(
                  labelText: 'Фамилия',
                  isDense: true,
                ),
                validator: validateName,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _firstName,
                focusNode: _firstNameFocus,
                textCapitalization: TextCapitalization.words,
                textInputAction: TextInputAction.next,
                inputFormatters: nameFormatters,
                onFieldSubmitted: (_) => _middleNameFocus.requestFocus(),
                decoration: const InputDecoration(
                  labelText: 'Имя',
                  isDense: true,
                ),
                validator: validateName,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _middleName,
                focusNode: _middleNameFocus,
                textCapitalization: TextCapitalization.words,
                textInputAction: TextInputAction.next,
                inputFormatters: nameFormatters,
                onFieldSubmitted: (_) => _birthFocus.requestFocus(),
                decoration: const InputDecoration(
                  labelText: 'Отчество',
                  hintText: 'необязательно',
                  isDense: true,
                ),
                validator: _optionalName,
              ),
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: BirthDateField(
                      value: _birthDate,
                      isDense: true,
                      errorText: _birthDateError,
                      focusNode: _birthFocus,
                      textInputAction: TextInputAction.next,
                      onSubmitted: (_) => _phoneFocus.requestFocus(),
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
                      focusNode: _phoneFocus,
                      keyboardType: TextInputType.phone,
                      // Enter в последнем поле личных данных — «Зарегистрировать».
                      // Если направление или услуга не выбраны, форма сама
                      // подсветит их.
                      textInputAction: TextInputAction.done,
                      onFieldSubmitted: (_) => _save(),
                      inputFormatters: uzPhoneLocal,
                      decoration: const InputDecoration(
                        labelText: 'Телефон',
                        prefixText: '+996 ',
                        hintText: '700 12 34 56',
                        isDense: true,
                      ),
                      validator: (v) {
                        final digits = (v ?? '').replaceAll(
                          RegExp(r'[^0-9]'),
                          '',
                        );
                        if (digits.isEmpty) return null; // необязательное
                        return digits.length == kUzPhoneLocalLength
                            ? null
                            : 'Введите 9 цифр номера';
                      },
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 12),
            if (multi)
              // Несколько услуг: направление — у каждой услуги своё (список
              // сгруппирован по направлениям), отдельного поля нет.
              ReceptionLinesField(
                // Ключ — по сбросу формы: после записи поиск услуг пустеет
                // для следующего пациента, как и остальные поля.
                key: ValueKey('reception-lines-$_formGen'),
                services: ref.watch(activeServicesProvider),
                kinds: referralKinds,
                selectable: selectable,
                lines: _lines,
                paymentsOn: paymentsOn,
                errorText: _linesError,
                // Правка — от ТЕКУЩИХ строк: два тапа до перестройки экрана
                // не должны считаться от одного старого списка.
                onChanged: (update) => setState(() {
                  _lines = update(_lines);
                  _linesError = null;
                }),
                onRetryServices: () => ref.invalidate(activeServicesProvider),
                onRetryKinds: () => ref.invalidate(allReferralKindsProvider),
              )
            else ...[
              _referralField(referralKinds, selectable, catalog),
              const SizedBox(height: 12),
              _serviceSelector(
                paymentsOn: paymentsOn,
                referralsConfigured: selectable.isNotEmpty,
              ),
              if (_variablePriceService(catalog) case final s?) ...[
                const SizedBox(height: 12),
                _servicePriceField(s),
              ],
            ],
            if (payBoxShown) ...[
              const SizedBox(height: 12),
              _payAtRegistrationBox(
                price,
                quiet: submit.autoPay,
                autoShift: submit.autoShift,
              ),
            ] else if (payMode == RegistrationPayment.byCashier) ...[
              const SizedBox(height: 8),
              const Text(
                'Оплата при регистрации: у вас нет права принимать оплату — '
                '$kPaymentByCashier.',
                style: TextStyle(fontSize: 12.5, color: AppColors.sub),
              ),
            ],
            const SizedBox(height: 12),
            TextFormField(
              controller: _note,
              maxLines: 2,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                labelText: 'Заметка (необязательно)',
                hintText: 'напр. жалобы, комментарий',
                isDense: true,
              ),
            ),
            if (paymentsOn) ...[
              // Плашка — у самой кнопки: регистратор видит причину до
              // нажатия, а не узнаёт её из отказа сервера.
              //
              // Смена откроется сама («Оплата без подтверждений») — плашка
              // «касса закрыта, откройте смену в Кассе» соврала бы. Слова об
              // автоматическом открытии — в блоке оплаты, а пока он не
              // виден (услуга не выбрана) — здесь.
              if (!autoShift.willOpen)
                ReceptionCashNotice(
                  cash: cash,
                  place: ReceptionCashPlace.registration,
                  onOpenCash: onOpenCash,
                  registerPricedWhenCashClosed: registerPriced,
                  // Кассу перед платной записью заводит сам репозиторий — но
                  // только у того, кто может её завести (payments.create).
                  canSetUpRegister: ref.watch(
                    authControllerProvider.select(
                      (s) => s.user?.can('payments.create') ?? false,
                    ),
                  ),
                )
              else if (!payBoxShown)
                _autoShiftNote(autoShift),
              // Касса закрыта, а смена сама не откроется — почему, словами
              // (плашка выше говорит только «откройте смену в Кассе»).
              if (autoShift.blocked) ...[
                const SizedBox(height: 6),
                _autoShiftNote(autoShift),
              ],
              if (gate == ReceptionCashGate.needsOverride) ...[
                const SizedBox(height: 10),
                TextFormField(
                  controller: _overrideReason,
                  maxLength: 160,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: InputDecoration(
                    // При оплате при регистрации это одна причина на запись
                    // и оплату — то же решение того же сотрудника.
                    labelText: payNow
                        ? 'Причина записи и оплаты при закрытой кассе'
                        : 'Причина записи при закрытой кассе',
                    hintText: 'напр. срочный пациент, смену откроют позже',
                    isDense: true,
                  ),
                  validator: validateCashOverrideReason,
                ),
              ],
            ],
            // Форма нескольких услуг: ошибка и кнопка — в нижней полосе
            // ([_stickySubmit]), всегда на виду. Прежняя форма — как была.
            if (!multi) ...[
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(_error!, style: const TextStyle(color: AppColors.red)),
              ],
              ?_labNoteView(),
              const SizedBox(height: 16),
              _submitButton(submit),
            ],
          ],
        ),
      ),
    );
  }

  /// «Стоимость услуги, сом» — только у услуги с нефиксированной ценой.
  ///
  /// Проверка — валидатором формы при нажатии (число больше нуля и меньше
  /// 1 000 000 000, словами). Сумма отсюда уходит в приём (`service_price`),
  /// в блок оплаты, в строку платежа и в чек — всё это берёт цену приёма.
  Widget _servicePriceField(ServiceItem s) {
    return TextFormField(
      key: const Key('reception-service-price'),
      controller: _servicePrice,
      // Целые сомы: запятая «1,500» иначе читалась бы как 1,5 сома.
      keyboardType: TextInputType.number,
      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9 ]'))],
      textInputAction: TextInputAction.done,
      // Enter — «Зарегистрировать», как в «Телефоне».
      onFieldSubmitted: (_) => _save(),
      // Сумма — и на кнопке, и в блоке оплаты: перестроить их сразу.
      onChanged: (_) => setState(() {}),
      decoration: InputDecoration(
        labelText: 'Стоимость услуги, сом',
        helperText:
            'Цена меняется. В прайсе — ${formatMoney(s.price.toString())}; '
            'исправьте, если сумма другая',
        helperMaxLines: 2,
        isDense: true,
      ),
      validator: validateRegistrationPrice,
    );
  }

  /// Read-only баннер выбранной карты в режиме «существующий пациент»:
  /// «{fullName} · №{mrn} · {birthDisplay}{ · phone}» с кнопкой [×], которая
  /// возвращает форму в режим регистрации нового пациента.
  Widget _patientBanner(Patient p) {
    final sub = <String>[
      '№${p.mrn}',
      if (p.birthDisplay.isNotEmpty) p.birthDisplay,
      if (p.phone != null && p.phone!.isNotEmpty) p.phone!,
    ].join('  ·  ');
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
      decoration: BoxDecoration(
        color: AppColors.tealBg,
        borderRadius: BorderRadius.circular(AppColors.rField),
        border: Border.all(color: AppColors.accent),
      ),
      child: Row(
        children: [
          InitialsAvatar(p.initials, size: 38),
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
                  sub,
                  style: const TextStyle(color: AppColors.sub, fontSize: 12.5),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Убрать пациента',
            icon: const Icon(Icons.close, size: 20),
            // Поля ФИО монтируются заново, а autofocus у «Фамилии» — только
            // при первом показе формы: курсор ставим явно.
            onPressed: () {
              setState(() => _existingPatient = null);
              _focusLastName();
            },
          ),
        ],
      ),
    );
  }

  /// Подпись услуги в поле выбора: по ней же ищут и сверяют выбор в [_save].
  ///
  /// Услуга без цены подписана [kServiceNoPrice], а не «0 сом»: раньше
  /// битая цена в прайсе читалась как ноль, и приём уходил бесплатным.
  static String _serviceLabel(ServiceItem s) =>
      '${s.name} · ${_servicePriceText(s)}'
      // Нефиксированная цена видна ещё до выбора: в прайсе — подсказка.
      '${s.priceFixed ? '' : ' · $kServicePriceAtRegistration'}';

  static String _servicePriceText(ServiceItem s) {
    final p = s.price;
    return p == null ? kServiceNoPrice : formatMoney(p.toString());
  }

  /// Пункты меню услуг — пересобираются, только когда пришёл новый прайс
  /// или сменилось направление.
  ///
  /// [DropdownMenu] сбрасывает отфильтрованный список, если получил другой
  /// экземпляр пунктов, а экран перестраивается при каждом обновлении
  /// очереди — без кэша фильтр слетал бы прямо во время набора.
  List<DropdownMenuEntry<String>>? _serviceEntries;
  List<ServiceItem>? _serviceEntriesFor;
  String? _serviceEntriesReferral;
  bool? _serviceEntriesConfigured;

  List<DropdownMenuEntry<String>> _entriesFor(
    List<ServiceItem> catalog,
    ReceptionServiceGroups groups, {
    required bool referralsConfigured,
  }) {
    if (_serviceEntries != null &&
        identical(catalog, _serviceEntriesFor) &&
        _serviceEntriesReferral == _referral &&
        _serviceEntriesConfigured == referralsConfigured) {
      return _serviceEntries!;
    }
    _serviceEntriesFor = catalog;
    _serviceEntriesReferral = _referral;
    _serviceEntriesConfigured = referralsConfigured;
    DropdownMenuEntry<String> entry(ServiceItem s) => DropdownMenuEntry<String>(
      value: s.id,
      label: _serviceLabel(s),
      // Без цены выбрать нельзя: «цены нет» — не «бесплатно».
      enabled: s.hasPrice,
      // Цена — отдельно справа, название переносится на вторую строку:
      // раньше на телефоне длинное название обрезалось вместе с ценой.
      labelWidget: Text(s.name, maxLines: 2, overflow: TextOverflow.ellipsis),
      trailingIcon: Text(
        _servicePriceText(s),
        style: TextStyle(
          color: s.hasPrice ? AppColors.sub : AppColors.red,
          fontSize: 12.5,
        ),
      ),
    );
    return _serviceEntries = [
      for (final s in groups.ofReferral) entry(s),
      if (groups.unassigned.isNotEmpty)
        const DropdownMenuEntry<String>(
          value: _kGroupUnassigned,
          label: kServicesWithoutReferral,
          enabled: false,
          labelWidget: Text(
            kServicesWithoutReferral,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: AppColors.sub,
            ),
          ),
        ),
      for (final s in groups.unassigned) entry(s),
    ];
  }

  /// Фильтр меню услуг: по названию и по категории.
  ///
  /// РАНЬШЕ сравнивали `toLowerCase().contains`: «печен» не находил
  /// «Печёночные пробы». Теперь обе стороны проходят [normalizeForSearch],
  /// как поиск пациентов.
  ///
  /// Заголовок «Без направления» остаётся, только если под ним что-то
  /// нашлось. Когда совпадений нет, вместо списка — неактивное пояснение,
  /// и оно говорит, ГДЕ искали: при выбранном направлении просмотрены только
  /// его услуги и «Без направления», а не весь прайс.
  static List<DropdownMenuEntry<String>> _filterServices(
    List<DropdownMenuEntry<String>> entries,
    String filter,
    Map<String, ServiceItem> byId, {
    required bool byReferral,
  }) {
    // Меню при перерисовке передаёт сюда уже отфильтрованный список, где
    // может лежать прежнее пояснение, — его отбрасываем и решаем заново.
    final real = [
      for (final e in entries)
        if (e.value != _kNoServiceMatch) e,
    ];
    final q = normalizeForSearch(filter);
    if (q.isEmpty) return real;
    final out = <DropdownMenuEntry<String>>[];
    DropdownMenuEntry<String>? header;
    for (final e in real) {
      if (e.value == _kGroupUnassigned) {
        header = e;
        continue;
      }
      final hit =
          normalizeForSearch(e.label).contains(q) ||
          normalizeForSearch(byId[e.value]?.category ?? '').contains(q);
      if (!hit) continue;
      if (header != null) {
        out.add(header);
        header = null;
      }
      out.add(e);
    }
    // Пояснение — вместо пустого списка: меню держит по ключу на пункт
    // полного списка, и строка сверх него уронила бы его; одна строка
    // взамен непустого списка — в пределах.
    if (out.isEmpty && real.isNotEmpty) {
      final where = byReferral
          ? 'Среди услуг этого направления'
          : 'В действующем прайсе';
      return [
        DropdownMenuEntry<String>(
          value: _kNoServiceMatch,
          label: '$where нет «${filter.trim()}»',
          enabled: false,
          labelWidget: Text(
            '$where нет «${filter.trim()}»',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: AppColors.sub, fontSize: 12.5),
          ),
        ),
      ];
    }
    return out;
  }

  /// Какой пункт подсветить (и выбрать по Enter) — первый подходящий в том
  /// же нормализованном виде, что и [_filterServices]. Встроенный поиск меню
  /// сравнивает `toLowerCase().contains` и на «печен» не подсветил бы
  /// найденные «Печёночные пробы»: Enter сбрасывал бы выбор.
  static int? _searchServices(
    List<DropdownMenuEntry<String>> entries,
    String query,
  ) {
    final q = normalizeForSearch(query);
    if (q.isEmpty) return null;
    final i = entries.indexWhere(
      (e) => e.enabled && normalizeForSearch(e.label).contains(q),
    );
    return i < 0 ? null : i;
  }

  /// Смена направления: услуга другого направления сбрасывается.
  ///
  /// Иначе на экране «Вакцинация», а в приём ушла бы выбранная раньше
  /// «Фиброскан печени». Услуга «Без направления» подходит любому и
  /// остаётся.
  void _onReferralChanged(String? key, List<ServiceItem> catalog) {
    final s = _selectedService(catalog);
    final drop =
        _serviceId != null && (s == null || !serviceFitsReferral(s, key));
    setState(() {
      _referral = key;
      if (drop) _serviceId = null;
      _serviceError = null;
    });
    // Текст — после: слушатель поля видит уже сброшенный выбор.
    if (drop) {
      _serviceText.clear();
      _servicePrice.clear();
    }
  }

  /// Поле «Направление» — справочник клиники.
  ///
  /// Обязательно, пока у клиники есть хоть одно направление для выбора.
  /// Нет ни одного (все скрыты или их разделы выключены) — поле не
  /// требуется, и вместо него подсказка, где их настроить: заставлять
  /// выбирать из пустого списка значило бы закрыть регистрацию.
  ///
  /// Справочник не загрузился — так и говорим, с повтором, а не показываем
  /// «не настроены»: пустой и незагруженный список — разные вещи.
  Widget _referralField(
    AsyncValue<List<ReferralKind>> kinds,
    List<ReferralKind> selectable,
    List<ServiceItem> catalog,
  ) {
    if (!kinds.hasValue) {
      final err = kinds.error;
      return InputDecorator(
        decoration: InputDecoration(
          labelText: 'Направление',
          isDense: true,
          errorText: err == null
              ? null
              : 'Список направлений не загрузился: ${friendlyError(err)}',
          errorMaxLines: 3,
        ),
        child: err == null
            ? const Row(
                children: [
                  SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  SizedBox(width: 8),
                  Text('загружается…', style: TextStyle(color: AppColors.sub)),
                ],
              )
            : Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () => ref.invalidate(allReferralKindsProvider),
                  child: const Text('Повторить'),
                ),
              ),
      );
    }
    if (selectable.isEmpty && _referral == null) {
      return const InputDecorator(
        decoration: InputDecoration(
          labelText: 'Направление (необязательно)',
          isDense: true,
        ),
        child: Text(
          kReferralsNotConfigured,
          style: TextStyle(color: AppColors.sub, fontSize: 13),
        ),
      );
    }
    final allLoad = ref.watch(allReferralKindsProvider).valueOrNull;
    final choices = referralChoices(
      selectable: selectable,
      all: <ReferralKind>[...?kinds.valueOrNull, ...?allLoad?.kinds],
      // Уже выбранное оставляем, даже если направление скрыли или его
      // раздел выключили при открытой форме: выпадашка, чьего значения нет
      // среди пунктов, падает с ошибкой. Оно помечено «(архив)».
      keep: <String?>[_referral],
    );
    return DropdownButtonFormField<String>(
      key: ValueKey('referral_$_formGen'),
      initialValue: _referral,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: selectable.isEmpty
            ? 'Направление (необязательно)'
            : 'Направление',
        isDense: true,
        // Список из пустого кэша без связи — стандартный, а не клиники:
        // говорим это, а не выдаём догадку за справочник.
        helperText: referralsUnverified(allLoad) ? kReferralsUnverified : null,
        helperMaxLines: 2,
        helperStyle: referralsUnverified(allLoad)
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
      onChanged: (v) => _onReferralChanged(v, catalog),
      validator: (v) =>
          (v == null && selectable.isNotEmpty) ? 'Выберите направление' : null,
    );
  }

  /// Поле услуги с поиском: услуги выбранного направления и отдельной
  /// группой — «Без направления» (прайс, ещё не разложенный по
  /// направлениям: без этой группы Регистратура до настройки осталась бы без
  /// услуг вовсе).
  ///
  /// Раньше здесь была выпадашка всего прайса без поиска: её листали на
  /// каждого пациента. Теперь услугу находят набором части названия. Свою
  /// цену ввести нельзя (см. начало файла).
  ///
  /// Без кассы ([paymentsOn] == false) поле необязательно — см.
  /// [_validateService].
  Widget _serviceSelector({
    required bool paymentsOn,
    required bool referralsConfigured,
  }) {
    final services = ref.watch(activeServicesProvider);
    final label = paymentsOn ? 'Услуга (оплата)' : 'Услуга (необязательно)';
    return AsyncValueWidget<List<ServiceItem>>(
      value: services,
      onRetry: () => ref.invalidate(activeServicesProvider),
      builder: (catalog) {
        final groups = servicesForReferral(
          catalog,
          _referral,
          referralsConfigured: referralsConfigured,
        );
        if (groups.needsReferral || groups.isEmpty) {
          // Выбирать не из чего — говорим почему, а не показываем пустое
          // меню, которое выглядит сломанным.
          final why = groups.needsReferral
              ? kPickReferralFirst
              : _referral != null
              ? kReferralHasNoServices
              : 'Прайс пуст — добавьте услуги в «Направления и услуги»';
          return InputDecorator(
            decoration: InputDecoration(
              labelText: label,
              isDense: true,
              errorText: _serviceError,
            ),
            child: Text(
              why,
              key: const Key('reception-service-empty'),
              style: const TextStyle(color: AppColors.sub, fontSize: 13),
            ),
          );
        }
        final byId = {for (final s in groups.all) s.id: s};
        final byReferral = _referral != null;
        return LayoutBuilder(
          // Ширина — явно из LayoutBuilder: так DropdownMenu ограничивает
          // подписи пунктов шириной поля и переносит их, а не раздвигает
          // меню за край экрана.
          builder: (context, c) => DropdownMenu<String>(
            // Ключ — и по направлению: у другого направления другие пункты,
            // и меню строится заново, а не дофильтровывает прежние.
            key: ValueKey('service_${_formGen}_${_referral ?? ''}'),
            width: c.maxWidth,
            controller: _serviceText,
            initialSelection: _serviceId,
            enableFilter: true,
            requestFocusOnTap: true,
            label: Text(label),
            hintText: 'Начните вводить название',
            // У направления своих услуг нет, но есть «Без направления» —
            // выбрать можно, а настроить прайс подсказываем.
            helperText: byReferral && groups.ofReferral.isEmpty
                ? kReferralHasNoServices
                : null,
            errorText: _serviceError,
            inputDecorationTheme: Theme.of(context).inputDecorationTheme,
            filterCallback: (entries, filter) =>
                _filterServices(entries, filter, byId, byReferral: byReferral),
            searchCallback: _searchServices,
            onSelected: (v) {
              setState(() {
                _serviceId = v;
                _serviceError = null;
              });
              _prefillPrice(catalog, v);
            },
            dropdownMenuEntries: _entriesFor(
              catalog,
              groups,
              referralsConfigured: referralsConfigured,
            ),
          ),
        );
      },
    );
  }

  /// Способ оплаты и исполнитель — прямо в форме, когда клиника работает
  /// «оплата при регистрации» и у сотрудника есть право принять оплату.
  ///
  /// То же, что спрашивает окно оплаты у плитки ([_askPaymentMethod]), но
  /// здесь, до нажатия: деньги берут тем же нажатием «Зарегистрировать и
  /// оплатить», отдельного подтверждения нет — поэтому сумма, способ и
  /// предупреждение об этом видны заранее.
  ///
  /// [quiet] — «Оплата без подтверждений»: окна «Чек» после оплаты не будет,
  /// и это сказано здесь же. [autoShift] — смена откроется сама при нажатии.
  Widget _payAtRegistrationBox(
    num? price, {
    bool quiet = false,
    ReceptionAutoShift autoShift = ReceptionAutoShift.notNeeded,
  }) {
    final last = ref.watch(lastPayMethodProvider);
    final method = _payMethod ?? (kPayMethods.contains(last) ? last : kPayCash);
    final specialistsAsync = ref.watch(specialistsProvider);
    final specialists = specialistsAsync.valueOrNull ?? const <StaffMember>[];
    final payrollOn = ref.watch(moduleOnProvider(kModPayroll));
    final performer = specialists.any((sp) => sp.uid == _payPerformerId)
        ? _payPerformerId
        : null;
    return Container(
      key: const Key('reception-pay-at-registration'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.tealBg,
        borderRadius: BorderRadius.circular(AppColors.rField),
        border: Border.all(color: AppColors.accent),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Сумма нефиксированной услуги не введена — словами, а не «0 сом»
          // и не цена прайса: возьмут ровно то, что введут в «Стоимость».
          Text(
            price == null
                ? 'Оплата при регистрации · стоимость не введена'
                : 'Оплата при регистрации · ${formatMoney(price.toString())}',
            key: const Key('reception-pay-at-registration-sum'),
            style: TextStyle(
              fontWeight: FontWeight.w700,
              color: price == null ? AppColors.amber : AppColors.ink,
            ),
          ),
          const SizedBox(height: 2),
          // С отметкой «Скидка или несколько способов» (только lab_reception)
          // оплата идёт окном после записи — обещать «тем же нажатием» было
          // бы неправдой (так и было в первой версии фазы 4б).
          Text(
            _payInWindow && _multiOn()
                ? kPayInWindowBoxText
                : 'Оплата проводится тем же нажатием, без отдельного '
                      'подтверждения.',
            style: const TextStyle(fontSize: 12, color: AppColors.sub),
          ),
          if (quiet)
            const Text(
              kAutoPayReceiptNote,
              key: Key('reception-auto-pay-note'),
              style: TextStyle(fontSize: 12, color: AppColors.sub),
            ),
          if (autoShift.willOpen) ...[
            const SizedBox(height: 6),
            _autoShiftNote(autoShift),
          ],
          const SizedBox(height: 8),
          PayMethodSelector(
            value: method,
            onChanged: (x) => setState(() => _payMethod = x),
          ),
          // Скидка и несколько способов — только окном (K5, lab_reception):
          // у «Цадмир (основная)» отметки нет, оплата — тем же нажатием.
          if (_multiOn())
            ReceptionPayInWindowToggle(
              value: _payInWindow,
              onChanged: (x) => setState(() => _payInWindow = x),
            ),
          if (specialistsAsync.hasError)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text(
                'Список специалистов не загрузился — исполнитель записан не '
                'будет.',
                style: TextStyle(fontSize: 12, color: AppColors.red),
              ),
            ),
          if (specialists.isNotEmpty) ...[
            const SizedBox(height: 10),
            DropdownButtonFormField<String?>(
              key: ValueKey('performer_$_formGen'),
              initialValue: performer,
              isExpanded: true,
              decoration: InputDecoration(
                labelText: 'Кто оказал услугу',
                helperText: payrollOn
                    ? 'Нужно для выработки и процента специалиста'
                    : null,
                isDense: true,
              ),
              items: [
                const DropdownMenuItem<String?>(
                  value: null,
                  child: Text('не указан'),
                ),
                for (final sp in specialists)
                  DropdownMenuItem<String?>(
                    value: sp.uid,
                    child: Text(
                      '${sp.fullName} · ${sp.role}',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: (x) => setState(() => _payPerformerId = x),
            ),
          ],
        ],
      ),
    );
  }

  /// Слова об автоматическом открытии смены: «откроется с остатком …» или
  /// почему не откроется ([ReceptionAutoShift.text]).
  Widget _autoShiftNote(ReceptionAutoShift auto) {
    final opens = auto.willOpen;
    // Проверка ещё идёт — серым, не янтарным: это не сбой.
    final checking = auto.kind == AutoShiftKind.olderShiftsLoading;
    return Text(
      auto.text ?? '',
      key: Key(
        opens
            ? 'reception-auto-shift'
            : (checking
                  ? 'reception-auto-shift-checking'
                  : 'reception-auto-shift-blocked'),
      ),
      style: TextStyle(
        fontSize: 12.5,
        height: 1.35,
        fontWeight: FontWeight.w600,
        color: opens
            ? AppColors.tealDark
            : (checking ? AppColors.sub : AppColors.amber),
      ),
    );
  }

  /// Очередь «Приёмы сегодня». [canCall] — право правки приёма И подключённые
  /// «Кабинеты»: без них вызывать некуда, а коллекция кабинетов закрыта
  /// правилами.
  Widget _queueCard(
    AsyncValue<List<Visit>> queue, {
    required bool paymentsOn,
    required bool canPay,
    required bool canUpdate,
    required bool canCall,
    required bool canOpenCard,
    required bool canPrintReceipt,
    required CashAvailability cash,
    required VoidCallback? onOpenCash,
  }) {
    // Касса закрыта без исключения — «Оплатить» не показываем: правила
    // оплату всё равно отклонят. Приёмы остаются в очереди «ждёт оплаты»,
    // медицинская работа по ним идёт; плашка над очередью говорит, почему
    // кнопки нет и куда идти.
    final payGate = canPay ? paymentGate(cash) : ReceptionCashGate.allowed;
    // Подписи направлений у приёмов без снимка названия — по справочнику
    // клиники (см. [VisitTile.referralKinds]).
    final referralKinds =
        ref.watch(allReferralKindsProvider).valueOrNull?.kinds ??
        const <ReferralKind>[];
    // Назначения дня по посещениям — строка на плитке, только у клиники с
    // «Лабораторным процессом» (фаза 3). У «Цадмир» назначения не читаются.
    final labOrders =
        receptionShowsLabOrders(
          labOn: ref.watch(labWorkflowOnProvider),
          ordersModuleOn: ref.watch(moduleOnProvider(kModOrders)),
          canReadOrders:
              ref.watch(authControllerProvider).user?.can('orders.read') ??
              false,
        )
        ? ref.watch(todayLabOrdersByVisitProvider)
        : null;
    // Утверждение внесённых результатов — этап «Результаты готовы» на
    // плитках. Одно чтение на набор результатов дня и только роли, которой
    // результаты видны; регистратору — «утверждение не проверено» словами.
    final canReadAnalyses =
        ref.watch(moduleOnProvider(kModAnalyses)) &&
        (ref.watch(authControllerProvider).user?.can('analyses.read') ?? false);
    final resultIdsKey = canReadAnalyses
        ? receptionResultIdsKey(labOrders?.valueOrNull)
        : null;
    final labResults = resultIdsKey == null
        ? null
        : ref.watch(todayLabResultFactsProvider(resultIdsKey));
    // Деньги посещений очереди — ОДНОЙ подпиской на платежи дня (не чтением
    // на плитку): у возвращённого посещения плитка говорила «Оплачено».
    final dayPayments = _queueDayPayments(paymentsOn);
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Expanded(
                child: _SectionTitle(
                  icon: Icons.list_alt_outlined,
                  text: 'Приёмы сегодня',
                ),
              ),
              IconButton(
                key: const Key('reception-queue-refresh'),
                tooltip: 'Обновить',
                icon: const Icon(Icons.refresh, size: 20),
                // Вся очередь, а не только список приёмов: платежи дня
                // (статус «Оплачено / Возвращено» плиток) и назначения дня —
                // тоже её данные. Раньше «Обновить» пересоздавал одни приёмы,
                // и упавшая подписка платежей («платежи дня не загрузились»)
                // не повторялась, пока не уйдёшь из Регистратуры (ревью 4б).
                onPressed: () {
                  ref.invalidate(todayVisitsProvider);
                  ref.invalidate(todayPaymentsLiveProvider);
                  ref.invalidate(todayLabOrdersByVisitProvider);
                  ref.invalidate(todayLabResultFactsProvider);
                },
              ),
            ],
          ),
          const SizedBox(height: 8),
          // Только тому, кто принимает оплату: регистратору без права кассы
          // плашка про оплату ничего не даёт.
          if (canPay &&
              ReceptionCashNotice.textFor(cash, ReceptionCashPlace.queue) !=
                  null) ...[
            ReceptionCashNotice(
              cash: cash,
              place: ReceptionCashPlace.queue,
              onOpenCash: onOpenCash,
            ),
            const SizedBox(height: 10),
          ],
          // Оплаты, отправленные с этого компьютера без ответа сервера (K6),
          // — словами и с «Проверить». Только у клиники с «Несколькими
          // услугами»: у «Цадмир» попытки хранятся лишь в памяти экрана.
          if (canPay &&
              labReceptionEnabled(
                clinic: ref.watch(currentClinicProvider).valueOrNull,
                sessionClinicId: ClinicScope.current,
                moduleOn: ref.watch(moduleOnProvider(kModLabReception)),
              ))
            PendingPaymentsBanner(
              onResolved: () => ref.invalidate(todayVisitsProvider),
            ),
          AsyncValueWidget<List<Visit>>(
            value: queue,
            onRetry: () => ref.invalidate(todayVisitsProvider),
            builder: (items) {
              if (items.isEmpty) {
                return const Padding(
                  padding: EdgeInsets.symmetric(vertical: 28),
                  child: Center(
                    child: Text(
                      'Сегодня ещё никого не записали',
                      style: TextStyle(color: AppColors.sub),
                    ),
                  ),
                );
              }
              final awaiting = items.where((v) => v.isAwaitingPayment).length;
              final active = items.where(_isActive).length;
              // Без кассы «Ждут оплаты» нет: оплаты здесь никто не ждёт (см.
              // [VisitTile.paymentsOn]). Если кассу выключили, пока был выбран
              // этот фильтр, показываем активные.
              final filter = (!paymentsOn && _queueFilter == _kFilterAwaiting)
                  ? _kFilterActive
                  : _queueFilter;
              final shown = switch (filter) {
                _kFilterAwaiting =>
                  items.where((v) => v.isAwaitingPayment).toList(),
                _kFilterActive => items.where(_isActive).toList(),
                // «Все»: закрытые (завершён, отменён, неявка) — вниз. Порядок
                // номеров внутри групп сохраняется: две выборки, а не sort,
                // который в Dart не обязан быть устойчивым.
                _ => [
                  ...items.where((v) => !v.isClosed),
                  ...items.where((v) => v.isClosed),
                ],
              };
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      if (paymentsOn)
                        _filterChip(
                          _kFilterAwaiting,
                          'Ждут оплаты',
                          awaiting,
                          filter,
                        ),
                      _filterChip(_kFilterActive, 'Активные', active, filter),
                      _filterChip(_kFilterAll, 'Все', items.length, filter),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (shown.isEmpty)
                    // Пустой фильтр — не пустой день: говорим, сколько всего,
                    // и даём одним нажатием показать всех.
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 20),
                      child: Column(
                        children: [
                          Text(
                            'В этом фильтре никого — всего сегодня '
                            '${items.length}',
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: AppColors.sub),
                          ),
                          const SizedBox(height: 8),
                          TextButton(
                            onPressed: () =>
                                setState(() => _queueFilter = _kFilterAll),
                            child: const Text('Показать все'),
                          ),
                        ],
                      ),
                    ),
                  for (final v in shown)
                    _withReceipt(
                      v,
                      canPrintReceipt,
                      // «Печать направления» — только где назначения дня
                      // читаются (клиника с «Лабораторным процессом», см.
                      // [receptionShowsLabOrders]); у «Цадмир» её нет.
                      receptionCanPrintDirection(v, paymentsOn: paymentsOn)
                          ? receptionDirectionGroup(
                              v,
                              labOrders?.valueOrNull?[v.id],
                            )
                          : null,
                      VisitTile(
                        visit: v,
                        referralKinds: referralKinds,
                        labOrdersLine: receptionLabOrdersLine(labOrders, v.id),
                        money: queueVisitStatus(
                          v,
                          cashModuleOn: paymentsOn,
                          day: dayPayments,
                          lab: receptionLabFacts(
                            labOrders,
                            v.id,
                            canReadAnalyses: canReadAnalyses,
                            results: labResults,
                          ),
                        ),
                        moneyDetail: queueMoneyDetail(
                          queueVisitStatus(
                            v,
                            cashModuleOn: paymentsOn,
                            day: dayPayments,
                          ),
                          gap: dayPayments.gap,
                        ),
                        busy: _busyId == v.id || _writing.contains(v.id),
                        paymentsOn: paymentsOn,
                        onPay:
                            (v.isAwaitingPayment &&
                                canPay &&
                                payGate != ReceptionCashGate.blocked &&
                                !_queuedOffline.contains(v.id))
                            ? () => _pay(v)
                            : null,
                        // Кнопки «Направить» нет: переход на профильный экран
                        // предлагается кнопкой в снэке после оплаты (см.
                        // _paidSnack) и не уводит кассира из очереди сам.
                        onRoute: null,
                        // Без кассы оплаты нет, и приём закрывают прямо из
                        // «зарегистрирован» — правила это разрешают только
                        // клинике с выключенной кассой (firestore.rules, visits).
                        onDone:
                            ((v.isPaid ||
                                    (!paymentsOn && v.isAwaitingPayment)) &&
                                canUpdate)
                            ? () => _markDone(v)
                            : null,
                        onCancel: (v.canCancel && canUpdate)
                            ? () => _closeVisit(v, status: kVisitCancelled)
                            : null,
                        onNoShow: (v.canCancel && canUpdate)
                            ? () => _closeVisit(v, status: kVisitNoShow)
                            : null,
                        onCall: canCall ? () => _callToCabinet(v) : null,
                        // Карта прямо из очереди: раньше врач шёл «Пациенты» →
                        // фамилия заново → карта.
                        onOpenCard:
                            (canOpenCard && (v.patientId?.isNotEmpty ?? false))
                            // Через [_modal]: пока карта открыта, [_save] не
                            // открывает поверх неё окно оплаты.
                            ? () => _modal(
                                () =>
                                    openPatientCard(context, ref, v.patientId),
                              )
                            : null,
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  /// Платежи дня для статуса плиток «Оплачено / Возвращено» (см.
  /// [queueVisitStatus]) — тем же способом, каким журнал посещений читает
  /// деньги посещений.
  ///
  /// Без «Кассы» деньги не читаются вовсе (плитка о них не говорит). Без
  /// права `payments.read` не подписываемся: правила откажут, а
  /// «Оплачено?» / «Завершён?» (без строки «см. кассу» — «Кассу» этой
  /// роли не открыть) — честный ответ без запроса. Повторная проверка 4б:
  /// выключение этой проверки не ловил ни один из 86 тестов — теперь её
  /// держит `test/k_tiles_registrar_queue_test.dart` (ноль подписок у
  /// «Регистратора»). Сбой, загрузка и ответ из кэша — тоже «не
  /// проверено», а не «возвратов нет».
  QueueDayPayments _queueDayPayments(bool paymentsOn) {
    if (!paymentsOn) return const QueueDayPayments.known(<Payment>[]);
    final canRead =
        ref.watch(authControllerProvider).user?.can('payments.read') ?? false;
    if (!canRead) return const QueueDayPayments.unknown(QueueMoneyGap.noAccess);
    final day = ref.watch(todayPaymentsLiveProvider);
    if (day.hasError) {
      return const QueueDayPayments.unknown(QueueMoneyGap.failed);
    }
    final snap = day.valueOrNull;
    if (snap == null) {
      return const QueueDayPayments.unknown(QueueMoneyGap.loading);
    }
    if (snap.fromCache) {
      return const QueueDayPayments.unknown(QueueMoneyGap.offline);
    }
    return QueueDayPayments.known(snap.payments);
  }

  /// Плитка приёма и под ней «Печать чека» — у оплаченного приёма, если
  /// платёж по нему известен (`payment_id` ставится тем же пакетом, что и
  /// платёж). Пациент вернулся за чеком, бумага замялась — регистратору не
  /// нужно идти в Кассу искать платёж в списке.
  ///
  /// [direction] — группа для «Печать направления» (оплаченное посещение с
  /// назначениями в лабораторию); `null` — кнопки нет.
  Widget _withReceipt(
    Visit v,
    bool canPrint,
    LabVisitGroup? direction,
    Widget tile,
  ) {
    final pid = v.paymentId;
    final receipt =
        canPrint && pid != null && pid.isNotEmpty && (v.isPaid || v.isDone);
    if (!receipt && direction == null) return tile;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        tile,
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            children: [
              // Направление в лабораторию со стойки (сверка 09.12, §3):
              // тот же лист, что во «Взятии», без похода в Лабораторию.
              if (direction != null)
                ReceptionDirectionButton(
                  key: Key('reception-direction-${v.id}'),
                  group: direction,
                ),
              if (receipt)
                ReceiptPrintButton(
                  key: Key('reception-receipt-${v.id}'),
                  label: 'Печать чека',
                  onPrint: (c) => printPaymentReceiptById(c, pid),
                ),
            ],
          ),
        ),
      ],
    );
  }

  /// Фильтр очереди «Подпись · N». [current] — действующий фильтр (он может
  /// отличаться от выбранного, см. `_queueCard`).
  Widget _filterChip(String value, String label, int count, String current) =>
      ChoiceChip(
        label: Text('$label · $count'),
        selected: current == value,
        onSelected: (_) => setState(() => _queueFilter = value),
      );
}

/// Держит вкладку [TabBarView] живой, когда она не на экране.
class _KeepAlive extends StatefulWidget {
  const _KeepAlive({required this.child});

  final Widget child;

  @override
  State<_KeepAlive> createState() => _KeepAliveState();
}

class _KeepAliveState extends State<_KeepAlive>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

/// Выбор кабинета для вызова.
///
/// Кабинет спрашиваем каждый раз, даже при повторном вызове: пациента могли
/// перенаправить, и подставить прошлый кабинет молча значит отправить человека
/// не туда.
class _CabinetPicker extends ConsumerWidget {
  const _CabinetPicker();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cabinets = ref.watch(cabinetsProvider);
    return AlertDialog(
      title: const Text('В какой кабинет?'),
      content: SizedBox(
        width: 380,
        child: cabinets.when(
          loading: () => const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Center(child: CircularProgressIndicator()),
          ),
          error: (e, _) => Text(
            friendlyError(e),
            style: const TextStyle(color: AppColors.red),
          ),
          data: (items) => items.isEmpty
              ? const Text(
                  'Кабинеты не заведены. Добавьте их в настройках — без '
                  'кабинета вызов бессмыслен: пациент не узнает, куда идти.',
                  style: TextStyle(fontSize: 13, color: AppColors.sub),
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final c in items)
                      ListTile(
                        title: Text(c.displayName),
                        subtitle: c.specialistName == null
                            ? null
                            : Text(c.specialistName!),
                        onTap: () => Navigator.pop(context, c),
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
      ],
    );
  }
}

/// Валидатор необязательного ФИО-поля (отчество): пусто — допустимо, цифры —
/// нет. Ввод и так фильтруется [nameFormatters], это защита от вставки.
String? _optionalName(String? v) {
  final t = (v ?? '').trim();
  if (t.isEmpty) return null;
  return RegExp(r'[0-9]').hasMatch(t) ? 'Без цифр' : null;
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

/// Диалог отмены приёма: причина ОБЯЗАТЕЛЬНА.
///
/// Возвращает текст причины либо `null`, если регистратор передумал. Причина
/// уходит в `visits/{id}.cancel_reason` и в журнал аудита — без неё отмена
/// превратилась бы в способ молча убрать приём из отчётности стойки.
class _CancelVisitDialog extends StatefulWidget {
  const _CancelVisitDialog();

  @override
  State<_CancelVisitDialog> createState() => _CancelVisitDialogState();
}

class _CancelVisitDialogState extends State<_CancelVisitDialog> {
  final _formKey = GlobalKey<FormState>();
  final _reason = TextEditingController();

  /// Частые причины — чтобы регистратор не печатал руками и статистика отмен
  /// собиралась по сопоставимым формулировкам.
  static const List<String> _presets = <String>[
    'Пациент передумал',
    'Ошибка регистрации',
    'Направлен в другую клинику',
    'Перенесён на другую дату',
  ];

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Отменить приём'),
      content: SizedBox(
        width: 360,
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final p in _presets)
                    ActionChip(
                      label: Text(p),
                      onPressed: () => setState(() => _reason.text = p),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _reason,
                autofocus: true,
                maxLength: 120,
                decoration: const InputDecoration(
                  labelText: 'Причина отмены',
                  isDense: true,
                ),
                validator: (v) =>
                    (v == null || v.trim().isEmpty) ? 'Укажите причину' : null,
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Не отменять'),
        ),
        FilledButton(
          onPressed: () {
            if (!_formKey.currentState!.validate()) return;
            Navigator.pop(context, _reason.text.trim());
          },
          child: const Text('Отменить приём'),
        ),
      ],
    );
  }
}

/// Что решает кнопка записи Регистратуры — см. `_submitState`.
class _SubmitState {
  const _SubmitState({
    required this.multi,
    required this.registerPriced,
    required this.gate,
    required this.payMode,
    required this.price,
    this.priceEntryPending = false,
    this.autoPay = false,
    this.autoShift = ReceptionAutoShift.notNeeded,
  });

  /// Форма нескольких услуг (модуль «Несколько услуг в посещении»).
  final bool multi;

  /// Клиника разрешила платную запись при закрытой кассе (C6).
  final bool registerPriced;
  final ReceptionCashGate gate;
  final RegistrationPayment payMode;

  /// Цена записи: выбранной услуги (у нефиксированной — введённая) или
  /// итог строк; `null` — неизвестна.
  final num? price;

  /// Выбрана услуга с нефиксированной ценой, а сумма ещё не введена или
  /// введена неверно: запись платная, но сколько — пока неизвестно.
  final bool priceEntryPending;

  /// «Оплата без подтверждений» действует для этой записи.
  final bool autoPay;

  /// Что будет со сменой кассы при нажатии (только при [autoPay]).
  final ReceptionAutoShift autoShift;

  bool get payNow => payMode == RegistrationPayment.payNow;
}

/// Ответ диалога оплаты приёма: способ плюс исполнитель (и причина
/// исключения, и опции окна K5).
///
/// Отдельный тип, а не строка со способом: исполнитель нужен расчёту
/// выработки, и протаскивать его вторым возвращаемым значением через
/// `showDialog` иначе нечем. Сам тип — общий с «К оплате» «Кассы»
/// ([VisitPayChoice] контроллера оплаты, K3): одно окно отдаёт ровно то,
/// что проводит общий путь.
typedef _PayChoice = VisitPayChoice;
