import 'dart:math';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _wizardGold = Color(0xFFD9A441);

class TournamentRegistrationWizard extends StatefulWidget {
  const TournamentRegistrationWizard({required this.client, required this.tournamentId, required this.tournamentName, this.onProfileUpdated, super.key});

  final SupabaseClient client;
  final String tournamentId;
  final String tournamentName;
  final ValueChanged<Map<String, dynamic>>? onProfileUpdated;

  @override
  State<TournamentRegistrationWizard> createState() => _TournamentRegistrationWizardState();
}

class _TournamentRegistrationWizardState extends State<TournamentRegistrationWizard> {
  final _teamName = TextEditingController();
  final _representative = TextEditingController();
  final _teamId = TextEditingController();
  final _submitToken = _uuidV4();
  int _step = 0;
  bool _loadingProfile = true;
  bool _saveDefaults = false;
  bool _submitting = false;
  String? _error;
  String? _submittedId;

  @override
  void initState() {
    super.initState();
    _loadDefaults();
  }

  @override
  void dispose() {
    _teamName.dispose();
    _representative.dispose();
    _teamId.dispose();
    super.dispose();
  }

  Future<void> _loadDefaults() async {
    try {
      final row = await widget.client
          .from('profiles')
          .select('default_team_name,default_team_representative,default_team_id')
          .eq('id', widget.client.auth.currentUser!.id)
          .maybeSingle();
      if (row != null) {
        _teamName.text = (row['default_team_name'] ?? '').toString();
        _representative.text = (row['default_team_representative'] ?? '').toString();
        _teamId.text = (row['default_team_id'] ?? '').toString();
        _saveDefaults = _teamName.text.isNotEmpty || _representative.text.isNotEmpty || _teamId.text.isNotEmpty;
      }
    } catch (_) {
      // The fields remain editable even if loading profile defaults fails.
    }
    if (mounted) setState(() => _loadingProfile = false);
  }

  bool _validateDetails() {
    final team = _teamName.text.trim();
    final representative = _representative.text.trim();
    final teamId = _teamId.text.trim();
    if (team.isEmpty || representative.isEmpty) {
      setState(() => _error = 'Nama tim dan nama perwakilan wajib diisi.');
      return false;
    }
    if (team.length > 60 || representative.length > 60 || teamId.length > 30) {
      setState(() => _error = 'Nama tim/perwakilan maksimal 60 karakter dan ID tim maksimal 30 karakter.');
      return false;
    }
    setState(() => _error = null);
    return true;
  }

  void _next() {
    if (_step == 0 && !_validateDetails()) return;
    setState(() {
      _error = null;
      _step = (_step + 1).clamp(0, 2).toInt();
    });
  }

  void _back() {
    if (_submitting) return;
    setState(() {
      _error = null;
      _step = (_step - 1).clamp(0, 2).toInt();
    });
  }

  Future<void> _confirmAndSubmit() async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Kirim permintaan pendaftaran?'),
        content: const Text('Permintaan akan dicatat di aplikasi. Ini belum mengunci slot, memverifikasi pembayaran, memasukkan Anda ke grup, atau menyinkronkan roster ke hitungpoint.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Periksa lagi')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Kirim permintaan')),
        ],
      ),
    );
    if (accepted == true) await _submit();
  }

  Future<void> _submit() async {
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final response = await widget.client.rpc('submit_tournament_registration_request', params: {
        'p_tournament_id': widget.tournamentId,
        'p_tournament_name': widget.tournamentName,
        'p_team_name': _teamName.text.trim(),
        'p_representative_name': _representative.text.trim(),
        'p_team_id': _teamId.text.trim().isEmpty ? null : _teamId.text.trim(),
        'p_save_profile': _saveDefaults,
        'p_submit_token': _submitToken,
      });
      if (_saveDefaults) {
        try {
          final profile = await widget.client.from('profiles').select().eq('id', widget.client.auth.currentUser!.id).single();
          widget.onProfileUpdated?.call(Map<String, dynamic>.from(profile));
        } catch (_) {}
      }
      if (!mounted) return;
      setState(() {
        _submittedId = response.toString();
        _submitting = false;
      });
    } on PostgrestException catch (error) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = error.message.contains('Tournament request')
            ? 'Permintaan belum tersimpan. Periksa kembali data dan coba lagi.'
            : 'Permintaan belum tersimpan. Pastikan aplikasi dan basis data sudah diperbarui, lalu coba lagi.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = 'Permintaan belum tersimpan. Periksa koneksi lalu coba lagi.';
      });
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Daftar turnamen')),
        body: _submittedId != null ? _successView() : Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
            child: Row(children: [
              for (var index = 0; index < 3; index++) ...[
                Expanded(child: Container(height: 4, decoration: BoxDecoration(color: index <= _step ? _wizardGold : Theme.of(context).colorScheme.outlineVariant, borderRadius: BorderRadius.circular(4)))),
                if (index < 2) const SizedBox(width: 8),
              ],
            ]),
          ),
          Padding(padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8), child: Align(alignment: Alignment.centerLeft, child: Text('Tahap ${_step + 1} dari 3 · ${widget.tournamentName}', style: Theme.of(context).textTheme.titleSmall))),
          Expanded(child: AnimatedSwitcher(duration: const Duration(milliseconds: 180), child: _step == 0 ? _detailsStep() : _step == 1 ? _reviewStep() : _confirmStep())),
          if (_error != null) Padding(padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4), child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
          SafeArea(top: false, child: Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 14), child: Row(children: [
            if (_step > 0) OutlinedButton(onPressed: _submitting ? null : _back, child: const Text('Kembali')),
            if (_step > 0) const SizedBox(width: 10),
            Expanded(child: FilledButton(
              onPressed: _submitting ? null : _step == 2 ? _confirmAndSubmit : _next,
              child: _submitting
                  ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : Text(_step == 0 ? 'Tinjau data' : _step == 1 ? 'Lanjut konfirmasi' : 'Konfirmasi pendaftaran'),
            )),
          ]))),
        ]),
      );

  Widget _detailsStep() => ListView(key: const ValueKey('details'), padding: const EdgeInsets.fromLTRB(20, 8, 20, 20), children: [
        Text('Isi data tim', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        Text('Data profil yang tersimpan digunakan sebagai isian awal. Anda tetap bisa mengganti nilainya untuk seri ini.', style: Theme.of(context).textTheme.bodyMedium),
        if (_loadingProfile) const Padding(padding: EdgeInsets.only(top: 14), child: LinearProgressIndicator()),
        const SizedBox(height: 20),
        TextField(controller: _teamName, maxLength: 60, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Nama tim', hintText: 'Contoh: WarungFT Alpha', prefixIcon: Icon(Icons.groups_outlined))),
        const SizedBox(height: 12),
        TextField(controller: _representative, maxLength: 60, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Nama perwakilan', prefixIcon: Icon(Icons.person_outline))),
        const SizedBox(height: 12),
        TextField(controller: _teamId, maxLength: 30, decoration: const InputDecoration(labelText: 'ID tim (opsional)', prefixIcon: Icon(Icons.tag))),
      ]);

  Widget _reviewStep() => ListView(key: const ValueKey('review'), padding: const EdgeInsets.fromLTRB(20, 8, 20, 20), children: [
        Text('Tinjau data tim', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
        const SizedBox(height: 14),
        Card(child: Column(children: [
          ListTile(leading: const Icon(Icons.emoji_events_outlined), title: const Text('Seri turnamen'), subtitle: Text(widget.tournamentName)),
          const Divider(height: 1),
          ListTile(leading: const Icon(Icons.groups_outlined), title: const Text('Nama tim'), subtitle: Text(_teamName.text.trim())),
          ListTile(leading: const Icon(Icons.person_outline), title: const Text('Perwakilan'), subtitle: Text(_representative.text.trim())),
          ListTile(leading: const Icon(Icons.tag), title: const Text('ID tim'), subtitle: Text(_teamId.text.trim().isEmpty ? 'Tidak diisi' : _teamId.text.trim())),
        ])),
        const SizedBox(height: 12),
        SwitchListTile(
          value: _saveDefaults,
          onChanged: (value) => setState(() => _saveDefaults = value),
          title: const Text('Simpan data ini ke profil'),
          subtitle: const Text('Agar terisi otomatis saat mendaftar lagi. Pilihan ini bisa diubah kapan saja di profil.'),
          secondary: const Icon(Icons.save_outlined),
          contentPadding: const EdgeInsets.symmetric(horizontal: 8),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(onPressed: () => setState(() { _step = 0; _error = null; }), icon: const Icon(Icons.edit_outlined), label: const Text('Ubah data sebelum konfirmasi')),
      ]);

  Widget _confirmStep() => ListView(key: const ValueKey('confirm'), padding: const EdgeInsets.fromLTRB(20, 8, 20, 20), children: [
        Text('Konfirmasi permintaan', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
        const SizedBox(height: 14),
        Card(color: Theme.of(context).colorScheme.primaryContainer, child: const Padding(padding: EdgeInsets.all(16), child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.info_outline),
          SizedBox(width: 12),
          Expanded(child: Text('Ini adalah permintaan pendaftaran, bukan konfirmasi slot. Kapasitas, QRIS/pembayaran, keanggotaan grup, dan sinkronisasi roster ke hitungpoint belum terhubung.')),
        ]))),
        const SizedBox(height: 12),
        Card(child: Column(children: [
          ListTile(title: const Text('Seri turnamen'), subtitle: Text(widget.tournamentName)),
          ListTile(title: const Text('Tim / perwakilan'), subtitle: Text('${_teamName.text.trim()} · ${_representative.text.trim()}')),
          ListTile(title: const Text('ID tim'), subtitle: Text(_teamId.text.trim().isEmpty ? 'Tidak diisi' : _teamId.text.trim())),
          ListTile(leading: Icon(_saveDefaults ? Icons.check_circle_outline : Icons.remove_circle_outline), title: const Text('Simpan ke profil'), subtitle: Text(_saveDefaults ? 'Ya, data default akan diperbarui saat permintaan dicatat.' : 'Tidak, profil tidak diubah.')),
        ])),
      ]);

  Widget _successView() => SafeArea(child: Center(child: SingleChildScrollView(padding: const EdgeInsets.all(24), child: Column(mainAxisSize: MainAxisSize.min, children: [
        const CircleAvatar(radius: 34, backgroundColor: _wizardGold, child: Icon(Icons.check, size: 38, color: Colors.black)),
        const SizedBox(height: 18),
        Text('Permintaan tercatat', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold), textAlign: TextAlign.center),
        const SizedBox(height: 10),
        Text('Permintaan untuk ${widget.tournamentName} sudah disimpan. Statusnya masih menunggu pengaturan kapasitas, verifikasi pembayaran, grup sesi, dan roster hitungpoint.', textAlign: TextAlign.center),
        const SizedBox(height: 12),
        SelectableText('ID permintaan: $_submittedId', textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 20),
        FilledButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Selesai')),
      ]))));
}

String _uuidV4() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}
