/// Состояние норм шаблона бланка для справочника анализов (фаза 2
/// «Ибн Сина»): действует ли утверждённая версия и совпадает ли с ней
/// черновик.
///
/// ЗАЧЕМ. Справочник правит держатель `catalog.manage` (в том числе
/// Ресепшен), а нормы действуют только из версии, которую утвердил держатель
/// `lab.refs.approve`. Без явной пометки сотрудник, поправивший норму в
/// черновике, решил бы, что она уже работает, — а флаг у пациентов
/// по-прежнему ставится по прежней версии (или не ставится вовсе).
library;

import 'analysis_type.dart';

enum TemplateVersionState {
  /// Утверждённой версии нет: флаг и норма не ставятся.
  draftOnly,

  /// Черновик совпадает с утверждённой версией.
  approved,

  /// Черновик правили после утверждения — действует прежняя версия.
  changedAfterApproval,

  /// Версия есть, снимок ещё загружается.
  checking,

  /// Версия есть, но снимок не прочитать — сверить черновик нельзя (это не
  /// «совпадает»).
  unknown,
}

class TemplateVersionStatus {
  const TemplateVersionStatus(this.state, this.text);

  final TemplateVersionState state;

  /// Подпись для карточки и редактора.
  final String text;
}

/// Состояние норм вида [t].
///
/// [snapshot] — снимок утверждённой версии `t.currentVersion` (`null` — не
/// загружен или не найден); [loading] — снимок ещё грузится; [failed] —
/// чтение версии упало.
TemplateVersionStatus templateVersionStatus(
  AnalysisType t, {
  Map<String, dynamic>? snapshot,
  bool loading = false,
  bool failed = false,
}) {
  final n = t.currentVersion;
  if (n == null) {
    return const TemplateVersionStatus(
      TemplateVersionState.draftOnly,
      'черновик, нормы не утверждены',
    );
  }
  if (loading) {
    return TemplateVersionStatus(
      TemplateVersionState.checking,
      'утверждена версия $n · сверяем черновик…',
    );
  }
  if (failed || snapshot == null) {
    return TemplateVersionStatus(
      TemplateVersionState.unknown,
      'утверждена версия $n · сверить черновик с ней не удалось',
    );
  }
  if (draftDiffersFromVersion(t, snapshot)) {
    return TemplateVersionStatus(
      TemplateVersionState.changedAfterApproval,
      'черновик изменён после версии $n',
    );
  }
  return TemplateVersionStatus(
    TemplateVersionState.approved,
    'утверждена версия $n',
  );
}
