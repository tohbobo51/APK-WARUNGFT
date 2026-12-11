import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

const _baseUrl = 'https://hitungpointv2.vercel.app';

class ScorePage extends StatefulWidget {
  const ScorePage({super.key});
  @override State<ScorePage> createState() => _ScorePageState();
}

class _ScorePageState extends State<ScorePage> with WidgetsBindingObserver {
  List<dynamic> tournaments = [];
  List<dynamic> standings = [];
  List<dynamic> matches = [];
  String? selectedId;
  bool loading = true;
  bool offline = false;
  String? error;
  Timer? timer;
  int tab = 0;

  @override void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
    timer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) _load(silent: true);
    });
  }
  @override void dispose() { timer?.cancel(); WidgetsBinding.instance.removeObserver(this); super.dispose(); }
  @override void didChangeAppLifecycleState(AppLifecycleState state) { if (state == AppLifecycleState.resumed) _load(silent: true); }

  Future<Map<String,dynamic>> _get(String path) async {
    final response = await http.get(Uri.parse('$_baseUrl$path')).timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) throw Exception('HTTP ${response.statusCode}');
    return jsonDecode(response.body) as Map<String,dynamic>;
  }
  Future<void> _load({bool silent = false, String? requestedId}) async {
    if (!silent && mounted) setState(() { loading=true; error=null; });
    try {
      final list = await _get('/api/tournaments');
      final items = (list['tournaments'] as List<dynamic>? ?? []);
      final wanted = requestedId ?? selectedId;
      final active = wanted != null && items.any((x) => x['id'] == wanted) ? wanted : (items.isEmpty ? null : items.first['id'].toString());
      List<dynamic> board = [], history = [];
      if (active != null) {
        final tid = Uri.encodeQueryComponent(active);
        final values = await Future.wait([_get('/api/standings?tournamentId=$tid'), _get('/api/matches?tournamentId=$tid')]);
        board = (values[0]['standings'] as List<dynamic>? ?? []);
        history = (values[1]['matches'] as List<dynamic>? ?? []);
      }
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('arena_score_cache', jsonEncode({'tournaments':items,'selectedId':active,'standings':board,'matches':history,'savedAt':DateTime.now().toIso8601String()}));
      if (!mounted) return;
      setState(() { tournaments=items; selectedId=active; standings=board; matches=history; loading=false; offline=false; error=null; });
    } catch (_) {
      if (!mounted) return;
      final prefs = await SharedPreferences.getInstance();
      final cached = prefs.getString('arena_score_cache');
      if (cached != null) {
        try {
          final data = jsonDecode(cached) as Map<String,dynamic>;
          setState(() { tournaments=data['tournaments'] as List<dynamic>? ?? []; selectedId=data['selectedId'] as String?; standings=data['standings'] as List<dynamic>? ?? []; matches=data['matches'] as List<dynamic>? ?? []; loading=false; offline=true; error=null; });
          return;
        } catch (_) { }
      }
      setState(() {loading=false; offline=true; error='Skor belum bisa dimuat. Periksa koneksi internet lalu coba lagi.';});
    }
  }
  String _n(dynamic value) => value?.toString() ?? '0';
  @override Widget build(BuildContext context) {
    dynamic selected;
    for (final item in tournaments) { if (item['id'] == selectedId) { selected = item; break; } }
    return Scaffold(appBar: AppBar(title: const Text('Skor Turnamen'), actions:[IconButton(onPressed:()=>_load(),icon:const Icon(Icons.refresh),tooltip:'Muat ulang')]),
      body: loading && tournaments.isEmpty ? const Center(child:CircularProgressIndicator()) : error != null ? _empty(error!, Icons.wifi_off) : RefreshIndicator(onRefresh:()=>_load(),child: ListView(padding:const EdgeInsets.all(16),children:[
        if (offline) const Card(child:ListTile(leading:Icon(Icons.cloud_off),title:Text('Mode offline'),subtitle:Text('Menampilkan cache skor terakhir.'))),
        if (tournaments.isEmpty) _empty('Belum ada sesi turnamen.', Icons.emoji_events_outlined) else DropdownButtonFormField<String>(value:selectedId,decoration:const InputDecoration(labelText:'Pilih sesi'),items:tournaments.map((t)=>DropdownMenuItem(value:t['id'].toString(),child:Text(t['name']?.toString() ?? 'Sesi'))).toList(),onChanged:(v){if(v!=null){setState(()=>selectedId=v);_load(silent:true,requestedId:v);}}),
        const SizedBox(height:12), if(selected!=null) Text('${_n(selected['_count']?['matches'])} match • data diperbarui dari situs WARUNG FT',style:Theme.of(context).textTheme.bodySmall),
        const SizedBox(height:12), SegmentedButton<int>(segments:const [ButtonSegment(value:0,label:Text('Klasemen'),icon:Icon(Icons.leaderboard)),ButtonSegment(value:1,label:Text('Riwayat'),icon:Icon(Icons.history))],selected:{tab},onSelectionChanged:(v)=>setState(()=>tab=v.first)),
        const SizedBox(height:16), if(tab==0) ..._buildStandings(context) else ..._buildMatches(context),
      ])));
  }
  List<Widget> _buildStandings(BuildContext context) {
    if(standings.isEmpty) return [_empty('Belum ada hasil untuk sesi ini.',Icons.query_stats)];
    final podium = standings.take(3).toList();
    return [
      Text('3 Besar',style:Theme.of(context).textTheme.titleLarge), const SizedBox(height:8),
      ...podium.map((r)=>Card(child:ListTile(leading:CircleAvatar(backgroundColor:r['position']==1?const Color(0xFFD9A441):null,child:Text('#${_n(r['position'])}')),title:Text(r['teamName']?.toString()??'Tim'),subtitle:Text('${_n(r['kills'])} kill • ${_n(r['matchesPlayed'])} match'),trailing:Text('${_n(r['totalPoints'])} TP',style:const TextStyle(fontWeight:FontWeight.bold))))),
      const SizedBox(height:12), Text('Klasemen Lengkap',style:Theme.of(context).textTheme.titleLarge), const SizedBox(height:6),
      SingleChildScrollView(scrollDirection:Axis.horizontal,child:DataTable(columns:const [DataColumn(label:Text('#')),DataColumn(label:Text('Tim')),DataColumn(label:Text('Match')),DataColumn(label:Text('PP')),DataColumn(label:Text('K')),DataColumn(label:Text('TP')),DataColumn(label:Text('Tren'))],rows:standings.map((r)=>DataRow(cells:[DataCell(Text(_n(r['position']))),DataCell(ConstrainedBox(constraints:const BoxConstraints(maxWidth:140),child:Text(r['teamName']?.toString()??'',overflow:TextOverflow.ellipsis))),DataCell(Text(_n(r['matchesPlayed']))),DataCell(Text(_n(r['placementPoints']))),DataCell(Text(_n(r['kills']))),DataCell(Text(_n(r['totalPoints']),style:const TextStyle(fontWeight:FontWeight.bold))),DataCell(Text(_trend(r['teamName']?.toString()??'')))] )).toList())),
    ];
  }
  List<Widget> _buildMatches(BuildContext context) {
    if(matches.isEmpty) return [_empty('Belum ada riwayat match.',Icons.history)];
    return matches.reversed.map((m){final results=(m['results'] as List<dynamic>? ?? []);return Card(child:ExpansionTile(title:Text('Match ${_n(m['matchNumber'])}'),subtitle:Text('${results.length} tim'),children:results.map((r)=>ListTile(dense:true,leading:Text('#${_n(r['rank'])}'),title:Text(r['teamName']?.toString()??''),subtitle:Text('${_n(r['placementPoint'])} PP • ${_n(r['kills'])} kill'),trailing:Text('${_n(r['totalPoint'])} TP'))).toList()));}).toList();
  }
  String _trend(String teamName) {
    final ordered = [...matches]..sort((a,b)=>(a['matchNumber'] as num? ?? 0).compareTo(b['matchNumber'] as num? ?? 0));
    final ranks=<int>[];
    for(final match in ordered) {
      final results=match['results'] as List<dynamic>? ?? [];
      for(final result in results) {
        if(result['teamName']==teamName && result['rank'] is num) { ranks.add((result['rank'] as num).toInt()); break; }
      }
    }
    if(ranks.length<2 || ranks.first==ranks.last) return '—';
    return ranks.last<ranks.first ? '↑ ${ranks.first-ranks.last}' : '↓ ${ranks.last-ranks.first}';
  }
  Widget _empty(String text,IconData icon)=>Padding(padding:const EdgeInsets.all(24),child:Center(child:Column(children:[Icon(icon,size:42),const SizedBox(height:8),Text(text,textAlign:TextAlign.center)])));
}
