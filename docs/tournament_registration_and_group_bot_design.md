# Pendaftaran turnamen dan tombol Bot di grup

## Implementasi aplikasi saat ini

Tab **Sesi Turnamen** memuat daftar seri dari `GET /api/tournaments`. API situs saat ini mengembalikan ID, nama, dan jumlah match. Model `Tournament` belum memiliki sesi pertandingan, kapasitas, biaya, jadwal, atau relasi grup. Aplikasi karena itu menampilkan seri yang tersedia dan tidak menampilkan ketersediaan slot.

Wizard aplikasi memiliki tiga tahap:

1. Pilih seri dari API hitungpoint.
2. Isi nama tim dan nama perwakilan; ID tim opsional. Nilai profil dipakai sebagai isian awal dan tetap bisa diedit.
3. Pilih apakah nilai terakhir disimpan ke profil, tinjau ringkasan, lalu konfirmasi pengiriman.

Supabase menyimpan permintaan dalam `tournament_registration_requests` dengan status awal `requested`. Pemanggilan RPC menyimpan permintaan dan, bila dipilih, memperbarui data profil dalam satu transaksi. RLS membatasi pembacaan permintaan ke pemiliknya. Kunci idempotensi menghindari duplikasi ketika klien mengulang pengiriman yang sama.

Status `requested` belum mengunci slot. Pembayaran, auto-join grup, roster scoring, dan keputusan admin belum dijalankan.

## Sinkronisasi roster Supabase ke hitungpoint

### Sumber data

Jadikan Supabase sebagai sumber kebenaran untuk permintaan, status pembayaran, dan keputusan penerimaan. Hanya registrasi yang telah diterima dan dibayar terverifikasi yang boleh masuk roster scoring. Permintaan aplikasi saat ini masih `requested`, sehingga belum eligible untuk disinkronkan.

Situs tetap memakai Prisma untuk roster yang dibaca scorer dan parser. GET `/api/tournaments/[id]/teams` dapat mempertahankan format `{ teams: [{ id, name }] }`. Jangan memakai PUT yang ada untuk sinkronisasi aplikasi. PUT tersebut mengganti seluruh roster dan memakai cookie admin.

### Kontrak dan keamanan

1. Tambahkan pemetaan ID turnamen Supabase ke `Tournament.id` CUID milik situs. Jangan memakai nama turnamen sebagai kunci karena nama dapat berubah.
2. Tambahkan identitas sumber pada roster Prisma, misalnya `externalRegistrationId` unik dan `source = 'supabase'`. Pertahankan entri manual tanpa mengubah atau menghapusnya.
3. Buat endpoint khusus `POST /api/integrations/supabase/roster-sync`. Endpoint menerima event versi, ID event, ID turnamen eksternal, ID registrasi, nama tim, status kelayakan, dan `updatedAt`.
4. Verifikasi HMAC-SHA256 pada raw request body. Header memuat timestamp dan signature. Tolak timestamp lama, signature invalid, payload terlalu besar, status yang tidak diizinkan, atau turnamen yang belum dipetakan.
5. Simpan event receipt dan perubahan roster dalam transaksi Prisma. Retry dengan ID event dan hash body yang sama mengembalikan hasil sebelumnya. ID sama dengan body berbeda menghasilkan `409`. Abaikan event yang lebih lama dari versi yang sudah diterapkan.
6. Upsert hanya ID registrasi tersebut. Jangan menghapus seluruh roster pada event biasa. Sediakan rekonsiliasi snapshot terpisah yang hanya menyentuh data bersumber Supabase.
7. Buat outbox di Supabase. Trigger perubahan status membuat outbox row setelah commit. Edge Function atau worker server-side mengirim event, mencoba ulang kegagalan sementara dengan backoff, dan menyimpan kegagalan permanen untuk ditinjau.

### Kredensial dan urutan rilis

APK hanya menggunakan Supabase URL dan anon key dengan RLS. APK tidak menyimpan `service_role`, HMAC secret, scorer code, atau kredensial admin situs.

Simpan `HITUNGPOINT_SYNC_URL` dan `HITUNGPOINT_SYNC_SECRET` di Edge Function/worker. Simpan secret pasangan di environment server hitungpoint, misalnya `SUPABASE_ROSTER_SYNC_SECRET`. Konfigurasikan pada Vercel atau host service yang benar. Setelah itu uji di staging: event baru, retry identik, replay body berbeda, event lama, pemetaan tidak ada, dan kegagalan endpoint.

## Kontrol admin melalui bubble Bot dalam grup

Tidak ada halaman panel admin terpisah. Owner/admin menggunakan inline button di pesan Bot pada grup sesi. Anggota melihat pengumuman dan tombol peserta. Tombol admin hanya dirender untuk owner/admin yang relevan, tetapi setiap aksi tetap divalidasi server-side.

### Pesan dan data

`group_messages` sudah membedakan `message_kind='bot'` dan `message_kind='user'`. Fondasi itu belum menyimpan tombol atau event turnamen. Tambahkan model sesi grup yang menyimpan `group_id`, referensi seri, kapasitas, jadwal, rules, status, dan opsi waitlist. Simpan event Bot sebagai bubble persisten yang merujuk ke sesi.

Untuk aksi UI, gunakan deklarasi tombol terbatas seperti `action_key`, label, versi, dan referensi sesi. Deklarasi tombol hanya menentukan tampilan. Handler Flutter memanggil RPC khusus. RPC mengambil identitas dari `auth.uid()` dan memeriksa role, membership, sesi, status, serta waktu. Klien tidak membuat pesan Bot atau menentukan peran.

Jangan menyimpan password room pada payload bubble publik. `group_message_actions` terpisah lebih aman daripada URL callback yang dipercaya. Aksi tetap memakai ID sesi/pesan dan RPC dengan allowlist.

### Alur dalam grup

- **Slot penuh:** transaksi pendaftaran mengunci kapasitas, mengubah status sesi menjadi penuh, lalu menerbitkan bubble Bot berisi rules. Jika waitlist aktif, bubble menyediakan tombol daftar cadangan.
- **Pengumuman OPR/GAS:** owner/admin membuka tombol `Atur jadwal` pada bubble Bot, mengisi waktu OPR dan GAS, lalu RPC menjadwalkan pengumuman. Sekitar 15 detik sebelum waktu GAS, Bot menampilkan pesan pengingat dan tombol tindakan admin yang sesuai.
- **Room ID/password:** tombol admin `Isi room` membuka form singkat di grup untuk memasukkan ID dan password. Setelah diterbitkan, bubble peserta menampilkan tombol `Salin ID` dan `Salin Password`. RPC hanya mengembalikan nilai kepada pendaftar yang berhak; pesan publik dan cache umum tidak menyimpan password.
- **Check-in:** Bot menerbitkan bubble dengan tombol `Hadir` selama jendela 5–15 menit sebelum mulai. RPC memeriksa pendaftar, membership, waktu server, dan status sesi. Job terjadwal menandai no-show dan melepas slot.
- **Cadangan:** jika opsi waitlist aktif, pelepasan slot mempromosikan pendaftar berikutnya secara atomik menurut urutan antrean. Jika mati, slot kembali kosong untuk tindakan admin.
- **Protes/bukti:** tombol `Laporkan hasil` membuka form pribadi untuk uraian dan screenshot. Detail laporan tidak masuk ke timeline publik. Owner/admin melihat tombol `Buka antrean laporan` di bubble Bot dalam grup dan meninjau tiket melalui RPC dengan audit log.

### Pengamanan wajib

Semua perubahan status, kapasitas, check-in, room secret, antrean, dan publikasi dilakukan melalui RPC `SECURITY DEFINER` dengan `search_path` tetap, pemeriksaan `auth.uid()`, role, membership, status, dan idempotency. RLS menolak mutasi langsung oleh klien. Audit log menyimpan aktor, tindakan, entitas, dan timestamp. Tombol lama atau sesi yang sudah ditutup ditolak oleh server.

## Tahapan implementasi berikutnya

1. Tambahkan model sesi dan field jadwal/kapasitas di sistem yang dipilih sebagai sumber kebenaran. Buat pemetaan seri dan grup.
2. Lengkapi status registrasi, verifikasi pembayaran, dan outbox Supabase. Jangan tandai status `paid` dari tombol APK; pembayaran nanti harus diverifikasi server-side.
3. Tambahkan endpoint roster sinkron dengan HMAC, receipt idempotensi, versi, retry, dan rekonsiliasi.
4. Tambahkan RPC dan bubble actions Bot di grup. Mulai dari aturan, pengumuman OPR/GAS, dan room credentials.
5. Tambahkan check-in, pelepasan no-show, waitlist opsional, serta antrean protes/bukti.
6. Uji role owner/admin/member, replay RPC, event lama, double tap, kapasitas bersamaan, data room yang tidak berhak dibaca, dan retry sinkronisasi sebelum produksi.
