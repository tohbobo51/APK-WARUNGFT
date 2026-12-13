import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:image_picker/image_picker.dart';
import 'package:image/image.dart' as img;
import 'package:supabase_flutter/supabase_flutter.dart';

const _profileGold = Color(0xFFD9A441);

class ProfileSettingsPage extends StatefulWidget {
  const ProfileSettingsPage({required this.client, required this.profile, this.openAvatarOptions = false, super.key});
  final SupabaseClient client;
  final Map<String, dynamic> profile;
  final bool openAvatarOptions;

  @override
  State<ProfileSettingsPage> createState() => _ProfileSettingsPageState();
}

class _ProfileSettingsPageState extends State<ProfileSettingsPage> {
  late final TextEditingController _username;
  late final TextEditingController _displayName;
  late final TextEditingController _bio;
  late final TextEditingController _freeFireId;
  late final TextEditingController _inGameName;
  late final TextEditingController _teamName;
  late final TextEditingController _teamRepresentative;
  late final TextEditingController _teamId;
  XFile? _photo;
  bool _removePhoto = false;
  bool _busy = false;
  String? _error;

  DateTime? get _usernameChangedAt => DateTime.tryParse(widget.profile['username_changed_at']?.toString() ?? '')?.toLocal();
  bool get _usernameCanChange {
    final changedAt = _usernameChangedAt;
    return changedAt == null || DateTime.now().isAfter(changedAt.add(const Duration(days: 7)));
  }

  @override
  void initState() {
    super.initState();
    _username = TextEditingController(text: (widget.profile['username'] ?? '').toString());
    _displayName = TextEditingController(text: (widget.profile['display_name'] ?? '').toString());
    _bio = TextEditingController(text: (widget.profile['bio'] ?? '').toString());
    _freeFireId = TextEditingController(text: (widget.profile['free_fire_id'] ?? '').toString());
    _inGameName = TextEditingController(text: (widget.profile['in_game_name'] ?? '').toString());
    _teamName = TextEditingController(text: (widget.profile['default_team_name'] ?? '').toString());
    _teamRepresentative = TextEditingController(text: (widget.profile['default_team_representative'] ?? '').toString());
    _teamId = TextEditingController(text: (widget.profile['default_team_id'] ?? '').toString());
    if (widget.openAvatarOptions) {
      WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) _avatarOptions(); });
    }
  }

  @override
  void dispose() {
    _username.dispose();
    _displayName.dispose();
    _bio.dispose();
    _freeFireId.dispose();
    _inGameName.dispose();
    _teamName.dispose();
    _teamRepresentative.dispose();
    _teamId.dispose();
    super.dispose();
  }

  Future<void> _avatarOptions() async {
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(child: Wrap(children: [
        ListTile(leading: const Icon(Icons.photo_library_outlined), title: const Text('Pilih foto dari galeri'), onTap: () => Navigator.pop(context, 'pick')),
        if (widget.profile['avatar_path'] != null || _photo != null)
          ListTile(leading: const Icon(Icons.delete_outline, color: Colors.red), title: const Text('Hapus foto profil'), onTap: () => Navigator.pop(context, 'remove')),
        ListTile(leading: const Icon(Icons.close), title: const Text('Batal'), onTap: () => Navigator.pop(context)),
      ])),
    );
    if (action == 'remove') {
      setState(() { _removePhoto = true; _photo = null; _error = null; });
      return;
    }
    if (action == 'pick') {
      try {
        final picked = await ImagePicker().pickImage(source: ImageSource.gallery, imageQuality: 95, maxWidth: 1600);
        if (picked != null && mounted) {
          setState(() { _photo = picked; _removePhoto = false; _error = null; });
        }
      } catch (_) {
        if (mounted) setState(() => _error = 'Galeri tidak dapat dibuka. Periksa izin aplikasi.');
      }
    }
  }

  String _usernameCooldownText() {
    final changed = _usernameChangedAt;
    if (changed == null || _usernameCanChange) return '';
    final available = changed.add(const Duration(days: 7));
    final local = available.toLocal();
    return 'Username dapat diubah lagi pada ${local.day.toString().padLeft(2, '0')}/${local.month.toString().padLeft(2, '0')}/${local.year}.';
  }

  Future<void> _save() async {
    final username = _username.text.trim().toLowerCase();
    if (!RegExp(r'^[a-z0-9._]{3,20}$').hasMatch(username)) {
      setState(() => _error = 'Username harus 3–20 karakter: huruf kecil, angka, titik, atau garis bawah.');
      return;
    }
    if (username != (widget.profile['username'] ?? '').toString() && !_usernameCanChange) {
      setState(() => _error = _usernameCooldownText());
      return;
    }
    if (_displayName.text.trim().isEmpty) {
      setState(() => _error = 'Nama tampilan wajib diisi.');
      return;
    }
    final ffid = _freeFireId.text.trim();
    if (ffid.isNotEmpty && !RegExp(r'^[0-9]{5,20}$').hasMatch(ffid)) {
      setState(() => _error = 'ID Free Fire harus berisi 5–20 digit angka.');
      return;
    }
    if (_teamName.text.trim().length > 60 || _teamRepresentative.text.trim().length > 60 || _teamId.text.trim().length > 30) {
      setState(() => _error = 'Nama tim/perwakilan maksimal 60 karakter dan ID tim maksimal 30 karakter.');
      return;
    }

    setState(() { _busy = true; _error = null; });
    final oldAvatarPath = widget.profile['avatar_path'] as String?;
    String? uploadedPath;
    try {
      final userId = widget.client.auth.currentUser!.id;
      String? newAvatarPath = oldAvatarPath;
      final avatarUpdatedAt = _photo != null || _removePhoto ? DateTime.now().toUtc().toIso8601String() : widget.profile['avatar_updated_at'];
      if (_removePhoto) {
        newAvatarPath = null;
      } else if (_photo != null) {
        final sourceBytes = await _photo!.readAsBytes();
        final decoded = img.decodeImage(sourceBytes);
        if (decoded == null) throw const FormatException('Format foto tidak didukung. Pilih JPG atau PNG.');
        final square = img.copyResizeCropSquare(decoded, size: 256);
        final bytes = Uint8List.fromList(img.encodeJpg(square, quality: 70));
        uploadedPath = '$userId/avatar.jpg';
        await widget.client.storage.from('avatars').uploadBinary(
          uploadedPath,
          bytes,
          fileOptions: const FileOptions(upsert: true, contentType: 'image/jpeg'),
        );
        newAvatarPath = uploadedPath;
      }
      await widget.client.from('profiles').update({
        'username': username,
        'display_name': _displayName.text.trim(),
        'bio': _bio.text.trim(),
        'free_fire_id': ffid,
        'in_game_name': _inGameName.text.trim(),
        'default_team_name': _teamName.text.trim().isEmpty ? null : _teamName.text.trim(),
        'default_team_representative': _teamRepresentative.text.trim().isEmpty ? null : _teamRepresentative.text.trim(),
        'default_team_id': _teamId.text.trim().isEmpty ? null : _teamId.text.trim(),
        'avatar_path': newAvatarPath,
        'avatar_updated_at': avatarUpdatedAt,
      }).eq('id', userId);

      if (oldAvatarPath != null && oldAvatarPath != newAvatarPath) {
        try { await widget.client.storage.from('avatars').remove([oldAvatarPath]); } catch (_) {}
      }
      final refreshed = await widget.client.from('profiles').select().eq('id', userId).single();
      if (mounted) Navigator.of(context).pop(Map<String, dynamic>.from(refreshed));
    } on FormatException catch (e) {
      if (uploadedPath != null && uploadedPath != oldAvatarPath) {
        try { await widget.client.storage.from('avatars').remove([uploadedPath]); } catch (_) {}
      }
      if (mounted) setState(() => _error = e.message);
    } on PostgrestException catch (e) {
      if (uploadedPath != null && uploadedPath != oldAvatarPath) {
        try { await widget.client.storage.from('avatars').remove([uploadedPath]); } catch (_) {}
      }
      if (!mounted) return;
      final message = e.message.contains('USERNAME_COOLDOWN')
          ? _usernameCooldownText()
          : e.code == '23505'
              ? 'Username sudah digunakan. Pilih username lain.'
              : 'Profil gagal disimpan. Periksa koneksi lalu coba kembali.';
      setState(() => _error = message);
    } catch (_) {
      if (uploadedPath != null && uploadedPath != oldAvatarPath) {
        try { await widget.client.storage.from('avatars').remove([uploadedPath]); } catch (_) {}
      }
      if (mounted) setState(() => _error = 'Profil gagal disimpan. Periksa koneksi dan kebijakan server.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final avatarPath = _removePhoto ? null : widget.profile['avatar_path'] as String?;
    ImageProvider? image;
    if (_photo != null) image = FileImage(File(_photo!.path));
    else if (avatarPath != null) {
      final url = widget.client.storage.from('avatars').getPublicUrl(avatarPath);
      image = CachedNetworkImageProvider(Uri.parse(url).replace(queryParameters: {'v': (widget.profile['avatar_updated_at'] ?? '').toString()}).toString());
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Pengaturan profil')),
      body: SafeArea(child: ListView(padding: const EdgeInsets.all(20), children: [
        Center(child: InkWell(
          onTap: _busy ? null : _avatarOptions,
          borderRadius: BorderRadius.circular(60),
          child: CircleAvatar(
            radius: 48,
            backgroundColor: _profileGold.withValues(alpha: .2),
            backgroundImage: image,
            child: image == null ? const Icon(Icons.person, size: 48, color: _profileGold) : null,
          ),
        )),
        const SizedBox(height: 8),
        const Center(child: Text('Ketuk foto untuk memilih atau menghapus')),
        const SizedBox(height: 22),
        TextField(
          controller: _username,
          enabled: _usernameCanChange,
          autocorrect: false,
          decoration: InputDecoration(
            labelText: 'Username', prefixText: '@',
            helperText: _usernameCanChange ? 'Username dapat diubah satu kali setiap 7 hari.' : _usernameCooldownText(),
          ),
        ),
        const SizedBox(height: 14),
        TextField(controller: _displayName, textCapitalization: TextCapitalization.words, maxLength: 60, decoration: const InputDecoration(labelText: 'Nama tampilan')),
        const SizedBox(height: 14),
        TextField(controller: _bio, maxLength: 300, maxLines: 3, decoration: const InputDecoration(labelText: 'Bio (opsional)')),
        const SizedBox(height: 14),
        TextField(controller: _freeFireId, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'ID Free Fire (opsional)')),
        const SizedBox(height: 14),
        TextField(controller: _inGameName, maxLength: 60, decoration: const InputDecoration(labelText: 'Nama in-game (opsional)')),
        const SizedBox(height: 18),
        Text('Data default pendaftaran turnamen', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        const Text('Data ini hanya menjadi isian awal yang bisa Anda ubah saat mendaftar. Data ini tidak mendaftarkan tim secara otomatis.'),
        const SizedBox(height: 12),
        TextField(controller: _teamName, maxLength: 60, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Nama tim (opsional)')),
        const SizedBox(height: 12),
        TextField(controller: _teamRepresentative, maxLength: 60, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Nama perwakilan (opsional)')),
        const SizedBox(height: 12),
        TextField(controller: _teamId, maxLength: 30, decoration: const InputDecoration(labelText: 'ID tim (opsional)')),
        if (_error != null) Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ),
        const SizedBox(height: 20),
        ElevatedButton(onPressed: _busy ? null : _save, child: Text(_busy ? 'Menyimpan…' : 'Simpan perubahan')),
      ])),
    );
  }
}
