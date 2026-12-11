# Arena Chat — Tahap 1

Aplikasi Flutter/Dart Android untuk fondasi Arena Chat: OTP email Supabase, profil/username/avatar, bio dan ID Free Fire, lencana role, keluar sesi, hapus akun lewat server, tema terang/gelap, dan navigasi bawah. Tab Chat/Grup/Skor saat ini berupa placeholder sesuai instruksi untuk berhenti setelah Tahap 1.

## Yang sudah dikonfigurasi

- URL proyek dan publishable key Supabase diletakkan di `.env`. Publishable key memang ditujukan untuk aplikasi klien; **jangan pernah memasukkan `service_role` key ke APK**.
- Tabel `public.profiles` telah ada di proyek Supabase yang tersambung. Migrasi `stage1_profile_rls_hardening` sudah diterapkan: pengguna terautentikasi boleh membuat profilnya sendiri dengan role `user`; trigger menolak perubahan role oleh klien.
- Bucket `avatars` disiapkan dengan batas 2 MB; unggah/ubah/hapus objek dibatasi ke folder UUID pengguna.
- Edge Function `delete-account` telah dideploy dengan JWT wajib. Fungsi memverifikasi sesi, menghapus avatar pengguna, lalu menghapus akun melalui admin API yang hanya digunakan server.
- Kode memakai Supabase Auth OTP, query profil ber-RLS, dan validasi format username.

## Penting sebelum pemakaian

1. Pada Supabase Dashboard → Authentication → Sign In / Providers, pastikan provider Email aktif. Email template harus mengirim **kode OTP 6 digit**, bukan hanya tautan login. Atur expiry dan rate limit sesuai kebijakan aplikasi.
2. Kredensial service-role tidak dimasukkan ke APK; Edge Function memakai secret server Supabase.

## Menjalankan / membuat APK (di komputer dengan Flutter dan Android SDK)

Paket sumber ini tidak memuat folder platform Android yang dihasilkan Flutter. Di komputer dengan Flutter SDK dan Android SDK:

```bash
unzip arena_chat_stage1_source.zip -d arena_chat
cd arena_chat
flutter create --project-name arena_chat --org id.arenachat --platforms=android ../arena_chat_android
cp pubspec.yaml ../arena_chat_android/pubspec.yaml
cp .env ../arena_chat_android/.env
cp -r lib ../arena_chat_android/
cd ../arena_chat_android
flutter pub get
flutter run
flutter build apk --release
```

Pastikan `minSdk` di `android/app/build.gradle(.kts)` sekurang-kurangnya 26 (Android 8). APK ada di `build/app/outputs/flutter-apk/app-release.apk`. Untuk Google Play siapkan signing key, gunakan `flutter build appbundle --release`, dan lengkapi kebijakan privasi/syarat penggunaan serta deklarasi konten buatan pengguna.

## Rincian teknis

- Target tahap mengikuti PDF: Tahap 1 saja. Tahap 2–6 belum dibuat.
- Tema saat ini kembali ke default ketika aplikasi diluncurkan ulang.
- Status/role badge membaca kolom role dari Supabase; role tidak bisa diubah oleh klien.
- Username unik dijamin constraint unik PostgreSQL, bukan sekadar pengecekan UI.
