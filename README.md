# Chat WarungFT — Android

Aplikasi Flutter/Dart untuk Chat WarungFT: OTP email Supabase, pengaturan profil/username/avatar, bio dan ID Free Fire, lencana role, logout, hapus akun melalui server, tema, pencarian pengguna, dan direct chat dengan lampiran. Tab **Skor** mengambil klasemen dan hasil pertandingan WARUNG FT; tab **Slot** membuka portal pendaftaran WARUNG FT di dalam aplikasi.

## Konfigurasi backend

- URL proyek dan publishable key Supabase berada di `.env`. Publishable key memang untuk klien; jangan pernah memasukkan `service_role` key ke APK.
- Tabel `public.profiles` memakai RLS. Pengguna terautentikasi hanya dapat membuat/mengubah profilnya sendiri dan trigger melindungi kolom role.
- Trigger database menegakkan perubahan username paling cepat sekali setiap 7 hari; timestamp cooldown tidak dapat ditulis oleh klien.
- Pencarian username menggunakan RPC terbatas (maksimal 25 hasil) karena profil tidak dapat dibaca massal oleh pengguna lain.
- `direct_conversations` dan `direct_messages` memakai RLS agar hanya peserta percakapan yang dapat membaca/mengirim pesan.
- Bucket `avatars` membatasi upload ke folder UUID pemilik dengan batas ukuran 2 MB. Foto profil dapat dipilih dari galeri atau dihapus; avatar kosong memakai siluet.
- Bucket `chat-attachments` bersifat privat, dibatasi 10 MB, dan aksesnya hanya untuk peserta percakapan. Foto lampiran dikompresi di perangkat (maksimum 1080 px, JPEG kualitas 78) sebelum upload.
- Chat memakai SQLite lokal per akun: percakapan, riwayat pesan, dan media tersimpan pada penyimpanan privat aplikasi. Penerima menyimpan pesan/file lokal dahulu; setelah file lengkap tersimpan, aplikasi menghapus objek Storage lalu mengirim delivered-ack agar antrean pesan di server dihapus.
- Supabase berfungsi sebagai relay sementara. Pesan/media yang belum diterima kedaluwarsa setelah 14 hari; Edge Function `cleanup-chat-relay` membersihkan objek Storage dan row lama setiap hari melalui `pg_cron`/`pg_net`.
- Avatar dipotong persegi 256×256, dikodekan JPEG kualitas 70, diunggah dengan overwrite ke path tetap per pengguna, dan memakai versi waktu untuk cache-busting. Foto profil kontak disimpan dalam cache perangkat.
- Media lokal berada di ruang privat aplikasi, bukan otomatis di Galeri. Backup percakapan ke Google Drive masing-masing pengguna belum tersedia; riwayat lokal dapat hilang jika data aplikasi dihapus atau perangkat diganti.
- Edge Function `delete-account` memverifikasi sesi, menghapus avatar, lalu menghapus akun memakai kredensial server.
- Pastikan provider Email Supabase aktif dan email template menampilkan kode OTP 6 digit menggunakan `{{ .Token }}`. APK tidak menyediakan tombol salin/tempel; kode pada email dibuat mudah dipilih/disalin manual karena klien email umumnya memblokir tombol clipboard berbasis skrip.

## WARUNG FT

- **Skor:** memilih turnamen, menampilkan klasemen/podium, tren dan riwayat match dari API publik website. Refresh berkala dan cache untuk tampilan offline.
- **Slot:** membuka `https://hitungpointv2.vercel.app/daftar` melalui WebView.
- Portal Slot saat ini masih portal website, bukan pendaftaran native. Repo web yang terhubung belum memiliki model/API slot, registrasi, anggota, atau payment gateway yang terverifikasi. Situs menyebut hold 10 menit dan QRIS/verifikasi manual; jangan menganggap pembayaran berhasil dari aplikasi. Detail audit: [docs/score-site-integration.md](docs/score-site-integration.md).
- **Chat:** pencarian pengguna berdasarkan username, percakapan langsung, teks, gambar/file privat, cache lokal SQLite dan relay sementara. **Grup** dan bot admin belum tersedia. Role dan otorisasi harus diperiksa di server, bukan hanya menyembunyikan kontrol UI.

## Build APK

Workflow GitHub Actions di `.github/workflows/android-apk.yml` berjalan pada `ubuntu-latest` saat perubahan didorong ke `main` dan menyediakan APK release sebagai artifact. Unduh artifact dari halaman Actions pada workflow yang sukses. APK bukan otomatis dirilis ke Google Play.

Untuk signing konsisten, satu kali jalankan `bash scripts/configure_android_signing.sh` pada komputer dengan JDK, OpenSSL, dan GitHub CLI yang memiliki izin mengelola Actions secrets repo. Skrip membuat keystore di `~/.android/chat-warungft-release.jks` dan mengirim secrets signing ke GitHub tanpa mencetak password. Simpan cadangan keystore di tempat aman dan jangan commit ke repository. Jika APK lama ditandatangani dengan key runner sementara yang berbeda, perlu uninstall **satu kali** sebelum memasang APK pertama dengan keystore tetap. Setelah itu, APK build berikutnya dapat dipasang langsung sebagai update.

Untuk build lokal diperlukan Flutter SDK dan Android SDK:

```bash
flutter pub get
flutter build apk --release
```

APK lokal berada di `build/app/outputs/flutter-apk/app-release.apk`. Untuk distribusi Play Store diperlukan signing key, kebijakan privasi/syarat penggunaan, dan deklarasi konten buatan pengguna.
