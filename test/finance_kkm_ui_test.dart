import 'package:cadmir/core/utils/date_range.dart';
import 'package:cadmir/core/utils/period_presets.dart';
import 'package:cadmir/features/auth/application/auth_controller.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/clinics/data/clinics_repository.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/finance/application/finance_providers.dart';
import 'package:cadmir/features/finance/application/kkm_providers.dart';
import 'package:cadmir/features/finance/data/kkm_repository.dart';
import 'package:cadmir/features/finance/domain/kkm_shift.dart';
import 'package:cadmir/features/finance/domain/payment_refund.dart';
import 'package:cadmir/features/finance/presentation/finance_states.dart';
import 'package:cadmir/features/finance/presentation/kkm/kkm_screen.dart';
import 'package:cadmir/features/finance/presentation/kkm/kkm_widgets.dart';
import 'package:cadmir/features/payments/domain/payment.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Экран ККМ без Firebase: список смен и сверка подменены, репозиторий —
/// подделка, которая запоминает вызовы. Проверяется то, что видит и делает
/// кассир: текущая смена с живой сверкой, чеки без номера, закрытие с
/// обязательным Z-отчётом, история со сверкой, права.

class _FakeAuth extends AuthController {
  _FakeAuth(this.user);

  final AuthUser user;

  @override
  AuthState build() => AuthState(AuthStatus.authenticated, user);
}

class _FakeKkm implements KkmRepository {
  final closes = <(String, String, KkmZTotals)>[];
  final refundAttaches = <(String, String)>[];
  int opens = 0;

  @override
  Future<void> attachRefundFiscalNumber(String refundId, String number) async {
    refundAttaches.add((refundId, number.trim()));
  }

  @override
  Future<void> close(
    KkmShift shift, {
    required String zNumber,
    required KkmZTotals totals,
    String? note,
  }) async {
    closes.add((shift.id, zNumber, totals));
  }

  @override
  Future<KkmShift> open({String? note}) async {
    opens++;
    return const KkmShift(id: 'new', status: kKkmOpen);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _cashier = AuthUser(
  id: 'u1',
  email: 'c@c.kg',
  fullName: 'Кассир',
  permissions: <String>['payments.read', 'payments.create', 'kkm.manage'],
);

const _viewer = AuthUser(
  id: 'u2',
  email: 'v@c.kg',
  fullName: 'Наблюдатель',
  permissions: <String>['payments.read'],
);

final DateTime _now = DateTime.now();
final KkmShift _open = KkmShift(
  id: 'k1',
  status: kKkmOpen,
  openedAt: _now.subtract(const Duration(hours: 2)),
);
final KkmShift _closed = KkmShift(
  id: 'k0',
  status: kKkmClosed,
  openedAt: DateTime(2026, 11, 20, 8),
  closedAt: DateTime(2026, 11, 20, 20),
  zNumber: 'Z-12',
  zTotals: const KkmZTotals(cash: 1000, card: 500, refunds: 0),
);

Payment _pay(String id, num total, String method, DateTime at, {String? f}) =>
    Payment(
      id: id,
      patientName: 'Пациент $id',
      items: const <PaymentItem>[],
      total: total,
      method: method,
      status: kPayPaid,
      day: DateRange.iso(at),
      createdAt: at,
      fiscalNumber: f,
    );

final List<Payment> _payments = <Payment>[
  // Открытая смена: наличные без номера чека и карта с номером.
  _pay('a', 1000, kPayCash, _now.subtract(const Duration(hours: 1))),
  _pay(
    'b',
    700,
    kPayCard,
    _now.subtract(const Duration(minutes: 30)),
    f: 'F-1',
  ),
  // Закрытая смена: по системе наличных 1200, по Z-отчёту 1000.
  _pay('c', 1200, kPayCash, DateTime(2026, 11, 20, 10), f: 'F-2'),
  _pay('d', 500, kPayCard, DateTime(2026, 11, 20, 11), f: 'F-3'),
];

/// Частичный возврат наличными в окне открытой смены — без номера чека.
final PaymentRefund _refundNoNumber = PaymentRefund(
  id: 'rf-1',
  paymentId: 'a',
  amount: 300,
  amounts: const MethodAmounts(cash: 300),
  reason: 'Часть курса не оказана',
  refundDay: DateRange.iso(_now),
  createdAt: _now.subtract(const Duration(minutes: 10)),
);

Widget _app(
  AuthUser user, {
  List<KkmShift>? shifts,
  bool embedded = false,
  _FakeKkm? repo,
  DateRange? period,
  List<PaymentRefund> refunds = const <PaymentRefund>[],
  Set<String>? fiscalizedRefundIds = const <String>{},
  bool allClinics = false,
  Clinic? clinic,
}) {
  final list = shifts ?? <KkmShift>[_open, _closed];
  return ProviderScope(
    overrides: [
      if (allClinics) ...[
        financeAllClinicsProvider.overrideWith((ref) => true),
        currentClinicProvider.overrideWith(
          (ref) => Stream<Clinic?>.value(clinic),
        ),
      ],
      authControllerProvider.overrideWith(() => _FakeAuth(user)),
      kkmRepositoryProvider.overrideWithValue(repo ?? _FakeKkm()),
      kkmShiftsProvider.overrideWith(
        (ref) async => KkmShiftList(items: List<KkmShift>.of(list)),
      ),
      kkmCheckProvider.overrideWith((ref, id) async {
        final s = list.firstWhere((x) => x.id == id);
        return KkmCheck(
          shift: s,
          reconciliation: KkmReconciliation.compute(
            shift: s,
            payments: _payments,
            refunds: refunds,
            fiscalizedRefundIds: fiscalizedRefundIds,
          ),
        );
      }),
      if (period != null)
        financePeriodProvider.overrideWith(
          (ref) => PeriodSelection.custom(period),
        ),
    ],
    child: MaterialApp(
      home: embedded
          ? const Scaffold(body: KkmScreen(embedded: true))
          : const KkmScreen(),
    ),
  );
}

void _size(WidgetTester tester, Size s) {
  tester.view.physicalSize = s;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

Future<void> _scrollTo(WidgetTester tester, Finder f) async {
  await tester.scrollUntilVisible(
    f,
    300,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
}

void main() {
  for (final size in <Size>[const Size(375, 812), const Size(1300, 900)]) {
    testWidgets('текущая смена, живая сверка и история — '
        '${size.width.toInt()} px', (tester) async {
      _size(tester, size);
      await tester.pumpWidget(_app(_cashier));
      await tester.pumpAndSettle();

      expect(find.text('ККМ — фискальные смены'), findsOneWidget);
      expect(find.textContaining('отдельна от смены кассы'), findsOneWidget);
      expect(find.textContaining('Открыта '), findsOneWidget);
      // По системе с открытия: наличные 1000, карта 700 — Z ещё не введён.
      expect(find.textContaining(financeMoney(1000)), findsWidgets);
      expect(find.textContaining(financeMoney(700)), findsWidgets);
      expect(find.text('Z не введён'), findsNWidgets(3));
      expect(
        find.text('Платежи без номера чека ККМ: 1 на ${financeMoney(1000)}'),
        findsOneWidget,
      );
      expect(find.text('Привязать номер'), findsOneWidget);
      expect(find.text('Закрыть с Z-отчётом'), findsOneWidget);
      await _scrollTo(tester, find.text('Z-отчёт № Z-12'));
      expect(find.text('Z-отчёт № Z-12'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('сверка закрытой смены — расхождение подсвечено и названо', (
    tester,
  ) async {
    _size(tester, const Size(1300, 900));
    await tester.pumpWidget(_app(_cashier));
    await tester.pumpAndSettle();
    await _scrollTo(tester, find.text('Сверка'));
    await tester.tap(find.text('Сверка'));
    await tester.pumpAndSettle();
    expect(find.text('Сверка смены ККМ'), findsOneWidget);
    expect(
      find.text('Есть расхождения с Z-отчётом: наличные.'),
      findsOneWidget,
    );
    // Z − система: 1000 − 1200.
    expect(find.text(financeMoneySigned(-200)), findsOneWidget);
    expect(find.text('сходится'), findsNWidgets(2));
  });

  testWidgets('закрытие: все поля Z-отчёта обязательны, пустое — не ноль', (
    tester,
  ) async {
    _size(tester, const Size(1300, 900));
    final repo = _FakeKkm();
    await tester.pumpWidget(_app(_cashier, repo: repo));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Закрыть с Z-отчётом'));
    await tester.pumpAndSettle();

    Finder field(String label) => find.widgetWithText(TextField, label);
    await tester.tap(find.text('Закрыть смену'));
    await tester.pumpAndSettle();
    expect(find.text('Введите номер Z-отчёта.'), findsOneWidget);

    await tester.enterText(field('Номер Z-отчёта'), 'Z-13');
    await tester.enterText(field('Наличные'), '900');
    await tester.pumpAndSettle();
    // Расхождение видно ДО закрытия: по системе 1000, введено 900.
    expect(
      find.textContaining('расхождение ${financeMoneySigned(-100)}'),
      findsOneWidget,
    );
    await tester.tap(find.text('Закрыть смену'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Введите все три итога'), findsOneWidget);
    expect(repo.closes, isEmpty);

    await tester.enterText(field('Карта'), '700');
    await tester.enterText(field('Возвраты (наличные и карта)'), '0');
    await tester.tap(find.text('Закрыть смену'));
    await tester.pumpAndSettle();
    expect(repo.closes, hasLength(1));
    final (id, z, totals) = repo.closes.single;
    expect(id, 'k1');
    expect(z, 'Z-13');
    expect(
      <num?>[totals.cash, totals.card, totals.refunds],
      <num>[900, 700, 0],
    );
    expect(find.text('Закрыть фискальную смену'), findsNothing);
    expect(
      find.text('Фискальная смена закрыта. Проверьте сверку.'),
      findsOneWidget,
    );
  });

  testWidgets('чек без номера — окно привязки номера', (tester) async {
    _size(tester, const Size(1300, 900));
    await tester.pumpWidget(_app(_cashier));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Привязать номер'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, 'Номер чека ККМ'), findsOneWidget);
    await tester.tap(find.text('Позже'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, 'Номер чека ККМ'), findsNothing);
  });

  testWidgets('без kkm.manage — только просмотр', (tester) async {
    _size(tester, const Size(1300, 900));
    await tester.pumpWidget(_app(_viewer));
    await tester.pumpAndSettle();
    expect(find.textContaining('Открыта '), findsOneWidget);
    expect(find.text('Закрыть с Z-отчётом'), findsNothing);
    expect(find.text('Привязать номер'), findsNothing);

    // Новый ключ — новая область провайдеров: другой список смен.
    await tester.pumpWidget(
      KeyedSubtree(
        key: UniqueKey(),
        child: _app(_viewer, shifts: <KkmShift>[_closed]),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Фискальная смена не открыта'), findsOneWidget);
    expect(find.text('Открыть фискальную смену'), findsNothing);
  });

  testWidgets('открытие смены — с подтверждением', (tester) async {
    _size(tester, const Size(1300, 900));
    final repo = _FakeKkm();
    await tester.pumpWidget(
      _app(_cashier, shifts: <KkmShift>[_closed], repo: repo),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Открыть фискальную смену'));
    await tester.pumpAndSettle();
    expect(find.text('Открыть фискальную смену?'), findsOneWidget);
    expect(repo.opens, 0);
    await tester.tap(find.text('Открыть'));
    await tester.pumpAndSettle();
    expect(repo.opens, 1);
    expect(find.text('Фискальная смена открыта'), findsOneWidget);
  });

  testWidgets('вкладка в «Финансах»: история — за общий период', (
    tester,
  ) async {
    _size(tester, const Size(1300, 900));
    final period = DateRange(DateTime(2026, 12, 1), DateTime(2026, 12, 2));
    await tester.pumpWidget(_app(_cashier, embedded: true, period: period));
    await tester.pumpAndSettle();
    // Без своего AppBar.
    expect(find.text('ККМ — фискальные смены'), findsNothing);
    await _scrollTo(tester, find.byType(Chip));
    expect(
      find.text('Произвольный: ${periodLabel(period, bare: true)}'),
      findsOneWidget,
    );
    // Смена 20.11 в период 01–02.12 не попадает — и это сказано словами.
    expect(find.text('Z-отчёт № Z-12'), findsNothing);
    expect(
      find.text('За период закрытых фискальных смен нет.'),
      findsOneWidget,
    );

    // Выбор периода здесь же меняет общий период «Финансов».
    await tester.tap(find.byType(Chip));
    await tester.pumpAndSettle();
    final item = find.widgetWithText(
      CheckedPopupMenuItem<PeriodPreset>,
      'Этот год',
    );
    await tester.ensureVisible(item);
    await tester.pumpAndSettle();
    await tester.tap(item);
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(KkmScreen)),
    );
    final now = container.read(financePeriodProvider);
    expect(now.preset, PeriodPreset.thisYear);
    final inYear = now.range.containsIso('2026-11-20');
    expect(find.text('Z-отчёт № Z-12'), inYear ? findsOneWidget : findsNothing);
  });

  test('длительность смены и текст расхождения', () {
    expect(kkmDuration(const Duration(hours: 5, minutes: 20)), '5 ч 20 мин');
    expect(kkmDuration(const Duration(days: 2, hours: 3)), '2 дн 3 ч');
    expect(kkmDiffText(null, zEntered: false), 'Z не введён');
    expect(kkmDiffText(0.001, zEntered: true), 'сходится');
    expect(kkmDiffText(-200, zEntered: true), financeMoneySigned(-200));
    expect(parseKkmAmount(' '), isNull);
    expect(parseKkmAmount('1 200,5'), 1200.5);
  });

  // U7. Владелец платформы выбрал в «Финансах» «Все клиники»: обзор и отчёты
  // считают по всем, а ККМ — по клинике сессии. Раньше вкладка молча
  // показывала одну клинику.
  testWidgets('«Все клиники»: плашка — ККМ только одной клиники', (
    tester,
  ) async {
    _size(tester, const Size(375, 812));
    await tester.pumpWidget(
      _app(
        _cashier,
        embedded: true,
        allClinics: true,
        clinic: const Clinic(
          id: 'c1',
          name: 'Цадмир Бишкек',
          type: 'hepatology',
          subtitle: '',
          modules: <String>{},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.textContaining('ККМ — только клиника «Цадмир Бишкек»'),
      findsOneWidget,
    );
    expect(find.textContaining('переключитесь на неё'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Название клиники не загрузилось — не выдумываем его.
    await tester.pumpWidget(
      KeyedSubtree(
        key: UniqueKey(),
        child: _app(_cashier, embedded: true, allClinics: true),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.textContaining('ККМ — только текущая клиника сессии'),
      findsOneWidget,
    );

    // Обычный режим — плашки нет.
    await tester.pumpWidget(
      KeyedSubtree(key: UniqueKey(), child: _app(_cashier, embedded: true)),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('ККМ — только'), findsNothing);
  });

  // K3. Возврат без номера чека — в сверке, с привязкой номера.
  testWidgets('возврат без номера чека — список и привязка номера', (
    tester,
  ) async {
    _size(tester, const Size(1300, 900));
    final repo = _FakeKkm();
    await tester.pumpWidget(
      _app(_cashier, repo: repo, refunds: <PaymentRefund>[_refundNoNumber]),
    );
    await tester.pumpAndSettle();
    expect(
      find.text('Возвраты без номера чека ККМ: 1 на ${financeMoney(300)}'),
      findsOneWidget,
    );
    expect(
      find.text('Возврат ${financeMoney(300)} · наличные'),
      findsOneWidget,
    );
    // Две кнопки: платёж без чека и возврат без чека.
    expect(find.text('Привязать номер'), findsNWidgets(2));
    await tester.tap(find.text('Привязать номер').last);
    await tester.pumpAndSettle();
    expect(find.text('Номер чека возврата'), findsWidgets);

    // Пустой номер — не номер.
    await tester.tap(find.text('Привязать'));
    await tester.pumpAndSettle();
    expect(
      find.text('Введите номер чека возврата с ленты ККМ.'),
      findsOneWidget,
    );
    expect(repo.refundAttaches, isEmpty);

    await tester.enterText(
      find.widgetWithText(TextField, 'Номер чека возврата'),
      ' В-15 ',
    );
    await tester.tap(find.text('Привязать'));
    await tester.pumpAndSettle();
    expect(repo.refundAttaches, <(String, String)>[('rf-1', 'В-15')]);
    expect(find.text('Номер чека возврата привязан'), findsOneWidget);
  });

  testWidgets('номера возвратов не проверены — сказано словами', (
    tester,
  ) async {
    _size(tester, const Size(1300, 900));
    await tester.pumpWidget(
      _app(
        _cashier,
        refunds: <PaymentRefund>[_refundNoNumber],
        fiscalizedRefundIds: null,
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Номера чеков возвратов в окне смены не проверены'),
      findsOneWidget,
    );
    expect(find.textContaining('Возвраты без номера чека ККМ:'), findsNothing);
  });

  testWidgets('без права ККМ и кассы номер возврата не привязать', (
    tester,
  ) async {
    _size(tester, const Size(1300, 900));
    await tester.pumpWidget(
      _app(_viewer, refunds: <PaymentRefund>[_refundNoNumber]),
    );
    await tester.pumpAndSettle();
    expect(
      find.text('Возвраты без номера чека ККМ: 1 на ${financeMoney(300)}'),
      findsOneWidget,
    );
    expect(find.text('Привязать номер'), findsNothing);
  });
}
