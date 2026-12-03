// Фаза 2 «Ибн Сина», интеграция: дефекты, найденные перекрёстной проверкой
// групп R/T/A/E, — каждый закреплён здесь тестом, который краснел до
// исправления (проверено поломкой).
//
// Правило проекта — «отсутствие данных — не ноль» и «не придумывать нормы»:
// флаг и норма значения — только из утверждённой версии; где оценивать не по
// чему, это сказано словами; живая клиника «Цадмир» (без модуля
// lab_workflow) читается и печатается как раньше.

import 'dart:io';

import 'package:cadmir/core/auth/clinic_types.dart';
import 'package:cadmir/core/auth/role_catalog.dart';
import 'package:cadmir/features/analyses/domain/analysis_record.dart';
import 'package:cadmir/features/analyses/domain/analysis_result_view.dart';
import 'package:cadmir/features/analyses/domain/analysis_value.dart';
import 'package:cadmir/features/analyses/domain/lab_values.dart';
import 'package:cadmir/features/analyses/presentation/analyses_journal_pdf.dart';
import 'package:cadmir/features/analyses/presentation/analysis_pdf.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_component.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_type.dart';
import 'package:cadmir/features/analysis_types/domain/ref_rule.dart';
import 'package:cadmir/features/clinics/domain/clinic.dart';
import 'package:cadmir/features/lab_refs/domain/lab_refs_approval.dart';
import 'package:cadmir/features/lab_refs/domain/lab_workflow_gate.dart';
import 'package:cadmir/features/staff/presentation/staff_tile.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

AnalysisRecord _rec(Map<String, dynamic> extra) =>
    AnalysisRecord.fromJson(<String, dynamic>{
      'id': 'r1',
      'full_name': 'Тестов Тест',
      'birth_year': 1970,
      'analysis_type': 'Печёночный тест',
      'date': '2026-12-04',
      ...extra,
    });

/// Панель с флагом, записанным мимо утверждённой версии (прежний путь ввода
/// в первые секунды входа, старая вкладка): ключа template_version нет.
Map<String, dynamic> _flaggedPanel() => <String, dynamic>{
  'results': <Map<String, dynamic>>[
    <String, dynamic>{
      'code': 'TBIL',
      'name': 'Общий',
      'value': 30,
      'unit': 'мкмоль/л',
      'flag': kFlagHigh,
      'ref_label': '3,3–17',
    },
  ],
};

Clinic _clinic(String id, Set<String> stored) => Clinic(
  id: id,
  name: 'Клиника',
  type: 'general',
  subtitle: '',
  modules: effectiveModules(stored),
);

void main() {
  group('Новая запись: ключ версии — только в клинике с модулем (L5)', () {
    test('«Цадмир»: ключа нет, даже если нормы под рукой', () {
      final link = newResultTemplateLink(
        labOn: false,
        norms: const LabNorms.approved(
          AnalysisType(id: 't', name: 'T', resultType: kResultPanel),
          3,
        ),
      );
      expect(link.trackTemplate, isFalse);
      expect(link.templateVersion, isNull);
    });
    test('лаборатория: null без утверждённой версии, номер — с ней', () {
      final none = newResultTemplateLink(
        labOn: true,
        norms: const LabNorms.notApproved(),
      );
      expect(none.trackTemplate, isTrue);
      expect(none.templateVersion, isNull);
      final v3 = newResultTemplateLink(
        labOn: true,
        norms: const LabNorms.approved(
          AnalysisType(id: 't', name: 'T', resultType: kResultPanel),
          3,
        ),
      );
      expect(v3.trackTemplate, isTrue);
      expect(v3.templateVersion, 3);
    });
  });

  group('Гонка с утверждением: значения прежних норм не уходят с новой '
      'версией', () {
    const v = <AnalysisValue>[AnalysisValue(code: 'A', name: 'A', value: 1)];
    test('введено по v1, сохраняется с v2 — нельзя', () {
      expect(labValuesStale(values: v, measuredWith: 1, current: 2), isTrue);
      expect(labNormsChangedText(2), contains('№ 2'));
    });
    test('введено без версии, утверждена v1 — нельзя', () {
      expect(labValuesStale(values: v, measuredWith: 0, current: 1), isTrue);
    });
    test('введено в сетке прежнего пути (не бланком) — нельзя', () {
      expect(
        labValuesStale(values: v, measuredWith: null, current: null),
        isTrue,
      );
    });
    test('та же версия или пустой бланк — можно', () {
      expect(labValuesStale(values: v, measuredWith: 2, current: 2), isFalse);
      expect(
        labValuesStale(values: v, measuredWith: 0, current: null),
        isFalse,
      );
      expect(
        labValuesStale(values: const [], measuredWith: null, current: 5),
        isFalse,
      );
      expect(labNormsChangedText(null), contains('нормы вида изменились'));
    });
  });

  test('правка панели не стирает значения строк, которых нет в сетке', () {
    const stored = <AnalysisValue>[
      AnalysisValue(code: 'TBIL', name: 'Общий', value: 17),
      AnalysisValue(code: 'DBIL', name: 'Прямой', value: 4),
    ];
    final merged = mergeEditedLabValues(
      stored: stored,
      edited: const [AnalysisValue(code: 'TBIL', name: 'Общий', value: 18)],
      gridCodes: const ['TBIL'],
    );
    expect(merged.map((v) => '${v.code}=${v.value}'), <String>[
      'TBIL=18',
      'DBIL=4',
    ]);
    // Строка, которая В сетке, но стёрта, — стёрта (не воскрешается).
    final cleared = mergeEditedLabValues(
      stored: stored,
      edited: const [],
      gridCodes: const ['TBIL', 'DBIL'],
    );
    expect(cleared, isEmpty);
  });

  group('Вычисляемое значение — округлено до знаков строки', () {
    test('17,3 − 4,1 = 13,2, а не 13.200000000000001', () {
      const components = <AnalysisComponent>[
        AnalysisComponent(code: 'TBIL', name: 'Общий', decimals: 1),
        AnalysisComponent(code: 'DBIL', name: 'Прямой', decimals: 1),
        AnalysisComponent(
          code: 'IBIL',
          name: 'Непрямой',
          decimals: 1,
          valueType: kValueCalculated,
          formula: 'TBIL - DBIL',
        ),
      ];
      final values = measureLabValues(components, const {
        'TBIL': LabInput(number: 17.3),
        'DBIL': LabInput(number: 4.1),
      }, norms: const LabNorms.notApproved());
      expect(values.last.value, 13.2);
      expect(values.last.display, '13.2');
      expect(roundCalculated(2.5, 0), 3);
      // Целое — целым: «15», а не «15.0» (как до округления).
      expect(roundCalculated(15.000000000000002, 1), 15);
      expect(roundCalculated(15.000000000000002, 1), isA<int>());
      expect(roundCalculated(null, 2), isNull);
    });
  });

  group('Утверждено, но оценивать не по чему — сказано словами', () {
    final type = const AnalysisType(
      id: 't',
      name: 'Т',
      resultType: kResultPanel,
      components: <AnalysisComponent>[
        AnalysisComponent(
          code: 'N',
          name: 'Число без нормы',
          printLabel: 'до 5',
        ),
        AnalysisComponent(
          code: 'C',
          name: 'Выбор',
          valueType: kValueChoice,
          options: ['да', 'нет'],
        ),
        AnalysisComponent(code: 'T', name: 'Цвет', valueType: kValueText),
        AnalysisComponent(
          code: 'W',
          name: 'Только словами',
          refs: <RefRule>[RefRule(refText: 'Отсутствует')],
        ),
      ],
    );
    final norms = LabNorms.approved(type, 1);
    List<AnalysisValue> measure() => measureLabValues(type.components, const {
      'N': LabInput(number: 7),
      'C': LabInput(text: 'да'),
      'T': LabInput(text: 'жёлтый'),
      'W': LabInput(number: 1),
    }, norms: norms);

    test('число без числовой нормы — флага нет, причина есть', () {
      final v = measure();
      expect(v[0].flag, isNull);
      expect(v[0].refLabel, 'до 5');
      expect(v[0].flagNote, kFlagNoteNoNumericNorm);
      expect(v[3].flag, isNull);
      expect(v[3].flagNote, kFlagNoteNoNumericNorm);
    });
    test('выбор без нормальных ответов — причина; свободный текст — нет', () {
      final v = measure();
      expect(v[1].flag, isNull);
      expect(v[1].flagNote, kFlagNoteNoNormalOptions);
      expect(v[2].flag, isNull);
      expect(v[2].flagNote, isNull);
    });
  });

  group('Запись без утверждённых норм: экран, журнал и печать — одно '
      'правило', () {
    test('лаборатория, ключа версии нет: флагов нет, пометка есть', () {
      final r = _rec(_flaggedPanel());
      expect(analysisNormsUnapproved(r, labWorkflow: true), isTrue);
      expect(analysisPrintsAsDraft(r, labWorkflow: true), isTrue);
      final shown = withoutUnapprovedNorms(r, labWorkflow: true);
      expect(shown.results.single.flag, isNull);
      expect(shown.results.single.refLabel, isNull);
      expect(shown.abnormal, isEmpty);
      final cell = journalResultCell(r, null, labWorkflow: true);
      expect(cell, isNot(contains('выше')));
      expect(cell, endsWith(kNormsNotApprovedText));
    });
    test('«Цадмир» (без модуля): та же запись — как раньше', () {
      final r = _rec(_flaggedPanel());
      expect(analysisNormsUnapproved(r, labWorkflow: false), isFalse);
      expect(analysisPrintsAsDraft(r, labWorkflow: false), isFalse);
      expect(
        identical(withoutUnapprovedNorms(r, labWorkflow: false), r),
        isTrue,
      );
      expect(
        journalResultCell(r, null, labWorkflow: false),
        'Общий 30 мкмоль/л (выше нормы)',
      );
    });
    test('одиночный со снимком в лаборатории без версии — без нормы', () {
      final r = _rec(<String, dynamic>{
        'result': '30',
        'result_value': <String, dynamic>{
          'code': 'GLU',
          'name': 'Сахар',
          'value': 30,
          'flag': kFlagHigh,
          'ref_label': 'до 5',
        },
      });
      final lab = singleResultView(r, null, labWorkflow: true);
      expect(lab.flag, '');
      expect(lab.reference, '');
      expect(lab.note, kNormsNotApprovedText);
      final live = singleResultView(r, null, labWorkflow: false);
      expect(live.flag, isNotEmpty);
    });
    // Одиночный без снимка: в клинике-лаборатории черновая норма
    // справочника не применяется, у «Цадмир» — как раньше (флаг по виду).
    test('одиночный без снимка: лаборатория — без флага, «Цадмир» — с ним', () {
      const glu = AnalysisType(
        id: 'g',
        name: 'Сахар',
        resultType: kResultQuantitative,
        unit: 'ммоль/л',
        refLow: 3.3,
        refHigh: 5.5,
      );
      final r = _rec(<String, dynamic>{
        'analysis_type': 'Сахар',
        'result': '9',
      });
      final lab = singleResultView(r, glu, labWorkflow: true);
      expect(lab.flag, '');
      expect(lab.reference, '');
      expect(lab.note, kNormsNotApprovedText);
      final live = singleResultView(r, glu, labWorkflow: false);
      expect(live.flag, isNotEmpty);
      expect(live.reference, isNotEmpty);
    });

    test('по утверждённой версии — флаги остаются', () {
      final r = _rec(<String, dynamic>{
        ..._flaggedPanel(),
        'analysis_type_id': 'x',
        'template_version': 2,
      });
      expect(analysisNormsUnapproved(r, labWorkflow: true), isFalse);
      expect(
        withoutUnapprovedNorms(r, labWorkflow: true).results.single.flag,
        kFlagHigh,
      );
    });
  });

  group('Ворота записи результата: три состояния', () {
    final lab = _clinic('ibs', {kModAnalyses, kModLabWorkflow});
    final live = _clinic('default', {kModAnalyses});
    LabWorkflowState s(AsyncValue<Clinic?> c, String? session) =>
        labWorkflowState(clinic: c, sessionClinicId: session);

    test('неизвестно: нет сессии, грузится, ошибка, чужой документ', () {
      expect(s(AsyncValue.data(lab), null), LabWorkflowState.unknown);
      expect(s(const AsyncValue.loading(), 'ibs'), LabWorkflowState.unknown);
      expect(
        s(AsyncValue.error(StateError('x'), StackTrace.empty), 'ibs'),
        LabWorkflowState.unknown,
      );
      expect(s(AsyncValue.data(live), 'ibs'), LabWorkflowState.unknown);
    });
    test('включён / выключен; документа нет — выключен (как раньше)', () {
      expect(s(AsyncValue.data(lab), 'ibs'), LabWorkflowState.on);
      expect(s(AsyncValue.data(live), 'default'), LabWorkflowState.off);
      expect(s(const AsyncValue.data(null), 'default'), LabWorkflowState.off);
      // Без «Лаборатории» модуль не работает.
      final noAn = _clinic('ibs', {kModLabWorkflow});
      expect(s(AsyncValue.data(noAn), 'ibs'), LabWorkflowState.off);
    });
  });

  group('Зависимость «Лабораторного процесса» видна в «Клиниках»', () {
    test('moduleRequiresAll = requires + клиентские зависимости', () {
      final info = kModuleCatalog.firstWhere((m) => m.key == kModLabWorkflow);
      expect(moduleRequiresAll(info), <String>{kModAnalyses});
      final orders = kModuleCatalog.firstWhere((m) => m.key == kModOrders);
      expect(moduleRequiresAll(orders), orders.requires);
    });
    // Сторож: редактор модулей не читает requires мимо moduleRequiresAll —
    // иначе «Лабораторный процесс» без «Лаборатории» снова не получил бы
    // красной пометки «Не работает без …».
    test('clinics_screen.dart зависимости берёт из moduleRequiresAll', () {
      final src = File(
        'lib/features/clinics/presentation/clinics_screen.dart',
      ).readAsStringSync();
      expect(src, isNot(contains('m.requires.where')));
      expect(
        'moduleRequiresAll('.allMatches(src).length,
        greaterThanOrEqualTo(2),
      );
    });
  });

  group('Роль «Заведующий лабораторией» — только где есть модуль', () {
    test('«Цадмир»: роли нет в выборе; назначенная — остаётся', () {
      expect(
        roleChoicesFor(labWorkflowOn: false),
        isNot(contains(roleLabHead)),
      );
      expect(
        roleChoicesFor(labWorkflowOn: false, current: roleLabHead),
        contains(roleLabHead),
      );
      expect(roleChoicesFor(labWorkflowOn: true), contains(roleLabHead));
      // Остальные роли — те же, в том же порядке.
      expect(
        roleChoicesFor(labWorkflowOn: false).keys.toList(),
        kRoleChoices.keys.where((k) => k != roleLabHead).toList(),
      );
    });
  });

  group('Шаг транзакции утверждения — отказ значением, имя из профиля', () {
    const viewed = AnalysisType(
      id: 'ibs__GLU',
      name: 'Сахар крови',
      resultType: kResultPanel,
      components: [AnalysisComponent(code: 'GLU', name: 'Сахар')],
    );
    final typeData = <String, dynamic>{...viewed.toMap(), 'clinic_id': 'ibs'};
    ApprovalTxOutcome plan({
      Map<String, dynamic>? type,
      Map<String, dynamic>? staff,
      String clinic = 'ibs',
    }) => planApprovalTransaction(
      viewed: viewed,
      typeId: 'ibs__GLU',
      typeData: type,
      staffData: staff,
      clinicId: clinic,
      approverUid: 'u1',
      refSource: 'Вкладыш набора, лот 0001',
      refSourceKind: 'reagent_insert',
      changeNote: '',
      serverTime: 'T',
    );

    test('имя утвердившего — full_name профиля, обрезанный', () {
      final out = plan(type: typeData, staff: {'full_name': '  Асанова А. '});
      expect(out.refusal, isNull);
      expect(out.writes!.versionDoc['approved_by_name'], 'Асанова А.');
      expect(out.writes!.version, 1);
    });
    test('отказы — значением со словами, без исключения', () {
      expect(plan(staff: {'full_name': 'А'}).refusal, contains('не найден'));
      expect(
        plan(
          type: typeData,
          staff: {'full_name': 'А'},
          clinic: 'other',
        ).refusal,
        contains('другой клинике'),
      );
      expect(plan(type: typeData, staff: null).refusal, contains('ФИО'));
      final approved = <String, dynamic>{
        ...typeData,
        'current_version': 1,
        'current_version_id': 'ibs__GLU__v1',
      };
      expect(
        plan(type: approved, staff: {'full_name': 'А'}).refusal,
        contains('утверждена версия 1'),
      );
    });
  });
}
