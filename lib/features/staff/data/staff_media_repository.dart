import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../audit/data/audit_writer.dart' show isPermissionDenied;
import '../../auth/domain/auth_user.dart';

/// Фото и факсимиле сотрудника — `staff_media/{uid}` (фаза 5в, ТЗ 3.2, 4.3).
///
/// ЗАЧЕМ ОТДЕЛЬНЫЙ ДОКУМЕНТ. Факсимиле лежало в профиле `staff/{uid}`, а
/// профиль читают только сам сотрудник, супер-админ и директор: лаборант,
/// печатающий бланк, чужую подпись не видел, и на бланке выходила линия
/// для подписи от руки. `staff_media` читает вся своя клиника, а пишут
/// его: фото — сам сотрудник и администратор, факсимиле — только сам
/// (владелец платформы — тоже нет).
///
/// Откат 5в (ТЗ раздел 6): ДО приёмки 5в факсимиле пишется в ОБА места —
/// своей веткой профиля (`StaffRepository.setOwnSignature`) и сюда: старый
/// клиент берёт подпись только из профиля.
final staffMediaRepositoryProvider = Provider<StaffMediaRepository>(
  (ref) => StaffMediaRepository(() => FirebaseFirestore.instance),
);

/// Фото и факсимиле сотрудника [uid] (одно чтение на открытие карточки).
final staffMediaProvider = FutureProvider.autoDispose
    .family<StaffMediaRead, String>(
      (ref, uid) => ref.watch(staffMediaRepositoryProvider).read(uid),
    );

/// Предел фото в base64 — то же число, что в правилах (`mediaOk`).
const int kStaffPhotoMax = 150000;

/// Предел факсимиле в `staff_media` — правила: строго меньше 262 144.
const int kStaffMediaSignatureMax = 262143;

/// Ключи документа — ровно `hasOnly` правила `mediaOk`.
const List<String> kStaffMediaKeys = <String>[
  'clinic_id',
  'photo_png',
  'signature_png',
  'updated_by',
  'updated_at',
];

/// Чем кончилось чтение `staff_media/{uid}`.
enum StaffMediaOutcome {
  /// Документ есть.
  found,

  /// Документа нет: своя клиника получает «нет» (ветка `allow get` для
  /// отсутствующего документа, ТЗ 4.3).
  absent,

  /// Отказ правил. Отсутствующий документ своей клиники, если ветка
  /// «нет вместо отказа» не сработала, тоже приходит сюда (ТЗ 4.3).
  denied,

  /// Сеть или иной сбой.
  failed,
}

/// Итог чтения: [photoPng] и [signaturePng] — только у [StaffMediaOutcome.found].
class StaffMediaRead {
  const StaffMediaRead(this.outcome, {this.photoPng, this.signaturePng});

  final StaffMediaOutcome outcome;
  final String? photoPng;
  final String? signaturePng;

  static String? _str(Object? v) =>
      v is String && v.trim().isNotEmpty ? v.trim() : null;

  factory StaffMediaRead.fromData(Map<String, dynamic>? data) => data == null
      ? const StaffMediaRead(StaffMediaOutcome.absent)
      : StaffMediaRead(
          StaffMediaOutcome.found,
          photoPng: _str(data['photo_png']),
          signaturePng: _str(data['signature_png']),
        );
}

/// Документ `staff_media` — только ключи правила; `null` у [photoPng] или
/// [signaturePng] — стереть, ключ не передан ([setPhoto]/[setSignature]
/// `false`) — не трогать.
Map<String, dynamic> staffMediaData({
  required String clinicId,
  required String? updatedBy,
  bool setPhoto = false,
  String? photoPng,
  bool setSignature = false,
  String? signaturePng,
  Object? serverTime,
}) => <String, dynamic>{
  'clinic_id': clinicId,
  if (setPhoto) 'photo_png': _blankToNull(photoPng),
  if (setSignature) 'signature_png': _blankToNull(signaturePng),
  'updated_by': updatedBy,
  'updated_at': serverTime ?? FieldValue.serverTimestamp(),
};

String? _blankToNull(String? v) {
  final t = v?.trim();
  return (t == null || t.isEmpty) ? null : t;
}

/// Откуда взято факсимиле для печати.
enum FacsimileSource { media, profile, none }

/// Факсимиле для бланка и пояснение, если его нет по понятной причине.
class FacsimileLookup {
  const FacsimileLookup(this.png, this.source, {this.note});

  final String? png;
  final FacsimileSource source;

  /// Слова для человека, если подписи на бланке не будет из-за 5в
  /// ([kFacsimileNotMovedNote]); иначе `null`.
  final String? note;
}

/// Отказ при чтении отсутствующего `staff_media` чужого подписанта (ТЗ 4.3):
/// не «факсимиле нет», а «ещё не перенесено».
const String kFacsimileNotMovedNote =
    'Подписант ещё не сохранил факсимиле в новом месте — на бланке линия для '
    'подписи от руки. Попросите его открыть «Моя подпись» и сохранить её '
    'заново.';

/// Факсимиле для печати: из `staff_media`, иначе из профиля (ТЗ 7, 5в).
///
/// [media] — чтение `staff_media/{uid}`; [profile] — подпись из профиля
/// (своя — из сессии, чужая — чтение `staff/{uid}`, которое у лаборанта
/// кончается отказом). Ни там, ни там — линия от руки; если `staff_media`
/// ответил отказом — с пояснением [kFacsimileNotMovedNote].
Future<FacsimileLookup> lookupFacsimile({
  required Future<StaffMediaRead> Function() media,
  required Future<String?> Function() profile,
}) async {
  StaffMediaRead m;
  try {
    m = await media();
  } catch (_) {
    m = const StaffMediaRead(StaffMediaOutcome.failed);
  }
  final fromMedia = m.signaturePng;
  if (m.outcome == StaffMediaOutcome.found && fromMedia != null) {
    return FacsimileLookup(fromMedia, FacsimileSource.media);
  }
  String? fromProfile;
  try {
    fromProfile = _blankToNull(await profile());
  } catch (_) {
    fromProfile = null;
  }
  if (fromProfile != null) {
    return FacsimileLookup(fromProfile, FacsimileSource.profile);
  }
  return FacsimileLookup(
    null,
    FacsimileSource.none,
    note: m.outcome == StaffMediaOutcome.denied ? kFacsimileNotMovedNote : null,
  );
}

class StaffMediaRepository {
  StaffMediaRepository(this._dbOf, {String? Function()? uid})
    : _uidOf = uid ?? (() => FirebaseAuth.instance.currentUser?.uid);

  final FirebaseFirestore Function() _dbOf;
  final String? Function() _uidOf;

  DocumentReference<Map<String, dynamic>> _doc(String uid) =>
      _dbOf().collection('staff_media').doc(uid);

  /// Чтение `staff_media/{uid}` с исходом словами, без исключений.
  Future<StaffMediaRead> read(String uid) async {
    try {
      final d = await _doc(uid).get();
      return StaffMediaRead.fromData(d.exists ? d.data() : null);
    } catch (e) {
      return StaffMediaRead(
        isPermissionDenied(e)
            ? StaffMediaOutcome.denied
            : StaffMediaOutcome.failed,
      );
    }
  }

  /// Своё факсимиле (только сам — правила). [clinicId] — клиника СВОЕГО
  /// профиля (правило сверяет с ним). `null`/пусто — стереть.
  Future<void> setOwnSignature({
    required String clinicId,
    required String? signaturePng,
  }) async {
    final uid = _uidOf();
    if (uid == null) throw StateError('Не выполнен вход');
    final png = _blankToNull(signaturePng);
    if (png != null && png.length > kStaffMediaSignatureMax) {
      throw ArgumentError('Изображение подписи слишком большое.');
    }
    await _doc(uid).set(
      staffMediaData(
        clinicId: clinicId,
        updatedBy: uid,
        setSignature: true,
        signaturePng: png,
      ),
      SetOptions(merge: true),
    );
  }

  /// Фото сотрудника [uid] (сам или администратор). [clinicId] — клиника
  /// ПРОФИЛЯ сотрудника. `null`/пусто — стереть.
  Future<void> setPhoto({
    required String uid,
    required String clinicId,
    required String? photoPng,
  }) async {
    final me = _uidOf();
    if (me == null) throw StateError('Не выполнен вход');
    final png = _blankToNull(photoPng);
    if (png != null && png.length > kStaffPhotoMax) {
      throw ArgumentError(
        'Фото слишком большое: уменьшите его до '
        '${(kStaffPhotoMax / 1024).floor()} КБ.',
      );
    }
    await _doc(uid).set(
      staffMediaData(
        clinicId: clinicId,
        updatedBy: me,
        setPhoto: true,
        photoPng: png,
      ),
      SetOptions(merge: true),
    );
  }

  /// Факсимиле сотрудника [uid] для печати: `staff_media`, иначе профиль
  /// ([profile] — как его прочесть).
  Future<FacsimileLookup> facsimileOf(
    String uid, {
    required Future<String?> Function() profile,
  }) => lookupFacsimile(media: () => read(uid), profile: profile);

  /// Своё факсимиле для печати: `staff_media`, иначе из профиля сессии.
  Future<FacsimileLookup> ownFacsimile(AuthUser? me) async {
    if (me == null) return const FacsimileLookup(null, FacsimileSource.none);
    return facsimileOf(me.id, profile: () async => me.signaturePng);
  }
}
