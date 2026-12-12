# Bot Admin Grup WarungFT

Bot grup berjalan di Supabase/PostgreSQL, bukan di aplikasi Android. Semua fitur bot per grup nonaktif secara default dan hanya owner atau admin pada grup tersebut yang dapat mengubah pengaturannya. Otorisasi tetap diperiksa oleh RPC server; menyembunyikan menu di aplikasi bukan kontrol keamanan.

## Penerapan

1. Untuk project baru, terapkan migration grup `202612130003_group_chat_platform.sql`, lampiran `202612130006_group_attachments.sql`, bot `202612130007_group_admin_bot.sql`, lalu koreksi policy Storage `202612130008_group_attachment_policy_fix.sql`.
2. Sebelum deploy pada project lama, periksa tabel, kolom, fungsi, policy, dan migration history. History dapat tertinggal jika SQL pernah dijalankan manual; jangan jalankan ulang migration dasar yang membuat tabel/constraint tanpa `IF NOT EXISTS` hanya karena versinya tidak tercatat. Terapkan hanya perubahan yang memang belum ada.
3. Buat rilis APK terbaru agar menu **Bot admin grup** tersedia bagi owner/admin grup.
4. Buka grup sebagai owner/admin, pilih menu **Bot admin grup**, lalu aktifkan bot dan fitur yang diperlukan.

Menu bot hanya ditampilkan untuk anggota dengan peran `owner` atau `admin`. Moderator dapat menggunakan alat moderasi grup lain yang sudah ada, tetapi tidak dapat mengubah konfigurasi bot.

## Fitur

- **Sambutan anggota baru:** pesan netral diterbitkan melalui trigger database saat keanggotaan baru benar-benar dibuat. Trigger tidak menyambut pembuat grup sendiri.
- **`/aturan`:** menampilkan teks aturan yang diatur admin. Perintah hanya ditangani ketika bot dan fitur aturan aktif; jika tidak, permintaan ditolak dan tidak disimpan sebagai pesan pengguna.
- **Filter tautan:** menolak teks yang memuat URL `http`/`https`, `www`, atau domain biasa bagi anggota biasa. Owner/admin/moderator dikecualikan agar dapat mengelola grup. Filter memeriksa teks/keterangan pesan.
- **Filter spam:** menolak pengulangan pesan yang sama melewati ambang dalam jendela waktu yang dikonfigurasi, serta membatasi laju menjadi maksimal 8 pesan per 10 detik. Batas laju juga mencakup pesan lampiran.

Pesan buatan bot disimpan dengan `message_kind = 'bot'` dan tanpa `sender_id`; pesan pengguna memiliki `message_kind = 'user'` dan tetap wajib memiliki pengirim. Klien tidak diberi izin INSERT langsung pada tabel pesan, sehingga pengguna tidak dapat menyamar sebagai bot melalui API aplikasi.

## Privasi dan batasan

Isi pesan diproses secara lokal oleh fungsi database untuk pemeriksaan aturan. Tidak ada isi pesan yang dikirim ke model AI atau layanan moderasi pihak ketiga. Pesan yang ditolak oleh filter tidak dimasukkan ke `group_messages`, dan pesan penolakan tidak menyertakan ulang isi pesan. Filter tautan berbasis pola; tautan yang disamarkan (misalnya dengan spasi atau ejaan seperti `dot`) dapat lolos. Filter spam menolak pesan secara konservatif berdasarkan pengulangan teks dan frekuensi, tanpa klasifikasi AI.
