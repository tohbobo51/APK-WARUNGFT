import 'dart:async';
import 'dart:io';

import 'package:app_links/app_links.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'features/app_gate/app_gate.dart';
import 'features/chat/chat_page.dart';
import 'features/chat/chat_room.dart';
import 'features/chat/contact_info.dart';
import 'features/notifications/crash_reporting.dart';
import 'features/notifications/push_service.dart';
import 'features/groups/groups_page.dart';
import 'features/admin/admin_page.dart';
import 'features/profile/profile_settings_page.dart';
import 'features/score/score_page.dart';
import 'features/slots/slots_page.dart';

final supabase = Supabase.instance.client;
final rootNavigatorKey = GlobalKey<NavigatorState>();
const gold = Color(0xFFD9A441);

/// Kode undangan yang diterima lewat App Link sebelum pengguna masuk.
String? pendingInviteCode;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await dotenv.load(fileName: '.env');
  final url = dotenv.env['SUPABASE_URL'] ?? '';
  final key = dotenv.env['SUPABASE_ANON_KEY'] ?? '';
  if (url.isEmpty || key.isEmpty) {
    runApp(const ConfigErrorApp());
    return;
  }
  await Supabase.initialize(url: url, anonKey: key);
  await PushService.init();
  await CrashReporting.init();
  supabase.auth.onAuthStateChange.listen((state) {
    if (state.event == AuthChangeEvent.signedOut) PushService.stop();
  });
  runApp(const ConfiguredApp());
}

class ConfigErrorApp extends StatelessWidget {
  const ConfigErrorApp({super.key});
  @override
  Widget build(BuildContext context) => const MaterialApp(
        home: Scaffold(body: Center(child: Padding(
          padding: EdgeInsets.all(24),
          child: Text('Konfigurasi Supabase belum diisi. Periksa file .env.'),
        ))),
      );
}
class ConfiguredApp extends StatefulWidget {
  const ConfiguredApp({super.key});
  State<ConfiguredApp> createState() => _ConfiguredAppState();
}

class _ConfiguredAppState extends State<ConfiguredApp> {
  ThemeMode mode = ThemeMode.dark;
  void toggleTheme() => setState(() => mode = mode == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark);

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Chat WarungFT',
        navigatorKey: rootNavigatorKey,
        scaffoldMessengerKey: pushMessengerKey,
        debugShowCheckedModeBanner: false,
        themeMode: mode,
        theme: _theme(Brightness.light),
        darkTheme: _theme(Brightness.dark),
        home: AuthGate(toggleTheme: toggleTheme, isDark: mode == ThemeMode.dark),
      );

  ThemeData _theme(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final scheme = ColorScheme.fromSeed(seedColor: gold, brightness: brightness,
      surface: dark ? const Color(0xFF151515) : const Color(0xFFFFFBF2));
    return ThemeData(useMaterial3: true, colorScheme: scheme,
      scaffoldBackgroundColor: dark ? const Color(0xFF101010) : const Color(0xFFFFFBF2),
      appBarTheme: const AppBarTheme(centerTitle: false),
      inputDecorationTheme: InputDecorationTheme(
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
        filled: true, contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14)),
      elevatedButtonTheme: ElevatedButtonThemeData(style: ElevatedButton.styleFrom(
        backgroundColor: gold, foregroundColor: Colors.black, minimumSize: const Size.fromHeight(50),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)))),
    );
  }
}

/// Membuka chat terkait dari payload notifikasi (type & chat_id).
Future<void> openChatFromPayload(Map<String, dynamic> data) async {
  final type = data['type']?.toString();
  final chatId = data['chat_id']?.toString();
  if (type == null || chatId == null) return;
  final me = supabase.auth.currentUser?.id;
  if (me == null) return;
  final navigator = rootNavigatorKey.currentState;
  if (navigator == null) return;
  try {
    if (type == 'direct') {
      final conv = await supabase.from('direct_conversations').select('id,user_a,user_b').eq('id', chatId).maybeSingle();
      if (conv == null) return;
      final userA = conv['user_a'].toString();
      final userB = conv['user_b'].toString();
      // Hanya anggota chat yang boleh membuka percakapan ini.
      if (userA != me && userB != me) return;
      final partnerId = userA == me ? userB : userA;
      final profile = await supabase.from('profiles').select('id,username,display_name,avatar_path,avatar_updated_at').eq('id', partnerId).maybeSingle();
      if (profile == null) return;
      navigator.push(MaterialPageRoute<void>(
        builder: (_) => DirectChatPage(client: supabase, conversationId: chatId, partner: Map<String, dynamic>.from(profile)),
      ));
    } else if (type == 'group') {
      final group = await supabase.from('chat_groups').select('id,name,description,photo_path,visibility,created_by,created_at,archived_at,chat_locked,lock_at,unlock_at,announcement_only,join_approval_required,slow_mode_seconds').eq('id', chatId).maybeSingle();
      if (group == null) return;
      final membership = await supabase.from('group_memberships').select('member_role').eq('group_id', chatId).eq('user_id', me).maybeSingle();
      if (membership == null) return; // bukan anggota grup
      group['_member_role'] = membership['member_role'];
      navigator.push(MaterialPageRoute<void>(
        builder: (_) => GroupRoom(client: supabase, group: Map<String, dynamic>.from(group), globalAdmin: false),
      ));
    }
  } catch (_) {}
}

/// Menangani tautan undangan https://hitungpointv2.vercel.app/g/CODE.
Future<void> handleInviteLink(Uri? uri) async {
  if (uri == null) return;
  if (uri.host != 'hitungpointv2.vercel.app') return;
  final segments = uri.pathSegments;
  if (segments.length < 2 || segments.first != 'g') return;
  final code = segments[1].split('?').first;
  if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(code)) return;
  if (supabase.auth.currentUser == null) {
    pendingInviteCode = code;
    return;
  }
  await joinInviteCode(code);
}

Future<void> joinInviteCode(String code) async {
  final context = rootNavigatorKey.currentContext;
  if (context == null) return;
  final ok = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('Bergabung ke grup'),
      content: const Text('Tautan ini mengundang Anda bergabung ke grup di Chat WarungFT. Lanjutkan?'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Batal')),
        FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Gabung')),
      ],
    ),
  );
  if (ok != true) return;
  try {
    final result = await supabase.rpc('join_group_by_invite', params: {'p_token': code});
    if (!rootNavigatorKey.currentContext!.mounted) return;
    ScaffoldMessenger.of(rootNavigatorKey.currentContext!).showSnackBar(SnackBar(
      content: Text(result == 'request' ? 'Permintaan bergabung dikirim; menunggu persetujuan admin.' : 'Berhasil bergabung ke grup.'),
    ));
  } catch (_) {
    final ctx = rootNavigatorKey.currentContext;
    if (ctx == null || !ctx.mounted) return;
    ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(content: Text('Undangan tidak valid atau sudah kedaluwarsa.')));
  }
}

class AuthGate extends StatelessWidget {
  const AuthGate({required this.toggleTheme, required this.isDark, super.key});
  final VoidCallback toggleTheme;
  final bool isDark;
  @override
  Widget build(BuildContext context) => StreamBuilder<AuthState>(
    stream: supabase.auth.onAuthStateChange,
    builder: (context, snapshot) {
      final session = supabase.auth.currentSession;
      if (session == null) return OtpLogin(toggleTheme: toggleTheme, isDark: isDark);
      return FutureBuilder<Map<String, dynamic>?>(
        future: supabase.from('profiles').select().eq('id', session.user.id).maybeSingle(),
        builder: (context, profile) {
          if (profile.connectionState != ConnectionState.done) return const LoadingPage();
          if (profile.hasError) return ErrorPage(message: 'Profil gagal dimuat: ${profile.error}');
          final row = profile.data;
          if (row == null || row['username'] == null || (row['username'] as String).isEmpty) {
            return ProfileSetup(toggleTheme: toggleTheme, isDark: isDark);
          }
          return AppGate(client: supabase, role: (row['role'] ?? 'user').toString(),
            child: HomeShell(profile: row, toggleTheme: toggleTheme, isDark: isDark));
        },
      );
    },
  );
}

class OtpLogin extends StatefulWidget {
  const OtpLogin({required this.toggleTheme, required this.isDark, super.key});
  final VoidCallback toggleTheme;
  final bool isDark;
  @override
  State<OtpLogin> createState() => _OtpLoginState();
}
class _OtpLoginState extends State<OtpLogin> {
  final email = TextEditingController();
  final code = TextEditingController();
  bool sent = false, busy = false;
  String? error;
  Future<void> sendCode() async {
    setState(() { busy = true; error = null; });
    try {
      await supabase.auth.signInWithOtp(email: email.text.trim(), shouldCreateUser: true);
      setState(() => sent = true);
    } on AuthException catch (e) {
      if (mounted) setState(() => error = 'Supabase menolak permintaan: ${e.message}');
    } on SocketException {
      if (mounted) setState(() => error = 'Tidak dapat terhubung ke internet. Periksa koneksi lalu coba lagi.');
    } catch (e) {
      if (mounted) setState(() => error = 'Permintaan OTP gagal: $e');
    }
    finally { if (mounted) setState(() => busy = false); }
  }
  Future<void> verify() async {
    if (!RegExp(r'^\d{6}$').hasMatch(code.text.trim())) {
      setState(() => error = 'Kode OTP harus tepat 6 digit.');
      return;
    }
    setState(() { busy = true; error = null; });
    try {
      await supabase.auth.verifyOTP(email: email.text.trim(), token: code.text.trim(), type: OtpType.email);
      final user = supabase.auth.currentUser!;
      final existing = await supabase.from('profiles').select('id').eq('id', user.id).maybeSingle();
      if (existing == null) {
        await supabase.from('profiles').insert({'id': user.id, 'display_name': user.email?.split('@').first ?? '', 'role': 'user'});
      }
    } catch (e) { setState(() => error = 'Kode salah atau kedaluwarsa. Silakan coba lagi.'); }
    finally { if (mounted) setState(() => busy = false); }
  }
  @override
  void dispose() { email.dispose(); code.dispose(); super.dispose(); }
  @override
  Widget build(BuildContext context) => Scaffold(body: SafeArea(child: Center(child: SingleChildScrollView(
    padding: const EdgeInsets.all(24), child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 420),
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Align(alignment: Alignment.centerRight, child: IconButton(onPressed: widget.toggleTheme, icon: Icon(widget.isDark ? Icons.light_mode : Icons.dark_mode))),
      const SizedBox(height: 24), const Icon(Icons.sports_esports, size: 64, color: gold),
      const SizedBox(height: 12), Text('Chat WarungFT', textAlign: TextAlign.center, style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.bold)),
      const SizedBox(height: 8), const Text('Komunitas turnamen Free Fire', textAlign: TextAlign.center),
      const SizedBox(height: 32), TextField(controller: email, keyboardType: TextInputType.emailAddress, enabled: !sent, decoration: const InputDecoration(labelText: 'Alamat email', prefixIcon: Icon(Icons.email_outlined))),
      if (sent) ...[const SizedBox(height: 14), TextField(controller: code, keyboardType: TextInputType.number, maxLength: 6, inputFormatters: [FilteringTextInputFormatter.digitsOnly], decoration: const InputDecoration(labelText: 'Kode OTP (6 digit)', prefixIcon: Icon(Icons.lock_outline)))],
      if (error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
      const SizedBox(height: 18), ElevatedButton(onPressed: busy ? null : (sent ? verify : sendCode), child: Text(busy ? 'Mohon tunggu…' : sent ? 'Verifikasi kode' : 'Kirim kode masuk')),
      if (sent) ...[
        TextButton(onPressed: busy ? null : () => setState(() => sent = false), child: const Text('Ganti email')),
      ],
    ]),
  )))));
}

class ProfileSetup extends StatefulWidget {
  const ProfileSetup({required this.toggleTheme, required this.isDark, super.key});
  final VoidCallback toggleTheme; final bool isDark;
  @override
  State<ProfileSetup> createState() => _ProfileSetupState();
}
class _ProfileSetupState extends State<ProfileSetup> {
  final username = TextEditingController(), displayName = TextEditingController();
  final bio = TextEditingController(), freeFireId = TextEditingController(), inGameName = TextEditingController();
  XFile? photo; bool busy = false; String? error;
  Future<void> pickPhoto() async { final p = await ImagePicker().pickImage(source: ImageSource.gallery, imageQuality: 82, maxWidth: 1280); if (p != null) setState(() => photo = p); }
  Future<void> save() async {
    final u = username.text.trim().toLowerCase();
    if (!RegExp(r'^[a-z0-9._]{3,20}$').hasMatch(u)) { setState(() => error = 'Username harus 3–20 karakter: huruf kecil, angka, titik, atau garis bawah.'); return; }
    if (displayName.text.trim().isEmpty) { setState(() => error = 'Nama tampilan wajib diisi.'); return; }
    setState(() {busy=true; error=null;});
    try {
      final id = supabase.auth.currentUser!.id;
      final old = await supabase.from('profiles').select('id').eq('id', id).maybeSingle();
      String? avatarPath;
      if (photo != null) {
        final source = await photo!.readAsBytes();
        final decoded = img.decodeImage(source);
        if (decoded == null) throw const FormatException('Format foto tidak didukung. Pilih JPG atau PNG.');
        final square = img.copyResizeCropSquare(decoded, size: 256);
        final bytes = img.encodeJpg(square, quality: 70);
        avatarPath = '$id/avatar.jpg';
        await supabase.storage.from('avatars').uploadBinary(avatarPath, bytes, fileOptions: const FileOptions(upsert: true, contentType: 'image/jpeg'));
      }
      final values = {'username': u, 'display_name': displayName.text.trim(), 'bio': bio.text.trim(), 'free_fire_id': freeFireId.text.trim(), 'in_game_name': inGameName.text.trim(), if (avatarPath != null) 'avatar_path': avatarPath, if (avatarPath != null) 'avatar_updated_at': DateTime.now().toUtc().toIso8601String()};
      if (old == null) { await supabase.from('profiles').insert({'id': id, ...values, 'role': 'user'}); }
      else { await supabase.from('profiles').update(values).eq('id', id); }
      await supabase.auth.refreshSession();
      if (mounted) setState(() {});
    } on PostgrestException catch (e) {
      setState(() => error = e.code == '23505' ? 'Username sudah dipakai. Pilih username lain.' : 'Profil gagal disimpan. Periksa koneksi dan kebijakan server.');
    } on FormatException catch (e) { setState(() => error = e.message); }
    catch (_) { setState(() => error = 'Profil gagal disimpan. Periksa koneksi dan konfigurasi foto profil.'); }
    finally { if (mounted) setState(() =>busy=false); }
  }
  @override
  void dispose() { username.dispose(); displayName.dispose(); bio.dispose(); freeFireId.dispose(); inGameName.dispose(); super.dispose(); }
  @override
  Widget build(BuildContext context) => Scaffold(appBar: AppBar(title: const Text('Buat profil')),
    body: SafeArea(child: ListView(padding: const EdgeInsets.all(20), children: [
      const Text('Lengkapi profil untuk mulai menggunakan Chat WarungFT.'), const SizedBox(height: 22),
      Center(child: InkWell(onTap: pickPhoto, child: CircleAvatar(radius: 42, backgroundColor: gold.withValues(alpha:.2), backgroundImage: photo == null ? null : FileImage(File(photo!.path)), child: photo == null ? const Icon(Icons.add_a_photo, color: gold) : null))),
      const SizedBox(height: 20), TextField(controller: username, autocorrect: false, decoration: const InputDecoration(labelText: 'Username unik', prefixText: '@', helperText: '3–20 karakter: a-z, 0-9, titik, garis bawah')),
      const SizedBox(height: 14), TextField(controller: displayName, textCapitalization: TextCapitalization.words, decoration: const InputDecoration(labelText: 'Nama tampilan')),
      const SizedBox(height: 14), TextField(controller: bio, maxLength: 300, maxLines: 3, decoration: const InputDecoration(labelText: 'Bio (opsional)')),
      const SizedBox(height: 14), TextField(controller: freeFireId, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'ID Free Fire (opsional)')),
      const SizedBox(height: 14), TextField(controller: inGameName, decoration: const InputDecoration(labelText: 'Nama in-game (opsional)')),
      if (error != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
      const SizedBox(height: 20), ElevatedButton(onPressed: busy ? null : save, child: Text(busy ? 'Menyimpan…' : 'Simpan profil')),
    ])));
}

class HomeShell extends StatefulWidget {
  const HomeShell({required this.profile, required this.toggleTheme, required this.isDark, super.key});
  final Map<String,dynamic> profile; final VoidCallback toggleTheme; final bool isDark;
  @override State<HomeShell> createState() => _HomeShellState();
}
class _HomeShellState extends State<HomeShell> {
  int selected=0;
  late Map<String,dynamic> currentProfile;
  StreamSubscription<Uri>? _appLinksSub;

  @override void initState() {
    super.initState();
    currentProfile=Map<String,dynamic>.from(widget.profile);
    PushService.start(supabase);
    PushService.openHandler = (message) => openChatFromPayload(message.data);
    final launch = PushService.consumeLaunchMessage();
    if (launch != null) openChatFromPayload(launch.data);
    _initAppLinks();
    if (pendingInviteCode != null) {
      final code = pendingInviteCode;
      pendingInviteCode = null;
      Timer(const Duration(milliseconds: 600), () => joinInviteCode(code!));
    }
  }

  Future<void> _initAppLinks() async {
    final appLinks = AppLinks();
    try {
      final initial = await appLinks.getInitialLink();
      if (initial != null) handleInviteLink(initial);
    } catch (_) {}
    _appLinksSub = appLinks.uriLinkStream.listen(handleInviteLink);
  }

  @override
  void dispose() {
    _appLinksSub?.cancel();
    super.dispose();
  }

  @override void didUpdateWidget(covariant HomeShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.profile != widget.profile) currentProfile=Map<String,dynamic>.from(widget.profile);
  }
  void _profileUpdated(Map<String,dynamic> value) => setState(()=>currentProfile=value);
  @override Widget build(BuildContext context) {
    final pages = [ChatPage(client:supabase, onOpenSlots:()=>setState(()=>selected=2)), GroupsPage(client:supabase, role:(currentProfile['role']??'user').toString()), SlotsPage(client:supabase, onProfileUpdated:_profileUpdated), const ScorePage(), ProfilePage(profile:currentProfile, toggleTheme:widget.toggleTheme, isDark:widget.isDark, onProfileUpdated:_profileUpdated)];
    return Scaffold(body: IndexedStack(index:selected, children:pages), bottomNavigationBar: NavigationBar(selectedIndex:selected, onDestinationSelected:(i)=>setState(()=>selected=i), destinations: const [NavigationDestination(icon:Icon(Icons.chat_bubble_outline),label:'Chat'),NavigationDestination(icon:Icon(Icons.groups_outlined),label:'Grup'),NavigationDestination(icon:Icon(Icons.confirmation_number_outlined),label:'Slot'),NavigationDestination(icon:Icon(Icons.emoji_events_outlined),label:'Skor'),NavigationDestination(icon:Icon(Icons.person_outline),label:'Profil')]));
  }
}

class PlaceholderPage extends StatelessWidget {
  const PlaceholderPage({required this.title, required this.icon, required this.message, super.key});
  final String title,message; final IconData icon;
  @override Widget build(BuildContext context)=>Scaffold(appBar:AppBar(title:Text(title)),body:Center(child:Padding(padding:const EdgeInsets.all(28),child:Column(mainAxisSize:MainAxisSize.min,children:[Icon(icon,size:54,color:gold),const SizedBox(height:14),Text(message,textAlign:TextAlign.center)]))));
}

class ProfilePage extends StatelessWidget {
  const ProfilePage({required this.profile, required this.toggleTheme, required this.isDark, required this.onProfileUpdated, super.key});
  final Map<String,dynamic> profile; final VoidCallback toggleTheme; final bool isDark;
  final ValueChanged<Map<String,dynamic>> onProfileUpdated;
  Future<void> _editProfile(BuildContext context, {bool openAvatarOptions=false}) async {
    final updated = await Navigator.of(context).push<Map<String,dynamic>>(
      MaterialPageRoute(builder: (_) => ProfileSettingsPage(client:supabase, profile:profile, openAvatarOptions:openAvatarOptions)),
    );
    if (updated != null) onProfileUpdated(updated);
  }
  Future<void> _deleteAccount(BuildContext context) async {
    final ok = await showDialog<bool>(context:context,builder:(c)=>AlertDialog(title:const Text('Hapus akun permanen?'),content:const Text('Profil, akses masuk, dan foto profil Anda akan dihapus. Tindakan ini tidak dapat dibatalkan.'),actions:[TextButton(onPressed:()=>Navigator.pop(c,false),child:const Text('Batal')),TextButton(onPressed:()=>Navigator.pop(c,true),child:const Text('Hapus akun'))]));
    if(ok!=true) return;
    try {
      final response = await supabase.functions.invoke('delete-account');
      if (response.status >= 200 && response.status < 300) {
        await supabase.auth.signOut(scope: SignOutScope.local);
      } else if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Akun belum terhapus. Silakan coba lagi.')));
      }
    } catch (_) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Penghapusan gagal. Periksa koneksi lalu coba lagi.')));
    }
  }
  Future<void> _togglePresenceHidden(BuildContext context, bool value) async {
    try {
      await supabase.from('profiles').update({'presence_hidden': value}).eq('id', supabase.auth.currentUser!.id);
      onProfileUpdated({...profile, 'presence_hidden': value});
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Fitur ini membutuhkan migrasi basis data terbaru.')));
      }
    }
  }
  @override Widget build(BuildContext context) {
    final role=(profile['role']??'user').toString();
    final badge=role=='owner'?'OWNER':role=='admin'?'ADMIN':'';
    return Scaffold(appBar:AppBar(title:const Text('Profil')),body:ListView(padding:const EdgeInsets.all(20),children:[
      Center(child:InkWell(onTap:()=>_editProfile(context,openAvatarOptions:true),borderRadius:BorderRadius.circular(50),child:CircleAvatar(radius:42,backgroundColor:gold.withValues(alpha:.2),backgroundImage:profile['avatar_path']==null?null:CachedNetworkImageProvider(Uri.parse(supabase.storage.from('avatars').getPublicUrl(profile['avatar_path'])).replace(queryParameters:{'v':(profile['avatar_updated_at']??'').toString()}).toString()),child:profile['avatar_path']==null?const Icon(Icons.person,color:gold,size:38):null))),
      const SizedBox(height:14),Center(child:Text(profile['display_name']??'',style:Theme.of(context).textTheme.titleLarge)),
      Center(child:Text('@${profile['username']??''}',style:Theme.of(context).textTheme.bodyMedium)),
      if ((profile['bio']??'').toString().isNotEmpty) Padding(padding:const EdgeInsets.only(top:8),child:Center(child:Text(profile['bio'],textAlign:TextAlign.center))),
      if ((profile['free_fire_id']??'').toString().isNotEmpty) ListTile(leading:const Icon(Icons.sports_esports),title:const Text('ID Free Fire'),subtitle:Text(profile['free_fire_id'])),
      if ((profile['in_game_name']??'').toString().isNotEmpty) ListTile(leading:const Icon(Icons.tag),title:const Text('Nama in-game'),subtitle:Text(profile['in_game_name'])),
      if ((profile['default_team_name']??'').toString().isNotEmpty || (profile['default_team_representative']??'').toString().isNotEmpty) ListTile(leading:const Icon(Icons.groups_2_outlined),title:Text((profile['default_team_name']??'').toString().isEmpty ? 'Data default turnamen' : profile['default_team_name'].toString()),subtitle:Text('Perwakilan: ${(profile['default_team_representative']??'—').toString()}${(profile['default_team_id']??'').toString().isEmpty ? '' : ' · ID: ${profile['default_team_id']}'}')),
      if(badge.isNotEmpty) Padding(padding:const EdgeInsets.only(top:8),child:Center(child:Chip(label:Text(badge),avatar:const Icon(Icons.verified,size:16),backgroundColor:gold.withValues(alpha:.2)))),
      const SizedBox(height:10),ListTile(leading:const Icon(Icons.manage_accounts_outlined),title:const Text('Pengaturan profil'),subtitle:const Text('Username, ID, bio, nama, dan foto profil'),onTap:()=>_editProfile(context)),
      SwitchListTile(
        secondary: Icon((profile['presence_hidden'] ?? false) == true ? Icons.visibility_off_outlined : Icons.visibility_outlined),
        title: const Text('Sembunyikan status online'),
        subtitle: const Text('Sembunyikan status "online" dan "sedang mengetik" Anda dari orang lain'),
        value: (profile['presence_hidden'] ?? false) == true,
        onChanged: (value) => _togglePresenceHidden(context, value),
      ),
      ListTile(leading:const Icon(Icons.block_outlined),title:const Text('Kontak diblokir'),subtitle:const Text('Kelola daftar kontak yang Anda blokir'),onTap:()=>Navigator.of(context).push(MaterialPageRoute<void>(builder:(_)=>BlockedContactsPage(client:supabase)))),
      ListTile(leading:Icon(role=='owner' || role=='admin' ? Icons.admin_panel_settings_outlined : Icons.campaign_outlined),title:Text(role=='owner' || role=='admin' ? 'Administrasi WarungFT' : 'Pengumuman resmi'),subtitle:Text(role=='owner' || role=='admin' ? 'Pengumuman dan pengaturan aplikasi' : 'Informasi dari WarungFT'),onTap:()=>Navigator.of(context).push(MaterialPageRoute<void>(builder:(_)=>AdminPage(client:supabase,role:role)))),
      const SizedBox(height:24),ListTile(leading:Icon(isDark?Icons.light_mode:Icons.dark_mode),title:const Text('Tema terang/gelap'),trailing:Switch(value:isDark,onChanged:(_)=>toggleTheme())),
      const Divider(),ListTile(leading:const Icon(Icons.logout),title:const Text('Keluar dari perangkat ini'),onTap:() async { await PushService.removeFromServer(supabase); await supabase.auth.signOut(); }),
      ListTile(leading: const Icon(Icons.devices),title:const Text('Keluar dari semua perangkat'),onTap:() async { await PushService.removeFromServer(supabase, allDevices:true); await supabase.auth.signOut(scope:SignOutScope.global); }),
      ListTile(leading: const Icon(Icons.delete_forever,color:Colors.red),title:const Text('Hapus akun',style:TextStyle(color:Colors.red)),onTap:()=>_deleteAccount(context)),
    ]));
  }
}

class LoadingPage extends StatelessWidget { const LoadingPage({super.key}); @override Widget build(BuildContext context)=>const Scaffold(body:Center(child:CircularProgressIndicator())); }
class ErrorPage extends StatelessWidget { const ErrorPage({required this.message,super.key}); final String message; @override Widget build(BuildContext context)=>Scaffold(body:Center(child:Padding(padding:const EdgeInsets.all(20),child:Text(message,textAlign:TextAlign.center)))); }
