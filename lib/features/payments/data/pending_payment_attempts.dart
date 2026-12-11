/// Незавершённые попытки оплаты посещений — в хранилище этого рабочего
/// места (фаза 4б «Ибн Сина», K6).
///
/// ЗАЧЕМ. Id попытки оплаты (`VisitPaymentAttempts`) жил только в памяти
/// вкладки. Платёж, отправленный без ответа сервера (связь пропала), лежит
/// в очереди SDK; кассир перезагружал страницу — и о том, что оплата этого
/// посещения уже уходила, программа забывала: окно оплаты бралось с НОВЫМ
/// id, а «ушло ли первое?» никто не мог сказать. Теперь id отправленной и
/// не подтверждённой попытки записан здесь до ответа сервера:
///  * повтор оплаты того же посещения после перезагрузки идёт с ТЕМ ЖЕ id —
///    `PaymentsRepository.create` находит уже проведённый платёж с этим id и
///    второго не пишет (идемпотентность уже есть на сервере, здесь её
///    только не теряют);
///  * при открытии «К оплате» и Регистратуры такие попытки показаны
///    словами, с кнопкой «Проверить», которая спрашивает СЕРВЕР.
///
/// Только у клиник с модулем `lab_reception` (решают экраны через
/// `labReceptionEnabled`): у «Цадмир (основная)» оплата — ровно прежняя.
///
/// Хранилище может отказать (приватный режим, запрет сайта): тогда оплата
/// идёт как раньше, а отказ сказан словами ([PendingAttemptsLoad.failed]),
/// а не «незавершённых нет».
library;

import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/utils/formatters.dart';
import '../domain/payment.dart';

/// Хранилище попыток этого рабочего места.
final pendingPaymentAttemptsStoreProvider =
    Provider<PendingPaymentAttemptsStore>(
      (ref) => PendingPaymentAttemptsStore(),
    );

/// Отправленная, но не подтверждённая сервером оплата посещения.
class PendingVisitPayment {
  const PendingVisitPayment({
    required this.clinicId,
    required this.visitId,
    required this.attemptId,
    required this.amount,
    required this.patientName,
    required this.queueNumber,
    required this.day,
    required this.startedAt,
  });

  /// Клиника, в которой платили: другая клиника этого же компьютера свои
  /// попытки не видит (и не может проверить — правила не дадут).
  final String clinicId;
  final String visitId;

  /// Id документа платежа (`payments/{attemptId}`).
  final String attemptId;

  /// Сколько брали (после скидки).
  final num amount;
  final String patientName;
  final int queueNumber;

  /// День посещения `ГГГГ-ММ-ДД` (для текста).
  final String day;
  final DateTime startedAt;

  Map<String, Object?> toJson() => <String, Object?>{
    'clinic_id': clinicId,
    'visit_id': visitId,
    'attempt_id': attemptId,
    'amount': amount,
    'patient_name': patientName,
    'queue_number': queueNumber,
    'day': day,
    'started_at': startedAt.millisecondsSinceEpoch,
  };

  /// `null` — запись не читается (её пропускают, считая, см.
  /// [PendingAttemptsLoad.unreadable]).
  static PendingVisitPayment? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final clinic = raw['clinic_id'];
    final visit = raw['visit_id'];
    final attempt = raw['attempt_id'];
    final amount = raw['amount'];
    final started = raw['started_at'];
    if (clinic is! String || clinic.isEmpty) return null;
    if (visit is! String || visit.isEmpty) return null;
    if (attempt is! String || attempt.isEmpty) return null;
    if (amount is! num || started is! int) return null;
    final q = raw['queue_number'];
    return PendingVisitPayment(
      clinicId: clinic,
      visitId: visit,
      attemptId: attempt,
      amount: amount,
      patientName: raw['patient_name']?.toString() ?? '',
      queueNumber: q is int ? q : 0,
      day: raw['day']?.toString() ?? '',
      startedAt: DateTime.fromMillisecondsSinceEpoch(started),
    );
  }

  /// Попытка свободной продажи в «Кассе» (ключ [freeSaleKey]), а не
  /// оплаты посещения.
  bool get isFreeSale => visitId.startsWith(kFreeSalePrefix);

  /// «Оплата приёма № 7 (Асанова Айгуль) на 1 200 сом от 04.12.2026».
  String get label {
    final no = queueNumber > 0 ? ' № $queueNumber' : '';
    final name = patientName.trim().isEmpty ? '' : ' (${patientName.trim()})';
    final p = day.split('-');
    final d = p.length == 3 ? ' от ${p[2]}.${p[1]}.${p[0]}' : '';
    final what = isFreeSale ? 'Продажа в кассе' : 'Оплата приёма$no';
    return '$what$name на ${formatMoney(amount.toString())}$d';
  }
}

/// Префикс ключа свободной продажи в поле `visitId` попытки.
const String kFreeSalePrefix = 'free:';

/// Ключ СВОБОДНОЙ ПРОДАЖИ в «Кассе» для хранилища попыток (сверка
/// 09.12.2026). У продажи нет посещения, по которому узнать повтор, поэтому
/// ключ — её содержимое: день, карта (или ФИО), позиции и итог. Та же продажа,
/// набранная заново после перезагрузки страницы, даёт тот же ключ — и уходит
/// с id первой попытки: второго платежа сервер не запишет. Другая продажа
/// (другой пациент, позиция или сумма) — другой ключ.
String freeSaleKey({
  required String day,
  required String? patientId,
  required String patientName,
  required List<({String service, num price, int qty})> items,
  required num total,
}) {
  final who = (patientId ?? '').trim().isNotEmpty
      ? 'id:${patientId!.trim()}'
      : 'name:${patientName.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ')}';
  final lines = [
    for (final i in items)
      '${i.service.trim().toLowerCase()}|${i.price}|${i.qty}',
  ]..sort();
  return '$kFreeSalePrefix$day|$who|${lines.join(';')}|$total';
}

/// Прочитанные попытки клиники.
class PendingAttemptsLoad {
  const PendingAttemptsLoad(
    this.items, {
    this.failed = false,
    this.unreadable = 0,
  });

  final List<PendingVisitPayment> items;

  /// Хранилище этого компьютера не прочиталось: незавершённые попытки
  /// НЕИЗВЕСТНЫ — это не «их нет».
  final bool failed;

  /// Записей, которые не удалось разобрать.
  final int unreadable;
}

/// Хранилище попыток: `shared_preferences` (на вебе — localStorage сайта).
class PendingPaymentAttemptsStore {
  PendingPaymentAttemptsStore({Future<SharedPreferences> Function()? open})
    : _open = open ?? SharedPreferences.getInstance;

  final Future<SharedPreferences> Function() _open;

  static const String _key = 'pay_attempts_pending_v1';

  /// Всё содержимое и число нечитаемых записей. Бросает, если хранилище
  /// не открылось.
  Future<(List<PendingVisitPayment>, int)> _all(SharedPreferences p) async {
    final raw = p.getString(_key);
    if (raw == null || raw.isEmpty) return (<PendingVisitPayment>[], 0);
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return (<PendingVisitPayment>[], 1);
    }
    if (decoded is! List) return (<PendingVisitPayment>[], 1);
    final out = <PendingVisitPayment>[];
    var bad = 0;
    for (final e in decoded) {
      final p = PendingVisitPayment.fromJson(e);
      if (p == null) {
        bad++;
      } else {
        out.add(p);
      }
    }
    return (out, bad);
  }

  Future<void> _write(SharedPreferences p, List<PendingVisitPayment> all) =>
      p.setString(_key, jsonEncode([for (final e in all) e.toJson()]));

  /// Попытки клиники [clinicId], старые сверху. Никогда не бросает.
  Future<PendingAttemptsLoad> load(String clinicId) async {
    try {
      final p = await _open();
      final (all, bad) = await _all(p);
      final mine = all.where((e) => e.clinicId == clinicId).toList()
        ..sort((a, b) => a.startedAt.compareTo(b.startedAt));
      return PendingAttemptsLoad(mine, unreadable: bad);
    } catch (_) {
      return const PendingAttemptsLoad(<PendingVisitPayment>[], failed: true);
    }
  }

  /// Запомнить попытку (одна на посещение: новая заменяет прежнюю).
  /// Возвращает `false`, если хранилище отказало, — оплата при этом идёт:
  /// без записи она просто ведёт себя как раньше.
  Future<bool> put(PendingVisitPayment e) async {
    try {
      final p = await _open();
      final (all, _) = await _all(p);
      all.removeWhere(
        (x) => x.clinicId == e.clinicId && x.visitId == e.visitId,
      );
      all.add(e);
      await _write(p, all);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Попытка посещения [visitId] клиники [clinicId] (или `null`).
  Future<PendingVisitPayment?> find(String clinicId, String visitId) async {
    final l = await load(clinicId);
    for (final e in l.items) {
      if (e.visitId == visitId) return e;
    }
    return null;
  }

  /// Забыть попытку посещения [visitId]. Никогда не бросает.
  Future<void> remove(String clinicId, String visitId) async {
    try {
      final p = await _open();
      final (all, _) = await _all(p);
      final before = all.length;
      all.removeWhere((x) => x.clinicId == clinicId && x.visitId == visitId);
      if (all.length != before) await _write(p, all);
    } catch (_) {
      // Не забылась — при следующем открытии «Проверить» скажет, что
      // платёж проведён, и уберёт её.
    }
  }
}

/// Что ответил сервер на «Проверить».
enum PendingCheckStatus {
  /// Платёж с этим id есть на сервере — оплата проведена.
  landed,

  /// На сервере платежа нет: оплата не дошла (или отклонена).
  notLanded,

  /// Нет связи с сервером — проверить нельзя.
  offline,

  /// Сервер отказал или ответ не читается.
  failed,
}

/// Итог проверки попытки.
class PendingCheck {
  const PendingCheck(this.status, {this.payment, this.error});

  final PendingCheckStatus status;
  final Payment? payment;
  final String? error;

  /// Что сказать кассиру о попытке [p]: у свободной продажи нет посещения,
  /// и «проведите оплату посещения» её не повторит.
  String textFor(PendingVisitPayment p) =>
      p.isFreeSale && status == PendingCheckStatus.notLanded
      ? 'Сервер этой продажи НЕ получил. Если деньги с пациента взяты — '
            'проведите в «Кассе» ту же продажу (те же позиции и сумма) и на '
            'вопрос ответьте «та же продажа»: она уйдёт тем же номером '
            'попытки, и второго платежа не будет.'
      : text;

  /// Что сказать кассиру.
  String get text => switch (status) {
    PendingCheckStatus.landed =>
      'Проведена: сервер получил платёж'
          '${payment == null ? '' : ' на ${formatMoney(payment!.total.toString())}'}'
          '. Деньги второй раз не брать.',
    PendingCheckStatus.notLanded =>
      'Сервер этого платежа НЕ получил. Если деньги с пациента взяты — '
          'проведите оплату посещения ещё раз: она уйдёт тем же номером '
          'попытки, и второго платежа не будет.',
    PendingCheckStatus.offline =>
      'Нет связи с сервером — проверить сейчас нельзя. Повторите, когда '
          'связь вернётся.',
    PendingCheckStatus.failed =>
      'Проверить не удалось${error == null ? '' : ': $error'}. Это не '
          'значит, что платежа нет.',
  };
}

/// Спрашивает СЕРВЕР, есть ли платёж попытки [p]: [byIdFromServer] — чтение
/// `payments/{id}` с сервера (`PaymentsRepository.byId(…, fromServer: true)`),
/// `null` — документа нет. Чистая развилка: проверяется тестом без
/// Firestore.
Future<PendingCheck> checkPendingVisitPayment(
  PendingVisitPayment p,
  Future<Payment?> Function(String id) byIdFromServer,
) async {
  try {
    final payment = await byIdFromServer(p.attemptId);
    if (payment == null) {
      return const PendingCheck(PendingCheckStatus.notLanded);
    }
    return PendingCheck(PendingCheckStatus.landed, payment: payment);
  } on FirebaseException catch (e) {
    if (e.code == 'unavailable') {
      return const PendingCheck(PendingCheckStatus.offline);
    }
    return PendingCheck(PendingCheckStatus.failed, error: e.code);
  } on FormatException {
    // Документ есть, но не читается — платёж БЫЛ проведён: «не дошла»
    // сказать нельзя.
    return const PendingCheck(
      PendingCheckStatus.failed,
      error: 'платёж на сервере есть, но не читается — сообщите руководителю',
    );
  } catch (e) {
    return PendingCheck(PendingCheckStatus.failed, error: e.toString());
  }
}
