import 'package:cadmir/features/payments/domain/service_item.dart';
import 'package:cadmir/features/referrals/domain/referral_kind.dart';
import 'package:cadmir/features/referrals/presentation/direction_dialogs.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Смена вида услуги снимает связь с видами анализов ДАЖЕ когда справочник
/// видов не прочитался (интеграция фазы 3).
///
/// Раньше при непрочитанном справочнике диалог не трогал связь вовсе: услуга
/// «Биохимия», переведённая в «Консультацию», сохраняла `analysis_type_ids`,
/// и регистрация «консультации» создавала назначения в лабораторию
/// (`planVisitLabOrders` по связи вид не смотрит).
void main() {
  Future<ServiceDraft?> saveAfterKind(
    WidgetTester tester, {
    required ServiceLabLinkSource link,
    required String toKindLabel,
  }) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    ServiceDraft? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showServiceDialog(
                context,
                existing: const ServiceItem(
                  id: 's1',
                  name: 'Биохимия',
                  price: 500,
                  kind: kServiceKindAnalysis,
                  analysisTypeIds: <String>['t-alt', 't-ast'],
                ),
                kinds: const <ReferralKind>[],
                labLink: link,
                onSave: (d) async => saved = d,
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Анализ').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text(toKindLabel).last);
    await tester.pumpAndSettle();
    // Диалог говорит заранее, что связь будет снята.
    expect(find.byKey(const Key('service-lab-link-kind-note')), findsOneWidget);
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    return saved;
  }

  testWidgets('справочник не прочитан — смена вида всё равно снимает связь', (
    tester,
  ) async {
    final d = await saveAfterKind(
      tester,
      link: const ServiceLabLinkSource.unavailable('справочник не загрузился.'),
      toKindLabel: 'Консультация',
    );
    expect(d, isNotNull);
    expect(d!.kind, kServiceKindConsultation);
    expect(d.analysisTypeIds, isEmpty);
    expect(d.analysisTypeIds, isNotNull);
  });

  testWidgets('справочник прочитан — так же', (tester) async {
    final d = await saveAfterKind(
      tester,
      link: const ServiceLabLinkSource.loaded([]),
      toKindLabel: 'Процедура',
    );
    expect(d!.analysisTypeIds, isEmpty);
    expect(d.analysisTypeIds, isNotNull);
  });
}
