import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'tournament_registration_wizard.dart';

const _baseUrl = 'https://hitungpointv2.vercel.app';

class SlotsPage extends StatefulWidget {
  const SlotsPage({required this.client, this.onProfileUpdated, super.key});
  final SupabaseClient client;
  final ValueChanged<Map<String, dynamic>>? onProfileUpdated;

  @override
  State<SlotsPage> createState() => _SlotsPageState();
}

class _SlotsPageState extends State<SlotsPage> {
  List<_Tournament> _tournaments = [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final response = await http.get(Uri.parse('$_baseUrl/api/tournaments')).timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) throw const FormatException('Server turnamen tidak dapat dimuat.');
      final payload = jsonDecode(response.body);
      if (payload is! Map<String, dynamic> || payload['tournaments'] is! List) {
        throw const FormatException('Format daftar turnamen tidak dikenali.');
      }
      final rows = (payload['tournaments'] as List).whereType<Map<String, dynamic>>();
      final tournaments = rows
          .map((row) => _Tournament(
                id: (row['id'] ?? '').toString(),
                name: (row['name'] ?? '').toString(),
                matchCount: int.tryParse((row['_count'] is Map ? row['_count']['matches'] : 0).toString()) ?? 0,
              ))
          .where((item) => item.id.isNotEmpty && item.name.isNotEmpty)
          .toList();
      if (!mounted) return;
      setState(() {
        _tournaments = tournaments;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error is FormatException ? error.message : 'Gagal memuat daftar turnamen. Periksa koneksi lalu coba lagi.';
      });
    }
  }

  Future<void> _openRegistration(_Tournament tournament) async {
    await Navigator.of(context).push<void>(MaterialPageRoute<void>(
      builder: (_) => TournamentRegistrationWizard(client: widget.client, tournamentId: tournament.id, tournamentName: tournament.name, onProfileUpdated: widget.onProfileUpdated),
    ));
  }

  Future<void> _openWebsite() async {
    await Navigator.of(context).push<void>(MaterialPageRoute<void>(builder: (_) => const _TournamentWebsitePage()));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Text('Sesi Turnamen'),
          actions: [
            IconButton(onPressed: _openWebsite, icon: const Icon(Icons.open_in_browser), tooltip: 'Buka situs hitungpoint'),
            IconButton(onPressed: _load, icon: const Icon(Icons.refresh), tooltip: 'Muat ulang'),
          ],
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
                ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.wifi_off, size: 44),
                    const SizedBox(height: 12),
                    Text(_error!, textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    FilledButton(onPressed: _load, child: const Text('Coba lagi')),
                  ])))
                : _tournaments.isEmpty
                    ? const Center(child: Padding(padding: EdgeInsets.all(24), child: Text('Belum ada sesi turnamen yang tersedia.', textAlign: TextAlign.center)))
                    : RefreshIndicator(
                        onRefresh: _load,
                        child: ListView(padding: const EdgeInsets.all(16), children: [
                          Card(
                            child: Padding(
                              padding: const EdgeInsets.all(16),
                              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                                const Icon(Icons.info_outline),
                                const SizedBox(width: 12),
                                Expanded(child: Text('Pilih seri turnamen untuk mengirim permintaan pendaftaran. Kapasitas slot, pembayaran, grup sesi, dan roster resmi belum disinkronkan; pengiriman ini belum menjamin slot diterima.', style: Theme.of(context).textTheme.bodyMedium)),
                              ]),
                            ),
                          ),
                          const SizedBox(height: 12),
                          ..._tournaments.map((tournament) => Card(
                                clipBehavior: Clip.antiAlias,
                                child: ListTile(
                                  leading: const CircleAvatar(child: Icon(Icons.emoji_events_outlined)),
                                  title: Text(tournament.name, maxLines: 2, overflow: TextOverflow.ellipsis),
                                  subtitle: Text('${tournament.matchCount} match tercatat · slot belum ditampilkan'),
                                  trailing: const Icon(Icons.chevron_right),
                                  onTap: () => _openRegistration(tournament),
                                ),
                              )),
                        ]),
                      ),
      );
}

class _Tournament {
  const _Tournament({required this.id, required this.name, required this.matchCount});
  final String id;
  final String name;
  final int matchCount;
}

class _TournamentWebsitePage extends StatefulWidget {
  const _TournamentWebsitePage();

  @override
  State<_TournamentWebsitePage> createState() => _TournamentWebsitePageState();
}

class _TournamentWebsitePageState extends State<_TournamentWebsitePage> {
  late final WebViewController _controller;
  int _progress = 0;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(NavigationDelegate(
        onProgress: (value) => setState(() => _progress = value),
        onPageStarted: (_) => setState(() => _error = null),
        onWebResourceError: (error) {
          if (error.isForMainFrame == true) setState(() => _error = 'Halaman gagal dimuat. Periksa koneksi lalu muat ulang.');
        },
        onNavigationRequest: (request) {
          final uri = Uri.tryParse(request.url);
          if (uri == null || uri.scheme != 'https') return NavigationDecision.prevent;
          return uri.host == 'hitungpointv2.vercel.app' ? NavigationDecision.navigate : NavigationDecision.prevent;
        },
      ))
      ..loadRequest(Uri.parse('$_baseUrl/'));
  }

  Future<void> _refresh() async {
    setState(() => _error = null);
    await _controller.reload();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Situs hitungpoint'), actions: [IconButton(onPressed: _refresh, icon: const Icon(Icons.refresh), tooltip: 'Muat ulang')]),
        body: Column(children: [
          if (_progress < 100 && _error == null) LinearProgressIndicator(value: _progress == 0 ? null : _progress / 100, minHeight: 2),
          Expanded(child: _error == null ? WebViewWidget(controller: _controller) : Center(child: Padding(padding: const EdgeInsets.all(24), child: Column(mainAxisSize: MainAxisSize.min, children: [Text(_error!, textAlign: TextAlign.center), const SizedBox(height: 12), FilledButton(onPressed: _refresh, child: const Text('Coba lagi'))])))),
        ]),
      );
}
