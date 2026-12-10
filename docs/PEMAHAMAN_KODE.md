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

## Verifikasi tahap kedua (10 Desember 2026)

Sisa dugaan di semua catatan sudah dicek satu per satu oleh 9 pemeriksa
terhadap kode terbaru. Laporan lengkap per bagian ada di
[pemahaman/verifikasi/](pemahaman/verifikasi/).

| Bagian | Terbukti | Salah | Sudah diperbaiki | Tidak pasti |
|---|---|---|---|---|
| 01 Database inti | 5 | 9 | 1 | 3 |
| 02 Sinkronisasi | 13 | 6 | 2 | 1 |
| 03 Transaksi, stok | 15 | 4 | 1 | 0 |
| 04 Order, cadangan, toko | 16 | 2 | 1 | 0 |
| 05 Akun, keamanan, printer | 25 | 7 | 0 | 3 |
| 06 Layar kasir utama | 28 | 4 | 2 | 2 |
| 07 Layar operasional | 37 | 2 | 2 | 0 |
| 08 Layar lain | 34 | 7 | 2 | 0 |
| 09 Relay | 20 | 6 | 2 | 1 |

Sebagian besar yang terbukti berdampak Rendah (teks, tombol tanpa
pengaman ketuk ganda, layar tanpa pesan error). Semua yang Sedang ke atas
sudah diperbaiki, kecuali yang tercatat di bagian "Belum diperbaiki".

### Sudah diperbaiki

Kasir dan layar:
- Pelanggan nota sebelumnya tidak lagi terbawa ke nota berikutnya.
- Isian uang yang diisi otomatis tidak lagi membuang sen (pelunasan, koreksi,
  harga stok, limit kredit, gaji, saldo awal, PPN).
- Dialog pelunasan menampilkan pesan error.
- Diskon di atas margin meminta PIN persetujuan, bukan pesan merah.
- Batal persetujuan estimasi tidak mengosongkan keranjang.
- Ganti PIN hanya menerima angka, maksimal 12, dan tombol Batal tidak memunculkan error.
- Gabung pelanggan: tujuan wajib dipilih, dengan konfirmasi kedua.
- Pembelian: isian diskon, ongkir, PPN, dan bayar yang salah ketik ditolak.
  Retur pembelian bisa pecahan.
- Gaji hanya dibayar ke karyawan yang sedang tampil.
- Layar Karyawan tidak error bila ada nama kosong.
- Printer utama baru menggantikan yang lama.
- Pemulihan saat start memeriksa berkas dan password cadangan sebelum
  database lama dikarantina.
- Onboarding: mundur dari pembuatan PIN tidak menagih kode pemulihan.
- Pengaturan toko, garansi, dan modul karyawan hanya bisa diubah pemilik.
- Akun Premium:
  - reset password dikirim ke server;
  - password akun baru minimal 8 karakter;
  - token perangkat bisa disalin;
  - mencabut perangkat meminta konfirmasi;
  - kegagalan kirim akun ke server diberitahukan.
- Revisi estimasi: jumlah jasa wajib bulat, dan diskon yang salah ketik ditolak.

Data, stok, sinkron:
- Komisi dihitung ulang hanya dari retur aktif, dan komisi jasa nominal tetap
  berlaku untuk jasa gratis.
- Akses karyawan yang ditolak di toko baru langsung mengunci sesi.
- Reset perangkat membersihkan daftar toko yang berkasnya sudah dihapus.
- Retur yang tiba sudah VOID tidak lagi menambah stok.
- Modal rata-rata tidak melonjak setelah stok minus.
- Batal/retur pembelian mengeluarkan stok dengan harga beli aslinya.
- Sisa utang pembelian memperhitungkan refund yang sudah diterima.
- Pembatalan saldo awal dari HP lain ikut membatalkan utang/piutang awal.
- PPN retur mengikuti koreksi nota. Rekap PPN ikut mengurangkan retur arsip.
- Retur nota arsip memakai nilai koreksi terakhir.
- Pengaturan toko dibaca dari toko yang benar.
- Pengingat follow-up membawa tahapnya setelah diarsip otomatis, dan prospek
  tetap muncul setelah masa garansi lewat.
- Pemulihan multi-toko:
  - memeriksa antrean di semua toko;
  - mempertahankan toko yang tidak ada di arsip;
  - menjaga nomor urut sinkron.
- Cursor sinkron tidak bisa mundur.
- Empat alasan konflik permanen tidak lagi dicoba ulang sampai jadi dead-letter.
- Snapshot dan escrow mendukung kunci lama setelah rotasi.
- Opname dari HP lain diterapkan sebagai selisih.
- Pengumuman nomor nota tidak membuat nota kosong.

Keamanan dan relay:
- Akses karyawan dipasang dari payload bertanda tangan pemilik, termasuk
  status aktif. Relay menolak versi izin yang lebih lama.
- Klaim kode undangan atomik.
- Perangkat karyawan ditolak sebelum body snapshot dibaca.
- Login: akun yang tidak ada tetap menjalankan PBKDF2 (tidak bocor lewat
  waktu), dan perbandingan hash konstan.
- Relay berhenti rapi saat SIGTERM. Parameter `since` yang salah
  mendapat 400.

Tes baru:
- `pusatkupos/test/e2e/perbaikan_temuan_test.dart`: 12 tes.
- `relay/tool/e2e_test.dart`: klaim undangan bersamaan.

### Belum diperbaiki

- 03 B3 (opname tertahan menghitung ganda penjualan HP lain) dan 02 B9 (harga
  barang kalah oleh HLC penjualan) butuh kolom baru. Aplikasi belum punya
  mekanisme migrasi skema (masih v1), jadi ditunda sampai migrasi dibuat.
- 02 `void_menang` di HP ketiga: void menunggu pembatalan retur dari HP asal,
  dan bisa jadi dead-letter bila HP asal offline lebih dari ±4 jam.
- 02 B7 (`VACUUM INTO` pada SQLCipher) perlu diuji di HP Android sungguhan.
- Temuan Rendah lainnya ada di laporan per bagian. Kebanyakan berupa tombol
  tanpa pengaman ketuk ganda, layar tanpa pesan error saat gagal memuat,
  dan teks teknis.
