import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/utils/error_messages.dart';
import '../data/patients_repository.dart';
import 'patients_screen.dart';

/// Открывает карту пациента по идентификатору — из любого экрана.
///
/// ЗАЧЕМ. Карта открывалась только из списка «Пациенты». Врач в
/// recall-листе или регистратор в очереди видели пациента, но чтобы
/// посмотреть его историю, шли в другой раздел и искали заново.
Future<void> openPatientCard(
  BuildContext context,
  WidgetRef ref,
  String? patientId,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final navigator = Navigator.of(context);
  if (patientId == null || patientId.isEmpty) {
    messenger.showSnackBar(
      const SnackBar(content: Text('У этой записи нет карты пациента')),
    );
    return;
  }
  try {
    final p = await ref.read(patientsRepositoryProvider).byId(patientId);
    await navigator.push(
      MaterialPageRoute<void>(builder: (_) => PatientCardPage(patient: p)),
    );
  } catch (e) {
    messenger.showSnackBar(
      SnackBar(content: Text(friendlyError(e)), backgroundColor: AppColors.red),
    );
  }
}
