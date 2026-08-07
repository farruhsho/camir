import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/clinics/data/clinics_repository.dart';

/// Бренд печатных бланков — шапка и подвал, одинаковые для всех PDF.
///
/// Появился, чтобы убрать живой баг мультиарендности: во ВСЕХ шести PDF-модулях
/// (`analysis_pdf`, `analyses_journal_pdf`, `fibroscan_pdf`,
/// `fibroscan_journal_pdf`, `warehouse_pdf`, `cash_report_pdf`) название
/// «Медицинский центр «Цадмир»» и подпись «Гематологический центр» были
/// захардкожены. Клиника-арендатор с профилем ЛОР печатала бланк
/// гематологического центра «Цадмир» — с чужим названием на документе, который
/// пациент уносит с собой.
///
/// Данные берутся из документа активной клиники (`clinics/{id}`), поэтому
/// достаточно один раз завести реквизиты в разделе «Клиники».
class PdfBrand {
  const PdfBrand({
    required this.title,
    required this.subtitle,
    this.address,
    this.phone,
    this.licenseNo,
    this.stampPng,
  });

  /// Название клиники — крупной строкой в шапке.
  final String title;

  /// Специальность/подзаголовок под названием.
  final String subtitle;

  /// Адрес и телефон — второй строкой шапки (если заполнены).
  final String? address;
  final String? phone;

  /// Номер лицензии — в подвале бланка (если заполнен).
  final String? licenseNo;

  /// Штамп клиники — PNG в base64 прямо в документе `clinics/{id}`.
  /// Firebase Storage для этого не нужен: печать помещается в лимит документа
  /// (1 MiB), а лишний сервис ради одной картинки — избыточная сложность.
  final String? stampPng;

  /// Контактная строка «адрес · телефон» (пустая, если реквизитов нет).
  String get contactLine =>
      <String>[?address, ?phone].where((s) => s.isNotEmpty).join(' · ');

  /// Фолбэк, когда документ клиники ещё не загружен или недоступен: печатаем
  /// нейтральную шапку, а не чужое название.
  static const PdfBrand fallback = PdfBrand(
    title: 'Медицинский центр',
    subtitle: '',
  );
}

/// Бренд бланков активной клиники. Синхронный (не Async): пока документ
/// клиники грузится или недоступен, отдаётся [PdfBrand.fallback], а печать не
/// должна блокироваться загрузкой.
final pdfBrandProvider = Provider<PdfBrand>((ref) {
  final clinic = ref.watch(currentClinicProvider).valueOrNull;
  if (clinic == null) return PdfBrand.fallback;
  return PdfBrand(
    title: clinic.name.trim().isEmpty ? PdfBrand.fallback.title : clinic.name,
    subtitle: clinic.subtitle,
    address: clinic.address,
    phone: clinic.phone,
    licenseNo: clinic.licenseNo,
    stampPng: clinic.stampPng,
  );
});
