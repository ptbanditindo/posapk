# 08 — UI lainnya (layar pendukung, dialog, widget bersama)

Cakupan: `pusatkupos/lib/ui/` — `owner_viewer.dart`, `receipt_dialog.dart`,
`session_recovery.dart`, `startup_recovery.dart`, `upload_backup_dialog.dart`,
`error_messages.dart`, `theme.dart`, `widgets.dart`, seluruh `widgets/`, dan 17
layar di `screens/` (lihat tabel). Semua file dibaca baris per baris sampai baris
terakhir. Tidak ada kode yang diubah.

| File | Baris |
|---|---|
| owner_viewer.dart | 1506 |
| receipt_dialog.dart | 347 |
| session_recovery.dart | 184 |
| startup_recovery.dart | 429 |
| upload_backup_dialog.dart | 279 |
| error_messages.dart | 177 |
| theme.dart | 236 |
| widgets.dart | 255 |
| widgets/health_surface.dart | 462 |
| widgets/kategori_widgets.dart | 116 |
| widgets/store_switcher.dart | 52 |
| widgets/sync_status_banner.dart | 448 |
| widgets/unit_form_dialog.dart | 214 |
| screens/employees_screen.dart | 786 |
| screens/followup_screen.dart | 797 |
| screens/followup_settings_screen.dart | 425 |
| screens/opening_balance_screen.dart | 744 |
| screens/pajak_screen.dart | 713 |
| screens/archive_search_screen.dart | 690 |
| screens/printer_settings_screen.dart | 665 |
| screens/escrow_screen.dart | 530 |
| screens/supplier_screen.dart | 473 |
| screens/sync_conflicts_screen.dart | 474 |
| screens/bengkel_profile_screen.dart | 362 |
| screens/jasa_screen.dart | 381 |
| screens/stores_screen.dart | 275 |
| screens/store_features_screen.dart | 315 |
| screens/store_setup_screen.dart | 205 |
| screens/dashboard_screen.dart | 264 |
| screens/diagnostics_screen.dart | 305 |
| **Total** | **13109** |

Catatan penting tentang navigasi: layar menu utama (Dashboard=0, Kasir=1,
Riwayat=2, Pelanggan=3, Stok=4, Order=5, Jasa=6, Laporan=7, Supplier=8,
Follow up=9, Karyawan=10, Pengaturan=11, Premium=12) dipasang di `IndexedStack`
(`home_shell.dart:481`) dan **tetap hidup** setelah dibuka pertama kali. Artinya
`initState` hanya jalan sekali; layar yang tidak punya tombol muat ulang dan tidak
mendengarkan `AppState` bisa menampilkan data basi.

---

## 1. Ringkasan tujuan tiap file dan apa yang dilihat pengguna

### File di `lib/ui/`

**owner_viewer.dart — "Ringkasan toko" (mode pemilik hanya baca)**
Shell untuk perangkat pemilik yang hanya membaca (bukan perangkat kasir). Memuat
"ringkasan pemilik" bertanda tangan Ed25519 (disimpan di setting
`owner.summary.signed`), memverifikasi tanda tangan dengan
`serverLicensePublicKey`, lalu mendaftarkan perangkat sebagai *viewer* ke relay dan
menarik salinan toko. Pengguna melihat AppBar "Ringkasan toko · hanya baca" dengan
tombol kunci layar dan keluar, lalu 6 tab:
- Ringkasan: omzet hari ini, jumlah nota, piutang, stok menipis, nota terbaru.
- Riwayat: cari nota (maks. 200), ketuk untuk detail (jasa/part/diskon/retur/total/dibayar/sisa).
- Laporan: hari ini & semua data (2000–2100), jumlah pelanggan/barang.
- Data dan cadangan: status salinan (terhubung, kunci toko, cursor, pending, gagal), tombol "Perbarui salinan", "Muat salinan", "Perlu diputuskan (n)".
- Akses: kelola akun karyawan lewat `OwnerApi` (tambah/ubah, izin, toko), buat kode undangan perangkat, cabut perangkat, daftar undangan.
- Pengaturan: info lisensi dari ringkasan, email Google, "Hubungkan perangkat", "Impor ringkasan pemilik".
Bila ringkasan belum ada → layar tunggu dengan tombol "Muat salinan toko".

**receipt_dialog.dart — pratinjau & cetak struk**
`showReceiptPreview` membuka dialog struk: pilihan lebar 58 mm/80 mm (32/48
kolom), teks struk monospace + logo, status antrean cetak terakhir, tombol Tutup,
WhatsApp (bila fitur aktif dan nomor HP ada; nomor dinormalisasi ke 62…), dan
Cetak/Cetak ulang. `printReceiptFor` mencetak langsung tanpa dialog.

**session_recovery.dart — "Sesi pemilik tidak ditemukan"**
Muncul saat sesi hilang tapi PIN masih ada. Pengguna memasukkan kode pemulihan
pemilik → bila cocok, buat PIN baru → masuk HomeShell. Ada tombol "Masuk sebagai
karyawan" (buka onboarding).

**startup_recovery.dart — "Aplikasi gagal dibuka"**
Root aplikasi pengganti saat boot gagal. Menampilkan diagnosis, versi skema, pesan
error mentah, dan 4 tombol: Coba buka ulang, Pulihkan dari cadangan (pilih arsip →
kata sandi cadangan → PIN pemilik → boot dengan karantina → restore), Ekspor berkas
data (.db mentah), Buka mode aman (karantina DB lama, mulai kosong).

**upload_backup_dialog.dart — "Periksa kelengkapan cadangan"**
Dialog yang memastikan semua perangkat toko sudah sinkron sebelum unggah snapshot
ke server. Menampilkan "x dari y perangkat sudah sinkron", daftar perangkat dan
status, tombol Periksa lagi / Unggah cadangan (aktif hanya bila lengkap & tidak
basi).

**error_messages.dart — penerjemah error**
`describeError`/`friendlyError` mengubah exception (relay, protokol, escrow,
database terkunci, kunci/dekripsi, token/sesi, penyimpanan penuh, kode HTTP) menjadi
kalimat + langkah. Tidak tampil sendiri; dipakai layar lain.

**theme.dart** — tema Material 3 (seed #155E75), tombol min. tinggi 48, input
bulat, snackbar mengambang, tema gelap/terang.

**widgets.dart** — komponen bersama: `SectionCard` (judul+trailing pindah ke bawah
bila sempit), `StatCard`, `MoneyText`, `EmptyState`, `showSnack`, `confirmAction`,
`unitTypeLabel`.

### `lib/ui/widgets/`

- **health_surface.dart** — `loadHealthSnapshot` mengumpulkan status cadangan
  lokal, sinkron, arsip, antrean cetak. `OperationalHealthStrip` (strip satu baris
  di beranda, refresh 5 menit, merah bila bermasalah) dan `HealthDialog`
  ("Status perangkat", 4 bagian, tombol Periksa lagi).
- **kategori_widgets.dart** — chip filter kategori (`KategoriFilterChips`, hanya
  tampil bila ≥2 kategori) dan `KategoriDropdown` untuk formulir jasa/barang.
- **store_switcher.dart** — dialog "Pilih toko aktif".
- **sync_status_banner.dart** — `SyncHealthBanner` (banner merah bila >24 jam tanpa
  sinkron sukses), `SyncStatusStrip` (strip status sinkron + tombol "Sinkron",
  refresh tiap 1 menit; varian merah untuk perangkat dicabut / perlu update), dan
  `BackupStatusFooter` (teks cadangan lokal terakhir, untuk akun gratis).
- **unit_form_dialog.dart** — dialog "Unit baru" (jenis unit sesuai jenis bengkel +
  "Lainnya (tulis sendiri)", nopol, jenis kendaraan, tahun, komponen, keterangan).

### `lib/ui/screens/`

- **employees_screen.dart** — menu Karyawan (premium). Tab Karyawan (daftar + "Atur
  imbalan"), Komisi dan gaji (ringkasan siklus, bonus, Bayar gaji, riwayat gaji),
  Hutang (daftar + tambah hutang). Dialog kompensasi: jenis imbalan, gaji, mode
  komisi (persen/nominal), komisi barang/jasa, periode, tanggal/hari gaji, rekening.
- **followup_screen.dart** — menu Follow up. Kartu kuota, statistik (hari ini,
  terlambat, arsip), filter, daftar pengingat; tombol WA (pakai 1 kredit kuota),
  Detail (riwayat), ubah Status (janji bayar, akan datang, arsip, dll.).
- **followup_settings_screen.dart** — "Pengaturan pengingat": saklar aktif, jam
  mulai/selesai, batas pesan, interval tiap jenis pengingat, validasi angka.
- **opening_balance_screen.dart** — "Saldo awal toko": sekali per toko; tambah
  baris stok awal / utang supplier / piutang pelanggan, simpan; setelah aktif bisa
  koreksi (void) dan bayar utang / tagih piutang awal.
- **pajak_screen.dart** — "PPN" (khusus pemilik): rekap PPN per bulan, rincian
  tarif, catat/batal pembayaran PPN, ekspor CSV, salin, cetak.
- **archive_search_screen.dart** — "Cari arsip di server": cari nota lama (token
  HMAC), buka (dekripsi lokal), lihat struk, retur barang dari arsip, ekspor semua
  arsip.
- **printer_settings_screen.dart** — "Printer": daftar printer (maks. `maxPrinters`),
  hubungkan/putus/jadikan utama/uji cetak/ubah/hapus; dialog tambah/ubah dengan
  cari perangkat Bluetooth/USB/jaringan.
- **escrow_screen.dart** — "Cadangan kunci pemulihan": buat frasa 12 kata + 3 share
  admin, verifikasi, pulihkan, unggah/unduh Google Drive, ekspor/impor berkas.
- **supplier_screen.dart** — menu Supplier (premium + saklar fitur): daftar
  supplier, tab "Tindak lanjut reseller" (barang menipis per supplier), tab
  "Pembelian & Utang" (`PurchaseDebtTab`, file lain).
- **sync_conflicts_screen.dart** — "Data yang perlu diputuskan": ringkasan antrean,
  kartu tiap konflik (alasan, entitas, status, rincian), tombol Coba lagi / Selesaikan
  dengan pemilik / Abaikan.
- **bengkel_profile_screen.dart** — "Jenis bengkel": centang jenis layanan, simpan;
  `JasaPresetDialog` untuk memasukkan contoh jasa + tarif ke daftar tarif.
- **jasa_screen.dart** — menu Jasa: daftar tarif jasa dengan filter kategori, tambah
  /ubah jasa (nama, kategori, tarif, modal khusus pemilik, interval servis).
- **stores_screen.dart** — "Daftar toko": ganti toko aktif, tambah toko (premium +
  Google) dengan fitur opsional.
- **store_features_screen.dart** — "Modul dan fitur toko": saklar fitur opsional
  (butuh PIN pemilik), peringatan induk mati, riwayat perubahan.
- **store_setup_screen.dart** — "Siapkan bengkel Anda" (sekali jalan untuk pemilik):
  nama, alamat, jenis bengkel, tawaran isi contoh jasa; "Nanti saja".
- **dashboard_screen.dart** — beranda "Ringkasan": 6–7 kartu angka hari ini,
  pintasan, 8 nota terbaru.
- **diagnostics_screen.dart** — "Diagnostik perangkat": integritas, ukuran berkas,
  antrean sinkron, konflik, selisih stok/kas; salin/ekspor laporan.

---

## 2. Alur layar dan layanan data per aksi

### owner_viewer.dart
- Buka layar → `_bootstrap`: `SessionService.load`, `SecureStore.read(owner.enroll_token)`,
  `SyncService.relayDeviceToken`, `AppDatabase.getSetting(owner.summary.signed)` →
  `_parseSummary` (verifikasi Ed25519, cek owner sama, `runViewerSyncWrite(_seedOwner)` →
  `LicenseService.installRemoteOwner/installToken`) atau `_loadLocal`; lalu
  `_connectViewer(silent)` dan `_refreshConnectionState` (`DeviceService.currentDevice`,
  `SyncService.relayDeviceId/existingStoreKey/relayDeviceToken`).
- "Muat salinan toko"/"Hubungkan perangkat" → `SyncService.configure` → bila belum
  terdaftar `registerRelayDevice(viewer: true)` else `refreshStoreKey` → bila kunci ada
  `bootstrapNow` → `_loadLocal` → `_refreshAccess`.
- `_loadLocal` → `listRecords(limit 200)`, `dashboard`, `listStock`, `listCustomers`,
  `reportSummary(2000..2100)`, `reportSummary(today,today)`, `SyncService.status`.
- "Perbarui salinan" → `SyncService.syncNow` + `status` + `_loadLocal`.
- "Muat salinan" → `SyncService.bootstrapNow`.
- Tab Akses (indeks 4) → listener tab memanggil `_refreshAccess` → `OwnerApi.accounts/devices/invites`.
- "Tambah akun"/ubah → `StoreSettingsService.ensure` → dialog → `OwnerApi.saveAccount`.
- Ikon QR → `OwnerApi.createInvite` → dialog kode (salin ke clipboard).
- "Cabut" → konfirmasi → `OwnerApi.revokeDevice`.
- "Impor ringkasan pemilik" → `FilePicker.pickFile(json)` → `readSummaryFile` → `_parseSummary(persist: true)`.
- Keluar → konfirmasi → `signOutToOnboarding`. Kunci → `lockNow`.
- Ketuk nota → `AppDatabase.recordDetail`.

### receipt_dialog.dart
- Buka → `PrinterStore.primary`, `PrintQueueService.latest` → `ReceiptService.build(width)`.
- Ganti 58/80 mm → `ReceiptService.build` ulang.
- WhatsApp → `launchUrl(wa.me/62…?text=)` (teks dipotong 3500 karakter).
- Cetak → `PrintQueueService.printReceipt(document, width)` → `latest`.
- `printReceiptFor` → `PrinterStore.primary` → `PrintQueueService.printReceipt`.

### session_recovery.dart
- Pulihkan → `LicenseService.verifyRecoveryCode` → `ownerId` → `isPremium` → push
  `PinSetupPage` → `PinService.setup` → `SessionService.save` → `AppState.load/refreshPinState/setOperator` → `HomeShell`.
- Masuk sebagai karyawan → `AppDatabase.useMainDatabase` → push `OnboardingFlow`.

### startup_recovery.dart
- Coba buka ulang → `StartupService.boot()` → `runApp(PusatkuApp)` bila sukses.
- Mode aman → konfirmasi → `boot(quarantine: true)`.
- Pulihkan cadangan → `BackupService.pickBackupArchive` → `needsPassphrase` → dialog
  kata sandi → (PIN secure store? → verifikasi PIN) → `boot(quarantine: true)` → (PIN
  lama di DB? verifikasi) → `BackupService.restoreBackup` → `AppState.load` → `runApp`.
- Ekspor berkas data → (boot bila DB tertutup) → `backup_platform.readFile` → `FilePicker.saveFile`.

### upload_backup_dialog.dart
- Buka → `SyncService.startUploadCheck`. Periksa lagi → `refreshUploadCheck(id)`; bila
  `stale` → `syncNow` + `startUploadCheck`. Unggah → `uploadSnapshot(roundId)` → tutup `true`.

### widgets/
- health_surface: `LicenseService.isPremium`, `BackupService.status`, `SyncService.status/outboxSummary`, `ArchiveService.status`, `PrintQueueService.pendingCount/failedCount`.
- sync_status_banner: `LicenseService.isPremium`, `SyncService.status/outboxSummary/syncNow`; tombol perangkat dicabut → `resetDeviceSession` (owner) atau `signOutSession` → `EntryGate`. Footer → `BackupService.lastLocalAt`.
- unit_form_dialog / store_switcher / kategori: tanpa layanan data (hanya mengembalikan nilai).

### screens/
- **employees**: muat → `LicenseService.isPremium`, `EmployeeService.listEmployees`, lalu `payrollSummary/listDebts/listSalaryPayments`. Atur imbalan → `EmployeeService.updateCompensation`. Bayar gaji → `confirmAction` → `EmployeeService.paySalary` (+`SyncService.enqueueSalary`). Tambah hutang → `EmployeeService.addDebt` (+`enqueueDebt`).
- **followup**: muat → (`syncItems` bila tarik/ikon sync) `loadSettings`, `quotaStatus`, `listItems` aktif & arsip. WA → `confirmAction` → `FollowupService.followUp` → dialog pesan → salin/`launchUrl`. Status → (alasan/tanggal) → `FollowupService.changeStatus`. Detail → `FollowupService.events`.
- **followup_settings**: muat → `FollowupService.loadSettings`; simpan → validasi → `saveSettings`.
- **opening_balance**: muat → `OpeningBalanceService.active/summary/openPayables/openReceivables`, `AppDatabase.listStock/listCustomers`, `SupplierService.listSuppliers`. Simpan → `OpeningBalanceService.post`. Koreksi → `voidActive`. Bayar/tagih → `payPayable`/`collectReceivable` (semua + `enqueueOpeningBalance`).
- **pajak**: muat → `PajakReportService.rekap/listPayments`. Ekspor → `exportCsv`. Salin → `rekapCsv`. Cetak → `PrinterStore.primary` + `PrinterService.printText`. Catat → `PajakPaymentService.createPayment`. Batalkan → `voidPayment`.
- **archive_search**: Cari → `ArchiveService.search`; buka → `ArchiveService.open`; ekspor → `exportArchive` + `FilePicker.saveFile`; retur → `ArchiveReturnService.returnableLines` → `create` (+`enqueueArchiveReturn`, `enqueueStockMovement`).
- **printer_settings**: `PrinterStore.load/saveAll`; `PrinterManager.connect/disconnect/forget/discover`; `PrinterService.testPrint`.
- **escrow**: `EscrowService.isVerified/createdAt/hasLocalBundle/driveFileId/pendingPhraseOnce/pendingSharesOnce`; aksi `create`, `verifyPhrase`, `verifyShares`, `restoreWithPhrase`, `restoreWithShares`, `uploadToDrive`, `downloadFromDrive`, `exportBundleText`, `importBundleText`.
- **supplier**: `LicenseService.isPremium`, `FeatureFlagsService.load`, `SupplierService.listSuppliers/lowStockItems/saveSupplier/deleteSupplier/setFollowupStatus`.
- **sync_conflicts**: `SyncService.conflicts/status/retryConflict/ignoreConflict/syncNow`.
- **bengkel_profile**: `StoreSettingsService.ensure/save`; contoh jasa → `AppDatabase.listCatalog` → `saveCatalog` per baris.
- **jasa**: `AppDatabase.listCatalog`, `StoreSettingsService.read`, `saveCatalog`; dengar `AppState`.
- **stores**: `StoreService.listStores/switchStore/createStore`, `LicenseService.status`, `AppState.reloadStore`.
- **store_features**: `FeatureFlagsService.load/history/setEnabled`, `PinService.verifyDetailed`, `AppState.reloadStore`.
- **store_setup**: `AppState.saveStoreInfo`, `StoreSettingsService.ensure/save`, `AppDatabase.setSetting(toko.persiapan_selesai)`, `JasaPresetDialog`.
- **dashboard**: `AppDatabase.dashboard` (dengar `AppState`); kartu → `onNavigate(indeks)`.
- **diagnostics**: `DiagnosticsService.collect/exportToFile`.

---

## 3. Dugaan bug / cacat logika / masalah UX

Hanya temuan yang dicek langsung di kode. "Perlu dicek" = butuh konfirmasi
tambahan (layanan di file lain atau perilaku runtime).

### Tingkat TINGGI

**T1. Komisi mode "Nominal tetap" tersimpan 100× lebih kecil** —
`screens/employees_screen.dart:604-605, 627-628, 691` + `data/app_database.dart:3240-3242`,
`data/employee_service.dart:513-515`.
- Skenario: pemilik memilih Mode komisi "Nominal tetap", mengetik komisi jasa
  `10000` (sesuai hint "Contoh: 10000"). UI menyimpan `int.tryParse` apa adanya
  (10000, tanpa ×100). Saat nota dibuat, `nominal = barangNilai/jasaNilai` langsung
  dimasukkan ke `service_record_commissions.nominal`, yang di seluruh aplikasi adalah
  **sen** (ditampilkan via `formatRupiah(summary.commissionCents)`). Hasil: mekanik
  dapat Rp 100, bukan Rp 10.000.
- Bukti: mode PERSEN memakai `(shareJasa * jasaNilai) ~/ 100` dengan `shareJasa`
  dalam sen (konsisten), sedangkan NOMINAL menambah nilai mentah ke total sen.
  Dialog juga menampilkan nilai mentah sebagai awal (L567/L570), tidak memakai
  `formatRupiahPlain`.

**T2. Bayar gaji bisa ke karyawan yang berbeda dari yang ditampilkan** —
`screens/employees_screen.dart:329-331, 95, 113-117, 142, 344-363`.
- Skenario: tab "Komisi dan gaji" sedang menampilkan Andi. Pengguna pindah ke tab
  "Karyawan", menekan "Atur imbalan" di baris Budi (`_selected` = Budi), lalu Batal
  (atau penyimpanan gagal). `_loadSelected` tidak dipanggil, jadi `_summary`,
  `_debts`, `_salaryPayments` masih milik Andi. Kembali ke tab gaji: dropdown
  (dibangun ulang dengan `initialValue: _selected`) menunjukkan Budi, angka milik
  Andi. Tekan "Bayar gaji": dialog berkata "Bayar imbalan siklus ini untuk **Andi**?"
  (`_summary?.nama`), tetapi `paySalary(selected)` membayar **Budi**.
- Bukti: L95 `if (result == null) return;` tanpa reload; L142 memakai
  `_summary?.nama`; L149 memakai `selected = _selected`.

**T3. Retur dari arsip: semua baris terisi penuh secara bawaan** —
`screens/archive_search_screen.dart:472-477, 500-519, 566-568`.
- Skenario: pelanggan mengembalikan 1 dari 5 barang. Petugas membuka "Retur
  barang", mengisi jumlah di satu baris dan alasan, lalu Simpan. Karena setiap
  kolom jumlah sudah diisi `sisa_milli` (sisa penuh), baris lain yang tidak
  dikosongkan ikut diretur penuh — termasuk baris jasa — dan uang dikembalikan
  sebesar itu. Instruksi "Kosongkan baris yang tidak diretur" mudah terlewat oleh
  pengguna tua.
- Bukti: L472-477 `TextEditingController(text: formatQuantity(sisa_milli, 3))`; L503
  hanya melewati baris yang **kosong**; tidak ada konfirmasi ringkasan sebelum `create`.

### Tingkat SEDANG

**S1. Printer baru/ubahan yang dijadikan "utama" diam-diam diabaikan** —
`screens/printer_settings_screen.dart:46-53, 631-638` + `printer/printer_config.dart:420, 432`.
- Skenario: sudah ada Printer A (utama). Tambah Printer B dan nyalakan "Jadikan
  printer utama". `_addOrEdit` hanya menambahkan B ke akhir daftar tanpa mematikan
  `utama` di A; `saveAll` menormalkan dengan `utama: printer.utama && !primarySeen`,
  sehingga A (lebih dulu) menang. Struk tetap keluar di A, tanpa pesan apa pun.
  Hal sama saat mengubah printer kedua menjadi utama lewat dialog "Ubah".
- Bukti: hanya `_makePrimary` (L66-71) yang mematikan `utama` printer lain.

**S2. Data karyawan dan supplier tidak dimuat ulang** —
`screens/employees_screen.dart:31-35`, `screens/supplier_screen.dart:27-31`, `home_shell.dart:481` (IndexedStack).
- Skenario: pemilik membuka menu Karyawan (kosong), lalu membuat akun karyawan di
  menu Premium, kembali ke Karyawan — tetap "Belum ada karyawan". Tidak ada tombol
  muat ulang / tarik-untuk-refresh, dan layar tidak mendengar `AppState`. Hal sama
  untuk data dari sinkronisasi perangkat lain dan untuk Supplier (mis. stok baru
  menipis).
- Bukti: `_load` hanya dipanggil di `initState` dan setelah aksi; layar disimpan
  di `IndexedStack`.

**S3. Ganti bulan PPN cepat-cepat bisa menampilkan rekap bulan lain** —
`screens/pajak_screen.dart:37-59, 61-66`.
- Skenario: tekan "Bulan berikutnya" dua kali cepat. Dua `_load` berjalan paralel;
  bila hasil bulan pertama datang belakangan, `setState` menimpa dengan rekap bulan
  pertama sementara label menunjukkan bulan kedua. Tombol "Catat pembayaran" lalu
  memakai `_masa` (bulan kedua) dengan `sisa` dari rekap bulan pertama.
- Bukti: `_load` tidak mencocokkan `_masa` saat hasil tiba (bandingkan dengan
  pola `_selected != selected` di employees L66). Tombol panah tidak dinonaktifkan
  saat `_loading`.

**S4. Mode ringkasan pemilik bisa buntu bila ringkasan tersimpan gagal diverifikasi** —
`owner_viewer.dart:111-119, 255-260, 841-842, 857-884, 1437-1440`.
- Skenario: ringkasan tersimpan (`owner.summary.signed`) gagal verifikasi (mis. kunci
  server berganti, atau `serverLicensePublicKey` kosong). `_summary` tetap null →
  layar tunggu menampilkan error dan tombol "Muat salinan toko" yang hanya memanggil
  `_connectViewer` → snackbar "Ringkasan pemilik belum tersedia." Tombol "Impor
  ringkasan pemilik" hanya ada di tab Pengaturan yang **tidak tampil** saat
  `_summary == null`. Satu-satunya jalan keluar adalah Keluar.
- Bukti: L826 TabBar dan L843 TabBarView hanya dibuat bila `summary != null`.

**S5. Dialog "Simpan akun" (mode ringkasan) tanpa pengaman tombol ganda dan pesan password salah** —
`owner_viewer.dart:602-636, 623-625, 605`.
- Tombol tidak dinonaktifkan selama `api.saveAccount` berjalan → tekan dua kali bisa
  mengirim dua permintaan (untuk akun baru: potensi akun ganda / error "username
  sudah dipakai" — perlu dicek di server).
- Bila `_api == null` (L605) tombol tidak melakukan apa pun tanpa pesan.
- Saat **mengubah** password akun lama, snackbar tetap berbunyi "Password awal:
  … Catat sekarang." (L624), dan password ditampilkan dalam teks biasa.
- Controller dibuang (L642-644) segera setelah `showDialog` selesai; dialog masih
  beranimasi tutup → risiko "TextEditingController used after being disposed"
  (perlu dicek di runtime; pola yang sama ada di banyak dialog lain di folder ini).

**S6. Banner "Data belum terkirim ke server" muncul walau tidak ada data menunggu** —
`widgets/sync_status_banner.dart:68-84, 109-116, 132-133`.
- Skenario: toko tutup 2 hari, tidak ada transaksi. `lastSuccess` > 24 jam →
  `stale = true` meski `outstanding = 0`. Banner merah berjudul "Data belum terkirim
  ke server" dengan isi "Tidak ada data baru yang menunggu dikirim." — kontradiktif
  dan menakutkan bagi pengguna awam.
- Bukti: `stale` hanya bergantung pada `anchor` (L76-78), bukan pada `outstanding`.

**S7. Saldo awal: input salah dibuang diam-diam** —
`screens/opening_balance_screen.dart:75, 137-141, 246-250, 323-325`.
- "Stok awal" tidak berbuat apa-apa bila belum ada barang (L75 `return` tanpa pesan).
- Jumlah stok tidak valid/0 → dialog tertutup tanpa pesan (L141).
- Nominal utang/piutang tidak valid → hilang tanpa pesan (L250).
- Tanggal jatuh tempo ditulis `31-12-2026` (bukan `2026-12-31`) → `DateTime.tryParse`
  null → baris tetap ditambah **tanpa** jatuh tempo, tanpa peringatan (L247, L258).
- Pembayaran/penagihan nominal tidak valid → tanpa pesan (L325).
- "Simpan saldo awal" (L702) langsung memposting tanpa konfirmasi padahal kartu atas
  menyebut "Sekali per toko".

**S8. Hapus supplier tanpa penanganan error** — `screens/supplier_screen.dart:96-103`.
- `deleteSupplier` tidak dibungkus try/catch. Bila layanan menolak (mis. supplier
  masih punya pembelian/utang — perlu dicek di `SupplierService`), exception tidak
  tertangkap, pengguna tidak mendapat pesan, daftar tidak dimuat ulang.

**S9. Pulihkan dari cadangan: `_busy` bisa macet & karantina tanpa konfirmasi** —
`startup_recovery.dart:96-133`.
- `restoreBackup` (L116) dan `boot` (L99) tidak dalam try/catch; bila melempar,
  `_busy` tetap `true` → semua tombol nonaktif selamanya (perlu dicek apakah
  `restoreBackup` bisa melempar; `_retry` L36 dan `_openSafeMode` L72 sama).
- `boot(quarantine: true)` dijalankan saat pulihkan tanpa dialog konfirmasi seperti
  di "Mode aman", dan **sebelum** verifikasi PIN gaya lama (L108). Bila PIN lama
  tersimpan di DB yang dikarantina, `isConfigured()` di DB baru kemungkinan `false`
  sehingga verifikasi pemilik terlewati (perlu dicek di `PinService`).
- Kata sandi cadangan wajib tapi dikosongkan → dialog tertutup diam-diam (L178).

**S10. Kompensasi: tidak ada validasi rentang di UI, desimal persen ditolak** —
`screens/employees_screen.dart:602-620, 723, 733`.
- Tanggal 45, hari 9, persen 150 lolos dari dialog lalu ditolak layanan dengan
  pesan teknis `Gagal menyimpan: Invalid argument(s): ...` (lihat
  `employee_service.dart:103-110`), dan semua isian dialog hilang.
- Persen "2,5" tidak bisa (int.tryParse) → pesan "Isi … dengan angka" membingungkan.

**S11. Inisial nama kosong membuat layar Karyawan crash** — `screens/employees_screen.dart:311-315`.
- `'${employee['nama'] ?? '?'}'.substring(0, 1)` — bila `nama` string kosong (bukan
  null), `substring(0,1)` melempar RangeError → layar merah/abu. Perlu dicek apakah
  `nama` bisa kosong (akun dibuat dari OwnerApi tanpa nama lengkap mungkin bisa).

### Tingkat RENDAH

- **R1** `owner_viewer.dart:93-95` — listener `TabController` terpanggil beberapa kali
  per perpindahan tab (saat animasi dan selesai) → `_refreshAccess` (3 panggilan API)
  bisa dobel.
- **R2** `owner_viewer.dart:995` — setiap ketikan di pencarian Riwayat menjalankan
  `_loadLocal` penuh (records, dashboard, stok, pelanggan, 2 laporan, status sync);
  hasil bisa datang tidak berurutan sehingga daftar tidak sesuai teks terakhir.
- **R3** `owner_viewer.dart:151, 269` — `setState` sebelum cek `mounted` setelah
  `await FilePicker`/rangkaian await di `_bootstrap` (rendah; biasanya masih mounted).
- **R4** `owner_viewer.dart:1111-1117` — "Uang diterima" dan "Sudah dibayar"
  berdampingan tanpa penjelasan beda (kas hari ini vs pembayaran nota hari ini);
  `L1130` diskon tanpa tanda minus sementara retur bertanda minus; `L1298, 1335`
  menampilkan `store_id` dan ID perangkat mentah.
- **R5** `owner_viewer.dart:1184` — `status?['failed'] as int?` akan melempar bila
  nilainya `num` non-int (perlu dicek tipe dari `SyncService.status`).
- **R6** `receipt_dialog.dart:26-40` — `printReceiptFor` tanpa try/catch; bila
  `printReceipt` melempar, error tak tertangani (perlu dicek apakah service selalu
  mengembalikan `result`).
- **R7** `session_recovery.dart:45-56` — `setState` setelah `await` tanpa cek
  `mounted` (dilindungi sebagian oleh `finally`).
- **R8** `startup_recovery.dart:253-287` — "Ekspor berkas data" tidak menyetel
  `_busy`; bila DB tertutup ia memanggil `boot()` dan mengabaikan hasilnya. Dapat
  ditekan berulang.
- **R9** `error_messages.dart:53` — kata kunci `'kunci'` terlalu umum: pesan apa pun
  berisi "kunci" (mis. "kunci layar") diberi saran "Minta pemilik mengirim ulang kunci
  toko…".
- **R10** `widgets/health_surface.dart:71-82` — "Cadangan belum ada" (belum pernah
  backup sama sekali) tidak dianggap masalah (strip tidak merah); `hasProblem` juga
  hanya mengenali status `'error'`, bukan `'failed'`, padahal label menerjemahkan
  keduanya sebagai "gagal" (L19-21).
- **R11** `widgets/unit_form_dialog.dart:139-146, 203` — label "Nomor polisi" untuk
  kendaraan tampak wajib tapi tidak divalidasi; tahun "20x0" atau huruf diubah jadi
  null tanpa pesan; tahun tidak dibatasi rentangnya.
- **R12** `screens/followup_screen.dart:780-781` — kartu arsip berbunyi "Diarsipkan
  <tanggal>" tetapi tanggal yang dipakai adalah `jatuhTempo`, bukan tanggal arsip.
- **R13** `screens/followup_screen.dart:212` — status "Sudah bayar" untuk piutang hanya
  menutup pengingat; perlu dicek apakah pengguna paham bahwa pembayaran nota tidak
  tercatat (konstanta di `followup_service.dart:46,58,72` tidak menyentuh pembayaran).
- **R14** `screens/followup_screen.dart:104-116` — tombol WA tidak dikunci selama
  `followUp` berjalan; dua tekanan cepat (dialog konfirmasi dua kali) dapat memakai 2
  kredit kuota. Pesan error mentah `'$error'` (L115, L276).
- **R15** `screens/followup_settings_screen.dart:279` — saat memuat, yang tampil hanya
  spinner tanpa `Scaffold`/AppBar (tidak ada tombol kembali di layar); `_load` (L62)
  tanpa try/catch → spinner abadi bila gagal; jam mulai > jam selesai tidak dicek.
- **R16** `screens/opening_balance_screen.dart:146` & `screens/jasa_screen.dart:351` —
  pesan "harus berupa angka **tanpa titik**" keliru: `parseRupiahToCents` menerima
  titik ribuan, dan kolom modal bahkan diisi awal dengan titik (`formatRupiahPlain`).
- **R17** `screens/opening_balance_screen.dart:490, 501` — "Stok" menjumlah kuantitas
  semua barang berbeda satuan menjadi satu angka; satuan ditulis "unit" bukan satuan
  barang; `posted_at` ISO mentah (L487).
- **R18** `screens/pajak_screen.dart:108-156` — "Cetak rekap" tidak menyetel `_busy`;
  tekan dua kali → dua cetakan.
- **R19** `screens/archive_search_screen.dart:105-123` — dialog loading dibuka tanpa
  `PopScope`; tombol Back Android bisa menutupnya, lalu `Navigator.pop(context)` di
  L116/L120 menutup **layar arsip** itu sendiri (perlu dicek perilaku back pada dialog
  `barrierDismissible: false`). Tanggal "dari" > "sampai" tidak dicek; status
  "VOID/LUNAS/KREDIT" mentah (L338-340).
- **R20** `screens/escrow_screen.dart:59-60, 370` — teks "Hanya ditampilkan sekali"
  tidak sesuai: `pendingPhraseOnce` hanya membaca (tidak menghapus,
  `escrow_service.dart:92-93`), frasa tampil di setiap kunjungan sampai diverifikasi.
  "Pulihkan dengan frasa" tidak mengecek isian kosong (L192).
- **R21** `screens/sync_conflicts_screen.dart:74-78, 304, 368` — label "(×1000)" dan
  `last_error` teknis ditampilkan ke pengguna; `_load` (L183) tanpa try/catch.
  Hanya ada Coba lagi/Abaikan; tidak ada pilihan "pakai data ini" meski judul layar
  "perlu diputuskan".
- **R22** `screens/supplier_screen.dart:169` — tab bernama "Tindak lanjut reseller"
  padahal isinya pemesanan ulang ke supplier (istilah membingungkan).
- **R23** `screens/jasa_screen.dart:29, 77-78` — `touch()` memicu listener `_load`,
  lalu `_load()` dipanggil lagi → dua query; setiap notifikasi `AppState` menampilkan
  spinner penuh dan daftar melompat ke atas. Tidak ada aksi hapus/nonaktifkan jasa.
- **R24** `screens/store_features_screen.dart:142-147` vs `startup_recovery.dart:237-239`
  — PIN lama yang lemah diterima untuk restore tetapi ditolak untuk ubah fitur
  (inkonsisten). Saklar fitur non-opsional tetap bisa diketuk (minta PIN lalu gagal —
  perlu dicek `setEnabled`).
- **R25** `screens/dashboard_screen.dart:229, 246` — nama pelanggan kosong menghasilkan
  judul kosong; status bayar mentah `VOID/LUNAS/KREDIT` (owner_viewer sudah memakai
  label "Lunas/Belum lunas").
- **R26** `screens/diagnostics_screen.dart:211-212, 255, 277` — kode alasan/status
  mentah dan nilai milli ("unit terkecil") ditampilkan apa adanya.
- **R27** `screens/stores_screen.dart:184-195` — nama toko kosong tidak dicegah di UI
  (bergantung validasi `createStore`, perlu dicek).
- **R28** Pola umum: banyak `_load()` di `initState` tanpa try/catch
  (employees L43, opening_balance L51, supplier L33, followup_settings L62,
  store_features L30, sync_conflicts L183, printer_settings L28, escrow L54,
  bengkel_profile L33) → bila satu query gagal, spinner berputar terus tanpa pesan.
- **R29** Pola umum UX untuk pengguna tua: banyak pesan error memakai `'$error'`
  mentah (mis. `Gagal menyimpan: Invalid argument(s): …`) alih-alih `friendlyError`;
  tema (`theme.dart`) tidak memperbesar ukuran huruf dasar — label kecil
  (`fontSize: 11–12`) dipakai di status cetak, strip sinkron, dan catatan.
