import 'dart:io';

import 'package:cadmir/features/analysis_types/data/analysis_types_repository.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_component.dart';
import 'package:cadmir/features/analysis_types/domain/analysis_type.dart';
import 'package:cadmir/features/analysis_types/domain/cbc_panel.dart';
import 'package:cadmir/features/analysis_types/domain/lab_blank_templates.dart';
import 'package:flutter_test/flutter_test.dart';

/// Что пишет редактор шаблона бланка в `analysis_types` (контракты L2, L3).
///
/// Номер утверждённой версии (`current_version`, `current_version_id`)
/// пишет ТОЛЬКО пакет утверждения вместе с документом версии; ветка
/// `catalog.manage` в правилах их коснуться не даёт. Если редактор
/// справочника хоть раз положит их в запись, сохранение черновика будет
/// отклоняться целиком — или, хуже, при ослабленных правилах черновик выдаст
/// себя за утверждённую версию.

/// Документ панели ОАК «Цадмир», как его пишет seedDefaults.
AnalysisType _liveCbc() => AnalysisType.fromMap(<String, dynamic>{
  'id': 'cbc',
  'clinic_id': 'default',
  'name': 'ОАК (панель)',
  'result_type': kResultPanel,
  'options': <String>[],
  'components': kCbcComponents.map((c) => c.toMap()).toList(),
  'active': true,
});

AnalysisType _approvedDraft() => AnalysisType.fromMap(<String, dynamic>{
  'id': 'ibs__URINE',
  'name': 'Анализ мочи',
  'result_type': kResultPanel,
  'code': 'URINE',
  'paper_title': 'Анализ мочи',
  'components': <Map<String, dynamic>>[
    <String, dynamic>{'code': 'A', 'name': 'А', 'order': 1},
    <String, dynamic>{'code': 'B', 'name': 'Б', 'order': 2},
  ],
  'active': true,
  'current_version': 2,
  'current_version_id': 'ibs__URINE__v2',
});

const Set<String> _forbidden = <String>{
  'current_version',
  'current_version_id',
  'active',
  'archived',
  'archive_reason',
  'clinic_id',
  'created_by',
  'created_at',
};

void main() {
  test('ключи редактора — только поля шаблона', () {
    expect(kTemplateEditorKeys.intersection(_forbidden), isEmpty);
  });

  group('создание', () {
    test('черновик бланка и панель «Цадмир» — без номера версии', () {
      for (final t in [
        _liveCbc(),
        _approvedDraft(),
        ...kLabBlankTemplates.map((b) => b.toType()),
      ]) {
        final m = templateCreateFields(t);
        expect(
          m.keys.toSet().intersection(_forbidden),
          isEmpty,
          reason: t.name,
        );
        expect(kTemplateEditorKeys.containsAll(m.keys), isTrue);
      }
    });
  });

  group('правка', () {
    test(
      'панель «Цадмир» без изменений пишет те же показатели, ничего не стирая',
      () {
        final before = _liveCbc();
        final w = templateUpdateFields(before, before.copyWith());
        expect(w.clear, isEmpty);
        expect(
          w.set['components'],
          kCbcComponents.map((c) => c.toMap()).toList(),
          reason: 'нормы ОАК из документа — байт в байт',
        );
        expect(w.set.keys.toSet(), <String>{
          'name',
          'result_type',
          'options',
          'components',
        });
      },
    );

    test('утверждённый вид: правка черновика не трогает номер версии', () {
      final before = _approvedDraft();
      final after = before.copyWith(
        name: 'Общий анализ мочи',
        components: [
          before.components.first.copyWith(unit: 'мл'),
          before.components.last,
        ],
      );
      final w = templateUpdateFields(before, after);
      expect(w.set.keys.toSet().intersection(_forbidden), isEmpty);
      expect(w.clear.intersection(_forbidden), isEmpty);
      expect(w.set['name'], 'Общий анализ мочи');
    });

    test('стирается только то, что было и убрано', () {
      final before = _approvedDraft().copyWith(
        material: 'моча',
        sections: const ['Микроскопия'],
      );
      final after = before.copyWith(
        clearCode: true,
        clearMaterial: true,
        sections: const <String>[],
      );
      final w = templateUpdateFields(before, after);
      expect(w.clear, <String>{'code', 'material', 'sections'});
      expect(w.set.containsKey('code'), isFalse);
      // Чего не было в документе — того запись не касается вовсе.
      expect(w.clear.contains('signers'), isFalse);
      expect(w.clear.contains('header_fields'), isFalse);
    });

    test('порядок строк сохраняется', () {
      final before = _approvedDraft();
      final reversed = before.copyWith(
        components: [
          before.components.last.copyWith(order: 1),
          before.components.first.copyWith(order: 2),
        ],
      );
      final comps =
          (templateUpdateFields(before, reversed).set['components'] as List)
              .cast<Map<String, dynamic>>();
      expect(comps.map((c) => c['code']), <String>['B', 'A']);
      expect(comps.map((c) => c['order']), <int>[1, 2]);
      final back = AnalysisType.fromMap(<String, dynamic>{
        'id': 'x',
        'name': 'x',
        'result_type': kResultPanel,
        'components': comps,
      });
      expect(back.components.map((c) => c.code), <String>['B', 'A']);
    });

    test('скрытые без модуля поля строки переживают правку', () {
      const c = AnalysisComponent(
        code: 'K',
        name: 'Кетоны',
        valueType: kValueSemiQuant,
        options: ['−', '+'],
        paperLabel: 'На бланке: норма «Отсутствует»',
      );
      final renamed = c.copyWith(name: 'Кетоновые тела');
      expect(renamed.toMap(), <String, dynamic>{
        ...c.toMap(),
        'name': 'Кетоновые тела',
      });
    });
  });

  test('сторож: в пути записи справочника нет номера версии', () {
    // Ключи версии ставит только пакет утверждения (lab_refs). В файлах
    // справочника они могут встречаться лишь в комментариях — ни одного
    // строкового литерала, который ушёл бы в запись.
    final files = <String>[
      'lib/features/analysis_types/data/analysis_types_repository.dart',
      'lib/features/analysis_types/presentation/analysis_types_screen.dart',
      'lib/features/analysis_types/presentation/panel_template_editor.dart',
      'lib/features/analysis_types/presentation/lab_blank_seed_dialog.dart',
      'lib/features/analysis_types/domain/lab_blank_templates.dart',
    ];
    final literal = RegExp(r'''['"]current_version(_id)?['"]''');
    for (final f in files) {
      final code = File(f)
          .readAsLinesSync()
          .where((l) => !l.trimLeft().startsWith('//'))
          .join('\n');
      expect(literal.hasMatch(code), isFalse, reason: f);
    }
  });
}
