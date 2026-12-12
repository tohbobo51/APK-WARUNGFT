/// Formatting helpers for UTC timestamps displayed in the device's local time.
class ChatTime {
  ChatTime._();

  static DateTime? localDateTime(
    dynamic value, {
    DateTime Function(DateTime utc)? toLocal,
  }) {
    final parsed = DateTime.tryParse(value?.toString() ?? '');
    if (parsed == null) return null;
    return (toLocal ?? (date) => date.toLocal())(parsed);
  }

  static String clock(
    dynamic value, {
    DateTime Function(DateTime utc)? toLocal,
  }) {
    final date = localDateTime(value, toLocal: toLocal);
    if (date == null) return '';
    return '${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
  }

  static String dayLabel(
    dynamic value, {
    DateTime? now,
    DateTime Function(DateTime utc)? toLocal,
  }) {
    final date = localDateTime(value, toLocal: toLocal);
    if (date == null) return '';
    final today = now ?? DateTime.now().toLocal();
    final messageDay = DateTime(date.year, date.month, date.day);
    final todayDay = DateTime(today.year, today.month, today.day);
    final difference = todayDay.difference(messageDay).inDays;
    if (difference == 0) return 'Hari ini';
    if (difference == 1) return 'Kemarin';
    return '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}';
  }

  static bool sameLocalDay(
    dynamic first,
    dynamic second, {
    DateTime Function(DateTime utc)? toLocal,
  }) {
    final a = localDateTime(first, toLocal: toLocal);
    final b = localDateTime(second, toLocal: toLocal);
    return a != null && b != null && a.year == b.year && a.month == b.month && a.day == b.day;
  }
}
