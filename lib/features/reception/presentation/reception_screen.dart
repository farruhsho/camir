import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../../../core/utils/server_ack.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/utils/input_formatters.dart';
import '../../../core/widgets/async_value_widget.dart';
import '../../../core/widgets/confirm_dialog.dart';
import '../../../core/widgets/koz_widgets.dart';
import '../../../core/widgets/patient_search.dart';
import '../../auth/application/auth_controller.dart';
import '../../patients/data/patients_repository.dart';
import '../../patients/domain/patient.dart';
import '../../patients/presentation/birth_date_field.dart';
import '../../payments/data/payments_repository.dart';
import '../../staff/data/staff_repository.dart';
import '../../staff/domain/staff_member.dart';
import '../../payments/data/services_repository.dart';
import '../../payments/domain/payment.dart';
import '../../payments/domain/service_item.dart';
import '../../visits/data/visit_repository.dart';
import '../../cabinets/data/cabinets_repository.dart';
import '../../cabinets/domain/cabinet.dart';
import '../../visits/domain/visit.dart';
import '../../visits/presentation/visit_tile.dart';
import '../../../core/utils/error_reporter.dart';

/// Sentinel-значение выпадашки услуг: «своя услуга» (ввод названия + цены).
const String _kCustomService = '__custom__';

/// Регистратура «Цадмир» — единый гид приёма: **регистрация → оплата →
/// направление**.
///
/// Форма заводит пациента (дедуп по телефону через
/// [PatientsRepository.findAllByPhone]) и создаёт приём в статусе
/// `awaiting_payment` с выбранной услугой (из прайса [activeServicesProvider]
/// или своей). Список «Сегодня» ([todayVisitsProvider]) показывает приёмы со
/// статусом и действиями по стадии: «Оплатить» (инкассация прямо здесь +
/// [VisitRepository.markPaid]), затем «Направить: …» (переход на профильный
/// экран специалиста) и «Завершить» ([VisitRepository.markDone]).
class ReceptionScreen extends ConsumerStatefulWidget {
  const ReceptionScreen({super.key});

  @override
  ConsumerState<ReceptionScreen> createState() => _ReceptionScreenState();
}

class _ReceptionScreenState extends ConsumerState<ReceptionScreen> {
  final _formKey = GlobalKey<FormState>();
  final _lastName = TextEditingController();
  final _firstName = TextEditingController();
  final _middleName = TextEditingController();
  final _phone = TextEditingController();
  final _note = TextEditingController();

  /// Поля «своей услуги» (когда в выпадашке выбран [_kCustomService]).
  final _customServiceName = TextEditingController();
  final _customServicePrice = TextEditingController();

  final _firstNameFocus = FocusNode();
  final _middleNameFocus = FocusNode();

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

  /// id приёма, по которому сейчас выполняется действие (оплата/завершение).
  String? _busyId;

  /// Приёмы, платёж по которым ушёл в офлайн-очередь и сервером не подтверждён.
  ///
  /// Набор, а не один флаг: раньше один обрыв связи выключал оплату ДЛЯ ВСЕХ
  /// приёмов до перезапуска приложения. Идемпотентности у платежа нет, поэтому
  /// не дать нажать повторно — единственная надёжная защита от двойного
  /// списания, но распространять её на чужие приёмы незачем.
  ///
  /// Это подстраховка на время, пока экран открыт; настоящая защита —
  /// отметка приёма оплаченным, которая уходит в той же очереди.
  final Set<String> _queuedOffline = <String>{};

  /// Выбранный из картотеки пациент — режим «приём для уже зарегистрированного».
  /// `null` — обычный режим регистрации нового пациента (идентичность вводится
  /// вручную). Когда задан, поля ФИО/дата/телефон не монтируются, а идентичность
  /// берётся напрямую из выбранной карты.
  Patient? _existingPatient;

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
    ]) {
      c.dispose();
    }
    _firstNameFocus.dispose();
    _middleNameFocus.dispose();
    super.dispose();
  }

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
    final existing = _existingPatient;
    final formOk = _formKey.currentState!.validate();
    // Дата рождения — обязательна ТОЛЬКО при регистрации нового пациента; для
    // существующей карты идентичность (и дата) уже есть. Диапазон пикера
    // гарантирует реализм (не в будущем, возраст ~120), поэтому в новой ветке
    // проверяем лишь «выбрана ли она вообще».
    if (existing == null && _birthDate == null) {
      setState(() => _birthDateError = 'Укажите дату рождения');
    }
    if (!formOk || (existing == null && _birthDate == null)) return;

    final catalog =
        ref.read(activeServicesProvider).valueOrNull ?? const <ServiceItem>[];
    final (serviceId, serviceName, servicePrice) = _resolveService(catalog);
    if (serviceName == null || servicePrice == null) {
      setState(() => _error = 'Не удалось определить услугу');
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });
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
      await ref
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
          );

      ref.invalidate(todayVisitsProvider);
      if (mounted) {
        final wasExisting = existing != null;
        _resetForm();
        _snack(
          wasExisting
              ? 'Приём создан. Ожидает оплаты.'
              : 'Пациент зарегистрирован. Приём ожидает оплаты.',
        );
      }
    } catch (e) {
      if (mounted) setState(() => _error = friendlyError(e));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// Открывает поиск по картотеке и переводит форму в режим «приём для уже
  /// зарегистрированного пациента» (идентичность берётся из выбранной карты).
  Future<void> _pickExisting() async {
    final p = await pickPatient(context);
    if (p != null && mounted) {
      setState(() {
        _existingPatient = p;
        _error = null;
        _birthDateError = null;
      });
    }
  }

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

  /// Инкассация приёма: спрашивает способ оплаты, проводит платёж в кассу и
  /// переводит приём в `paid`. Обновляет список приёмов и дневную кассу.
  Future<void> _pay(Visit v) async {
    if (_busyId != null) return;
    final price = v.servicePrice ?? 0;
    if (price <= 0) {
      _snack('У приёма не указана цена услуги', error: true);
      return;
    }
    final choice = await _askPaymentMethod(v);
    if (choice == null || !mounted) return;

    setState(() => _busyId = v.id);
    try {
      await ref
          .read(paymentsRepositoryProvider)
          .create(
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
          );
      await ref.read(visitRepositoryProvider).markPaid(v.id);
      ref.invalidate(todayVisitsProvider);
      ref.invalidate(todayPaymentsProvider);
      if (mounted) {
        _snack('Оплата проведена');
        // После оплаты сразу ведём на профильный экран по направлению
        // (Анализы/Фиброскан) — ручной кнопки «Направить» больше нет. Для
        // направлений без экрана (консультация) остаёмся в регистратуре.
        final route = _routeForReferral(v.referral);
        if (route != null) context.go(route);
      }
    } on WriteNotConfirmed catch (e) {
      // Третий путь оплаты. В кассе и в задолженностях это предупреждение уже
      // показывается диалогом, а здесь оставалось всплывашкой — она уедет
      // раньше, чем кассир прочтёт главное: повторять НЕЛЬЗЯ, платёж уже в
      // очереди и уйдёт сам. Повторное нажатие спишет с пациента дважды.
      //
      // ПРИЁМ ВСЁ РАВНО ПОМЕЧАЕМ ОПЛАЧЕННЫМ. Платёж лёг в очередь и уйдёт
      // сам — значит и отметка приёма должна уйти следом (Firestore сохраняет
      // порядок записей одного клиента). Без этого приём навсегда оставался
      // бы «ждёт оплаты»: кассир после перезапуска увидел бы его в очереди на
      // оплату и списал бы с пациента ВТОРОЙ раз — ровно то, от чего
      // предупреждает диалог.
      //
      // Отметка идёт без ожидания подтверждения: ждать второй раз незачем,
      // связи по-прежнему нет, а запись уже в той же очереди.
      unawaited(
        ref
            .read(visitRepositoryProvider)
            .markPaid(v.id)
            .catchError(
              (Object err) => unawaited(
                reportError(
                  err,
                  module: 'reception',
                  operation: 'mark_paid_offline',
                ),
              ),
            ),
      );
      ref.invalidate(todayVisitsProvider);
      if (!mounted) return;
      // Блокируем ЭТОТ приём, а не кассу целиком: раньше один обрыв связи
      // выключал оплату для всех приёмов до перезапуска приложения.
      setState(() => _queuedOffline.add(v.id));
      await showDialog<void>(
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
      );
    } catch (e) {
      if (mounted) _snack(friendlyError(e), error: true);
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  /// Небольшой диалог выбора способа оплаты + подтверждения. Возвращает выбранный
  /// метод ([kPayMethods]) или `null` при отмене.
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
  Future<_PayChoice?> _askPaymentMethod(Visit v) {
    var method = kPayCash;
    // Предзаполняем врачом приёма, если он известен.
    String? performerId = (v.doctorId?.isNotEmpty ?? false) ? v.doctorId : null;
    final specialists =
        ref.read(specialistsProvider).valueOrNull ?? const <StaffMember>[];
    final sum = formatMoney((v.servicePrice ?? 0).toString());
    return showDialog<_PayChoice>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Оплата приёма'),
          content: Column(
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
              DropdownButtonFormField<String>(
                initialValue: method,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Способ оплаты',
                  isDense: true,
                ),
                items: [
                  for (final m in kPayMethods)
                    DropdownMenuItem(
                      value: m,
                      child: Text(kPayMethodLabels[m]!),
                    ),
                ],
                onChanged: (x) => setLocal(() => method = x ?? kPayCash),
              ),
              if (ref.read(specialistsProvider).hasError)
                const Padding(
                  padding: EdgeInsets.only(top: 12),
                  child: Text(
                    'Список специалистов не загрузился — исполнитель записан '
                    'не будет.',
                    style: TextStyle(fontSize: 12, color: AppColors.red),
                  ),
                ),
              if (specialists.isNotEmpty) ...[
                const SizedBox(height: 12),
                DropdownButtonFormField<String?>(
                  initialValue: performerId,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Кто оказал услугу',
                    helperText: 'Нужно для выработки и процента специалиста',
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
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(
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
                ),
              ),
              child: Text('Оплатить · $sum'),
            ),
          ],
        ),
      ),
    );
  }

  /// Завершает приём (`paid` → `done`).
  /// Вызвать пациента: выбрать кабинет и зажечь номер на табло.
  Future<void> _callToCabinet(Visit v) async {
    final cabinet = await showDialog<Cabinet>(
      context: context,
      builder: (_) => const _CabinetPicker(),
    );
    if (cabinet == null || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(cabinetsRepositoryProvider).call(v, cabinet);
      messenger.showSnackBar(
        SnackBar(content: Text('№ ${v.queueNumber} → ${cabinet.name}')),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(friendlyError(e)),
          backgroundColor: AppColors.red,
        ),
      );
    }
  }

  Future<void> _markDone(String id) async {
    if (_busyId != null) return;
    setState(() => _busyId = id);
    try {
      await ref.read(visitRepositoryProvider).markDone(id);
      ref.invalidate(todayVisitsProvider);
    } catch (e) {
      if (mounted) _snack(friendlyError(e), error: true);
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  /// Закрывает приём отменой или неявкой (только до оплаты).
  ///
  /// Для отмены обязательна причина — иначе «отмена» становится способом тихо
  /// убрать приём из отчётности; причина уходит в аудит вместе со статусом.
  Future<void> _closeVisit(Visit v, {required String status}) async {
    if (_busyId != null) return;
    final isCancel = status == kVisitCancelled;
    String? reason;
    if (isCancel) {
      reason = await showDialog<String>(
        context: context,
        builder: (_) => const _CancelVisitDialog(),
      );
      if (reason == null) return;
    } else {
      final ok = await confirmDialog(
        context,
        title: 'Отметить неявку?',
        message:
            'Приём №${v.queueNumber} · ${v.patientName} будет закрыт как '
            '«Не явился». Отменить это действие нельзя.',
        confirmLabel: 'Отметить неявку',
      );
      if (!ok) return;
    }
    if (!mounted) return;
    setState(() => _busyId = v.id);
    try {
      await ref
          .read(visitRepositoryProvider)
          .close(v, status: status, reason: reason);
      ref.invalidate(todayVisitsProvider);
      if (mounted) {
        _snack(isCancel ? 'Приём отменён' : 'Отмечена неявка');
      }
    } catch (e) {
      if (mounted) _snack(friendlyError(e), error: true);
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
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
    // Оплата приёма — это платёж И перевод приёма в «оплачен». Проверять
    // только payments.create значило бы показать кнопку тому, у кого вторая
    // половина операции упадёт на правилах уже после списания денег.
    final canPay =
        (user?.can('payments.create') ?? false) &&
        (user?.can('visits.update') ?? false);
    // Закрыть, отменить, отметить неявку, позвать в кабинет — правки приёма,
    // а не заведение нового. Раньше все они висели на visits.create, и кассир
    // не мог закрыть приём, который сам же оплатил.
    final canUpdate = user?.can('visits.update') ?? false;
    final queue = ref.watch(todayVisitsProvider);
    final wide = MediaQuery.sizeOf(context).width >= 1000;

    final form = _formCard(canCreate);
    final list = _queueCard(
      queue,
      canCreate: canCreate,
      canPay: canPay,
      canUpdate: canUpdate,
    );

    return Scaffold(
      backgroundColor: AppColors.bg,
      appBar: AppBar(title: const Text('Регистратура')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: wide
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 3, child: form),
                    const SizedBox(width: 16),
                    Expanded(flex: 2, child: list),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [form, const SizedBox(height: 16), list],
                ),
        ),
      ),
    );
  }

  Widget _formCard(bool canCreate) {
    final existing = _existingPatient;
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
                    onPressed: canCreate ? _pickExisting : null,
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
                  DropdownMenuItem(value: e.key, child: Text(e.value)),
              ],
              onChanged: (v) => setState(() => _referral = v),
              validator: (v) => v == null ? 'Выберите направление' : null,
            ),
            const SizedBox(height: 12),
            _serviceSelector(),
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
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: const TextStyle(color: AppColors.red)),
            ],
            if (!canCreate) ...[
              const SizedBox(height: 12),
              const Text(
                'Недостаточно прав для регистрации пациентов.',
                style: TextStyle(color: AppColors.muted, fontSize: 12.5),
              ),
            ],
            const SizedBox(height: 16),
            GradientButton(
              label: existing == null
                  ? 'Зарегистрировать'
                  : 'Зарегистрировать приём',
              icon: Icons.save_outlined,
              loading: _saving,
              onPressed: (canCreate && !_saving) ? _save : null,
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
            onPressed: () => setState(() => _existingPatient = null),
          ),
        ],
      ),
    );
  }

  /// Выпадашка услуги (прайс + «своя услуга»). Услуга, за которую платит
  /// пациент. При выборе своей услуги показывает поля названия и цены.
  Widget _serviceSelector() {
    final services = ref.watch(activeServicesProvider);
    return AsyncValueWidget<List<ServiceItem>>(
      value: services,
      onRetry: () => ref.invalidate(activeServicesProvider),
      builder: (catalog) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DropdownButtonFormField<String>(
              key: ValueKey('service_$_formGen'),
              initialValue: _serviceId,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Услуга (оплата)',
                isDense: true,
              ),
              items: [
                for (final s in catalog)
                  DropdownMenuItem(
                    value: s.id,
                    child: Text(
                      '${s.name} · ${formatMoney(s.price.toString())}',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                const DropdownMenuItem(
                  value: _kCustomService,
                  child: Text('+ Своя услуга'),
                ),
              ],
              onChanged: (v) => setState(() => _serviceId = v),
              validator: (v) => v == null ? 'Выберите услугу' : null,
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

  Widget _queueCard(
    AsyncValue<List<Visit>> queue, {
    required bool canCreate,
    required bool canPay,
    required bool canUpdate,
  }) {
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
              return Column(
                children: [
                  for (final v in items)
                    VisitTile(
                      visit: v,
                      busy: _busyId == v.id,
                      onPay:
                          (v.isAwaitingPayment &&
                              canPay &&
                              !_queuedOffline.contains(v.id))
                          ? () => _pay(v)
                          : null,
                      // Кнопки «Направить» больше нет: после оплаты переход
                      // на профильный экран выполняется автоматически (см. _pay).
                      onRoute: null,
                      onDone: (v.isPaid && canUpdate)
                          ? () => _markDone(v.id)
                          : null,
                      onCancel: (v.canCancel && canUpdate)
                          ? () => _closeVisit(v, status: kVisitCancelled)
                          : null,
                      onNoShow: (v.canCancel && canUpdate)
                          ? () => _closeVisit(v, status: kVisitNoShow)
                          : null,
                      onCall: canUpdate ? () => _callToCabinet(v) : null,
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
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
  });

  final String method;

  /// `null` — специалист не выбран. Касса из-за этого не останавливается, но
  /// выручка попадёт в строку «без исполнителя» на экране «Выработка».
  final String? performerId;
  final String? performerName;
}
