import 'package:flutter_test/flutter_test.dart';
import 'package:arena_chat/features/chat/chat_time.dart';

void main() {
  group('ChatTime', () {
    test('menampilkan 09.00 WITA sebagai 08.00 pada perangkat WIB', () {
      final displayed = ChatTime.clock(
        '2026-12-13T01:00:00Z',
        // Simulasi DateTime.toLocal() pada perangkat dengan zona WIB (UTC+7).
        toLocal: (utc) => DateTime.utc(
          utc.year,
          utc.month,
          utc.day,
          utc.hour + 7,
          utc.minute,
        ),
      );
      expect(displayed, '08:00');
    });

    test('menggunakan format 24 jam dengan nol di depan', () {
      expect(ChatTime.clock('2026-12-13T01:05:00Z', toLocal: (utc) => utc), '01:05');
    });

    test('menampilkan label Hari ini dan Kemarin dari tanggal lokal', () {
      final now = DateTime(2026, 12, 13, 12);
      DateTime localWib(DateTime utc) => DateTime.utc(utc.year, utc.month, utc.day, utc.hour + 7);
      expect(ChatTime.dayLabel('2026-12-13T00:00:00Z', now: now, toLocal: localWib), 'Hari ini');
      expect(ChatTime.dayLabel('2026-12-12T00:00:00Z', now: now, toLocal: localWib), 'Kemarin');
    });

    test('mengembalikan string kosong untuk timestamp invalid', () {
      expect(ChatTime.clock('bukan-waktu'), isEmpty);
      expect(ChatTime.dayLabel(null), isEmpty);
    });
  });
}
