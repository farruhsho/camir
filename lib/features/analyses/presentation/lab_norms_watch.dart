import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lab_refs/data/analysis_type_versions_repository.dart';
import '../domain/lab_values.dart';

/// Нормы по источнику [source] — для экрана ввода и правки результата.
///
/// Утверждённая версия читается из `analysis_type_versions` (документ
/// неизменяемый, провайдер держит его в памяти). Пока не загружена — загрузка;
/// не загрузилась или документа нет — ошибка СЛОВАМИ: результат по виду с
/// утверждённой версией без её норм не сохраняется, иначе он ушёл бы «без
/// норм», когда нормы есть.
///
/// [listen] `false` — чтение без подписки (в обработчике кнопки).
AsyncValue<LabNorms> labNormsOf(
  WidgetRef ref,
  LabNormsSource source, {
  bool listen = true,
}) {
  switch (source) {
    case LegacyNormsSource():
      return const AsyncData(LabNorms.legacy());
    case NoApprovedNormsSource():
      return const AsyncData(LabNorms.notApproved());
    case ApprovedNormsSource(:final typeId, :final version):
      final p = approvedVersionProvider((typeId, version));
      final av = listen ? ref.watch(p) : ref.read(p);
      return av.when(
        skipLoadingOnRefresh: false,
        data: (v) => v == null
            ? AsyncError<LabNorms>(
                StateError(
                  'Утверждённая версия норм № $version не найдена — '
                  'результат по ней не сохранить. Сообщите заведующему '
                  'лабораторией.',
                ),
                StackTrace.current,
              )
            : AsyncData<LabNorms>(LabNorms.approved(v.type, v.version)),
        error: AsyncError<LabNorms>.new,
        loading: () => const AsyncLoading<LabNorms>(),
      );
  }
}

/// Сбросить загрузку версии — кнопка «Повторить».
void retryLabNorms(WidgetRef ref, LabNormsSource source) {
  if (source is ApprovedNormsSource) {
    ref.invalidate(approvedVersionProvider((source.typeId, source.version)));
  }
}
