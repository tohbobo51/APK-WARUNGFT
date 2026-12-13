import 'package:flutter/material.dart';

const _botGold = Color(0xFFD9A441);

class OfficialBotPage extends StatefulWidget {
  const OfficialBotPage({required this.displayName, required this.onOpenSlots, super.key});

  final String displayName;
  final VoidCallback onOpenSlots;

  @override
  State<OfficialBotPage> createState() => _OfficialBotPageState();
}

class _BotLine {
  const _BotLine(this.text, {this.user = false, this.menu = false});
  final String text;
  final bool user;
  final bool menu;
}

class _OfficialBotPageState extends State<OfficialBotPage> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  bool _keyboardVisible = true;
  late final List<_BotLine> _lines;

  @override
  void initState() {
    super.initState();
    final name = widget.displayName.trim();
    _lines = [
      _BotLine('Halo${name.isEmpty ? '' : ', $name'}! Saya Bot Asisten Resmi WarungFT. Saya bisa membantu membuka sesi turnamen dan menjelaskan alur yang tersedia.', menu: true),
    ];
  }

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _reply(String text) {
    final value = text.trim();
    if (value.isEmpty) return;
    final command = value.toLowerCase();
    final openSlots = command == 'daftar' || command.contains('daftar sesi') || command.contains('slot') || command.contains('sesi turnamen');
    setState(() {
      _lines.add(_BotLine(value, user: true));
      if (openSlots) {
        _lines.add(const _BotLine('Saya membuka daftar seri turnamen. Wizard bisa mencatat permintaan pendaftaran, tetapi kapasitas slot, pembayaran, grup sesi, dan roster hitungpoint belum dikonfirmasi otomatis.'));
      } else if (command.contains('cara daftar')) {
        _lines.add(const _BotLine('Pilih seri, isi atau ubah data tim/perwakilan/ID, pilih apakah data ingin disimpan di profil, lalu tinjau dan konfirmasi. Permintaan yang tersimpan belum berarti slot diterima atau pembayaran terverifikasi.'));
      } else if (command.contains('protes') || command.contains('bukti')) {
        _lines.add(const _BotLine('Antrean laporan/protes beserta unggahan bukti belum tersedia. Jangan kirim data sensitif di chat umum; fitur ini perlu backend dan akses admin terlebih dahulu.'));
      } else if (command.contains('bayar') || command.contains('qris')) {
        _lines.add(const _BotLine('Pembayaran QRIS belum aktif. Tombol simulasi pembayaran akan disediakan hanya setelah mode uji dan pencatatan server siap; pesan ini bukan bukti pembayaran.'));
      } else if (command.contains('aturan') || command.contains('rules')) {
        _lines.add(const _BotLine('Aturan final akan mengikuti aturan yang dipasang admin pada sesi/grup terkait. Belum ada aturan sesi yang terhubung ke bot.'));
      } else {
        _lines.add(const _BotLine('Pilih salah satu menu cepat di bawah. Saya akan memberi tahu dengan jelas jika sebuah proses belum aktif.'));
      }
    });
    _input.clear();
    if (openSlots) {
      _openSlots();
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.animateTo(_scroll.position.maxScrollExtent, duration: const Duration(milliseconds: 240), curve: Curves.easeOut);
    });
  }

  void _handleQuick(String label) {
    if (label == 'Daftar sesi') {
      _openSlots();
    } else {
      _reply(label);
    }
  }

  void _openSlots() {
    Navigator.of(context).pop();
    widget.onOpenSlots();
  }

  Widget _quickButton(String text, IconData icon) => OutlinedButton.icon(
        onPressed: () => _handleQuick(text),
        icon: Icon(icon, size: 18),
        label: Text(text),
        style: OutlinedButton.styleFrom(alignment: Alignment.centerLeft, padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12)),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          titleSpacing: 0,
          title: Row(children: [
            const CircleAvatar(backgroundColor: _botGold, child: Icon(Icons.smart_toy_outlined, color: Colors.black)),
            const SizedBox(width: 10),
            const Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Bot Asisten Resmi', style: TextStyle(fontSize: 17)),
              Text('Akun resmi · chat tetap', style: TextStyle(fontSize: 12, color: Colors.greenAccent)),
            ])),
            const Icon(Icons.push_pin, size: 18),
            const SizedBox(width: 4),
            const Icon(Icons.lock, size: 17),
            const SizedBox(width: 12),
          ]),
        ),
        body: Column(children: [
          Expanded(child: ListView.builder(
            controller: _scroll,
            padding: const EdgeInsets.fromLTRB(14, 16, 14, 12),
            itemCount: _lines.length,
            itemBuilder: (context, index) {
              final line = _lines[index];
              return Align(
                alignment: line.user ? Alignment.centerRight : Alignment.centerLeft,
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 330),
                  margin: const EdgeInsets.only(bottom: 12),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: line.user ? _botGold.withValues(alpha: .18) : Theme.of(context).colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(18),
                    border: line.menu ? Border.all(color: _botGold.withValues(alpha: .5)) : null,
                  ),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    if (!line.user) const Text('BOT ASISTEN RESMI', style: TextStyle(color: _botGold, fontSize: 10, fontWeight: FontWeight.bold, letterSpacing: .7)),
                    if (!line.user) const SizedBox(height: 6),
                    Text(line.text),
                    if (line.menu) ...[
                      const SizedBox(height: 12),
                      Wrap(spacing: 8, runSpacing: 8, children: [
                        _inlineAction('Pilih sesi turnamen', Icons.event_available_outlined, _openSlots),
                        _inlineAction('Cara daftar', Icons.help_outline, () => _reply('Cara daftar')),
                        _inlineAction('Pembayaran', Icons.qr_code_2, () => _reply('Pembayaran')),
                        _inlineAction('Protes & bukti', Icons.report_gmailerrorred_outlined, () => _reply('Protes & bukti')),
                      ]),
                    ],
                  ]),
                ),
              );
            },
          )),
          if (_keyboardVisible)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(12, 9, 12, 4),
              decoration: BoxDecoration(color: Theme.of(context).colorScheme.surface, border: Border(top: BorderSide(color: Theme.of(context).dividerColor))),
              child: Wrap(spacing: 8, runSpacing: 8, children: [
                _quickButton('Daftar sesi', Icons.event),
                _quickButton('Aturan', Icons.menu_book_outlined),
                _quickButton('Pembayaran', Icons.qr_code_2),
                _quickButton('Protes & bukti', Icons.flag_outlined),
              ]),
            ),
          SafeArea(top: false, child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
            child: Row(children: [
              IconButton(tooltip: _keyboardVisible ? 'Sembunyikan menu cepat' : 'Tampilkan menu cepat', onPressed: () => setState(() => _keyboardVisible = !_keyboardVisible), icon: Icon(_keyboardVisible ? Icons.keyboard_hide_outlined : Icons.keyboard_alt_outlined)),
              Expanded(child: TextField(controller: _input, textInputAction: TextInputAction.send, onSubmitted: _reply, decoration: const InputDecoration(hintText: 'Tanya Bot Asisten…', isDense: true, filled: true, border: OutlineInputBorder(borderRadius: BorderRadius.all(Radius.circular(24)), borderSide: BorderSide.none)))),
              const SizedBox(width: 8),
              IconButton.filled(onPressed: () => _reply(_input.text), icon: const Icon(Icons.send)),
            ]),
          )),
        ]),
      );

  Widget _inlineAction(String label, IconData icon, VoidCallback action) => ActionChip(
        avatar: Icon(icon, size: 17),
        label: Text(label),
        onPressed: action,
        side: BorderSide(color: _botGold.withValues(alpha: .55)),
      );
}
