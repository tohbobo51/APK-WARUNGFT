# Spesifikasi UI — Tahap 2 (Pola WhatsApp)

Status: **FASE DESAIN** — mockup menunggu persetujuan sebelum implementasi Flutter di branch `main` (satu-satunya branch).

Lingkup 4 layar inti: **Daftar Chat, Room Chat, Info Pesan, Link Undangan**.
Dikecualikan sesuai permintaan: status, telepon, video call, dan halaman grup komunitas.

## Design Token

### Warna

| Peran | Hex |
|---|---|
| Primary (header aksi, FAB, tombol) | `#128C7E` |
| Aksi / badge belum-dibaca | `#25D366` |
| Gelembung pesan terkirim | `#DCF8C6` |
| Gelembung pesan diterima | `#FFFFFF` |
| Latar area chat | `#EFE7DE` |
| Teks utama | `#111B21` |
| Teks sekunder | `#667781` |
| Centang dibaca | `#53BDEB` |
| Merah (hapus / setel ulang) | `#D93025` |

### Tipografi

Font: **Inter** (+ JetBrains Mono untuk link/kode). Semua jam format 24-jam `toLocal()`.

| Gaya | Ukuran / berat |
|---|---|
| Judul layar | 20 / SemiBold |
| Nama chat & anggota | 16 / SemiBold |
| Isi pesan | 14.5 / Regular |
| Keterangan / pratinjau | 12.5 / Regular |
| Jam & meta | 11 / Regular |

### Spasi & Radius

- Grid spasi: **4 / 8 / 12 / 16 / 24**
- Radius: gelembung **11**, kartu **16**, tombol pill **24**, avatar **penuh**
- Ikon outline 24px, stroke 1.8; FAB 56px; kotak ketik pill 48px; badge `tabular-nums`

## Interaksi Utama

1. **Centang 4 tahap** — jam menunggu → 1 centang (sampai server) → 2 abu (tersampaikan ke penerima) → 2 biru (dibaca). Tap centang di pesan sendiri membuka layar Info Pesan.
2. **Balas** — geser kanan gelembung (getar halus) atau tahan lama → kutipan bisa di-tap untuk melompat ke pesan asli.
3. **Multi-pilih** — tahan lama pesan → bar aksi: Balas, Bintangi, Teruskan, Hapus, Salin, Info; menu titik tiga per pesan.
4. **Hapus** — "hapus untuk saya" vs "hapus untuk semua" (khusus pesan sendiri); pesan terhapus tampil "Pesan ini dihapus".
5. **Reaksi emoji** — chip reaksi menempel di tepi bawah gelembung.
6. **Pesan suara** — tahan mikrofon untuk merekam, geser untuk membatalkan, putar di gelembung.
7. **Sedang mengetik… / online** — realtime broadcast, tidak disimpan ke DB.
8. **Diteruskan** — label di atas isi pesan saat pesan diteruskan.

## Pemetaan Backend (oyqsiluiisomctsfuciz)

- **Centang & Info Pesan** — tabel `message_status` terpisah dengan RLS: status tetap ter-update walau aplikasi tertutup; pesan pribadi tetap dihapus otomatis dari relay; chat ditandai "dibaca" hanya saat benar-benar dibuka.
- **Link undangan** — `https://hitungpointv2.vercel.app/g/KODE`; token disimpan sebagai hash; memakai fungsi server yang sudah ada: `add_group_member_by_username`, `join_group_by_invite`, sakelar `join_approval_required`.
- **Android App Links** — butuh `/.well-known/assetlinks.json` di domain web berisi SHA-256 keystore + intent filter `AUTOVERIFY` di aplikasi.

## Checklist Implementasi (branch main)

- [ ] Ganti `ChatTime` ke 24-jam `toLocal()` di semua layar
- [ ] Gelembung + status centang (widget `TickIcon`)
- [ ] Geser-kanan-balas + kutipan tap-to-jump
- [ ] Mode multi-pilih + bar aksi
- [ ] Reaksi emoji + label Diteruskan + pesan terhapus
- [ ] Tabel `message_status` + layar Info Pesan
- [ ] Layar Info Kontak (bisukan / blokir / media)
- [ ] Link undangan + QR + sakelar persetujuan admin
- [ ] Pesan suara (rekam + putar)
- [ ] "Sedang mengetik…" realtime
- [ ] Halaman kontak diblokir (dari Profil)
- [ ] Notifikasi tap → membuka chat terkait
