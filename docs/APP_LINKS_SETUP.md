# Setup App Links & Tautan Undangan Grup

Alur tautan undangan yang dipakai aplikasi:

```
https://hitungpointv2.vercel.app/g/<KODE-64-HEX>
```

- Kode = token undangan 64 karakter heksadesimal yang dibuat RPC `create_group_invite`
  (server hanya menyimpan hash SHA-256-nya di tabel `group_invites`).
- Karena token panjang, pengguna tidak perlu mengetiknya: cukup ketuk tautan.

## Komponen yang sudah terpasang

1. **Aplikasi (APK-WARUNGFT)**
   - Workflow build menyuntikkan `intent-filter` `autoVerify` untuk host
     `hitungpointv2.vercel.app` + `pathPrefix /g/` ke AndroidManifest.
   - Paket `app_links` menangkap tautan ketika aplikasi dibuka lewat link:
     belum login → kode disimpan, diproses setelah login; sudah login →
     dialog konfirmasi → `join_group_by_invite`.
   - Dialog "Gabung lewat tautan" di tab Grup menerima tautan penuh ATAU kode mentah.
2. **Situs web (hitungpointv2, Next.js di Vercel)**
   - Halaman `/g/[code]` (repo `tohbobo51/hitungpointv2`) untuk pengunjung
     yang belum punya aplikasi: instruksi pasang + tombol "Buka di aplikasi".
   - `public/.well-known/assetlinks.json` untuk verifikasi App Links.

## Langkah yang masih perlu Anda lakukan (SATU KALI)

1. Ambil SHA-256 sertifikat rilis dari keystore yang dipakai workflow:
   ```bash
   keytool -list -v -keystore release-keystore.jks -alias <KEY_ALIAS> | grep SHA256
   ```
   (keytool ada di Java/JDK; file keystore sama dengan secret
   `ANDROID_KEYSTORE_BASE64`. Kalau SHA debug juga mau didaftarkan, ulangi
   untuk keystore debug.)
2. Edit `public/.well-known/assetlinks.json` di repo **hitungpointv2**:
   ganti kedua placeholder dengan sidik jari SHA-256 (tanpa spasi, huruf kecil):
   ```json
   "sha256_cert_fingerprints": [
     "AA:BB:CC:...:99",
     "DD:EE:FF:...:11"
   ]
   ```
3. Commit → Vercel otomatis deploy ulang. Cek file dapat diakses:
   `https://hitungpointv2.vercel.app/.well-known/assetlinks.json`
4. Pasang ulang APK terbaru (signed dengan keystore yang sama) di HP, lalu
   ketuk tautan undangan dari WhatsApp/Telegram/Chrome — Android akan
   menawarkan membuka aplikasi, dan aplikasi menampilkan konfirmasi gabung.

Jika verifikasi gagal (SHA belum diisi), aplikasi tetap berfungsi penuh —
anggota cukup salin tautan dan tempel di "Gabung lewat tautan".

## Catatan keamanan token

- `create_group_invite` mengembalikan token asli SEKALI saja; server hanya
  menyimpan `token_hash`. Aplikasi menyimpan token terakhir di
  `SharedPreferences` (`invite_<groupId>`) supaya halaman "Tautan grup" tidak
  membuat token baru setiap dibuka.
- "Atur ulang tautan" mencabut semua undangan grup yang belum dicabut
  (`revoke_group_invite`) lalu membuat token baru — tautan lama mati.
- Hanya owner/admin/moderator grup yang boleh membuat dan mencabut undangan.
