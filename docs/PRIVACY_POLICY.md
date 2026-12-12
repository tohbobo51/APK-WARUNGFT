# Kebijakan Privasi Chat WarungFT

**Terakhir diperbarui: 13 Desember 2026**

Kebijakan ini menjelaskan data yang diproses oleh aplikasi Chat WarungFT. Untuk pertanyaan atau permintaan privasi, hubungi **tohbobo51@gmail.com**.

## Data yang diproses

Aplikasi menggunakan alamat email untuk autentikasi OTP dan Supabase Auth. Profil dapat memuat username, nama tampilan, bio, ID game, serta foto profil. Chat memproses isi pesan, metadata lampiran, dan laporan penyalahgunaan. Pengguna dapat memilih file untuk dikirim; file lampiran disimpan sementara di Supabase Storage. Izin kamera digunakan hanya saat pengguna memilih mengambil foto untuk lampiran chat; foto diproses di perangkat dan baru diunggah setelah pengguna mengirimkannya. Skor dan Slot membuka layanan web WARUNG FT, yang memiliki kebijakan privasinya sendiri.

Aplikasi menggunakan Firebase Crashlytics untuk mendiagnosis crash pada build rilis. Laporan dapat mencakup stack trace, jenis kejadian umum, versi aplikasi, serta model perangkat dan versi sistem operasi; Firebase juga dapat membuat identifier instalasi acak untuk mengelompokkan laporan. Aplikasi tidak menambahkan email, ID akun, username, isi chat, isi file, token autentikasi, token push, atau data profil sebagai field laporan. Handler Flutter/Dart mengganti teks exception dengan pesan generik sebelum mengirim laporan agar nilai sensitif yang mungkin muncul di pesan error tidak ikut terkirim; diagnostik native mengikuti perilaku standar Firebase Crashlytics. Auto-collection dimatikan secara default dan hanya diaktifkan oleh aplikasi pada build rilis; pelaporan dinonaktifkan pada build debug. Data diproses oleh Firebase/Google sesuai dokumentasi dan kebijakan layanan Firebase.

## Penyimpanan, akses, dan retensi

Riwayat pesan dan media tersimpan di SQLite serta penyimpanan privat aplikasi pada perangkat. Salinan yang belum diterima dapat direlay melalui server Supabase; pesan dan lampiran relay kedaluwarsa setelah 14 hari dan dibersihkan berkala. **Chat belum memakai enkripsi ujung-ke-ujung. Karena itu, server memproses dan secara teknis dapat mengakses isi pesan selama pesan berada di relay.** Pesan yang telah tersimpan lokal dapat tetap berada di perangkat penerima setelah relay dihapus. Menghapus aplikasi/data perangkat dapat menghapus riwayat lokal. Cadangan cloud chat belum tersedia.

Profil, percakapan, blokir, laporan, serta objek Storage diproses oleh backend Supabase untuk menyediakan layanan dan keselamatan. Laporan hanya dapat diakses server-side oleh pihak yang memiliki akses administratif ke backend. Lampiran chat dan avatar dihapus sebelum penghapusan akun; bila Storage gagal, penghapusan akun dibatalkan agar file tidak ditinggalkan. Laporan diagnostik Crashlytics disimpan dan dikelola di Firebase Console oleh pihak yang memiliki akses administratif ke proyek Firebase.

## Pilihan pengguna

Pengguna dapat memperbarui data profil, menghapus avatar, memblokir akun lain, melaporkan perilaku, serta menghapus akun dari aplikasi. Untuk pertanyaan, koreksi, atau permintaan privasi, hubungi alamat kontak di atas. Penghapusan chat lokal dapat dilakukan dengan menghapus data aplikasi; ekspor/backup belum tersedia.

## Keamanan dan perubahan

Kami menggunakan kontrol akses Supabase, RLS, dan bucket lampiran privat. Tidak ada sistem yang dapat menjamin keamanan mutlak. Kebijakan ini dapat diperbarui; versi terbaru akan tersedia di repositori resmi aplikasi.
