import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/auth/clinic_types.dart';
import '../../../core/auth/module_access.dart';
import '../../../core/navigation/patient_intents.dart';
import '../../../core/search/patient_search_index.dart' show normalizeForSearch;
import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/server_ack.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/input_formatters.dart';
import '../../../core/widgets/app_shell.dart' show allowedDestinations;
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/confirm_dialog.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../../core/widgets/patient_search.dart';
import '../../../core/widgets/pay_method_selector.dart';
import '../../auth/application/auth_controller.dart';
import '../../auth/domain/auth_user.dart';
import '../../clinics/data/clinics_repository.dart';
import '../../patients/data/patients_repository.dart';
import '../../patients/domain/patient.dart';
import '../../patients/presentation/birth_date_field.dart';
import '../../patients/presentation/open_patient_card.dart';
import '../../payments/application/cash_providers.dart'
    show CashAvailability, cashAvailabilityProvider;
import '../../payments/data/payments_repository.dart';
import '../../staff/data/staff_repository.dart';
import '../../staff/domain/staff_member.dart';
import '../../payments/data/services_repository.dart';
import '../../payments/domain/payment.dart';
import '../../payments/presentation/payment_receipt_dialog.dart';
import '../../payments/presentation/receipt_print.dart';
import '../../payments/domain/service_item.dart';
import '../../visits/data/visit_repository.dart';
import '../../cabinets/data/cabinets_repository.dart';
import '../../cabinets/domain/cabinet.dart';
import '../../visits/domain/visit.dart';
import '../../visits/presentation/visit_tile.dart';
import '../../../core/utils/error_reporter.dart';
import '../domain/payment_attempts.dart';
import '../domain/reception_cash.dart';
import 'reception_cash_notice.dart';

/// Sentinel-значение выпадашки услуг: «своя услуга» (ввод названия + цены).
const String _kCustomService = '__custom__';

/// Подпись пункта «своя услуга» в поле выбора услуги.
const String _kCustomServiceLabel = '+ Своя услуга';

/// Значение неактивного пункта-пояснения «в прайсе нет …» (см.
/// `_filterServices`). Выбрать его нельзя.
const String _kNoServiceMatch = '__no_match__';

/// Экран кассы — туда ведёт «касса закрыта»: там открывают смену.
const String _kCashRoute = '/payments';

/// Регистратура «Цадмир» — единый гид приёма: **регистрация → оплата →
/// направление**.
///
/// Форма заводит пациента (дедуп по телефону через
/// [PatientsRepository.findAllByPhone]) и создаёт приём в статусе
/// `awaiting_payment` с выбранной услугой (из прайса [activeServicesProvider]
/// или своей). Список «Сегодня» ([todayVisitsProvider]) показывает приёмы со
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
/// «Вызвать» — «Кабинеты»; направления «Анализы»/«Фиброскан» — их разделы.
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

  /// Поля «своей услуги» (когда в выпадашке выбран [_kCustomService]).
  final _customServiceName = TextEditingController();
  final _customServicePrice = TextEditingController();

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

  /// Id попыток оплаты приёмов: повтор оплаты того же приёма после сбоя
  /// идёт с тем же id и не создаёт второй платёж (см.
  /// [VisitPaymentAttempts]). `late` — генератору нужен `ref`, а он
  /// доступен только после создания состояния.
  late final VisitPaymentAttempts _payAttempts = VisitPaymentAttempts(
    () => ref.read(paymentsRepositoryProvider).newPaymentId(),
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

  String? _referral;

  /// id выбранной услуги прайса, либо [_kCustomService] для своей услуги.
  String? _serviceId;

  /// Счётчик сбросов формы: меняет ключ выпадашек (направление, услуга), чтобы
  /// после регистрации они визуально очистились (DropdownButtonFormField хранит
  /// своё значение и не реагирует на обнуление зеркальной переменной без
  /// пересоздания).
  int _formGen = 0;

  bool _saving = false;
  String? _error;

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
      _customServiceName,
      _customServicePrice,
      _serviceText,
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

  /// Определяет выбранную услугу (id прайса + имя + цену) из состояния формы.
  ///
  /// id — `null` для «своей услуги» (ручной ввод): такой строке нечего
  /// сопоставить в прайсе, и в аналитике она честно останется без ссылки.
  /// Возвращает `(null, null, null)`, если услуга не выбрана/не валидна.
  (String?, String?, num?) _resolveService(List<ServiceItem> catalog) {
    final id = _serviceId;
    if (id == null) return (null, null, null);
    if (id == _kCustomService) {
      final name = _customServiceName.text.trim();
      final price = num.tryParse(
        _customServicePrice.text.trim().replaceAll(',', '.'),
      );
      return (
        null,
        name.isEmpty ? null : name,
        (price != null && price > 0) ? price : null,
      );
    }
    for (final s in catalog) {
      if (s.id == id) return (s.id, s.name, s.price);
    }
    return (null, null, null);
  }

  Future<void> _save() async {
    // Enter в «Телефоне» тоже регистрирует — повторный Enter во время
    // сохранения не должен завести второй приём.
    if (_saving) return;
    final form = _formKey.currentState;
    if (form == null) return;
    final existing = _existingPatient;
    final formOk = form.validate();
    // Дата рождения — обязательна ТОЛЬКО при регистрации нового пациента; для
    // существующей карты идентичность (и дата) уже есть. Диапазон пикера
    // гарантирует реализм (не в будущем, возраст ~120), поэтому в новой ветке
    // проверяем лишь «выбрана ли она вообще».
    if (existing == null && _birthDate == null) {
      setState(() => _birthDateError = 'Укажите дату рождения');
    }
    final catalog =
        ref.read(activeServicesProvider).valueOrNull ?? const <ServiceItem>[];
    final serviceErr = _validateService(
      catalog,
      required: ref.read(moduleOnProvider(kModPayments)),
    );
    setState(() => _serviceError = serviceErr);
    if (!formOk ||
        serviceErr != null ||
        (existing == null && _birthDate == null)) {
      return;
    }

    final (serviceId, serviceName, servicePrice) = _resolveService(catalog);
    // Услугу могли не выбрать только без кассы (см. [_validateService]).
    // Выбранная же обязана определиться целиком: полуопределённая ушла бы в
    // приём названием без цены или ценой без названия.
    if (_serviceId != null && (serviceName == null || servicePrice == null)) {
      setState(() => _error = 'Не удалось определить услугу');
      return;
    }

    // Касса для ПЛАТНОГО приёма. Раньше регистратура о ней не знала: приём
    // записывался при закрытой кассе, пациент шёл к окну, где оплату принять
    // некому, а правила теперь такую запись и вовсе отклоняют — с текстом
    // «недостаточно прав». Говорим заранее и словами. Состояние берём в
    // момент нажатия: смену могли открыть или закрыть, пока форма
    // заполнялась.
    final gate = registrationGate(
      paymentsOn: ref.read(moduleOnProvider(kModPayments)),
      servicePrice: servicePrice,
      cash: ref.read(cashAvailabilityProvider),
    );
    if (gate == ReceptionCashGate.blocked) {
      setState(() => _error = kReceptionRegistrationClosed);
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
      // проводить.
      final ok = await _modal(
        () => confirmDialog(
          context,
          title: 'Записать при закрытой кассе?',
          message:
              'Смена кассы не открыта. Приём будет записан как исключение с '
              'причиной «$reason» — она попадёт в приём и в журнал действий. '
              'Оплатить его можно будет после открытия смены или тоже '
              'исключением.',
          confirmLabel: 'Записать исключением',
          danger: false,
        ),
      );
      if (!ok || !mounted) return;
      overrideReason = reason;
    }

    setState(() {
      _saving = true;
      _error = null;
    });
    Visit? created;
    var wasExisting = false;
    try {
      final Patient patient;
      if (existing != null) {
        // Приём для уже зарегистрированного пациента: создание карты и дедуп по
        // телефону пропускаем — идентичность берём из выбранной картотеки.
        patient = existing;
      } else {
        final phone = assembleUzPhone(_phone.text);
        final patientsRepo = ref.read(patientsRepositoryProvider);

        // Дедуп по телефону. Карт с одним номером может быть несколько —
        // один телефон на семью здесь норма, — поэтому выбор делает
        // регистратор, а не порядок документов в индексе.
        Patient? found;
        if (phone != null) {
          final dups = await patientsRepo.findAllByPhone(phone);
          if (dups.isNotEmpty) {
            if (!mounted) return;
            final choice = await _pickDuplicate(dups);
            if (choice == null) return; // отмена — прервать регистрацию
            found = choice.patient;
          }
        }

        // Новая карта, если не переиспользуем существующую.
        patient =
            found ??
            await patientsRepo.create(
              lastName: _lastName.text.trim(),
              firstName: _firstName.text.trim(),
              middleName: _middleName.text.trim(),
              birthYear: _birthDate!.year,
              birthDate: _birthDate,
              phone: phone,
              referral: _referral,
              consultation: _note.text.trim(),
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
            referral: _referral,
            serviceId: serviceId,
            serviceName: serviceName,
            servicePrice: servicePrice,
            note: _note.text.trim(),
            overrideReason: overrideReason,
          );

      ref.invalidate(todayVisitsProvider);
      wasExisting = existing != null;
      if (mounted) _resetForm();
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
  /// пациент платит здесь же; без кассы платить в системе не за что, а прайс
  /// правят в Кассе, и без неё его не завести вовсе. Обязательное поле
  /// заставляло бы на каждого пациента выдумывать «свою услугу» с ценой.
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
    final label = id == _kCustomService
        ? _kCustomServiceLabel
        : catalog.where((s) => s.id == id).map(_serviceLabel).firstOrNull;
    if (label == null) return 'Услуги нет в прайсе — выберите заново';
    if (_serviceText.text.trim() != label.trim()) {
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

  /// Диалог дедупликации. Возвращает: `true` — переиспользовать карту,
  /// `false` — завести новую, `null` — отменить регистрацию.
  /// Выбор карты среди найденных по телефону.
  ///
  /// Возвращает `null`, если регистрацию отменили, и `_DuplicateChoice` с
  /// выбранной картой либо с `null` внутри — «ни одна, завести новую».
  ///
  /// Диалог ПЕРЕЧИСЛЯЕТ всех найденных, а не показывает одного. Раньше
  /// показывался произвольный однофамилец или родственник, и ответ
  /// «Использовать» вешал приём на чужую карту — вместе со всеми результатами,
  /// которые потом к этому приёму привяжутся. Год рождения выведен рядом с ФИО
  /// именно для того, чтобы мать и сына можно было различить.
  Future<_DuplicateChoice?> _pickDuplicate(List<Patient> found) {
    final single = found.length == 1;
    return showDialog<_DuplicateChoice>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(single ? 'Пациент уже есть' : 'Найдено несколько карт'),
        content: SizedBox(
          width: 460,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                single
                    ? 'С этим телефоном уже есть карта. Это тот же человек?'
                    : 'С этим телефоном заведено ${found.length} карт — один '
                          'номер на семью здесь обычное дело. Выберите, кого '
                          'регистрируете, или заведите новую карту.',
                style: const TextStyle(fontSize: 13, color: AppColors.sub),
              ),
              const SizedBox(height: 12),
              for (final p in found)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: OutlinedButton(
                    onPressed: () => Navigator.pop(ctx, _DuplicateChoice(p)),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        '${p.fullName} · ${p.birthYear} г.р. · №${p.mrn}',
                        style: const TextStyle(color: AppColors.ink),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Отмена'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, const _DuplicateChoice(null)),
            child: const Text('Новая карта'),
          ),
        ],
      ),
    );
  }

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
    final price = v.servicePrice ?? 0;
    if (price <= 0) {
      _snack('У приёма не указана цена услуги', error: true);
      return false;
    }
    // Касса закрыта и исключения нет — окно оплаты не открываем: в нём всё
    // равно нечего подтвердить. Кнопки «Оплатить» в этом состоянии в очереди
    // нет; сюда попадаем, если смену закрыли, пока экран перестраивался.
    final gate = paymentGate(ref.read(cashAvailabilityProvider));
    if (gate == ReceptionCashGate.blocked) {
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
          needsReason: gate == ReceptionCashGate.needsOverride,
          initialReason: overrideHint,
        ),
      );
    } finally {
      // «Отмена» в окне — до проведения не дошло, слот освобождаем сразу.
      if (choice == null && mounted) setState(() => _busyId = null);
    }
    if (choice == null || !mounted) return false;

    // Всё, что понадобится после ожидания записи, берём ДО него. Пока платёж
    // уходит, кассир может открыть другой раздел, и `ref` закрытого экрана
    // бросает исключение.
    final container = ProviderScope.containerOf(context, listen: false);
    final payments = container.read(paymentsRepositoryProvider);
    // Id попытки — тот же, пока оплата ЭТОГО приёма не подтверждена: если
    // ответ сервера потерялся и кассир жмёт «Оплатить» снова, репозиторий
    // находит уже проведённый платёж с этим id и не пишет второй. Раньше id
    // не передавали (правило отказывало в чтении ещё не созданного
    // платежа — теперь `allow get` при `resource == null`), и повтор
    // заканчивался отказом «недостаточно прав» без ответа, взяты ли деньги.
    final attemptId = _payAttempts.idFor(v.id);
    try {
      final payment = await payments.create(
        patientId: v.patientId,
        patientName: v.patientName,
        mrn: v.mrn,
        visitId: v.id,
        items: [
          // service_id тянем из приёма: без него выручка по услугам
          // считалась бы совпадением названий. У приёмов, заведённых до
          // появления поля, его нет — такая строка честно останется без
          // ссылки, а не подцепится к похожей позиции прайса.
          PaymentItem(
            serviceId: v.serviceId,
            service: v.serviceName ?? 'Приём',
            price: price,
            // Исполнитель — вход расчёта выработки. Без него услуга
            // попадает в «выручку без исполнителя», а не теряется.
            performerId: choice.performerId,
            performerName: choice.performerName,
          ),
        ],
        method: choice.method,
        overrideReason: choice.overrideReason,
        paymentId: attemptId,
        // Платёж из очереди сервер ПОЗЖЕ отклонил: снять «в очереди» с
        // плитки и сказать, что деньги уже взяты (см. _queuedPaymentRejected).
        onRejectedLater: (_) => _queuedPaymentRejected(v, price),
      );
      // Оплата подтверждена: следующая оплата этого приёма (после возврата)
      // — уже новая попытка с новым id.
      _payAttempts.finish(v.id);
      // Способ запоминаем, как только платёж принят: кассир, который весь
      // день берёт картой, не должен каждый раз переключать «Наличные».
      container.read(lastPayMethodProvider.notifier).state = choice.method;
      // Очередь и касса — живые подписки и обновятся сами; перезапуск
      // очереди лишь ускоряет смену плитки на «Оплачен» у медленной связи.
      container.invalidate(todayVisitsProvider);
      // Окно «Чек» — после КАЖДОЙ оплаты, то же, что в Кассе: в нём
      // печатается чек пациенту (Enter), а у клиники с модулем «ККМ» для
      // наличных и карты ещё и вводится номер чека ККМ. Раньше окно
      // открывалось только ради номера ККМ: при оплате переводом и в
      // клинике без аппарата пациент уходил вовсе без бумаги.
      //
      // Через [_modal], как и все окна экрана. Раньше «Чек» в [_modalDepth]
      // не учитывался: если в это время заканчивалась регистрация, [_save]
      // вызывал [_focusLastName], и курсор уходил из «Номера чека ККМ» в
      // «Фамилию» за окном — цифры чека отсекались фильтром ФИО, а Enter
      // уводил дальше по форме.
      if (mounted) {
        await _modal(
          () => showPaymentReceipt(context, payment, afterPayment: true),
        );
      }
      // Кассир остаётся в Регистратуре. Раньше после каждой оплаты с
      // направлением программа сама уводила его на Анализы/Фиброскан:
      // очередь пропадала из виду, наполовину введённый следующий пациент
      // терялся, а на новом экране пациент даже не был подставлен. Теперь
      // переход — по кнопке в снэке, и пациент передаётся туда намерением.
      if (mounted) _paidSnack(v);
    } on WriteNotConfirmed catch (e) {
      // Третий путь оплаты. В кассе и в задолженностях это предупреждение уже
      // показывается диалогом, а здесь оставалось всплывашкой — она уедет
      // раньше, чем кассир прочтёт главное: повторять НЕЛЬЗЯ, платёж уже в
      // очереди и уйдёт сам.
      //
      // Отметку приёма отдельно больше не ставим: она в ТОМ ЖЕ пакете, что и
      // платёж, и уйдёт вместе с ним. Раньше её приходилось досылать вслед
      // отдельной записью, и без неё приём навсегда оставался «ждёт оплаты».
      container.invalidate(todayVisitsProvider);
      // Платёж уже в очереди и уйдёт сам — способ выбран осознанно,
      // запоминаем его так же, как при подтверждённой оплате.
      container.read(lastPayMethodProvider.notifier).state = choice.method;
      if (!mounted) return true;
      // Блокируем ЭТОТ приём, а не кассу целиком: раньше один обрыв связи
      // выключал оплату для всех приёмов до перезапуска приложения.
      setState(() => _queuedOffline.add(v.id));
      // Через [_modal] — по той же причине, что и «Чек» выше: иначе
      // законченная в это время регистрация уводила фокус из окна в форму.
      await _modal(
        () => showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (ctx) => AlertDialog(
            title: const Text('Оплата не подтверждена'),
            content: Text(e.toString()),
            actions: [
              FilledButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Понятно'),
              ),
            ],
          ),
        ),
      );
    } on PaymentException catch (e) {
      // Смену закрыли между открытием окна и проведением — тот же ответ,
      // что и у кнопки: куда идти, а не «ошибка».
      if (!mounted) return true;
      if (e.message == kNoShiftMessage) {
        _cashClosedSnack();
      } else {
        _snack(e.message, error: true);
      }
    } catch (e) {
      if (mounted) _snack(friendlyError(e), error: true);
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
    return true;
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
      _payAttempts.finish(visit.id);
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
  /// Кнопка «К анализам»/«К фиброскану» есть, только если этот экран
  /// пользователю доступен (права ∧ модули клиники — тот же список, что в
  /// меню): иначе кнопка вела бы на экран, откуда роутер выкинет обратно.
  /// Пациент передаётся через [analysesPrefillProvider] /
  /// [fibroscanPrefillProvider], а не параметром адреса.
  void _paidSnack(Visit v) {
    final route = _routeForReferral(v.referral);
    final user = ref.read(authControllerProvider).user;
    final modules = ref.read(currentClinicProvider).valueOrNull?.modules;
    final reachable =
        route != null &&
        allowedDestinations(user, modules).any((d) => d.route == route);
    SnackBarAction? action;
    if (reachable) {
      // Роутер и намерение берём сейчас: снэк живёт несколько секунд, и к
      // нажатию экран мог уже смениться — ни context, ни ref этого State
      // тогда трогать нельзя.
      final router = GoRouter.of(context);
      final intent = route == '/analyses'
          ? ref.read(analysesPrefillProvider.notifier)
          : ref.read(fibroscanPrefillProvider.notifier);
      final patientId = v.patientId;
      action = SnackBarAction(
        label: route == '/analyses' ? 'К анализам' : 'К фиброскану',
        onPressed: () {
          // Этот экран уже открыт: кассир успел перейти по меню, пока снэк
          // висел. go() на тот же адрес экран не пересоздаёт, и записанное
          // сюда намерение оставалось несъеденным — а при следующем заходе,
          // через минуты или часы, молча подставляло этого пациента в пустую
          // форму, возможно уже для чужой пробы. Поэтому намерение не трогаем;
          // снэк SnackBarAction закрывает сам.
          if (router.routerDelegate.currentConfiguration.uri.path == route) {
            return;
          }
          if (patientId != null && patientId.isNotEmpty) {
            intent.state = patientId;
          }
          router.go(route);
        },
      );
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('Оплата проведена'),
        duration: Duration(seconds: action == null ? 4 : 6),
        // Снэк с кнопкой по умолчанию висит до закрытия руками — здесь он
        // должен уйти сам и не заслонять очередь.
        persist: false,
        action: action,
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
  }) async {
    // Начинаем с последнего способа этой сессии: раньше всегда стояли
    // «Наличные», и оплата картой, если не заметить, уходила в кассу
    // наличными.
    final last = ref.read(lastPayMethodProvider);
    var method = kPayMethods.contains(last) ? last : kPayCash;
    // Предзаполняем врачом приёма, если он известен.
    String? performerId = (v.doctorId?.isNotEmpty ?? false) ? v.doctorId : null;
    final specialists =
        ref.read(specialistsProvider).valueOrNull ?? const <StaffMember>[];
    // Исполнитель — данные самого платежа (их читают и отчёты), поэтому поле
    // остаётся и без «Выработки». Подсказка про процент — только при ней:
    // иначе она отсылала бы к разделу, которого у клиники нет.
    final payrollOn = ref.read(moduleOnProvider(kModPayroll));
    final sum = formatMoney((v.servicePrice ?? 0).toString());
    final reason = TextEditingController(text: initialReason ?? '');
    final choice = await showDialog<_PayChoice>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          final reasonError = needsReason
              ? validateCashOverrideReason(reason.text)
              : null;
          return AlertDialog(
            title: Text(
              needsReason ? 'Оплата при закрытой кассе' : 'Оплата приёма',
            ),
            // Ширина задана явно: AlertDialog меряет содержимое по
            // собственной ширине, а ряд кнопок способа оплаты растягивается
            // на всю доступную — без рамки окно стало бы узким и подписи
            // обрезались.
            content: SizedBox(
              width: 420,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      v.patientName,
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        color: AppColors.ink,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${v.serviceName ?? 'Приём'} · $sum',
                      style: const TextStyle(color: AppColors.sub),
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      'Способ оплаты',
                      style: TextStyle(fontSize: 12.5, color: AppColors.sub),
                    ),
                    const SizedBox(height: 6),
                    PayMethodSelector(
                      value: method,
                      onChanged: (x) => setLocal(() => method = x),
                    ),
                    if (ref.read(specialistsProvider).hasError)
                      const Padding(
                        padding: EdgeInsets.only(top: 12),
                        child: Text(
                          'Список специалистов не загрузился — исполнитель '
                          'записан не будет.',
                          style: TextStyle(fontSize: 12, color: AppColors.red),
                        ),
                      ),
                    if (specialists.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      DropdownButtonFormField<String?>(
                        initialValue: performerId,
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
                              child: Text('${sp.fullName} · ${sp.role}'),
                            ),
                        ],
                        onChanged: (x) => setLocal(() => performerId = x),
                      ),
                    ],
                    if (needsReason) ...[
                      const SizedBox(height: 14),
                      const Text(
                        kReceptionPaymentOverride,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: AppColors.amber,
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: reason,
                        // Причину печатают первой: способ и исполнитель уже
                        // подставлены, а без причины оплата не пройдёт.
                        autofocus: (initialReason ?? '').isEmpty,
                        maxLength: 160,
                        onChanged: (_) => setLocal(() {}),
                        decoration: InputDecoration(
                          labelText: 'Причина оплаты без смены',
                          hintText: 'напр. кассир заболел, смену откроют позже',
                          errorText: reason.text.isEmpty ? null : reasonError,
                          isDense: true,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Отмена'),
              ),
              FilledButton(
                // Enter подтверждает оплату сразу — сумма и способ уже на
                // экране. При исключении фокус сначала в поле причины.
                autofocus: !needsReason || (initialReason ?? '').isNotEmpty,
                onPressed: reasonError != null
                    ? null
                    : () => Navigator.pop(
                        ctx,
                        _PayChoice(
                          method: method,
                          performerId: performerId,
                          performerName: performerId == null
                              ? null
                              : specialists
                                    .firstWhere(
                                      (sp) => sp.uid == performerId,
                                      orElse: () => specialists.first,
                                    )
                                    .fullName,
                          overrideReason: needsReason
                              ? reason.text.trim()
                              : null,
                        ),
                      ),
                child: Text(
                  needsReason
                      ? 'Оплатить исключением · $sum'
                      : 'Оплатить · $sum',
                ),
              ),
            ],
          );
        },
      ),
    );
    reason.dispose();
    return choice;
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

  /// Профильный экран специалиста по направлению приёма (`null` — нет экрана,
  /// напр. консультация).
  static String? _routeForReferral(String? referral) {
    switch (referral) {
      case kReferralFibroscan:
        return '/fibroscan';
      case kReferralAnalyses:
        return '/analyses';
      default:
        return null;
    }
  }

  void _resetForm() {
    setState(() {
      _referral = null;
      _serviceId = null;
      _error = null;
      _birthDate = null;
      _birthDateError = null;
      _serviceError = null;
      _existingPatient = null;
      _formGen++;
    });
    for (final c in [
      _lastName,
      _firstName,
      _middleName,
      _phone,
      _note,
      _customServiceName,
      _customServicePrice,
      _serviceText,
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
    final referralOn = <String, bool>{
      kReferralAnalyses: ref.watch(moduleOnProvider(kModAnalyses)),
      kReferralFibroscan: ref.watch(moduleOnProvider(kModFibroscan)),
    };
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
            final form = _formCard(
              paymentsOn: paymentsOn,
              referralOn: referralOn,
              cash: cash,
              onOpenCash: openCash,
            );
            // Две колонки — по ширине ОБЛАСТИ экрана, а не окна: 248 px
            // занимает боковое меню, и на ноутбуке с окном 1000–1200 px
            // очередь сжималась до ~280 px, а фамилия рядом с бейджем
            // статуса рвалась по 3–4 буквы на строку.
            if (c.maxWidth >= _kTwoColumnWidth) {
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
            return _narrowTabs(form, list, queue);
          },
        ),
      ),
    );
  }

  /// Прокручиваемая страница с отступами экрана.
  Widget _scrollPage(Widget child) =>
      SingleChildScrollView(padding: const EdgeInsets.all(16), child: child);

  /// Узкая область: «Регистрация» и «Очередь» — вкладками.
  ///
  /// Раньше очередь стояла под всей формой, и до «Оплатить» на телефоне
  /// приходилось прокручивать форму и полсписка. По умолчанию открыта
  /// регистрация: это основная работа того, у кого есть право регистрировать.
  Widget _narrowTabs(Widget form, Widget list, AsyncValue<List<Visit>> queue) {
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
              _KeepAlive(child: _scrollPage(form)),
              _KeepAlive(child: _scrollPage(list)),
            ],
          ),
        ),
      ],
    );
  }

  /// Приём ещё в работе: ждёт оплаты или оплачен и ждёт специалиста.
  static bool _isActive(Visit v) => v.isAwaitingPayment || v.isPaid;

  /// [referralOn] — подключены ли разделы, куда ведут направления (ключ —
  /// значение направления). Направления без своего раздела (консультация) в
  /// [referralOn] не входят и показываются всегда.
  ///
  /// [cash] — состояние кассы: при закрытой кассе платную запись не
  /// проводим (плашка у кнопки и переход [onOpenCash]), при праве
  /// исключения — спрашиваем причину прямо в форме.
  Widget _formCard({
    required bool paymentsOn,
    required Map<String, bool> referralOn,
    required CashAvailability cash,
    required VoidCallback? onOpenCash,
  }) {
    final existing = _existingPatient;
    // В клинике с «Кассой» услуга обязательна и в прайсе всегда дороже нуля,
    // поэтому любая запись здесь — платная: состояние кассы касается каждой.
    final gate = paymentsOn ? paymentGate(cash) : ReceptionCashGate.allowed;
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
            DropdownButtonFormField<String>(
              key: ValueKey('referral_$_formGen'),
              initialValue: _referral,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Направление',
                isDense: true,
              ),
              items: [
                for (final e in kReferralLabels.entries)
                  // Направление в раздел, которого у клиники нет, отправило бы
                  // пациента в никуда — в фиброскан клиники без фиброскана.
                  // Уже выбранное значение оставляем, даже если модуль
                  // выключили при открытой форме: выпадашка, чьего значения
                  // нет среди пунктов, падает с ошибкой.
                  if ((referralOn[e.key] ?? true) || e.key == _referral)
                    DropdownMenuItem(value: e.key, child: Text(e.value)),
              ],
              onChanged: (v) => setState(() => _referral = v),
              validator: (v) => v == null ? 'Выберите направление' : null,
            ),
            const SizedBox(height: 12),
            _serviceSelector(paymentsOn: paymentsOn),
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
              ReceptionCashNotice(
                cash: cash,
                place: ReceptionCashPlace.registration,
                onOpenCash: onOpenCash,
                // Кассу перед платной записью заводит сам репозиторий — но
                // только у того, кто может её завести (payments.create).
                canSetUpRegister: ref.watch(
                  authControllerProvider.select(
                    (s) => s.user?.can('payments.create') ?? false,
                  ),
                ),
              ),
              if (gate == ReceptionCashGate.needsOverride) ...[
                const SizedBox(height: 10),
                TextFormField(
                  controller: _overrideReason,
                  maxLength: 160,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    labelText: 'Причина записи при закрытой кассе',
                    hintText: 'напр. срочный пациент, смену откроют позже',
                    isDense: true,
                  ),
                  validator: validateCashOverrideReason,
                ),
              ],
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: const TextStyle(color: AppColors.red)),
            ],
            const SizedBox(height: 16),
            GradientButton(
              // При закрытой кассе — короткая подпись: объяснение и переход в
              // кассу уже в плашке над кнопкой. Длинная фраза на телефоне
              // 375 px не помещалась в кнопку и уходила за край.
              label: gate == ReceptionCashGate.blocked
                  ? kReceptionButtonCashClosed
                  : existing == null
                  ? 'Зарегистрировать'
                  : 'Зарегистрировать приём',
              icon: gate == ReceptionCashGate.blocked
                  ? Icons.lock_outline
                  : Icons.save_outlined,
              loading: _saving,
              // Форма строится только при праве visits.create (см. build).
              // Касса закрыта без права исключения — кнопка неактивна:
              // правила такую запись всё равно отклонят, а причина и
              // переход в кассу написаны прямо над кнопкой.
              onPressed: (_saving || gate == ReceptionCashGate.blocked)
                  ? null
                  : _save,
            ),
          ],
        ),
      ),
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
  static String _serviceLabel(ServiceItem s) =>
      '${s.name} · ${formatMoney(s.price.toString())}';

  /// Пункты меню услуг — пересобираются, только когда пришёл новый прайс.
  ///
  /// [DropdownMenu] сбрасывает отфильтрованный список, если получил другой
  /// экземпляр пунктов, а экран перестраивается при каждом обновлении
  /// очереди — без кэша фильтр слетал бы прямо во время набора.
  List<DropdownMenuEntry<String>>? _serviceEntries;
  List<ServiceItem>? _serviceEntriesFor;

  List<DropdownMenuEntry<String>> _entriesFor(List<ServiceItem> catalog) {
    if (_serviceEntries != null && identical(catalog, _serviceEntriesFor)) {
      return _serviceEntries!;
    }
    _serviceEntriesFor = catalog;
    return _serviceEntries = [
      for (final s in catalog)
        DropdownMenuEntry<String>(
          value: s.id,
          label: _serviceLabel(s),
          // Цена — отдельно справа, название переносится на вторую строку:
          // раньше на телефоне длинное название обрезалось вместе с ценой.
          labelWidget: Text(
            s.name,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          trailingIcon: Text(
            formatMoney(s.price.toString()),
            style: const TextStyle(color: AppColors.sub, fontSize: 12.5),
          ),
        ),
      const DropdownMenuEntry<String>(
        value: _kCustomService,
        label: _kCustomServiceLabel,
      ),
    ];
  }

  /// Фильтр меню услуг: по названию и по категории. «+ Своя услуга» остаётся
  /// всегда — если в прайсе нужного нет, выход должен быть виден, а не
  /// пропадать вместе с совпадениями.
  ///
  /// РАНЬШЕ сравнивали `toLowerCase().contains`: «печен» не находил
  /// «Печёночные пробы», и меню показывало один «+ Своя услуга» — регистратор
  /// заводил свою услугу с выдуманной ценой при том, что она есть в прайсе.
  /// Теперь обе стороны проходят [normalizeForSearch], как поиск пациентов.
  ///
  /// Когда совпадений нет, первой строкой идёт неактивное пояснение: один
  /// «+ Своя услуга» без слов не говорил, что прайс просмотрен и в нём пусто.
  static List<DropdownMenuEntry<String>> _filterServices(
    List<DropdownMenuEntry<String>> entries,
    String filter,
    Map<String, ServiceItem> byId,
  ) {
    // Меню при перерисовке передаёт сюда уже отфильтрованный список, где
    // может лежать прежнее пояснение, — его отбрасываем и решаем заново.
    final real = [
      for (final e in entries)
        if (e.value != _kNoServiceMatch) e,
    ];
    final q = normalizeForSearch(filter);
    if (q.isEmpty) return real;
    final matched = [
      for (final e in real)
        if (e.value != _kCustomService &&
            (normalizeForSearch(e.label).contains(q) ||
                normalizeForSearch(byId[e.value]?.category ?? '').contains(q)))
          e,
    ];
    final custom = [
      for (final e in real)
        if (e.value == _kCustomService) e,
    ];
    // Пояснение — только при непустом прайсе: меню держит по ключу на пункт
    // полного списка, и строка сверх него уронила бы его. Пустой прайс и так
    // виден по меню из одного «+ Своя услуга».
    if (matched.isEmpty && byId.isNotEmpty) {
      return [
        DropdownMenuEntry<String>(
          value: _kNoServiceMatch,
          label: 'В действующем прайсе нет «${filter.trim()}»',
          enabled: false,
          labelWidget: Text(
            'В действующем прайсе нет «${filter.trim()}» — выберите '
            '«$_kCustomServiceLabel»',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: AppColors.sub, fontSize: 12.5),
          ),
        ),
        ...custom,
      ];
    }
    return [...matched, ...custom];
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

  /// Поле услуги с поиском (прайс + «своя услуга»). Услуга, за которую платит
  /// пациент. При выборе своей услуги показывает поля названия и цены.
  ///
  /// Раньше здесь была выпадашка всего прайса без поиска: её листали на
  /// каждого пациента. Теперь услугу находят набором части названия.
  ///
  /// Без кассы ([paymentsOn] == false) поле необязательно — см.
  /// [_validateService].
  Widget _serviceSelector({required bool paymentsOn}) {
    final services = ref.watch(activeServicesProvider);
    return AsyncValueWidget<List<ServiceItem>>(
      value: services,
      onRetry: () => ref.invalidate(activeServicesProvider),
      builder: (catalog) {
        final byId = {for (final s in catalog) s.id: s};
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Ширина — явно из LayoutBuilder: так DropdownMenu ограничивает
            // подписи пунктов шириной поля и переносит их, а не раздвигает
            // меню за край экрана.
            LayoutBuilder(
              builder: (context, c) => DropdownMenu<String>(
                key: ValueKey('service_$_formGen'),
                width: c.maxWidth,
                controller: _serviceText,
                initialSelection: _serviceId,
                enableFilter: true,
                requestFocusOnTap: true,
                label: Text(
                  paymentsOn ? 'Услуга (оплата)' : 'Услуга (необязательно)',
                ),
                hintText: 'Начните вводить название',
                errorText: _serviceError,
                inputDecorationTheme: Theme.of(context).inputDecorationTheme,
                filterCallback: (entries, filter) =>
                    _filterServices(entries, filter, byId),
                searchCallback: _searchServices,
                onSelected: (v) => setState(() {
                  _serviceId = v;
                  _serviceError = null;
                }),
                dropdownMenuEntries: _entriesFor(catalog),
              ),
            ),
            if (_serviceId == _kCustomService) ...[
              const SizedBox(height: 12),
              TextFormField(
                controller: _customServiceName,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                  labelText: 'Название услуги',
                  isDense: true,
                ),
                validator: (v) =>
                    (v == null || v.trim().isEmpty) ? 'Укажите название' : null,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _customServicePrice,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: money(),
                decoration: const InputDecoration(
                  labelText: 'Цена, сом',
                  isDense: true,
                ),
                validator: validatePositiveNum,
              ),
            ],
          ],
        );
      },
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
                tooltip: 'Обновить',
                icon: const Icon(Icons.refresh, size: 20),
                onPressed: () => ref.invalidate(todayVisitsProvider),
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
                      VisitTile(
                        visit: v,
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

  /// Плитка приёма и под ней «Печать чека» — у оплаченного приёма, если
  /// платёж по нему известен (`payment_id` ставится тем же пакетом, что и
  /// платёж). Пациент вернулся за чеком, бумага замялась — регистратору не
  /// нужно идти в Кассу искать платёж в списке.
  Widget _withReceipt(Visit v, bool canPrint, Widget tile) {
    final pid = v.paymentId;
    if (!canPrint || pid == null || pid.isEmpty || !(v.isPaid || v.isDone)) {
      return tile;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        tile,
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Align(
            alignment: Alignment.centerRight,
            child: ReceiptPrintButton(
              key: Key('reception-receipt-${v.id}'),
              label: 'Печать чека',
              onPrint: (c) => printPaymentReceiptById(c, pid),
            ),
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

/// Ответ диалога дедупа.
///
/// Нужен отдельный тип: иначе «регистрацию отменили» и «ни одна карта не
/// подходит, заводим новую» оба приходили бы как `null`, а это два разных
/// решения — прервать работу или продолжить.
class _DuplicateChoice {
  const _DuplicateChoice(this.patient);

  /// Выбранная карта, либо `null` — «завести новую».
  final Patient? patient;
}

/// Ответ диалога оплаты приёма: способ плюс исполнитель.
///
/// Отдельный тип, а не строка со способом: исполнитель нужен расчёту
/// выработки, и протаскивать его вторым возвращаемым значением через
/// `showDialog` иначе нечем.
class _PayChoice {
  const _PayChoice({
    required this.method,
    required this.performerId,
    required this.performerName,
    this.overrideReason,
  });

  final String method;

  /// `null` — специалист не выбран. Касса из-за этого не останавливается, но
  /// выручка попадёт в строку «без исполнителя» на экране «Выработка».
  final String? performerId;
  final String? performerName;

  /// Причина оплаты «без смены» (исключение `cash.override`); `null` —
  /// обычная оплата в открытую смену.
  final String? overrideReason;
}
