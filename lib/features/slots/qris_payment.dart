import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'session_ui.dart';

const paymentBucket = 'session-payments';

String rupiah(num value) {
  final digits = value.round().toString();
  final out = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) out.write('.');
    out.write(digits[i]);
  }
  return 'Rp $out';
}

Future<XFile?> pickPaymentImage() => ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 1600, imageQuality: 90);

/// Mengunggah gambar ke `folder/` di bucket pembayaran dan mengembalikan path-nya.
Future<String> uploadPaymentImage(SupabaseClient client, String folder, XFile image) async {
  final name = image.name.toLowerCase();
  final type = name.endsWith('.png') ? 'png' : (name.endsWith('.webp') ? 'webp' : 'jpeg');
  final path = '$folder/${DateTime.now().microsecondsSinceEpoch}.$type';
  await client.storage.from(paymentBucket).uploadBinary(path, await image.readAsBytes(), fileOptions: FileOptions(contentType: 'image/$type'));
  return path;
}

Future<void> showPaymentImage(BuildContext context, SupabaseClient client, String path) async {
  try {
    final url = await client.storage.from(paymentBucket).createSignedUrl(path, 300);
    if (!context.mounted) return;
    await showDialog<void>(context: context, builder: (_) => Dialog(child: InteractiveViewer(child: Image.network(url))));
  } catch (_) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Gambar tidak dapat dibuka.')));
  }
}

/// Halaman bayar peserta: gambar QRIS, nominal, dan unggah bukti.
/// Status lunas hanya diubah admin di server, tidak pernah dari sini.
class QrisPaymentPage extends StatefulWidget {
  const QrisPaymentPage({required this.client, required this.registrationId, super.key});
  final SupabaseClient client;
  final String registrationId;

  @override
  State<QrisPaymentPage> createState() => _QrisPaymentPageState();
}

class _QrisPaymentPageState extends State<QrisPaymentPage> {
  Map<String, dynamic>? _info;
  String? _qrisUrl;
  String? _error;
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final rows = await widget.client.rpc('get_payment_info', params: {'p_registration': widget.registrationId});
      final list = List<Map<String, dynamic>>.from(rows as List);
      if (list.isEmpty) throw const FormatException('Pendaftaran tidak ditemukan.');
      final path = list.first['qris_path']?.toString();
      final url = path == null ? null : await widget.client.storage.from(paymentBucket).createSignedUrl(path, 600);
      if (mounted) setState(() { _info = list.first; _qrisUrl = url; _error = null; });
    } catch (_) {
      if (mounted) setState(() => _error = 'Detail pembayaran belum dapat dimuat. Periksa koneksi.');
    }
  }

  void _toast(String message) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _sendProof() async {
    final image = await pickPaymentImage();
    if (image == null || !mounted) return;
    setState(() => _sending = true);
    try {
      final path = await uploadPaymentImage(widget.client, 'proof/${widget.registrationId}', image);
      await widget.client.rpc('submit_payment_proof', params: {'p_registration': widget.registrationId, 'p_path': path});
      _toast('Bukti terkirim. Tunggu admin memeriksa.');
      await _load();
    } catch (e) {
      _toast(e is PostgrestException ? e.message : 'Bukti gagal dikirim. Coba lagi.');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final info = _info;
    final paid = info?['payment_status'] == 'paid';
    final proof = info?['proof_path']?.toString();
    final price = info?['price_idr'] as num? ?? 0;
    return Scaffold(
      appBar: AppBar(title: const Text('Pembayaran')),
      body: info == null
          ? Center(child: _error == null ? const CircularProgressIndicator() : TextButton(onPressed: _load, child: Text('$_error\nKetuk untuk mencoba lagi.', textAlign: TextAlign.center)))
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(padding: const EdgeInsets.all(16), children: [
                Text('${info['session_title']} · ${info['team_name']}', textAlign: TextAlign.center),
                const SizedBox(height: 8),
                Text(rupiah(price), textAlign: TextAlign.center, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w700)),
                const SizedBox(height: 16),
                if (paid)
                  const Card(child: ListTile(leading: Icon(Icons.verified, color: Colors.green), title: Text('Lunas'), subtitle: Text('Pembayaran sudah diverifikasi admin.')))
                else if (price <= 0)
                  const Text('Sesi ini gratis.', textAlign: TextAlign.center)
                else if (_qrisUrl == null)
                  const Text('Admin belum memasang gambar QRIS. Tanyakan di grup atau coba lagi nanti.', textAlign: TextAlign.center)
                else ...[
                  Container(color: Colors.white, padding: const EdgeInsets.all(8), child: InteractiveViewer(child: Image.network(_qrisUrl!))),
                  const SizedBox(height: 8),
                  const Text('Simpan atau screenshot QRIS ini, bayar dari e-wallet atau m-banking, lalu kirim bukti bayarnya.', textAlign: TextAlign.center),
                ],
                const SizedBox(height: 16),
                if (proof != null)
                  OutlinedButton.icon(
                    icon: const Icon(Icons.receipt_long),
                    label: Text(paid ? 'Lihat bukti bayar' : 'Bukti terkirim, menunggu admin'),
                    onPressed: () => showPaymentImage(context, widget.client, proof),
                  ),
                if (!paid && price > 0)
                  FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: waGold, foregroundColor: Colors.black, minimumSize: const Size.fromHeight(48)),
                    icon: const Icon(Icons.upload),
                    onPressed: _sending ? null : _sendProof,
                    label: Text(_sending ? 'Mengirim…' : (proof == null ? 'Kirim bukti bayar' : 'Ganti bukti bayar')),
                  ),
              ]),
            ),
    );
  }
}
