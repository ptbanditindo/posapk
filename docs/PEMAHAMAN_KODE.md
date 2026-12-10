# Pemahaman kode PusatkuPOS

Seluruh kode aplikasi (lib/, ±82 ribu baris Dart), sisi native Android
(Kotlin), dan relay sudah dibaca baris per baris oleh 9 pembaca. Catatan
rinci per bagian:

| Bagian | Catatan |
|---|---|
| Inti database, model, skema, state | [01-database-inti.md](pemahaman/01-database-inti.md) |
| Sinkronisasi, enkripsi, arsip | [02-sinkronisasi.md](pemahaman/02-sinkronisasi.md) |
| Transaksi, stok, pembelian, retur, PPN | [03-transaksi-stok.md](pemahaman/03-transaksi-stok.md) |
| Estimasi, order, pengingat, cadangan, toko | [04-order-cadangan-toko.md](pemahaman/04-order-cadangan-toko.md) |
| Akun, PIN, lisensi, pemulihan kunci, printer | [05-akun-keamanan-printer.md](pemahaman/05-akun-keamanan-printer.md) |
| Layar kasir, riwayat, pengaturan, premium | [06-ui-kasir-utama.md](pemahaman/06-ui-kasir-utama.md) |
| Layar estimasi, pembelian, stok, laporan | [07-ui-operasional.md](pemahaman/07-ui-operasional.md) |
| Layar lainnya dan widget | [08-ui-lainnya.md](pemahaman/08-ui-lainnya.md) |
| Server relay | [09-relay.md](pemahaman/09-relay.md) |

## Gambaran singkat

- Offline dulu: semua data di SQLite terenkripsi (SQLCipher) per toko di HP.
  Versi gratis sepenuhnya offline.
- Premium: perubahan masuk antrean `sync_outbox`, dienkripsi end-to-end, dan
  diteruskan relay ke perangkat lain. Urutan memakai HLC; konflik punya
  aturan dan layar sendiri.
- Nota dibuat dalam satu transaksi database dengan validasi harga, stok,
  kredit, persetujuan, dan PPN. Nota yang sudah terbit dikunci trigger;
  perubahan sesudahnya berupa dokumen baru (retur, void, koreksi, pelunasan).
- Stok lewat kartu stok dengan modal rata-rata.
- Lisensi Premium: token Ed25519 dari relay, jam acuan dari waktu server.

## Temuan yang sudah diverifikasi langsung di kode

Dari ±130 dugaan para pembaca, butir di bawah ini sudah dicek ulang dan
terbukti benar. Dugaan lain ada di catatan per bagian dan belum diverifikasi.

| # | Dampak | Lokasi | Masalah | Kena versi |
|---|---|---|---|---|
| 1 | Tinggi | purchase_service.dart `_nextNumber` | Nomor pembelian/retur pembelian tanpa tanggal, penghitung mulai 1 tiap hari: pembelian pertama hari berikutnya gagal disimpan (UNIQUE) | Gratis & Premium |
| 2 | Tinggi | pos_screen.dart `_customerRequired`, `_save` | "Estimasi saja" diperlakukan seperti utang: wajib jatuh tempo, nama pelanggan, izin kredit | Gratis & Premium |
| 3 | Sedang | estimates_screen.dart `_PaymentDialog`, purchase_screen.dart | Isian bayar otomatis dibulatkan ke rupiah; total ber-sen (PPN) jadi kurang bayar beberapa sen | Gratis & Premium |
| 4 | Sedang | app_database.dart `voidRecord` | Refund saat void memakai satu cara bayar nota, padahal pembayaran bisa campur tunai/transfer | Gratis & Premium |
| 5 | Sedang | reports_screen.dart `_tutupBuku` | Tutup buku bisa untuk bulan berjalan, tanpa konfirmasi | Gratis & Premium |
| 6 | Sedang | backup_service.dart (format 1/2) | Restore cadangan format lama dibatalkan diam-diam tapi dilaporkan sukses (versi sekarang selalu membuat format 3) | Hanya berkas lama |
| 7 | Tinggi | premium_screen.dart `_editAccount` | Password baru di "Ubah akun" karyawan tidak disimpan | Premium |
| 8 | Tinggi | employees_screen.dart + app_database.dart | Komisi "nominal tetap" 10000 tersimpan sebagai Rp 100 | Premium |
| 9 | Tinggi | archive_search_screen.dart | Retur nota arsip: semua baris terisi penuh, ikut diretur bila tidak dikosongkan | Premium |
| 10 | Tinggi | sync_secrets.dart | `sync.store_key_ring` tidak dipisah per toko; kunci toko lain tertimpa | Premium multi-toko |
| 11 | Tinggi | sync_service.dart kompensasi void vs retur | Query tidak mengambil `device_id`, antrean kompensasi selalu kosong | Premium |
| 12 | Tinggi | relay server.dart `_clientIp` | Rate limit percaya header `X-Forwarded-For`; batas tebak kode undangan/password bisa dilewati | Relay |
| 13 | Tinggi | relay db.dart | Satu koneksi PostgreSQL untuk semua request (dampak beban perlu dibuktikan) | Relay |

### Status perbaikan (10 Desember 2026)

Ke-13 temuan di atas sudah diperbaiki:

1. Nomor pembelian dan retur pembelian kini memuat tanggal.
2. "Estimasi saja" tidak lagi meminta jatuh tempo, nama pelanggan, atau izin
   kredit.
3. Isian bayar dan diskon memakai format yang menyimpan sen.
4. Batal nota mengembalikan uang per cara bayar. Refund retur yang belum
   tercatat dihitung sekali.
5. Tutup buku hanya untuk bulan yang sudah berakhir dan meminta konfirmasi.
6. Pulihkan cadangan format 1/2 ditandai selesai sebelum database dibuka
   ulang, jadi hasilnya tidak lagi dibatalkan diam-diam.
7. Password baru di "Ubah akun" disimpan.
8. Komisi nominal disimpan dalam sen.
9. Retur dari arsip dimulai dengan jumlah kosong.
10. Cincin kunci disimpan per toko. Cincin global lama hanya dipakai bila
    cocok dengan kunci toko itu.
11. Kompensasi membaca `device_id` retur dan mengenali id relay maupun id
    perangkat.
12. Relay tidak mempercayai `X-Forwarded-For` kecuali `RELAY_TRUST_PROXY=1`;
    yang dipakai entri paling kanan.
13. Relay memakai kumpulan koneksi (`RELAY_DB_POOL_SIZE`, bawaan 10).

Tes baru: `pusatkupos/test/e2e/perbaikan_temuan_test.dart` dan satu tes
layar estimasi di `pusatkupos/test/e2e/kasir_ui_flow_test.dart`.
