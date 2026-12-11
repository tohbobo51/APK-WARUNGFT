# Arena Chat — Android

Aplikasi Flutter/Dart untuk Arena Chat: OTP email Supabase, profil/username/avatar, bio dan ID Free Fire, lencana role, logout, hapus akun melalui server, tema, serta navigasi bawah. Tab **Skor** mengambil klasemen dan hasil pertandingan WARUNG FT; tab **Slot** membuka portal pendaftaran WARUNG FT di dalam aplikasi.

## Konfigurasi backend

- URL proyek dan publishable key Supabase berada di `.env`. Publishable key memang untuk klien; jangan pernah memasukkan `service_role` key ke APK.
- Tabel `public.profiles` memakai RLS. Pengguna terautentikasi hanya dapat membuat/mengubah profilnya sendiri dan trigger melindungi kolom role.
- Bucket `avatars` membatasi upload ke folder UUID pemilik dengan batas ukuran 2 MB.
- Edge Function `delete-account` memverifikasi sesi, menghapus avatar, lalu menghapus akun memakai kredensial server.
- Pastikan provider Email Supabase aktif dan email template mengirim kode OTP 6 digit.

## WARUNG FT

- **Skor:** memilih turnamen, menampilkan klasemen/podium, tren dan riwayat match dari API publik website. Refresh berkala dan cache untuk tampilan offline.
- **Slot:** membuka `https://hitungpointv2.vercel.app/daftar` melalui WebView.
- Portal Slot saat ini masih portal website, bukan pendaftaran native. Repo web yang terhubung belum memiliki model/API slot, registrasi, anggota, atau payment gateway yang terverifikasi. Situs menyebut hold 10 menit dan QRIS/verifikasi manual; jangan menganggap pembayaran berhasil dari aplikasi. Detail audit: [docs/score-site-integration.md](docs/score-site-integration.md).
- Chat/Grup dan bot admin belum terselesaikan. Role dan otorisasi harus diperiksa di server, bukan hanya menyembunyikan kontrol UI.

## Build APK

Workflow GitHub Actions di `.github/workflows/android-apk.yml` berjalan pada `ubuntu-latest` saat perubahan didorong ke `main` dan menyediakan APK release sebagai artifact. Unduh artifact dari halaman Actions pada workflow yang sukses. APK bukan otomatis dirilis ke Google Play.

Untuk build lokal diperlukan Flutter SDK dan Android SDK:

```bash
flutter pub get
flutter build apk --release
```

APK lokal berada di `build/app/outputs/flutter-apk/app-release.apk`. Untuk distribusi Play Store diperlukan signing key, kebijakan privasi/syarat penggunaan, dan deklarasi konten buatan pengguna.
