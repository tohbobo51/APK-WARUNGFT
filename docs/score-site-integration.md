# Integrasi website skor/slot WARUNG FT

Diperiksa pada 2026-12-12. Sumber website produksi yang diberikan pengguna: https://hitungpointv2.vercel.app/ . Project Vercel terhubung ke repo GitHub `tohbobo51/hitungpointv2`; domain produksi terverifikasi `hitungpointv2.vercel.app`.

## Endpoint skor terverifikasi

- `GET https://hitungpointv2.vercel.app/api/tournaments` → `{ tournaments: [{ id, name, createdAt, status, _count: { matches } }] }`.
- `GET /api/standings?tournamentId=<id>` → `{ standings, totalMatches, updatedAt, ... }`. Row klasemen berisi `position`, `teamName`, `matchesPlayed`, `kills`, `placementPoints`, `killPoints`, `totalPoints`, `bestRank`, `wins`.
- `GET /api/matches?tournamentId=<id>` → `{ matches }`; match berisi nomor match dan `results[]` dengan rank, team, kills, placement/kill/total points.
- ID aktif saat validasi: `cmx9udlt70000js08tvidfz7w` (Test C1) dan `cmxdm33hd0000ji07k86zclw4` (Test C2). Test C1 mengembalikan satu match dan 12 tim saat diuji. Jangan hardcode ID ini.
- Endpoint refresh di aplikasi berjalan setiap 15 detik ketika aplikasi aktif, dan hasil terakhir disimpan lokal untuk mode offline.

## Slot dan pembayaran

Website publik menampilkan `/daftar` berisi jadwal, harga, kapasitas/slot tersisa dan tombol Daftar Sekarang. Teks publik menyebut slot ditahan 10 menit setelah pendaftaran, batas 5 slot aktif per pemain, QRIS dan verifikasi manual panitia. Sumber: https://hitungpointv2.vercel.app/daftar .

Pada snapshot repo `tohbobo51/hitungpointv2` yang diperiksa, `prisma/schema.prisma` belum mempunyai model registrasi/slot/pembayaran/user, dan `src/app/api` belum mempunyai route daftar slot atau payment. Repo ini saat ini memang memiliki API skor di atas serta auth admin dan input hasil match. Karena itu aplikasi belum mengimplementasikan pendaftaran native/API atau payment gateway: portal `/daftar` hanya dapat dibuka melalui webview sampai source/backend slot resmi tersedia pada repository atau kontrak API-nya disepakati. Situs publik menyebut QRIS manual; payment gateway belum tersedia/terkonfirmasi.

## Catatan produk

Aplikasi Android memiliki tab native Slot yang membuka halaman `/daftar` di webview, serta tab Skor native. Untuk pendaftaran dan pembayaran sebagai fitur mobile end-to-end, implementasi server-side perlu ditambahkan di repo web: autentikasi peserta, model slot/registrasi/payment, transaksi atomik kapasitas dan hold 10 menit, endpoint status/daftar saya, serta webhook payment gateway idempotent. Jangan memindahkan secret/admin cookies atau kode scorer ke aplikasi.
