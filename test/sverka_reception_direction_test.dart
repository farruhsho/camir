// Сверка 09.12.2026, §3: регистратор печатает «Направление в лабораторию»
// со своего рабочего места (плитка посещения в очереди Регистратуры) — тем
// же листом и тем же чтением назначений, что вкладка «Лаборатория → Взятие».
import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/pdf/pdf_brand.dart';
import 'package:cadmir/features/auth/domain/auth_user.dart';
import 'package:cadmir/features/lab_work/domain/lab_queue.dart';
import 'package:cadmir/features/lab_work/presentation/lab_direction_pdf.dart';
import 'package:cadmir/features/lab_work/presentation/lab_direction_print.dart';
import 'package:cadmir/features/orders/data/orders_repository.dart';
import 'package:cadmir/features/orders/domain/lab_order.dart';
import 'package:cadmir/features/orders/presentation/reception_lab_orders.dart';
import 'package:cadmir/features/orders/presentation/specimen_label_pdf.dart';
import 'package:cadmir/features/orders/presentation/specimen_style.dart';
import 'package:cadmir/features/visits/domain/visit.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'r8_reception_fakes.dart';

/// Права роли «Регистратор» (role_catalog.dart): без кассы и без журнала.
const _registrar = AuthUser(
  id: 'u-reg',
  email: 'reg@test.kg',
  fullName: 'Регистратор Тестовый',
  permissions: <String>[
    'patients.read',
    'patients.create',
    'patients.update',
    'visits.create',
    'visits.read',
    'visits.update',
    'services.read',
    'orders.read',
    'orders.write',
    'attachments.read',
    'attachments.write',
  ],
);

const _style = SpecimenLabelStyle(
  prefix: 'TST-',
  studyNumbers: true,
  shortCode: 'TST',
);

LabOrder _order(
  String id,
  String name, {
  String visitId = 'v-paid',
  String status = kOrderOrdered,
}) => LabOrder(
  id: id,
  patientId: 'p1',
  patientName: 'Тестов Тест',
  mrn: '000123',
  visitId: visitId,
  kind: kOrderKindAnalysis,
  analysisTypeId: 't-$name',
  analysisTypeName: name,
  status: status,
  day: '2026-12-09',
);

Visit _visit(String id, String status) => Visit(
  id: id,
  patientId: 'p1',
  mrn: '000123',
  patientName: 'Тестов Тест',
  birthYear: 1990,
  status: status,
  queueNumber: 1,
  day: '2026-12-09',
);

/// Назначения посещения из «базы»: `listForVisit` — то же чтение, что у
/// «Взятия». [fail] — чтение отказало.
class _FakeOrders implements OrdersRepository {
  _FakeOrders(this.all, {this.fail = false});
  final List<LabOrder> all;
  final bool fail;
  final List<String> asked = <String>[];

  @override
  Future<List<LabOrder>> listForVisit(String visitId) async {
    asked.add(visitId);
    if (fail) throw StateError('нет сети');
    return [
      for (final o in all)
        if (o.visitId == visitId) o,
    ];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Printed {
  _Printed(this.group, this.style, this.note);
  final LabVisitGroup group;
  final SpecimenLabelStyle style;
  final String? note;
}

void main() {
  group('решения: когда и что печатать', () {
    test('только оплаченное / завершённое; без «Кассы» — любое живое', () {
      expect(
        receptionCanPrintDirection(_visit('v', kVisitPaid), paymentsOn: true),
        isTrue,
      );
      expect(
        receptionCanPrintDirection(_visit('v', kVisitDone), paymentsOn: true),
        isTrue,
      );
      expect(
        receptionCanPrintDirection(
          _visit('v', kVisitAwaitingPayment),
          paymentsOn: true,
        ),
        isFalse,
      );
      expect(
        receptionCanPrintDirection(
          _visit('v', kVisitAwaitingPayment),
          paymentsOn: false,
        ),
        isTrue,
      );
      for (final s in [kVisitCancelled, kVisitNoShow]) {
        expect(
          receptionCanPrintDirection(_visit('v', s), paymentsOn: false),
          isFalse,
        );
      }
    });

    test('группа — назначения этого посещения; все отменены — печатать '
        'нечего', () {
      final v = _visit('v-paid', kVisitPaid);
      expect(receptionDirectionGroup(v, null), isNull);
      expect(receptionDirectionGroup(v, const <LabOrder>[]), isNull);
      expect(
        receptionDirectionGroup(v, [
          _order('o1', 'ОАК', status: kOrderCancelled),
        ]),
        isNull,
      );
      final g = receptionDirectionGroup(v, [
        _order('o1', 'ОАК'),
        _order('o2', 'АЛТ', status: kOrderCancelled),
        _order('x', 'Чужое', visitId: 'v-other'),
      ])!;
      expect(g.visitId, 'v-paid');
      expect(g.orders.map((o) => o.id), ['o1', 'o2']);
    });

    test('сбой чтения назначений — лист «неполное», а не отказ', () async {
      final g = receptionDirectionGroup(_visit('v-paid', kVisitPaid), [
        _order('o1', 'ОАК'),
      ])!;
      final c = await loadLabDirectionContent(
        _FakeOrders(const <LabOrder>[], fail: true),
        g,
        source: LabDirectionSource.reception,
      );
      // Из Регистратуры — честно: назначения, известные Регистратуре, а не
      // «со взятым материалом» (так пишет только «Взятие»).
      expect(
        c.note,
        'Направление неполное: прочие назначения этого посещения не '
        'прочитаны. Здесь — только назначения, известные Регистратуре (1).',
      );
      expect(
        labDirectionContent(g, null).note,
        'Направление неполное: прочие назначения этого посещения не '
        'прочитаны. Здесь — только анализы со взятым материалом (1).',
      );
      expect(c.group.orders.map((o) => o.id), ['o1']);
    });
  });

  group('Регистратура: «Печать направления» на плитке', () {
    setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));
    useClinicScope();

    final today = <String, List<LabOrder>>{
      'v-paid': [_order('o1', 'ОАК'), _order('o2', 'АЛТ')],
      'v-wait': [_order('o3', 'ОАК', visitId: 'v-wait')],
    };
    // В базе у оплаченного посещения есть ещё отменённое назначение: лист
    // обязан его перечислить, как во «Взятии».
    final db = _FakeOrders([
      ...today['v-paid']!,
      _order('o4', 'Билирубин', status: kOrderCancelled),
      ...today['v-wait']!,
    ]);

    Widget app({
      required Set<String> modules,
      required List<_Printed> printed,
      SpecimenLabelStyle? style = _style,
      _FakeOrders? orders,
    }) => receptionApp(
      user: _registrar,
      clinic: testClinic(modules: modules),
      visits: FakeVisits(),
      payments: FakePayments(),
      queue: [
        _visit('v-paid', kVisitPaid),
        _visit('v-wait', kVisitAwaitingPayment),
      ],
      extraOverrides: <Override>[
        todayLabOrdersByVisitProvider.overrideWith(
          (ref) => Stream<Map<String, List<LabOrder>>>.value(today),
        ),
        ordersRepositoryProvider.overrideWithValue(orders ?? db),
        specimenStyleProvider.overrideWithValue(style),
        labDirectionPrinterProvider.overrideWithValue(({
          required PdfBrand brand,
          required LabVisitGroup group,
          required SpecimenLabelStyle style,
          String? note,
        }) async {
          printed.add(_Printed(group, style, note));
        }),
      ],
    );

    testWidgets('клиника с «Лабораторным процессом»: кнопка у оплаченного, '
        'лист — все назначения посещения', (tester) async {
      wide(tester);
      final printed = <_Printed>[];
      await tester.pumpWidget(
        app(modules: kAllModules.toSet(), printed: printed),
      );
      await tester.pumpAndSettle();

      final btn = find.byKey(const Key('reception-direction-v-paid'));
      expect(btn, findsOneWidget);
      // Не оплачено — материал не возьмут, направления нет.
      expect(find.byKey(const Key('reception-direction-v-wait')), findsNothing);

      await tester.ensureVisible(btn);
      await tester.tap(btn);
      await tester.pumpAndSettle();

      final p = printed.single;
      expect(p.style, same(_style));
      expect(p.note, isNull);
      expect(p.group.visitId, 'v-paid');
      expect(p.group.orders.map((o) => o.id), ['o1', 'o2', 'o4']);
      final rows = labDirectionRows(p.group, p.style);
      expect(rows.last.status, startsWith('Отменено'));
    });

    testWidgets('стиль номеров ещё не известен — словами, ничего не '
        'напечатано', (tester) async {
      wide(tester);
      final printed = <_Printed>[];
      await tester.pumpWidget(
        app(modules: kAllModules.toSet(), printed: printed, style: null),
      );
      await tester.pumpAndSettle();
      final btn = find.byKey(const Key('reception-direction-v-paid'));
      await tester.ensureVisible(btn);
      await tester.tap(btn);
      await tester.pump();
      expect(printed, isEmpty);
      expect(find.text(kSpecimenStyleUnknownText), findsOneWidget);
    });

    testWidgets('«Цадмир» без «Лабораторного процесса»: кнопки нет, '
        'назначения не читаются', (tester) async {
      wide(tester);
      final printed = <_Printed>[];
      final orders = _FakeOrders(const <LabOrder>[]);
      await tester.pumpWidget(
        app(
          modules: kAllModules.toSet()
            ..remove(kModLabWorkflow)
            ..remove(kModLabReception),
          printed: printed,
          orders: orders,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Печать направления'), findsNothing);
      expect(orders.asked, isEmpty);
    });
  });
}
