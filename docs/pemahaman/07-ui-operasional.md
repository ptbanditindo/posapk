# 07 — UI operasional (estimasi, pembelian, struk, stok, laporan, order, aturan toko, pelanggan)

Lokasi: `pusatkupos/lib/ui/screens/`. Semua file dibaca penuh, baris 1 sampai baris terakhir:

| File | Baris |
|---|---|
| estimates_screen.dart | 1258 |
| purchase_screen.dart | 1269 |
| receipt_settings_screen.dart | 1287 |
| stock_screen.dart | 1175 |
| reports_screen.dart | 1006 |
| orders_screen.dart | 917 |
| store_settings_screen.dart | 868 |
| customers_screen.dart | 828 |

Helper yang ikut dicek supaya temuan bisa dibuktikan: `core/money.dart` (parse/format rupiah), `core/quantity.dart` (`parseQuantityToMilli`, `formatQuantity`), `data/period_closing_service.dart`, potongan `data/order_service.dart`, `data/purchase_service.dart` (`agingBySupplier`), `data/app_database.dart` (`saveStockItem`).

Catatan helper yang penting untuk memahami temuan:
- `formatRupiahPlain(cents)` membulatkan ke rupiah utuh, jadi sen hilang. `formatRupiahInput` dibuat khusus untuk isian yang harus bisa dibaca balik tanpa kehilangan sen (lihat komentar di money.dart).
- `tryParseRupiahToCents` mengembalikan `null` bila format salah. Banyak layar menulis `?? 0`, jadi isian yang salah diam-diam menjadi 0.
- `formatQuantity(milli, 0)` memotong pecahan: 1.500 milli ditampilkan "1".
- `parseQuantityToMilli(text)` tanpa `desimal` sama dengan `desimal: 0`, jadi "1,5" ditolak (null).

---

## 1. Ringkasan per file

### estimates_screen.dart — Daftar estimasi
- Pengguna melihat judul "Estimasi", tombol segmen **Aktif / Semua**, kartu ringkas selisih (variance) konversi 30 hari, lalu daftar kartu estimasi: nomor (+versi), status berwarna (Aktif, Sudah jadi nota, Kedaluwarsa, Direvisi, Dibatalkan), pelanggan · unit, total, tanggal berlaku, nomor nota bila sudah dikonversi.
- Ketuk kartu: dialog detail berisi status, total, pelanggan, unit, masa berlaku, DPP/PPN (dari `mode_saat_dibuat_json.pajak_estimasi`), pembuat, penyetuju, total nota dan selisihnya, serta rincian baris (`estimate_items`).
- Tombol aksi: **Batalkan**, **Revisi** (bila status aktif dan boleh mengelola), **Jadikan nota** (bila aktif dan peran boleh `buat_nota`).
- Dialog tambahan: Revisi (ubah jumlah per baris, diskon total, alasan), Pembayaran (Tunai/Transfer + nominal dibayar), Persetujuan (PIN pemilik/penanggung jawab).
- Dibuka dari Order kerja (tombol "Daftar estimasi").

### purchase_screen.dart — Tab "Pembelian & Utang" (`PurchaseDebtTab`)
- Bila fitur mati: pesan "Pembelian dan utang dimatikan". Bila tanpa izin: "Akses pembelian terbatas".
- Bila aktif: jumlah nota pembelian + tombol **Catat pembelian**, kartu Ringkasan (total pembelian, utang pembelian, utang awal, total utang, sudah dibayar), kartu Utang supplier (per nota, ikon bayar), kartu Umur utang per supplier (0-30/31-60/61-90/>90), daftar Nota pembelian.
- Detail nota: barang, subtotal, diskon, ongkir, PPN, total, dibayar, sisa, riwayat pembayaran, retur (dengan tombol Batalkan retur khusus pemilik), tombol Bayar / Retur / Batalkan.
- Formulir pembelian: supplier, tanggal, cara bayar (Kredit/Tunai), jatuh tempo, pilih barang + jumlah + harga beli lalu (+), diskon, ongkir, PPN (nominal), dibayar sekarang + sumber dana, catatan.

### receipt_settings_screen.dart — Pengaturan struk
- AppBar "Pengaturan struk" dengan 6 tab: Tampilan, Kepala struk, Isi nota, Pembayaran, Penutup, Pratinjau. Menu ekspor/impor template, tombol Reset, tombol Simpan (ikon).
- Tampilan: lebar kertas, jumlah salinan, baris kosong sebelum potong, codepage, tanda VOID, banner pelunasan.
- Kepala struk: tagline, telepon/WA (disimpan ke setting `bengkel.tagline`/`bengkel.telepon`), saklar tampil tagline/alamat/kontak, huruf tebal/ganda, logo + lebar logo, baris tambahan kepala (maks 5).
- Isi nota: urutan blok (panah naik/turun + saklar), field info nota, rincian jasa/part, total, ubah label.
- Pembayaran: riwayat & sisa pembayaran, rekening bank.
- Penutup: teks penutup, baris tambahan penutup, garansi, tanda tangan.
- Pratinjau: pilih 58/80 mm, tampilan struk monospace, tombol Muat ulang dan Cetak tes.

### stock_screen.dart — Stok / sparepart
- Kolom cari, tombol **Barang** (hanya pemilik dengan izin ubah_stok), kartu "Opname menunggu sinkron" bila ada, chip filter kategori, daftar barang (ikon merah bila negatif/menipis, kode, harga jual, kategori, jumlah).
- Ketuk barang: formulir ubah. Menu titik tiga: Kartu stok, Stok masuk, Stok keluar, Opname. Tekan lama: Stok masuk.
- Kartu stok: saldo, nilai, HPP, peringatan selisih ledger, daftar mutasi.

### reports_screen.dart — Laporan
- Judul, tombol **Tutup buku bulanan** (pemilik), chip periode (Hari ini, 7 hari terakhir, Per bulan, Semua waktu), navigasi bulan.
- Ringkasan sederhana: Penjualan (setelah retur), Uang masuk, Belum dibayar pelanggan, Perkiraan laba (pemilik).
- Tombol "Lihat rincian lengkap" membuka: kartu statistik, kartu tutup buku, rincian omzet & laba, per jenis transaksi, penjualan di bawah harga patokan, koreksi nota, estimasi, margin per barang, nilai persediaan, saldo awal toko, uang diterima per metode, daftar nota (50 per halaman, "Muat 50 nota lagi").

### orders_screen.dart — Order kerja
- Judul "Order kerja bengkel", tombol Daftar estimasi (bila fitur estimasi aktif), tombol **Order baru**, info bila order kerja dimatikan, daftar kartu order (nomor antrian, nomor order, status, pelanggan · unit, keluhan, waktu masuk · mekanik).
- Dialog order baru: pelanggan (dropdown semua pelanggan), unit, keluhan, mekanik.
- Dialog detail: status, antrian, pelanggan, unit, mekanik, masuk, keluhan, chip ubah status (dengan label "(di luar alur)"), riwayat status.

### store_settings_screen.dart — Aturan transaksi
- Pola cepat (Layanan langsung / Order lengkap / Manual), saklar jenis transaksi, saklar tahap order kerja, saklar kasir & persetujuan (simpan estimasi, kendaraan wajib, persetujuan diskon dan pemilihnya — hanya premium), zona waktu, PPN (aktif, cara hitung, tarif, penanggung), peran & akses (premium), tombol **Simpan aturan transaksi** di paling bawah.

### customers_screen.dart — Pelanggan
- Kolom cari, tombol **Tambah**, daftar pelanggan (inisial, nama, HP · alamat). Ketuk: lembar bawah "Unit terdaftar" + tombol tambah unit. Menu: Ubah pelanggan, Gabung pelanggan.
- Dialog pelanggan baru/ubah: nama, HP, alamat, limit kredit (pemilik), setuju WA, jangan kirim promo.

---

## 2. Alur layar dan layanan data

### Estimasi
1. Buka: `StoreSettingsService.ensure()` → `OrderService.listEstimateRows(unconvertedOnly)` → `OrderService.varianceReport()`. Dimuat ulang setiap `AppState` berubah dan saat ganti filter / tarik ke bawah.
2. Ketuk kartu → `_EstimateDetailDialog` membaca `estimate_items` langsung dari `AppDatabase.db.query`.
3. **Batalkan** → dialog konfirmasi → `OrderService.cancelEstimate(syncId, enqueue: SyncService.enqueueEstimate)` → `_load()`.
4. **Revisi** → baca `estimate_items`, lalu untuk tiap baris part baca `stock_items` dan untuk jasa baca `harga_jasa` (harga diganti harga katalog terbaru) → `_RevisionDialog` → `_localId('customers'/'vehicle_or_units')` → `OrderService.createEstimate(revisiDariSyncId: ...)`. Bila `StateError` berisi "persetujuan" → `_ApprovalDialog` → ulangi sekali dengan PIN.
5. **Jadikan nota** → `_PaymentDialog` → `OrderService.convertEstimateToNote(...)` dengan enqueue nota/estimasi/order/komisi → `_load()` → `showReceiptPreview`. Pola persetujuan sama seperti revisi.

### Pembelian & utang
1. Buka: bila flag aktif, `PurchaseService.listPurchases()`, `listDebts()`, `agingBySupplier()`, `purchaseTotals()`.
2. **Catat pembelian** → `SupplierService.listSuppliers()` → `AppDatabase.listStock()` → formulir → `PurchaseService.createPurchase(PurchaseInput, enqueue: enqueuePurchase)` → `_load()`.
3. Ketuk nota → `PurchaseService.purchaseDetail(id)` → dialog detail.
4. **Bayar** → dialog nominal/metode/catatan → `PurchaseService.addPayment(enqueue: enqueuePurchasePayment)`.
5. **Retur** → `purchaseDetail` lagi → dialog qty per barang + alasan + metode refund → `PurchaseService.createReturn(enqueue: enqueuePurchaseReturn)`.
6. **Batalkan retur** (pemilik) → alasan ≥3 karakter → `PurchaseService.reverseReturn`.
7. **Batalkan pembelian** (hanya bila belum ada pembayaran dan semua retur VOID) → alasan → `PurchaseService.voidPurchase(enqueue: enqueuePurchase)`.

### Pengaturan struk
1. Buka: `ReceiptSettings.load()`, `AppDatabase.getSetting('bengkel.tagline'/'bengkel.telepon')` → isi controller → `_refreshPreview()`.
2. Setiap perubahan saklar/dropdown/teks → `_schedulePreview()` (debounce 300 ms): kumpulkan template, `validate()`, pratinjau ulang bila tab Pratinjau terbuka. Pindah ke tab Pratinjau juga memicu pratinjau.
3. Pratinjau → `ReceiptService.sample(template, width)`.
4. Simpan → `ReceiptSettings.save` + `AppDatabase.setSetting` tagline & telepon.
5. Reset → konfirmasi → template default → langsung `ReceiptSettings.save`.
6. Cetak tes → `PrinterStore.primary()` → `ReceiptService.sample` → `PrinterService.printReceipt`.
7. Logo → `FilePicker.pickFile`; ekspor → `FilePicker.saveFile`; impor → `FilePicker.pickFile` + `platform.readFile` + `ReceiptTemplate.fromJson` (wajib `version == 2`). Impor belum menyimpan; pengguna harus tekan Simpan.

### Stok
1. Buka / ketik cari: `AppDatabase.listStock(query)`, `OpnameService.pendingHolds()`, `StoreSettingsService.read()` (spesialisasi untuk kategori). Dimuat ulang saat AppState berubah.
2. Tambah/ubah barang → (bila supplier hub aktif) `SupplierService.listSuppliers(activeOnly)` + `supplierIdsForItem` → `_StockDialog` → `AppDatabase.saveStockItem(... stokAwalMilli: item?.jumlahMilli ...)` (service menerapkan selisih, bukan menimpa) → `SupplierService.syncItemSuppliers` → `AppState.touch()`.
3. Stok masuk → `AppDatabase.stockIn`; stok keluar → `AppDatabase.stockOut` (alasan wajib); opname → `OpnameService.record` (bisa "ditahan" sampai perangkat lain sinkron).
4. Kartu stok → `AppDatabase.stockCard(id)`.

### Laporan
1. Pilih periode → `_load()` → `_loadFirst`: (Per bulan) `PeriodClosingService.latest(periode)`; bila bulan lalu dan FINAL, ringkasan diambil dari snapshot tutup buku. Lainnya `AppDatabase.reportSummary`, `listRecords(limit 50)`, (pemilik) `belowPriceSales`, `correctionsInRange`, `estimateAging`, `PurchaseService.marginReport`, `PurchaseService.stockValuation`, `OpeningBalanceService.active`.
2. Muat lebih → `AppDatabase.listRecords(offset)`.
3. Tutup buku → `showDatePicker` (memilih tanggal mana saja di bulan itu) → `PeriodClosingService.close('YYYY-MM')` → snack → `_load()`.

### Order kerja
1. Buka: `StoreSettingsService.ensure()`, `OrderService.listWorkOrderRows()`, `AppDatabase.listCustomers()`, `EmployeeService.listEmployees()` (hanya aktif).
2. Order baru → dialog (pilih pelanggan memuat `AppDatabase.listUnits`) → `OrderService.createWorkOrder(enqueue, enqueueStatus)`.
3. Ketuk kartu → detail → `OrderService.statusLog`. Ubah status → (pemilik, di luar alur: konfirmasi) → `OrderService.changeStatus` → muat ulang log dan daftar.

### Aturan transaksi
1. Buka: `StoreSettingsService.ensure()`, `AccountService.listAccounts()`.
2. Semua perubahan hanya mengubah salinan `_settings` di memori (`_copy`). Baru tersimpan saat tombol bawah ditekan → `StoreSettingsService.save(enqueue: enqueueStoreSettings)` → `AppState.touch()` → `_load()`.
3. Tambah peran → dialog nama + "Salin akses dari" → akses disalin dari peran sumber. Hapus peran (bukan bawaan, tidak dipakai akun) → konfirmasi. Kembalikan akses bawaan (peran bawaan) → tanpa konfirmasi.

### Pelanggan
1. Buka / cari: `AppDatabase.listCustomers(query)`.
2. Tambah → `AppDatabase.addCustomer`; bila `DuplicateCustomerException` → konfirmasi "Pakai yang ada" → buka lembar unit pelanggan lama.
3. Ubah → `AppDatabase.customerRow` → dialog → `AppDatabase.updateCustomer` (limit hanya dikirim bila pemilik).
4. Gabung → pilih tujuan → `AppDatabase.mergeCustomers` (pindahkan unit, nota, estimasi, order, saldo awal; pelanggan asal dihapus).
5. Ketuk pelanggan → (bila fitur unit aktif) lembar unit → `AppDatabase.listUnits`; tambah unit → `StoreSettingsService.read`, `listCustomUnitTypes`, `UnitFormDialog`, `AppDatabase.addUnit`.

---

## 3. Dugaan bug / cacat logika / masalah UX

Format: **file:baris — tingkat** — masalah. Skenario. Bukti.

### Tinggi

1. **reports_screen.dart:227-246 (+ period_closing_service.dart:49-68, 71-149) — tinggi.** Tutup buku bisa dijalankan untuk bulan yang masih berjalan, tanpa konfirmasi, dan snapshot itu lalu dipakai permanen sebagai angka bulan tersebut.
   Skenario: tanggal 15 pemilik menekan "Tutup buku bulanan" dan memilih tanggal hari ini. `close('2026-12')` menyimpan snapshot setengah bulan dengan `status: 'FINAL'`. Tanggal 8 bulan berikutnya `maybeAutoClose()` melihat sudah ada FINAL lalu `return null` (tidak menutup ulang). Saat pemilik membuka laporan Desember (`_monthOffset > 0`), `_loadFirst` (baris 106-110) memakai `_summaryFromClosing`, jadi omzet dan laba Desember hanya berisi data 1–15 Desember.
   Bukti: `showDatePicker(lastDate: DateTime.now())` di baris 228-233, tidak ada `confirmAction`. `close()` tidak menolak periode berjalan. Auto-close melewati periode yang sudah FINAL. Perbaikan hanya mungkin bila pemilik menutup ulang secara manual (rev+1), tetapi UI tidak memberi tahu hal ini.

2. **estimates_screen.dart:1098-1100 & 1109 — tinggi/sedang (bergantung ada/tidaknya sen).** Isian "Dibayar" diisi otomatis dengan `formatRupiahPlain(total)`, yang membulatkan ke rupiah utuh.
   Skenario: total estimasi dengan PPN 11% = Rp 123.456,78. Kolom terisi "123.457" (dibulatkan ke atas) sehingga muncul "Kembalian Rp 0", atau total Rp 3.250,40 terisi "3.250" sehingga nota tercatat kurang bayar 40 sen dan jadi piutang tetapi label menulis "Sisa Rp 0". Pelanggan dianggap belum lunas.
   Bukti: `formatRupiahPlain` = `(cents/100).round()`. Komentar di money.dart menyebut `formatRupiahInput` dibuat khusus untuk kasus ini dan tidak dipakai di sini.

### Sedang

3. **estimates_screen.dart:262-275 (+ order_service.dart:449-460) — sedang.** Revisi oleh kasir yang perlu persetujuan karena harga di bawah batas atau diskon melebihi margin tidak memunculkan dialog PIN.
   Skenario: kasir merevisi estimasi. Diskon otomatis (`defaultDiskon`, baris 222) melebihi margin. `createEstimate` melempar `PriceRuleViolation('persetujuan_diperlukan', ...)`, bukan `StateError`. Catch `on StateError` (baris 262) tidak menangkapnya, jadi yang jalan catch umum (baris 276): pesan merah muncul dan proses berhenti tanpa meminta PIN.
   Bukti: `PriceRuleViolation implements Exception` (price_rules.dart:59). Hanya history_screen.dart:560 yang menangani `PriceRuleViolation` di UI. Untuk `_convert` (baris 338) **perlu dicek** apakah jalur konversi juga bisa melempar `PriceRuleViolation`.

4. **estimates_screen.dart:165-196 — sedang (perlu dicek apakah disengaja).** Revisi diam-diam mengganti harga setiap baris part dan jasa dengan harga katalog **saat ini** (`stock.hargaJualCents`, `harga_jasa.harga_jual`), bukan harga di estimasi lama. Bila harga naik, selisihnya ditutup lewat "diskon" default (baris 222). Bila harga turun, total revisi otomatis turun tanpa pemberitahuan. Teks dialog tidak menjelaskan bahwa harga sudah disesuaikan.

5. **estimates_screen.dart:975 — sedang.** Diskon revisi yang formatnya salah dianggap 0 (`tryParseRupiahToCents(...) ?? 0`). Contoh: diketik "10rb" atau "10.00", lalu revisi tersimpan tanpa diskon. Pesan "Diskon harus berupa angka" (baris 978) tidak pernah muncul untuk kasus ini, hanya untuk diskon negatif atau melebihi total. Sementara itu preview total (baris 995) juga memakai 0.

6. **purchase_screen.dart:975-978 — sedang.** Diskon, ongkir, PPN, dan "Dibayar sekarang" dengan format salah menjadi 0 tanpa peringatan. Contoh: "200.00" (bukan format ribuan yang valid) → `bayarAwal = 0`, sehingga seluruh nota dicatat sebagai utang. Tidak ada validasi atau pesan sama sekali.

7. **purchase_screen.dart:171-173 & 233-237 — sedang.** Isian bayar utang diisi `formatRupiahPlain(sisa)` yang membulatkan sen. Bila sisa utang punya sen (misalnya karena PPN atau diskon), setelah "bayar penuh" masih tertinggal utang beberapa sen yang tampil sebagai "Rp 0" di daftar Utang supplier dan tidak pernah hilang. Selain itu, nominal yang formatnya salah (`amount == null`) membuat dialog tertutup tanpa pesan apa pun (baris 237).

8. **purchase_screen.dart:296, 356-358 — sedang.** Retur pembelian memakai `formatQuantity(..., 0)` dan `parseQuantityToMilli(text)` dengan desimal 0. Barang pecahan (misalnya oli per liter, desimal 1) tidak bisa diretur sebagian: "1,5" ditolak menjadi null. Baris itu dilewati diam-diam. Bila semua baris tidak valid, `lines.isEmpty` membuat dialog tertutup tanpa pesan (baris 373). Sisa juga ditampilkan terpotong (1,5 terbaca "1").

9. **purchase_screen.dart:747-749; reports_screen.dart:632, 662, 892 — sedang/rendah.** Jumlah di detail pembelian, margin per barang, dan nilai persediaan ditampilkan dengan `formatQuantity(..., 0)`, sehingga 2,5 liter terbaca "2 liter". Pemilik bisa salah menilai persediaan. Di baris 892 ("Stok awal") jumlah semua barang dengan satuan berbeda dijumlahkan menjadi satu angka, dan angka itu tidak bermakna.

10. **reports_screen.dart:89-156 — sedang.** Balapan saat ganti periode. `_loadFirst` mengisi `_rows`, `_below`, `_margin`, `_valuation`, dan lainnya lewat `setState` tanpa memeriksa apakah periode masih sama. Skenario: tekan "Semua waktu" (lambat) lalu cepat tekan "Hari ini". Bila panggilan "Semua waktu" selesai belakangan, daftar nota, margin, dan koreksi berisi data semua waktu, sedangkan kartu ringkasan (`FutureBuilder` dengan `_future` terbaru) menampilkan hari ini. `_load` juga dipanggil di setiap `AppState.touch`, jadi balapan ini lebih mudah terjadi.

11. **reports_screen.dart:404-432 vs 779-823 — sedang (UX).** Ada dua angka "uang masuk" yang berbeda. Ringkasan sederhana "Uang masuk" = jumlah `cashByMethod` (menurut tanggal pembayaran, termasuk refund dan pelunasan nota lama). Rincian "Uang masuk dari nota periode ini" = `dibayarCents`. Bagi pemilik yang kurang terbiasa, kedua angka ini akan terlihat saling bertentangan. Begitu pula "Belum dibayar pelanggan" (baris 826-829), yang hanya mencakup piutang nota periode itu, bukan total piutang toko. Pada filter "Hari ini" angkanya bisa Rp 0 padahal toko masih punya banyak piutang.

12. **reports_screen.dart:647-689 — sedang (UX).** "Nilai persediaan" selalu menampilkan stok **saat ini** (`stockValuation()` tidak menerima periode), termasuk saat melihat bulan lalu dari snapshot. Tidak ada keterangan bahwa angka ini bukan nilai akhir bulan yang dipilih.

13. **customers_screen.dart:131-213, 311 — sedang.** Gabung pelanggan: (a) tujuan langsung terpilih ke pelanggan pertama di daftar (`targets.first`), (b) daftar tujuan hanya berisi hasil pencarian yang sedang aktif (`_mergeCustomer(customer, rows)`), sehingga bila pengguna sedang mencari "Budi", pelanggan lain tidak muncul, (c) teks tidak menyebut bahwa langkah ini tidak bisa dibatalkan. Untuk pengguna tua, risiko salah gabung tinggi karena pelanggan asal dihapus.

14. **store_settings_screen.dart:419-430, 746-770, 435-441 — sedang.** Bila tarif PPN sempat diisi tidak valid lalu PPN dimatikan, `_pajakPersenInvalid` tetap `true` padahal kolomnya sudah disembunyikan. Tombol Simpan lalu menolak dengan pesan "Tarif PPN belum valid" untuk kolom yang tidak terlihat, dan pengguna tidak tahu harus memperbaiki apa.

15. **store_settings_screen.dart (seluruh layar) & receipt_settings_screen.dart (seluruh layar) — sedang (UX).** Perubahan hanya ada di memori sampai tombol Simpan ditekan. Tidak ada `PopScope`/peringatan "perubahan belum disimpan". Di Aturan transaksi tombol Simpan ada di paling bawah halaman panjang, dan di Pengaturan struk hanya berupa ikon disket di AppBar. Pengguna yang menekan kembali kehilangan semua perubahan.

16. **orders_screen.dart:496-514 — sedang (UX).** Pilih pelanggan di Order baru berupa dropdown berisi **semua** pelanggan tanpa pencarian. Dengan ratusan pelanggan, dropdown ini sulit dipakai oleh pengguna sasaran.

### Rendah

17. **estimates_screen.dart:1115 — rendah (teks).** Pesan galat berbunyi "Nominal harus berupa angka tanpa titik atau huruf", padahal kolom diisi otomatis dengan titik ribuan ("150.000") dan parser menerima titik. Pesan ini membingungkan.
18. **estimates_screen.dart:1225-1228 — rendah (teks).** Dialog persetujuan selalu menulis "Konversi ini memerlukan persetujuan…", padahal juga dipakai untuk **revisi** (baris 268).
19. **estimates_screen.dart:964 — rendah.** `jumlah: qtyMilli ~/ 1000` membuat 0,5 tercatat sebagai jumlah 0. Ini aman hanya bila layanan memakai `qtyMilli` (perlu dicek).
20. **estimates_screen.dart:373-378; orders_screen.dart:145-152 — rendah.** Bila pemuatan gagal, `snapshot.data == null` hanya menampilkan "Coba buka kembali halaman ini" tanpa isi galat dan tanpa tombol coba lagi. `_loadData` tidak memakai try/catch.
21. **purchase_screen.dart:44-61 — rendah.** `_load` tanpa try/catch. Bila salah satu panggilan layanan gagal, `_loading` tetap `true` dan layar berputar terus.
22. **purchase_screen.dart:905, 1019-1028 — rendah.** Supplier awal = `suppliers.first` walaupun supplier itu tidak aktif (baris 1023 sengaja tetap menampilkannya), padahal helper menulis "Hanya supplier aktif yang bisa dipilih".
23. **purchase_screen.dart:961 — rendah (UX).** Menambah barang yang sama dua kali menimpa baris lama (bukan menjumlah) tanpa pemberitahuan.
24. **purchase_screen.dart:481 & 488 — rendah (teks/UX).** Tombol konfirmasi berbunyi "Batalkan nota" (yang dibatalkan adalah pembelian), berdampingan dengan tombol "Batal". Alasan kosong membuat dialog tertutup tanpa pesan.
25. **purchase_screen.dart:1041-1042 — rendah.** Tanggal pembelian boleh di masa depan (lastDate 2100). Umur utang akan negatif dan masuk kelompok 0-30.
26. **receipt_settings_screen.dart:684-700 — perlu dicek.** Tagline dan telepon tidak memicu `_schedulePreview` dan baru disimpan ke DB saat Simpan. Bila `ReceiptService.sample` membaca tagline/telepon dari DB, pratinjau tidak menampilkan isian yang sedang diedit.
27. **receipt_settings_screen.dart:937-948 vs 177-181 — rendah (UX).** Label kosong ditandai merah "Isi label atau kembalikan ke teks awal", tetapi saat disimpan label kosong otomatis diganti teks bawaan. Tanda merah itu tidak mencegah apa pun dan membingungkan.
28. **receipt_settings_screen.dart:222-257 — rendah.** Beberapa `_refreshPreview` bisa berjalan bersamaan (debounce + pindah tab + tombol). Hasil yang selesai terakhir menang, jadi pratinjau bisa sesaat menampilkan versi lama.
29. **receipt_settings_screen.dart:293, 357, 434; orders_screen.dart:689; customers_screen.dart:82 — rendah.** `setState`/`context` dipakai setelah `await` (dialog konfirmasi / file picker) tanpa cek `mounted`. Risikonya kecil karena dialog bersifat modal, tetapi polanya tidak konsisten dengan bagian lain.
30. **receipt_settings_screen.dart:313-339 — rendah.** Cetak tes tidak memanggil `_template.validate()` (beda dengan pratinjau dan simpan), sehingga template yang tidak valid tetap dikirim ke printer.
31. **stock_screen.dart:647-652 — rendah (perlu dicek).** Harga modal/jual diisi ulang dengan `formatRupiahPlain` (bulat). Bila harga modal punya sen (misalnya hasil rata-rata pembelian), sekadar membuka lalu menyimpan formulir (misalnya hanya ganti kategori) membulatkan harga modal.
32. **stock_screen.dart:788 — rendah (teks).** Untuk barang yang sudah ada, kolom berlabel "Stok awal" padahal isinya stok saat ini dan perubahannya diterapkan sebagai selisih. Helper "Pilih 1 atau 2 bila barang dijual pecahan" (baris 830), padahal pilihannya 0–3. Mengganti desimal menjadi lebih kecil pada barang berstok pecahan menghasilkan "Jumlah stok tidak valid" tanpa penjelasan.
33. **stock_screen.dart:305 — rendah.** Angka opname tertahan ditulis dengan `toStringAsFixed` (titik desimal, gaya Inggris), tidak konsisten dengan `formatQuantity` (koma).
34. **stock_screen.dart:120-121, 147-148; customers_screen.dart:71-72 — rendah (UX).** Simpan barang, stok masuk, stok keluar, dan tambah pelanggan yang berhasil tidak menampilkan pesan apa pun. Pengguna tua bisa ragu lalu mengulang.
35. **store_settings_screen.dart:842-844 vs 256-269 — rendah (teks).** Subjudul menulis "Peran baru dimulai tanpa akses", padahal dialog menyalin akses dari peran sumber ("Salin akses dari").
36. **store_settings_screen.dart:373 — rendah.** "Kembalikan akses bawaan" langsung menghapus pengaturan khusus peran tanpa konfirmasi (meski baru berlaku setelah Simpan).
37. **orders_screen.dart:155 & 718 — perlu dicek.** `AppState.instance.operator?.role ?? 'owner'`: bila operator null, izin dihitung sebagai pemilik. Aman hanya bila layar ini tidak mungkin terbuka tanpa login.
38. **orders_screen.dart:571-580 — perlu dicek.** Karyawan dengan `sync_id` null menghasilkan item dropdown bernilai `''`, sama dengan "Tanpa mekanik". Dua item bernilai sama memicu assertion `DropdownButton`. Perlu dicek apakah `employees.sync_id` bisa null.
39. **customers_screen.dart:286, 339-347 — rendah (UX).** Bila fitur unit dimatikan, mengetuk pelanggan (satu-satunya aksi ketuk) hanya memunculkan pesan merah. Jalur duplikat "Pakai yang ada" (baris 75-89) juga berakhir dengan pesan merah yang sama.
40. **reports_screen.dart:190-196 — rendah (perlu dicek).** Untuk snapshot lama, bila `laba_part_cents` memang 0, fallback menghitung `part_cents - modal` (sebelum diskon?), sehingga labelnya "setelah diskon" bisa tidak tepat.
41. **reports_screen.dart:248-265 — rendah.** `_loadMore` tanpa try/catch. Bila gagal, `_loadingMore` tetap `true` dan tombol "Memuat..." macet.

### Yang dicek dan ternyata aman
- stock_screen.dart:101: `saveStockItem` menerapkan selisih (`before.jumlahMilli + (milli - stokAwalMilli)`), jadi formulir yang terbuka lama tidak menimpa penjualan yang terjadi sementara.
- purchase_screen.dart:625-631: `agingBySupplier` selalu mengisi nilai `int`, jadi cast `as int` aman. Umur dihitung dari `tanggal` nota pembelian, sesuai teks subjudul.
- estimates_screen.dart:473-481: `masa_berlaku` disimpan dari `DateTime.now()` lokal (tanpa `Z`), jadi tidak ada geser hari antara status dan label.
- Tombol ganda: dialog bersifat modal dan ditutup sebelum proses async dimulai, sehingga tidak ditemukan pengiriman ganda yang nyata. Order detail dan Aturan transaksi sudah memakai `_saving`/`_busy`.
