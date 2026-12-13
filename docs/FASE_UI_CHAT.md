# Fase UI Chat — Catatan Rilis

Rangkaian perubahan UI ala WhatsApp untuk Chat WarungFT. Semua perubahan di
`main` (satu branch).

## Wajib: jalankan migrasi SQL terbaru

Buka Supabase Dashboard → SQL Editor → tempel seluruh isi
`supabase/migrations/202612140001_receipts_forward_presence.sql` → Run.
Migrasi ini bersifat tambahan (tidak mengubah fungsi lama) dan idempotent:

- Tabel `message_receipts` + RLS + index unik `(message_id, recipient_id)`
- RPC `mark_direct_chat_read`, `list_direct_receipts` — centang dua biru &
  "Info pesan" untuk chat pribadi
- RPC `mark_group_chat_read`, `list_group_receipts` — centang biru grup
  ketika semua anggota membaca
- Kolom `group_messages.reply_to / deleted_at / is_forwarded` +
  RPC `set_group_message_reply`, `flag_group_message_forwarded`,
  `delete_group_message`
- Tabel `group_message_reactions` + RLS anggota grup
- Kolom `profiles.presence_hidden` — sakelar "Sembunyikan status online"
- `GRANT SELECT (is_forwarded)` untuk `direct_messages`

Tanpa migrasi ini aplikasi tetap jalan; fitur yang bergantung padanya
diredupelihat secara halus (centang dua abu tetap berfungsi, info pesan
menampilkan catatan).

## Ringkasan fitur baru

**Daftar chat & layar chat pribadi**
- Gelembung kiri/kanan dengan ekor, jam di pojok, pemisah tanggal
  (Hari ini/Kemarin), jam 24 jam `toLocal()`.
- Swipe kanan = balas (getaran halus); kutipan balasan bisa diketuk untuk
  lompat ke pesan asli (sorot sementara).
- Tekan lama = multi-select + baris emoji reaksi di atas lembar aksi;
  bar aksi atas: Balas, Bintangi, Teruskan, Hapus; menu titik tiga:
  Salin, Sematkan, Info, Edit.
- Hapus untuk saya / hapus untuk semua (khusus pesan sendiri).
- Centang: jam pasir (belum terkirim — otomatis terkirim saat online),
  ✓ (sampai server), ✓✓ abu (sampai HP penerima), ✓✓ biru (dibaca —
  butuh migrasi; "dibaca" hanya ditandai saat chat benar-benar dibuka).
- Info pesan: "Dibaca oleh …" dan "Tersampaikan ke …" beserta waktunya.
- Pesan suara: tahan mikrofon untuk merekam, geser batal, putar di gelembung.
- Mengetik & online via Realtime (tidak disimpan ke DB), bisa disembunyikan
  per profil; diblokir otomatis tidak melihat.
- Gambar dibuka layar penuh dengan zoom; pesan lama dimuat saat digulir ke atas.
- Kirim offline: pesan masuk antrean lokal (ikon jam pasir), dikirim ulang
  otomatis tiap 12 detik dan saat aplikasi aktif kembali.
- Info kontak: foto besar, bisukan, media, grup bersama, bersihkan chat,
  blokir/buka blokir, laporkan. Halaman "Kontak diblokir" di Profil.

**Grup**
- Gelembung seragam dengan chat pribadi: nama pengirim, balas (kutipan),
  teruskan, reaksi emoji, bintang, pin, hapus, label "Diteruskan".
- Halaman info grup bertab Anggota & Pengaturan: cari anggota, label peran,
  tambah anggota lewat username, edit nama/deskripsi/foto, kontrol grup,
  bot, arsipkan, keluar.
- Tautan undangan `https://hitungpointv2.vercel.app/g/<kode>`: salin,
  bagikan, kode QR, teruskan, atur ulang, sakelar "Perlu persetujuan admin".
  Input token 64 karakter diganti input tautan.
- "Gabung lewat tautan" menerima URL penuh maupun kode mentah.

**Notifikasi**
- Ketuk notifikasi membuka chat terkait (payload `type` + `chat_id`,
  keanggotaan diverifikasi; chat yang dibisukan tidak menampilkan banner
  saat aplikasi terbuka).

**Lainnya**
- `.env` memakai publishable key baru.
- `pubspec`: `record`, `just_audio`, `qr_flutter`, `share_plus`, `app_links`.
- Workflow menambahkan izin `RECORD_AUDIO` + intent filter App Links.
- Situs web hitungpointv2 mendapat halaman `/g/[code]` +
  `.well-known/assetlinks.json` (lihat `docs/APP_LINKS_SETUP.md` untuk
  mengisi SHA-256 keystore).

## Yang secara sengaja belum dibuat

Status/panggilan/video call (di luar cakupan) dan halaman grup komunitas.
Centang biru yang berubah tanpa membuka aplikasi pengirim menunggu
penyesuaian edge function `send-push` (push pengirim sudah terverifikasi
anggota; saat ini biru muncul saat aplikasi dibuka kembali).
