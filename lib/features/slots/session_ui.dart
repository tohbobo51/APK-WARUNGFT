import 'package:flutter/material.dart';

import '../chat/chat_time.dart';

const waGold = Color(0xFFD9A441);

String nameOrUsername(dynamic display, dynamic username) {
  final d = (display ?? '').toString().trim();
  if (d.isNotEmpty) return d;
  final u = (username ?? '').toString().trim();
  return u.isNotEmpty ? '@$u' : 'Pengguna';
}

String infoTime(dynamic value) => value == null ? '' : '${ChatTime.dayLabel(value)}, ${ChatTime.clock(value)}';
