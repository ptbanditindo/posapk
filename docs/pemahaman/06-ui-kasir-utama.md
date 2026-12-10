# 06 - UI kasir utama (pintu masuk, PIN, navigasi, Kasir, Riwayat, Pengaturan, Premium)

Cakupan: 8 file di `pusatkupos/lib/ui/`. Semua baris dibaca berurutan sampai akhir.

| File | Baris |
|---|---|
| `screens/pos_screen.dart` | 2566 |
| `screens/history_screen.dart` | 2001 |
| `screens/premium_screen.dart` | 1854 |
| `screens/settings_screen.dart` | 1472 |
| `onboarding.dart` | 1179 |
| `home_shell.dart` | 688 |
| `entry_gate.dart` | 424 |
| `pin_gate.dart` | 400 |

Catatan ini hanya membaca kode UI. Perilaku layanan data (`AppDatabase`, `SyncService`, dan sebagainya) hanya dicek sebagian bila perlu untuk membuktikan dugaan bug. Ini disebut jelas di tiap temuan.

---

## 1. Ringkasan tujuan tiap file

### `entry_gate.dart`
- **EntryGate**: layar pertama setelah aplikasi menyala. Pengguna hanya melihat lingkaran loading sebentar, lalu dibawa ke salah satu dari tiga layar:
  - `SessionRecoveryScreen` bila PIN masih terpasang tetapi profil sesi hilang,
  - `OnboardingFlow` bila belum ada profil,
  - `PinGate` bila profil ada.
- Logika `_load` (40-72): membaca profil dari `SessionService.load()`. Bila kosong tetapi PIN ada, profil diambil dari identitas PIN (`readPinIdentity`). Profil pemilik yang `ownerId`-nya berbeda dari `LicenseService.ownerId()` lokal dibuang. Mode viewer membuka database viewer, mode lain memakai database utama.
- Fungsi global:
  - `signOutToOnboarding` (90-119): memeriksa antrean kirim (outbox). Bila masih ada data, muncul dialog Batal / Ekspor data / Tetap keluar. Setelah itu sesi ditutup dan aplikasi kembali ke EntryGate.
  - `signOutSession` (215-236): pemilik hanya menghapus profil. Karyawan menghapus profil dan PIN. Token enroll juga dihapus.
  - `resetDeviceSession` (241-353): khusus pemilik. Urutannya: dialog outbox, konfirmasi PIN pemilik, dialog "Reset perangkat?", catat audit, cabut identitas relay, hapus database lokal dan kunci rahasia, hapus sesi dan PIN, lalu kembali ke EntryGate.
  - `_confirmOwnerPin` (357-424): dialog PIN pemilik untuk reset.

### `pin_gate.dart`
- **PinGate**: kartu bertuliskan "PUSATKU POS" dengan nama atau peran pengguna, satu kolom PIN, tombol "Masuk ke aplikasi", dan tombol "Ganti akun atau keluar".
- `_submit` (54-158): memverifikasi PIN.
  - Bila PIN lama masih kurang dari 6 angka, pengguna dipaksa membuat PIN baru (`_forcePinUpgrade`).
  - Untuk karyawan, status `aktif` dan peran dibaca ulang dari tabel `employee_accounts`, lalu izinnya dihitung ulang lewat `StoreSettingsService`.
  - Setelah itu `AppState.setOperator` dipanggil, lalu aplikasi masuk ke `HomeShell` atau `OwnerViewerShell`. Pada mode `unlockOnly`, layar PIN hanya ditutup (pop).
- `lockNow` (392-400): menampilkan PinGate dalam mode buka kunci.

### `onboarding.dart`
- **OnboardingFlow**: 3 slide perkenalan dengan tombol "Lewati panduan", lalu halaman "Pilih cara masuk" yang berisi:
  - "Mulai gratis tanpa akun",
  - bila server dikonfigurasi: "Masuk dengan Google", "Masuk karyawan", dan "Ringkasan laporan toko".
- `_startFree`: membuat identitas pemilik, menampilkan kode pemulihan, membuat PIN, lalu masuk ke HomeShell.
- `_startGoogle`: `GoogleAuthService.activate`, membuat profil premium, membuat PIN, lalu masuk ke HomeShell.
- `_startViewer`: Google signIn, membuka database viewer, memasang ringkasan dan token enroll, membuat PIN, lalu masuk ke `OwnerViewerShell`.
- `_startEmployee`: membuka `EmployeeLoginPage`. Bila diwajibkan, karyawan mengganti password awal. Setelah itu PIN karyawan dibuat, lalu masuk ke HomeShell.
- **PinSetupPage**: dua kolom PIN (minimal 6 angka, maksimal 12 karakter).
- **EmployeeLoginPage**: kolom ID pemilik, nama pengguna, dan password, ditambah tombol "Punya kode hubungkan perangkat" yang membuka `_InviteDialog` lalu memanggil `PairingService.claim`.

### `home_shell.dart`
- **HomeShell**: kerangka utama setelah login.
  - AppBar berisi judul layar, nama operator, dan alamat toko, ditambah tombol terang/gelap.
  - Banner kesehatan sinkron dan operasional tampil di atas isi.
  - Navigasi: `NavigationRail` di layar lebar (≥900 px). Di HP: `NavigationBar` berisi 3 pintasan dan "Menu lain" yang membuka Drawer.
- Ada 13 layar: Ringkasan, Kasir, Riwayat, Pelanggan, Stok, Order, Jasa, Laporan, Supplier dan reseller, Pengingat pelanggan, Karyawan, Pengaturan, Premium.
  - Untuk karyawan, layar yang tampil disaring izin `lihat_*`.
  - Saklar fitur (`FeatureFlagsService`) dan "tampilan sederhana" ikut menyaring. Tampilan sederhana menyembunyikan Order, Supplier, dan Karyawan.
  - Menu Karyawan disembunyikan pada versi gratis.
- Kunci otomatis memakai timer idle dan lifecycle aplikasi (pause/resume).
- Saat pertama dibuka: `_maybeStoreSetup` dan pengingat jatuh tempo utang supplier (`PurchaseService.dueReminders`).
- Ganti toko: `StoreService.switchStore` lalu `AppState.reloadStore`.

### `screens/pos_screen.dart`
- **PosScreen (Kasir)**: satu halaman gulir berisi kartu-kartu:
  - Jenis transaksi (Jual sparepart, Servis langsung, Estimasi saja),
  - Pelanggan dan unit (dropdown dengan tombol tambah, kolom keluhan, pilihan mekanik untuk premium beserta perkiraan komisi),
  - Jasa,
  - Sparepart,
  - Garansi dan unit (unit ditinggal, garansi servis dalam bulan, atau garansi barang dalam hari/bulan),
  - Pembayaran (diskon, cara bayar Tunai/Transfer, alasan diskon, uang diterima, tombol "Uang pas", ringkasan DPP/PPN, total, kembalian, sisa, jatuh tempo).
- Bilah bawah selalu tampil: Total, kembalian atau "Belum dibayar", dan tombol "Simpan nota" / "Simpan estimasi".
- Dialog pendukung:
  - `_QuickCustomerDialog`,
  - `_JobDialog` (memilih dari daftar jasa atau menulis sendiri, bisa disimpan ke daftar jasa),
  - `_PartDialog` (memilih barang stok, bisa membuat barang baru lewat `_QuickStockDialog`),
  - `_ApprovalDialog` (PIN pemilik atau penanggung jawab).

### `screens/history_screen.dart`
- **HistoryScreen (Riwayat)**: kolom cari (no. nota atau nama), tombol muat ulang, tombol "Cari di server" (arsip), chip filter (Hari ini, Semua nota, Belum lunas, Pilih tanggal), dan daftar kartu nota yang dimuat 50 per halaman dengan tombol "Muat 50 nota lagi".
- Ketuk kartu: nota yang sudah diarsip dibuka lewat `ArchiveService.open`. Nota biasa membuka bottom sheet `_RecordDetailSheet` yang berisi:
  - ringkasan, tombol "Terima pelunasan", bagian koreksi, garansi, jasa, part, komisi, pembayaran, retur (dengan "Batalkan retur"), keluhan, catatan, alasan batal,
  - tombol: Klaim garansi, Tandai unit sudah diambil, Lihat struk, Cetak, Retur penjualan, Koreksi total nota, Batalkan nota.
- Dialog pendukung: pelunasan, koreksi, PIN persetujuan, alasan batal, alasan batal retur, `_CommissionDialog`, `_ReturnDialog`.

### `screens/settings_screen.dart`
- **SettingsScreen**: daftar panjang kartu:
  - Tampilan mudah (tampilan sederhana, tulisan besar),
  - Identitas toko,
  - Toko (kelola toko),
  - Jenis bengkel,
  - Struk dan printer,
  - Garansi bawaan,
  - Aturan transaksi,
  - PPN,
  - Karyawan (premium),
  - Fitur dan data toko (fitur, saldo awal, diagnostik),
  - Tindak lanjut,
  - Tampilan (tema),
  - Keamanan (kunci otomatis, Ganti PIN, Kunci sekarang, catatan enkripsi),
  - Pemulihan kunci,
  - Cadangan data (buat/pulihkan, ekspor ringkasan pemilik),
  - Cadangan otomatis (harian, jam, Telegram, kata sandi, status),
  - Sesi (Keluar, Reset perangkat),
  - Tentang (versi, laporan error, kebijakan privasi).

### `screens/premium_screen.dart`
- **PremiumScreen**: berisi kartu-kartu berikut.
  - Peringatan bila belum premium atau lisensi kedaluwarsa.
  - Lisensi dan ID pemilik: pasang token, masuk Google, pulihkan dengan kode, kunci publik.
  - Akun karyawan: tambah, lalu lewat menu titik tiga: ubah, reset password, reset PIN, audit.
  - Perangkat lokal: daftarkan perangkat pemilik atau karyawan, cabut.
  - Akses karyawan di server relay: kirim akun ke server, buat kode hubungkan, cabut perangkat relay.
  - Sinkronisasi: sambungkan, sinkron sekarang, bagikan kunci, ganti kunci, unggah/ambil cadangan, konflik, statistik.
  - Hapus akun (khusus pemilik).

---

## 2. Alur layar langkah demi langkah

### 2.1 Pembukaan aplikasi
1. `EntryGate._load` (entry_gate.dart:40) dijalankan:
   - membaca `SessionService.load()`,
   - bila kosong dan PIN ada, membaca `SessionService.readPinIdentity()`,
   - mencocokkan `ownerId` dengan `LicenseService.ownerId()`,
   - membuka database viewer atau database utama (`AppDatabase.openViewerDatabase` / `useMainDatabase`).
2. Hasilnya menentukan layar: `SessionRecoveryScreen`, `OnboardingFlow`, atau `PinGate`.

### 2.2 Onboarding
1. Slide 1 sampai 3, tombol "Lihat halaman berikutnya", lalu "Pilih cara masuk". Tombol "Lewati panduan" langsung ke pilihan.
2. **Mulai gratis**:
   - `_confirmOwnerRebind`: bila perangkat sudah punya `owner_identity`, pengguna wajib memasukkan kode pemulihan, kecuali `SessionService.allowOwnerRebind` bernilai true.
   - `LicenseService.ensureOwner()` dan `recoveryCodeOnce()`, lalu dialog kode pemulihan.
   - `_finish`: `PinSetupPage`, lalu `PinService.setup`, `SessionService.save`, `setSetting('app.store_id')`, `AppState.load`, `refreshPinState`, `setOperator`, lalu masuk ke HomeShell.
3. **Google**: `GoogleAuthService.activate()`, lalu profil premium, lalu `_finish`.
4. **Ringkasan laporan (viewer)**: `GoogleAuthService.signIn()`, `AppDatabase.openViewerDatabase`, `GoogleAuthService.install`, `setSetting('owner.summary.signed')`, `SecureStore.write('owner.enroll_token')`, lalu `_finish` ke `OwnerViewerShell`.
5. **Karyawan**:
   - Lewat password: `EmployeeAuthService.login()`. Bila `mustChangePassword`, muncul dialog ganti password (`EmployeeAuthService.changePassword`). Lalu `_finish` dengan PIN karyawan.
   - Lewat kode: `_InviteDialog`, `PairingService.claim()`, baca `employee_accounts`, `AccountService.storeIdsFor`, `StoreSettingsService.ensure`, lalu profil karyawan.

### 2.3 PIN
1. Pengguna mengetik PIN, lalu `PinService.verifyDetailed`.
   - `locked` atau `wrong`: pesan error.
   - `weakLegacyPin`: dialog wajib PIN baru (`PinService.change`).
2. Karyawan: status aktif dan peran dibaca dari `employee_accounts`, lalu `StoreSettingsService.ensure().accessFor`.
3. `AppState.setOperator`, `AppState.load`, lalu masuk ke HomeShell (atau pop bila `unlockOnly`).
4. "Ganti akun atau keluar": dialog konfirmasi, lalu `signOutToOnboarding`.

### 2.4 Navigasi utama (HomeShell)
- Daftar menu dihitung ulang tiap build dari operator, izin, saklar fitur, mode sederhana, dan status premium.
- `_position` adalah indeks ke daftar menu yang **sedang tampil**, bukan indeks layar tetap.
- Layar dibangun saat pertama dibuka (`_built`), lalu ditahan di `IndexedStack`. Kunci `storeRevision` membuat semua layar dibangun ulang saat toko diganti.
- Kunci otomatis: timer `_autoLockMinutes` (di-reset setiap sentuhan), atau saat kembali dari latar belakang bila durasi jeda melebihi batas.
- Drawer: menampilkan "Ganti toko aktif" bila ada lebih dari 1 toko (`StoreService.switchStore`, `AppState.reloadStore`), daftar menu, dan `BackupStatusFooter`.

### 2.5 Kasir
1. **Muat**: `StoreSettingsService.ensure`, `AppDatabase.listCustomers`, `listStock`, `listCatalog`, `AccountService.listAccounts`, `getSetting('garansi.default_bulan')`, dan `listUnits` bila pelanggan sudah dipilih. `_load` juga menjadi listener `AppState`, jadi dijalankan ulang di setiap `touch()`.
2. **Jenis transaksi**: chip. Memilih "Jual sparepart" mematikan garansi servis.
3. **Pelanggan**: dropdown. Pilihan "Pelanggan umum (tanpa nama)" hanya muncul bila pelanggan tidak wajib. Pelanggan wajib bila unit wajib atau nota belum lunas. Tombol tambah membuka `_QuickCustomerDialog`, lalu `AppDatabase.addCustomer` (enqueue `SyncService.enqueueCustomer`). Bila terdeteksi duplikat, muncul tawaran "Pakai yang ada".
4. **Unit**: dropdown per pelanggan (`listUnits`). Tombol tambah membuka `UnitFormDialog`, lalu `AppDatabase.addUnit` (enqueue `enqueueUnit`).
5. **Jasa**: `_JobDialog`. Pengguna memilih dari katalog (harga tidak boleh di atas tarif; bila di bawah tarif atau gratis, alasan wajib) atau menulis sendiri. Pemilik bisa mencentang "Simpan ke daftar jasa", yang memanggil `AppDatabase.saveCatalog` (enqueue `enqueueCatalog`).
6. **Part**: `_PartDialog`. Pengguna memilih barang, mengisi jumlah dan harga (tidak boleh di atas harga normal; bila di bawah, alasan wajib), dan jumlah dicek terhadap stok. Pemilik bisa membuat barang baru (`AppDatabase.saveStockItem` dengan `nextStockCode`, enqueue `enqueueStock` dan `enqueueStockMovement`). Baris dengan barang dan harga yang sama digabung.
7. **Diskon**: kolom diskon dalam Rp (aktif bila izin `diskon` ada). Untuk selain pemilik, diskon dibatasi sebesar margin. Alasan wajib bila ada diskon atau harga nego tanpa alasan.
8. **Bayar**: cara bayar Tunai/Transfer, kolom uang diterima, dan "Uang pas" yang membuat nominal selalu mengikuti total. Bila ada sisa, jatuh tempo wajib diisi lewat date picker.
9. **Simpan** (`_save`):
   - Validasi berurutan: izin, pelanggan/unit, ada baris, izin stok keluar, format diskon, diskon > total, diskon > margin, alasan, format bayar, transfer melebihi tagihan.
   - Bila ada sisa: cek izin kredit, cek jatuh tempo, lalu dialog "Nota belum lunas".
   - Lalu validasi mode sparepart, garansi, dan garansi barang.
   - Untuk estimasi: `_saveEstimate`, yang memanggil `OrderService.createEstimate` (enqueue `enqueueEstimate`).
   - Untuk nota: `_createWithApproval`, yang memanggil `AppDatabase.createTransaction` (enqueue `enqueueNote` dan `enqueueCommission`). Bila keluar `StateError` berisi "persetujuan", muncul `_ApprovalDialog` satu kali.
   - Setelah berhasil: `AppState.touch`, `FollowupService.scheduleSync`, `_load`, formulir dikosongkan, `requestId` baru.
10. **Cetak**: dialog "Nota tersimpan" berisi tombol "Lihat struk" (`showReceiptPreview`) dan "Cetak" (`printReceiptFor`). Untuk estimasi: `PrinterStore.primary` lalu `PrinterService.printText`.

### 2.6 Riwayat
1. **Daftar**: `AppDatabase.listRecords(from, to, query, limit 50, offset, onlyReceivable)`. Token `_loadToken` mencegah hasil lama menimpa hasil baru. Daftar dimuat ulang saat `AppState` berubah, saat kata cari diketik, dan saat filter diganti.
2. **Detail**: `AppDatabase.recordDetail(id)` dan `StoreSettingsService.ensure()`, lalu bottom sheet.
3. **Pelunasan**: dialog nominal (terisi otomatis dengan sisa) dan cara bayar, lalu `AppDatabase.settleReceivable` (requestId `settle-...`, enqueue `enqueueNotePayment`).
4. **Retur**: `_ReturnDialog`. Pengguna mencentang baris, mengisi jumlah, alasan (minimal 3 huruf), dan cara pengembalian uang. Lalu `SaleReturnService.createReturn` (enqueue `enqueueNoteReturn` dan `enqueueCommission`).
   - **Batalkan retur** (pemilik saja): alasan, lalu `SaleReturnService.reverseReturn`.
5. **Koreksi total nota**: nilai baru dan alasan, lalu `NotaAdjustmentService.createForRecord`. Bila keluar `PriceRuleViolation('di_bawah_batas_minimal')`, PIN persetujuan diminta satu kali.
6. **Batal (void)**: alasan, lalu `AppDatabase.voidRecord` (enqueue `enqueueNoteVoid`, `enqueueNotePayment`, `enqueueEstimate`, `enqueueWorkOrder`).
7. **Garansi**: konfirmasi, lalu `AppDatabase.claimWarranty` (enqueue `enqueueNoteWarranty`). Tombol "Tandai unit sudah diambil" memanggil `AppDatabase.markUnitTaken` (enqueue `enqueueNoteTaken`).
8. **Komisi** (pemilik saja): `_CommissionDialog`, lalu `EmployeeService.setCommissionOverride` untuk tiap mekanik.
9. Semua aksi di sheet dijaga `_run`: selama satu aksi berjalan, aksi lain tidak bisa dijalankan. Setelah aksi berhasil, sheet ditutup, `_load()` dipanggil, dan snackbar muncul.

### 2.7 Pengaturan
- Muat: `BackupService.loadSettings` dan `status`, `getSetting('security.auto_lock_minutes')`, garansi, dan `fitur.karyawan`.
- Tampilan sederhana dan tulisan besar: `AppState.setSimpleMode` dan `setLargeText`.
- Simpan identitas: `AppState.saveStoreInfo`. Simpan garansi: `AppDatabase.setSetting`.
- Kunci otomatis: `AppState.setAutoLockMinutes`. Ganti PIN: `PinService.change`. Kunci sekarang: `lockNow`.
- Cadangan manual: dialog kata sandi, lalu `BackupService.createBackup`.
- Pulihkan cadangan:
  - pilih berkas (`pickBackupArchive`),
  - PIN pemilik (`verifyDetailed`),
  - konfirmasi,
  - `needsPassphrase`, lalu kata sandi,
  - `restoreBackup`,
  - `AppState.reloadStore` dan `touch`.
- Ekspor ringkasan pemilik: PIN, lalu `OwnerSummaryService.export`.
- Cadangan otomatis: `BackupService.saveSettings` dan `createAutomaticBackup`. Tombol salin kata sandi meminta PIN, lalu `autoPassphrase()` disalin ke clipboard.
- Keluar: `signOutToOnboarding`. Reset perangkat: `resetDeviceSession`.
- Laporan error: `setSetting(crashUploadSettingKey)`, `CrashReporter.upload`, `exportText`, `clear`.

### 2.8 Premium
- Muat: `LicenseService.status` dan `owner`, `AccountService.listAccounts`, `DeviceService.listDevices`, `SyncService.status`, `getSetting('license.email')`, `ReconciliationService.openRequests`. Daftar akun dan perangkat relay diambil lewat `OwnerApi` bila tersedia.
- **Lisensi**: tempel token, lalu `LicenseService.installToken`, lalu dialog kode pemulihan dan `clearRecoveryCode`. Alternatif: Google (`GoogleAuthService.activate`), atau verifikasi kode pemulihan (`verifyRecoveryCode`).
- **Akun karyawan**:
  - Tambah: `AccountService.createAccount`, lalu `_pushAccountsToServer(silent)`, yang memanggil `OwnerApi.saveAccount` untuk setiap akun.
  - Ubah: `AccountService.updateAccount`.
  - Reset password: `AccountService.resetPassword`. Reset PIN: `resetPin`. Audit: `auditRows`.
- **Perangkat lokal**: `DeviceService.registerDevice` (pemilik atau karyawan) dan `revokeDevice`.
- **Akses relay**: `OwnerApi.accounts`, `devices`, `createInvite` (kode hubungkan), dan `revokeDevice`.
- **Sinkronisasi**: `SyncService.registerRelayDevice`, `syncNow`, `syncStoreKeysToDevices`, `rotateStoreKey`, `bootstrapNow`, `showUploadBackupDialog`, dan layar `SyncConflictsScreen`.
- **Hapus akun**:
  - bila `OwnerApi` belum ada, muncul info,
  - bila ada: `_DeleteAccountDialog` (ketik HAPUS dan PIN), `PinService.verify`, `OwnerApi.deleteAccount`, lalu tawaran `resetDeviceSession`.

---

## 3. Layanan data per aksi (ringkas)

| Aksi | Layanan |
|---|---|
| Buka aplikasi | `SessionService.load/readPinIdentity`, `LicenseService.ownerId`, `AppDatabase.openViewerDatabase/useMainDatabase` |
| Masuk PIN | `PinService.verifyDetailed/change`, `AppDatabase.db.query('employee_accounts')`, `StoreSettingsService.ensure`, `AppState.setOperator/load` |
| Keluar | `SyncService.outboxSummary/exportOutboxJson`, `SyncScheduler.stop`, `BackupScheduler.whenIdle`, `SessionService.clearProfile/clear`, `PinService.clear`, `SecureStore.delete` |
| Reset perangkat | + `AuditService.recordNow`, `SyncService.purgeDeviceIdentity`, `AppDatabase.deleteLocalDatabases`, `LicenseService.clearCache` |
| Onboarding gratis | `LicenseService.owner/ensureOwner/recoveryCodeOnce/verifyRecoveryCode`, `PinService.setup`, `SessionService.save` |
| Onboarding Google/viewer | `GoogleAuthService.activate/signIn/install`, `SecureStore.write` |
| Karyawan | `EmployeeAuthService.login/changePassword`, `PairingService.claim`, `AccountService.storeIdsFor` |
| Shell | `StoreService.listStores/switchStore`, `needsStoreSetup`, `PurchaseService.dueReminders`, `FeatureFlagsService` |
| Kasir simpan | `AppDatabase.createTransaction` / `OrderService.createEstimate`, `SyncService.enqueueNote/Commission/Estimate`, `FollowupService.scheduleSync`, `AppDatabase.recordDetail` |
| Kasir master | `addCustomer`, `addUnit`, `listCustomUnitTypes`, `saveCatalog`, `saveStockItem`, `nextStockCode` |
| Riwayat | `listRecords`, `recordDetail`, `settleReceivable`, `voidRecord`, `claimWarranty`, `markUnitTaken`, `SaleReturnService.createReturn/reverseReturn`, `NotaAdjustmentService.createForRecord`, `EmployeeService.setCommissionOverride`, `ArchiveService.open` |
| Pengaturan | `BackupService.*`, `PinService.*`, `AppState.save*`, `OwnerSummaryService.export`, `CrashReporter` |
| Premium | `LicenseService.*`, `AccountService.*`, `DeviceService.*`, `SyncService.*`, `OwnerApi.*`, `ReconciliationService.openRequests`, `GoogleAuthService.activate` |

---

## 4. Dugaan bug, cacat logika, dan masalah UX

Hanya temuan yang sudah diverifikasi di kode. Temuan yang masih bergantung pada perilaku lain ditandai "perlu dicek".

### TINGGI

**B1. "Estimasi saja" ikut diwajibkan jatuh tempo, izin kredit, dan nama pelanggan.** (pos_screen.dart:217-218, 660-677, 1641-1669)
- Bukti: `sisa = _total - _bayarCents`. Pada estimasi, uang diterima biasanya kosong, jadi `sisa > 0`. Blok di 661-677 berlaku untuk semua jenis transaksi. Hanya dialog konfirmasi yang dilewati untuk estimasi (678). `_customerRequired` juga bernilai true karena ada sisa.
- Skenario: kasir membuat estimasi untuk calon pelanggan, lalu menekan "Simpan estimasi". Muncul pesan "Jatuh tempo wajib diisi untuk nota dengan sisa bayar." atau "Nota belum lunas wajib memakai nama pelanggan.". Karyawan tanpa izin `beri_kredit` sama sekali tidak bisa membuat estimasi. Kolom "Jatuh tempo (wajib)" juga tampil di layar estimasi.

**B2. Membatalkan dialog PIN persetujuan saat menyimpan estimasi membuat estimasi dicetak dan keranjang dikosongkan.** (pos_screen.dart:854-855, 871-877, 905-918)
- Bukti: `_createEstimateWithApproval` mengembalikan `null` saat `_askApproval` dibatalkan. `_saveEstimate` menganggap `null` berarti "penyimpanan estimasi dimatikan" (sesuai `OrderService.createEstimate` yang mengembalikan null bila `simpanEstimasiLepas` mati). Akibatnya estimasi dicetak, muncul snackbar "Estimasi hanya dicetak karena penyimpanan estimasi dimatikan.", lalu semua baris dihapus.
- Skenario: kasir memberi diskon besar dan diminta PIN pemilik. Pemilik tidak ada, jadi kasir menekan Batal. Printer mencetak estimasi, pesan yang muncul salah, dan seluruh isi keranjang hilang.

**B3. Mengubah password karyawan lewat "Ubah peran dan akses" diam-diam tidak tersimpan.** (premium_screen.dart:511-545 dan 1685-1696)
- Bukti: dialog edit menampilkan kolom "Password baru (kosongkan jika tetap)". Namun `_editAccount` hanya mengirim nama, peran, aktif, izin, dan toko ke `AccountService.updateAccount`. Signature `updateAccount` (account_service.dart:395) memang tidak punya parameter password. Snackbar tetap "Akun ... diperbarui."
- Skenario: pemilik mengira password karyawan sudah diganti, padahal password lama masih berlaku.

**B4. Pemilik bisa terkunci di onboarding gratis bila halaman buat PIN dibatalkan atau aplikasi tertutup sebelum PIN dibuat.** (onboarding.dart:101-133, 142-201, 433-439)
- Bukti: `LicenseService.ensureOwner()` membuat `owner_identity` **sebelum** PIN dibuat. Bila `PinSetupPage` ditutup dengan tombol back, `_finish` langsung return tanpa membatalkan identitas. Saat "Mulai gratis" ditekan lagi, `_confirmOwnerRebind` melihat `owner()` tidak null, sementara `allowOwnerRebind` bernilai false (default di session_service.dart:146, dan dipakai sekali di 144). Akibatnya pengguna wajib memasukkan kode pemulihan.
- Teks kode pemulihan berbunyi "hanya muncul sekali", padahal `recoveryCodeOnce()` hanya membaca SecureStore dan baru dihapus di premium_screen.
- Skenario: orang tua salah tekan back di halaman PIN dan tidak mencatat kode. Ia tidak bisa memulai lagi tanpa reinstall atau hapus data aplikasi. Perlu dicek apakah `SessionRecoveryScreen` menangani kasus ini (tidak terjangkau, karena `pinConfigured` bernilai false).

### SEDANG

**S1. Pesan error di dialog "Terima pelunasan" tidak pernah tampil.** (history_screen.dart:703-705, 747-752)
- Bukti: `String? error;` dideklarasikan **di dalam** builder `StatefulBuilder`, jadi setiap `setDialogState` membangun ulang builder dan `error` kembali bernilai null.
- Skenario: kasir mengetik nominal melebihi sisa, atau "abc", lalu menekan "Simpan pelunasan". Tidak terjadi apa-apa dan tidak ada penjelasan.

**S2. Teks dialog outbox saat Reset perangkat menyesatkan.** (entry_gate.dart:145-149, 162-163, 264)
- Bukti: `resetDeviceSession` memakai `_showOutboxDialog` yang sama dengan proses keluar. Teksnya "Data ini tetap tersimpan di perangkat setelah Anda keluar" dengan tombol "Tetap keluar", padahal reset akan **menghapus** data itu.
- Skenario: pemilik membaca bahwa datanya aman, lalu menekan "Tetap keluar". Dialog berikutnya memang memperingatkan, tetapi kalimat pertama sudah salah.

**S3. Ganti PIN di Pengaturan tidak membatasi angka maupun panjang.** (settings_screen.dart:521-529, 549-566; pin_gate.dart:338-339)
- Bukti: kolom PIN baru tidak punya `digitsOnly` dan tidak punya `maxLength`. Bila PIN berisi huruf, `PinService.setup` melempar `ArgumentError` di dalam `onPressed` async tanpa try/catch, sehingga dialog diam saja tanpa pesan. Bila PIN berupa angka lebih dari 12 digit, PIN tetap tersimpan, padahal `PinGate` membatasi input `maxLength: 12`. Akibatnya PIN itu tidak bisa diketik lagi saat login.
- Hal yang sama berlaku untuk `_forcePinUpgrade` (pin_gate.dart:182-199): tanpa maxLength.

**S4. Tombol "Simpan PIN baru" di Ganti PIN bisa ditekan dua kali.** (settings_screen.dart:547-566)
- Bukti: tidak ada flag `saving` selama `await PinService.change`.
- Skenario: tekan dua kali. Panggilan kedua memakai PIN lama yang sudah diganti, sehingga hasilnya false, dan `Navigator.pop` bisa terpanggil dua kali. Perlu dicek apakah pop kedua menutup route HomeShell.

**S5. Membatalkan Ganti PIN menampilkan pesan error.** (settings_screen.dart:543-545, 577-584)
- Bukti: tombol Batal mengembalikan false, sehingga snackbar berwarna error muncul: "PIN belum diubah. Periksa PIN lama Anda."
- Pengguna tua mengira dirinya salah memasukkan PIN.

**S6. Kasir: setelah nota tersimpan, pelanggan sebelumnya tetap terpilih.** (pos_screen.dart:756-773)
- Bukti: blok reset menghapus `_unitId`, baris, diskon, dan bayar, tetapi **tidak** menghapus `_customerId`, `_metode`, dan `_jenis`.
- Skenario: nota berikutnya untuk pelanggan lain tercatat atas nama pelanggan sebelumnya bila kasir lupa mengganti dropdown. Perlu dikonfirmasi apakah ini memang disengaja.

**S7. Tambah unit di kasir tanpa try/catch.** (pos_screen.dart:373-386)
- Bukti: `AppDatabase.addUnit` dipanggil tanpa `try`. Bila gagal (misalnya nopol duplikat atau validasi), exception tidak tertangani dan tidak ada snackbar.

**S8. Dialog "Pelanggan baru" diam saja bila nama atau HP kosong.** (pos_screen.dart:1841-1842)
- Bukti: `if (... isEmpty) return;` tanpa pesan. Ini membingungkan untuk target pengguna.

**S9. Mengaktifkan "Tampilan sederhana" melempar pengguna ke layar lain.** (home_shell.dart:378-381, 478; settings_screen.dart:622-623)
- Bukti: `_position` adalah indeks di daftar menu yang terlihat. Bila daftar menyusut (Order, Supplier, dan Karyawan disembunyikan), posisi Pengaturan (misalnya 11) menjadi ≥ panjang daftar, lalu direset ke 0 (Ringkasan). Pada kasus lain, posisi yang sama bisa menunjuk layar yang berbeda tanpa pemberitahuan. Hal yang sama terjadi bila izin atau premium berubah.

**S10. Token perangkat karyawan "hanya tampil sekali" tetapi tidak bisa disalin.** (premium_screen.dart:635-650)
- Bukti: token ditampilkan dengan `Text` biasa (bukan `SelectableText`) dan tidak ada tombol Salin, padahal teksnya "Salin sekarang".

**S11. Instruksi kode hubungkan tidak sesuai nama tombol.** (premium_screen.dart:263-267 vs onboarding.dart:644-650, 1067)
- Bukti: teks menyuruh memilih "Hubungkan perangkat karyawan", padahal di HP karyawan jalurnya "Masuk karyawan", lalu "Punya kode hubungkan perangkat".

**S12. "Cabut" perangkat lokal tanpa konfirmasi, tanpa try/catch, dan tanpa indikator sibuk.** (premium_screen.dart:1096-1104)
- Bukti: `onPressed` langsung memanggil `DeviceService.revokeDevice` lalu `_load`. Satu ketukan tak sengaja langsung mencabut perangkat. Bila gagal, exception tidak tertangani. Bandingkan dengan `_revokeRelayDevice` yang memakai dialog.

**S13. Tombol sinkronisasi tidak dikunci saat `_busy`.** (premium_screen.dart:1219-1242)
- Bukti: `onPressed: premium ? _syncNow : null` tanpa cek `_busy`, jadi "Sinkron sekarang", "Ganti kunci toko", dan seterusnya bisa ditekan berulang saat proses masih berjalan.

**S14. Akun baru dibuat lokal tetapi gagal dikirim ke server, tanpa kabar.** (premium_screen.dart:495-503)
- Bukti: `_pushAccountsToServer(silent: true)` menelan semua error. Snackbar tetap menyatakan akun dibuat. Karyawan yang memakai login password bisa gagal masuk. Password awal hanya ditampilkan di snackbar ("Catat sekarang"), yang hilang dalam beberapa detik.

### RENDAH

- **R1.** PinGate: `onSubmitted` (pin_gate.dart:347) memanggil `_submit` tanpa cek `_busy`, sehingga menekan Enter berkali-kali menjalankan verifikasi paralel dan menambah hitungan percobaan. Di beberapa jalur (67-75, 97-101), `setState` dipanggil setelah `await` tanpa cek `mounted`.
- **R2.** `_forcePinUpgrade`: bila `PinService.change` melempar error, `saving` tetap true dan `barrierDismissible: false`, sehingga kedua tombol nonaktif dan dialog macet (pin_gate.dart:211-232). Bila `change` mengembalikan false, dialog tertutup tanpa pesan.
- **R3.** Pesan validasi "Diskon/Nominal bayar harus berupa angka tanpa titik atau huruf" (pos_screen.dart:613, 647) salah, karena `parseRupiahToCents` menerima titik ribuan ("50.000"). Pesan ini menyesatkan.
- **R4.** Kolom pelunasan diisi `formatRupiahPlain(sisa)` (history_screen.dart:695), yang membulatkan ke rupiah. Bila sisa mengandung sen, nominal terisi kurang dan pelunasan tidak lunas. `formatRupiahInput` lebih tepat.
- **R5.** Kasir `_load` tidak punya try/catch (pos_screen.dart:246-304). Bila satu query gagal, `_loading` tetap true dan layar Kasir berputar terus. Hal yang sama berlaku untuk `PremiumScreen._load` (56-93).
- **R6.** Dropdown pelanggan (pos_screen.dart:1223-1233): `listUnits` async tanpa pengecekan apakah pelanggan masih sama. Bila pelanggan diganti cepat, unit pelanggan lama bisa tampil.
- **R7.** Validasi garansi dan stok tetap dijalankan untuk estimasi (pos_screen.dart:706-710; `_PartDialog` 2177; `_addPart` 481-489). Estimasi untuk barang yang stoknya habis ditolak. Perlu dicek apakah ini memang kebijakan.
- **R8.** `_saveGaransi` (settings_screen.dart:181): input bukan angka diam-diam disimpan sebagai 1.
- **R9.** Dialog PIN persetujuan koreksi (history_screen.dart:882-885) diam saja bila PIN kosong.
- **R10.** Kunci otomatis saat resume (home_shell.dart:82-86) tidak memeriksa `pinConfigured`, sedangkan `_resetIdleTimer` memeriksanya. Perlu dicek apa yang terjadi bila sesi tanpa PIN terkunci.
- **R11.** `_openStoreSwitcher` memanggil `_loadStores()`, yang juga menjalankan `_maybeStoreSetup` dan `_checkDebtReminders` lagi (home_shell.dart:138-139, 241). Dialog pengingat jatuh tempo bisa muncul lagi setiap kali toko diganti. Perlu dicek di `PurchaseService.dueReminders`.
- **R12.** `_registerEmployeeDevice`: controller `nama` tidak di-dispose (premium_screen.dart:577). Kebocoran kecil.
- **R13.** Dropdown "Kunci otomatis" (settings_screen.dart:941-955): bila nilai tersimpan bukan 0/1/2/5/10/30, `DropdownButtonFormField` akan assert. Perlu dicek apakah nilai lain mungkin tersimpan.
- **R14.** `_canManageAccounts` mengizinkan karyawan dengan izin `kelola_akun` (premium_screen.dart:880-882), padahal `AccountService.createAccount/updateAccount` memanggil `_requireOwner`. Karyawan melihat tombol yang selalu gagal.
- **R15.** Layar Pengaturan bisa dibuka karyawan yang punya izin `lihat_pengaturan`. Simpan identitas toko, garansi, saklar karyawan, dan pengaturan cadangan atau token Telegram tidak dicek `isOwner` di UI. `AppState.saveStoreInfo` juga tanpa cek izin. Perlu dicek apakah ada penjaga lain.
- **R16.** Laporan error otomatis aktif bila setting belum ada (settings_screen.dart:1406: `value != '0'`). Ini opt-out, sehingga perlu dicek dari sisi privasi dan kebijakan Play Store.
- **R17.** UX umum: layar Pengaturan berisi sekitar 18 kartu, dan Premium sekitar 7 kartu teknis ("Ganti kunci toko", "Nomor urut data terakhir", "Kunci publik pemilik"). Tampilan sederhana tidak menyederhanakan isi kedua layar ini, sehingga membingungkan untuk target pengguna tua.
- **R18.** Kasir: setelah `_addCustomer`, `AppState.touch()` memicu listener `_load` dan `_load` juga dipanggil langsung (pos_screen.dart:330-331, 385-386, 752-754). Akibatnya pemuatan ganda. Tidak salah, hanya boros.
