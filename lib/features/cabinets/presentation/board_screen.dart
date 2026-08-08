import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/pdf/pdf_brand.dart';
import '../../../core/theme/app_colors.dart';
import '../data/cabinets_repository.dart';
import '../domain/cabinet.dart';

/// Табло очереди для зала ожидания.
///
/// ЧТО ЗДЕСЬ ЕСТЬ И ЧЕГО НЕТ. На экран идут только номер талона, кабинет и —
/// если он указан — специалист. Имени пациента, номера карты и услуги здесь
/// нет и быть не может: табло видит весь зал, включая случайных людей, а
/// «Иванов И. И. → кабинет гепатолога» сообщает посторонним о диагнозе не хуже
/// самого диагноза. Для специализированного центра достаточно знать профиль
/// клиники, чтобы сделать вывод.
///
/// Экран рассчитан на отдельный монитор: крупная типографика, тёмный фон,
/// никакой навигации — на него не нажимают, на него смотрят.
class BoardScreen extends ConsumerWidget {
  const BoardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final calls = ref.watch(boardCallsProvider);
    final brand = ref.watch(pdfBrandProvider);

    return Scaffold(
      backgroundColor: const Color(0xFF0E1520),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      brand.title,
                      style: const TextStyle(
                        fontSize: 26,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Выйти из режима табло',
                    icon: const Icon(Icons.close, color: Colors.white54),
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              Expanded(
                child: calls.when(
                  loading: () => const Center(
                    child: CircularProgressIndicator(color: Colors.white24),
                  ),
                  // Табло не показывает технических ошибок залу: вместо стектрейса
                  // — нейтральная строка, а разбираться будет персонал.
                  error: (_, _) => const Center(
                    child: Text(
                      'Ожидайте приглашения',
                      style: TextStyle(fontSize: 32, color: Colors.white38),
                    ),
                  ),
                  data: (items) => items.isEmpty
                      ? const Center(
                          child: Text(
                            'Ожидайте приглашения',
                            style: TextStyle(
                              fontSize: 34,
                              color: Colors.white38,
                            ),
                          ),
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _hero(items.first),
                            const SizedBox(height: 20),
                            if (items.length > 1)
                              Expanded(
                                child: ListView(
                                  children: [
                                    for (final c in items.skip(1)) _row(c),
                                  ],
                                ),
                              ),
                          ],
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Последний вызов — самым крупным блоком: именно его ищет глазами тот, кого
  /// только что позвали.
  Widget _hero(BoardCall c) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 28),
    decoration: BoxDecoration(
      color: AppColors.accent.withValues(alpha: 0.16),
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: AppColors.accent, width: 2),
    ),
    child: Row(
      children: [
        Text(
          '№ ${c.queueNumber}',
          style: const TextStyle(
            fontSize: 96,
            height: 1,
            fontWeight: FontWeight.w900,
            color: Colors.white,
          ),
        ),
        const SizedBox(width: 32),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                c.cabinetName,
                style: const TextStyle(
                  fontSize: 44,
                  fontWeight: FontWeight.w800,
                  color: Colors.white,
                ),
              ),
              if (c.specialistName != null)
                Text(
                  c.specialistName!,
                  style: const TextStyle(fontSize: 22, color: Colors.white70),
                ),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _row(BoardCall c) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 160,
            child: Text(
              '№ ${c.queueNumber}',
              style: const TextStyle(
                fontSize: 34,
                fontWeight: FontWeight.w800,
                color: Colors.white,
              ),
            ),
          ),
          Expanded(
            child: Text(
              c.cabinetName,
              style: const TextStyle(fontSize: 28, color: Colors.white70),
            ),
          ),
        ],
      ),
    ),
  );
}
