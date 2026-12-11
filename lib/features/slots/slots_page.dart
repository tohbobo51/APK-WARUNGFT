import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

const _registrationUrl = 'https://hitungpointv2.vercel.app/daftar';

class SlotsPage extends StatefulWidget {
  const SlotsPage({super.key});
  @override State<SlotsPage> createState() => _SlotsPageState();
}
class _SlotsPageState extends State<SlotsPage> {
  late final WebViewController controller;
  int progress = 0;
  String? error;
  @override void initState() {
    super.initState();
    controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(NavigationDelegate(
        onProgress:(value)=>setState(()=>progress=value),
        onPageStarted:(_)=>setState(()=>error=null),
        onWebResourceError:(e){if(e.isForMainFrame==true)setState(()=>error='Halaman daftar slot gagal dimuat. Periksa koneksi lalu muat ulang.');},
        onNavigationRequest:(request){
          final uri=Uri.tryParse(request.url);
          if(uri==null || uri.scheme!='https') return NavigationDecision.prevent;
          if(uri.host=='hitungpointv2.vercel.app') return NavigationDecision.navigate;
          return NavigationDecision.prevent;
        },
      ))
      ..loadRequest(Uri.parse(_registrationUrl));
  }
  Future<void> _refresh() async { setState(()=>error=null); await controller.reload(); }
  @override Widget build(BuildContext context)=>Scaffold(
    appBar:AppBar(title:const Text('Daftar Slot'),actions:[IconButton(onPressed:_refresh,icon:const Icon(Icons.refresh),tooltip:'Muat ulang')]),
    body:Column(children:[if(progress<100 && error==null)LinearProgressIndicator(value:progress==0?null:progress/100,minHeight:2),Expanded(child:error!=null?Center(child:Padding(padding:const EdgeInsets.all(24),child:Column(mainAxisSize:MainAxisSize.min,children:[const Icon(Icons.wifi_off,size:44),const SizedBox(height:12),Text(error!,textAlign:TextAlign.center),const SizedBox(height:12),FilledButton(onPressed:_refresh,child:const Text('Coba lagi'))]))):RefreshIndicator(onRefresh:_refresh,child:WebViewWidget(controller:controller)))]),
  );
}
