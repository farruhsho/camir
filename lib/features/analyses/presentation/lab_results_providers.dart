/// Провайдеры рабочих мест лаборатории (фаза 3 «Ибн Сина»): списки
/// «Результаты» и «На утверждение», «четыре глаза» клиники.
///
/// Все — autoDispose: живут, пока открыт экран лаборатории, и не держат
/// медданные клиники после выхода (в `kClinicScopedProviders` их поэтому
/// нет — сбрасывать нечего).
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/clinic_scope.dart';
import '../../clinic_settings/data/clinic_settings_repository.dart';
import '../data/analyses_repository.dart';
import '../domain/result_status.dart';

/// «Результаты»: черновики и «готово» клиники, самые давние сверху.
final labResultsWorklistProvider =
    FutureProvider.autoDispose<AnalysisRecordList>(
      (ref) => ref.watch(analysesRepositoryProvider).listByStatus(
        const <String>[kResultDraft, kResultDone],
      ),
    );

/// «На утверждение»: «готово» и «проверено», самые давние сверху.
final approvalWorklistProvider = FutureProvider.autoDispose<AnalysisRecordList>(
  (ref) => ref.watch(analysesRepositoryProvider).listByStatus(const <String>[
    kResultDone,
    kResultVerified,
  ]),
);

/// «Четыре глаза» клиники сессии ([effectiveFourEyes]): сохранённое
/// значение, а без него, пока настройки грузятся или не прочитались, —
/// включено. Строже правил ошибиться можно (кнопки нет, а правила бы
/// пустили — человек спросит), мягче — нельзя.
///
/// Настройки ДРУГОЙ клиники (подписка ещё не пересоздана после смены
/// клиники у владельца платформы) — тоже «неизвестно», то есть включено.
final resultFourEyesProvider = Provider.autoDispose<bool>((ref) {
  final settings = ref.watch(clinicSettingsProvider);
  if (!settings.hasValue || settings.hasError) return true;
  final s = settings.valueOrNull;
  if (s != null && s.clinicId != ClinicScope.current) return true;
  return effectiveFourEyes(s?.fourEyes);
});

/// Короткий код клиники для номера исследования (`formatStudyNo`); `null` —
/// не задан или настройки не загружены: номер печатается с «ЛАБ», а не с id
/// клиники.
final studyNoShortCodeProvider = Provider.autoDispose<String?>((ref) {
  final s = ref.watch(clinicSettingsProvider).valueOrNull;
  return s != null && s.clinicId == ClinicScope.current ? s.shortCode : null;
});
