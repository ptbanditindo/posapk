# 01 — Database inti, model, core, auth, state, entry point

Cakupan baca (semua baris, sampai akhir file), path relatif ke `pusatkupos/lib`:

| File | Baris |
|---|---|
| data/app_database.dart | 5204 |
| data/models.dart | 819 |
| data/schema.dart | 2698 |
| core/app_config.dart, app_log.dart, crash_reporter.dart, dates.dart, ids.dart, money.dart, phone.dart, quantity.dart, relay_url.dart, startup.dart, startup_diagnosis.dart, summary_file_io/stub/web.dart, wa_link.dart | 859 (total) |
| auth/operator.dart, auth/permissions.dart | 79 + 41 |
| state/app_state.dart | 265 |
| main.dart, app.dart | 39 + 103 |

Satuan uang di seluruh kode adalah **sen** (int, 1 rupiah = 100). Komentar di `schema.dart:14` ("Uang dalam rupiah integer") tidak sesuai dengan kode.
Kuantitas barang memakai **milli-unit** (1/1000 satuan).

---

## 1. Tujuan tiap file

### data/app_database.dart
Singleton `AppDatabase.instance`. Isinya antara lain:
- **Siklus hidup DB**: `init`, `_open`, `openSafeMode` (karantina berkas rusak), `openViewerDatabase` / `useMainDatabase` (salinan "mode ringkasan" yang dibuka `query_only`), `runViewerSyncWrite` (koneksi tulis kedua yang hanya terlihat lewat `Zone`), `switchStore`, `createDatabaseAt` (membuat DB toko baru dan bisa menyalin owner, lisensi, dan akun), `deleteLocalDatabases` (logout pemilik).
- **Enkripsi**: SQLCipher hanya di Android/iOS/macOS (`_usesSqlCipher`). Kunci 256-bit acak disimpan di `SecureStore` (`database.encryption_key`). Windows/Linux/web memakai SQLite polos.
- **Backup/restore**: `exportPortableCopy` (memakai `VACUUM INTO` atau `sqlcipher_export` ke berkas polos), `exportPlainDatabaseAt`, `createEncryptedCopy`, `validateEncryptedCopy`/`validatePlainCopy`/`inspectPlainDatabase` (menjalankan integrity_check, foreign_key_check, menghitung baris, dan checksum SHA-256 per tabel), `migratePlainCopy`, `setPlainUserVersion`, `checkpoint`.
- **Pengaturan**: `getSetting`/`setSetting`/`deleteSetting` (tabel `app_meta`).
- **HLC**: `nextSyncHlc` (nilai maksimum dari outbox, 19 tabel `_hlcTables`, dan lantai `sync.hlc_floor`, lalu `nextHlc`) dan `noteRemoteHlc`.
- **Master data**: pelanggan (`listCustomers`, `customerByPhone`, `addCustomer`, `updateCustomer`, `mergeCustomers`), unit (`listUnits`, `listCustomUnitTypes`, `addUnit`), stok (`listStock`, `stockCard`, `nextStockCode`, `saveStockItem`, `stockIn`, `stockOut`, `opname`/`applyOpnameTx`, `_adjustStock`), katalog jasa (`listCatalog`, `saveCatalog`, `deleteCatalog`).
- **Transaksi**: `createTransaction`, `_insertMechanicsAndCommissions`, `recalculateRecordCommissions`, `recalculateRecordTotals`, `voidRecord`, `settleReceivable`, `claimWarranty`, `markUnitTaken`.
- **Penomoran**: `allocateDocumentNumber`, `allocateQueueNumber`, `deviceCode`, `_branchCode`.
- **Baca dan laporan**: `listRecords` (menggabungkan stub `purged_documents`), `recordDetail`, `reportSummary`, `belowPriceSale`, `correctionsInRange`, `estimateAging`, `dashboard`.
- **Helper SQL statis**: `latestAdjustmentTotalSql`, `latestAdjustmentJoinSql` (mengambil koreksi terakhir menurut HLC), `roundDivideSql` (pembagian integer dengan pembulatan setengah menjauhi nol), `marginRevenueSql`, `recordModalSql`.

### data/models.dart
Berisi DTO tanpa logika DB: `Customer`, `VehicleUnit` (dengan `displayLabel`), `StockItem` (`jumlahMilli`, `lowStock`), `ServiceCatalog`, `ServiceRecordSummary` (komponen efektif setelah koreksi, `sisaBayarCents` yang memprioritaskan kolom `sisa_bayar`, status garansi, serta konstruktor `archived` untuk nota yang sudah dipurge), `JobDraft`/`PartDraft` (mutable, diisi ulang oleh `createTransaction`), `PaymentRow`, `SaleReturnRow`/`SaleReturnItemRow`, `CommissionRow`, `RecordDetail`, `ReportSummary` (getter `totalNetCents`, `labaKotorNetCents`), `BelowPriceSale`, `CorrectionEntry`, `EstimateAgingRow`, `DashboardData`.

### data/schema.dart
- `createCleanSchema` membuat skema inti v1. Tidak ada migrasi; database lama dibuang.
- `createOperationalSchema` dijalankan pada setiap `onOpen`/`onUpgrade` dan memakai `IF NOT EXISTS`. Isinya: audit_events, stock_balances, payroll, store_features, opname_holds, pembelian/utang supplier, reversal retur, stock_cost_state, saldo awal, pembayaran PPN.
- `createIntegrityBaseline` membuat purged_documents, period_closings, archive_* dan `protocol_version`.
- `createPrintQueueSchema`, `createPerformanceIndexes`, `createArchiveReturnSchema`.

### core/
- `app_config.dart`: konstanta build lewat `--dart-define` (URL layanan, versi app, `protocolVersion = 2`, URL privasi, URL arsip).
- `app_log.dart`: ring buffer 200 entri. Kunci sensitif (pin/token/…) dibuang, dan error hanya disimpan tipenya. `trace()` membungkus Future.
- `crash_reporter.dart`: menangkap `FlutterError.onError` dan `PlatformDispatcher.onError`. Laporan dianonimkan (email dan angka panjang disamarkan), disimpan di `app_meta['crash.pending']` (maksimal 20), lalu dikirim ke `$service/relay/crash` 5 detik kemudian. Pengiriman bisa dimatikan lewat `crash.kirim_otomatis = '0'`.
- `dates.dart`: zona toko (WIB/WITA/WIT) sebagai offset tetap. `storeWallTime`, `todayKey`, dan `isoStartOfDay`/`isoEndOfDay` mengubah tanggal kalender toko menjadi rentang UTC ISO. `localTime` dipakai untuk tampilan.
- `ids.dart`: `newSyncId` (10 karakter waktu base32 + 16 karakter acak), `newDeviceCode` (6 karakter), `isStrongDeviceCode`, `newNotaPrefix`.
- `money.dart`: `parseRupiahToCents` dengan format Indonesia (titik = ribuan, koma = desimal, maksimal 2 desimal, nilai negatif ditolak), `formatRupiah` (dibulatkan ke rupiah), `formatRupiahInput`.
- `phone.dart`: `normalizePhone` (+62 atau 62 menjadi 0; nomor berawalan 8 diberi awalan 0) dan `escapeLike`.
- `quantity.dart`: format, parse, dan pembulatan milli-unit.
- `relay_url.dart`: hanya https yang diterima; http hanya untuk loopback.
- `startup.dart`: urutan boot: locale, lalu `AppDatabase.init` (atau `openSafeMode`), seed dummy, `AppState.load`, BackupScheduler, SyncScheduler. Error dikembalikan sebagai nilai, tidak dilempar.
- `startup_diagnosis.dart`: memetakan teks error ke penyebab dan tindakan dalam bahasa Indonesia.
- `summary_file_*.dart`: membaca berkas ringkasan (io/web/stub). `wa_link.dart`: masking nomor, validasi WA, dan `wa.me` link.

### auth/
- `operator.dart`: identitas sesi (`kind` owner/employee/viewer). `can()` selalu true untuk owner dan selalu false untuk viewer; selain itu memeriksa set permissions. `withAccess` mengganti peran dan izin per toko.
- `permissions.dart`: konstanta nama izin dan `Permissions.require` (viewer selalu ditolak).

### state/app_state.dart
ChangeNotifier singleton. Menyimpan info toko, tema, auto-lock, simpleMode, largeText, premium, operator, dan `scene` (starting/unauthenticated/ready/recovering/restoring/switchingStore). `refreshOperatorAccess` menghitung ulang izin karyawan per toko aktif dari `employee_accounts` dan `employee_store_access`.

### main.dart / app.dart
`main` menjalankan `runZonedGuarded`: memasang CrashReporter, menjalankan `boot()`, lalu `PusatkuApp` atau `StartupRecoveryApp`. `PusatkuApp` adalah MaterialApp yang memperhatikan AppState. Selama restore atau pindah toko, overlay `AbsorbPointer` menutupi UI. Opsi teks besar menskalakan teks 1,25x.

---

## 2. Alur penting

### 2.1 Init / buka database (`init` → `_open`)
1. Web: memakai factory ffi_web dan path `pusatkupos.db`. Store `utama`.
2. Desktop (Win/Linux): `sqfliteFfiInit`. Folder `getApplicationSupportDirectory` → `StoreRegistry.open` → `ensureDefault(pusatkupos.db)` menghasilkan `storeId` dan path.
3. `_prepareSchemaUpgrade`: membaca berkas penanda `<db>.schema_version`. Bila isinya lebih besar dari `schemaVersion (1)`, **semua berkas DB dihapus** dan sesi tersimpan di SecureStore dibersihkan.
4. `recoverInterruptedRestore(path)` melanjutkan restore yang terputus. Bila gagal dan berkas DB tidak ada, error dilempar lagi supaya aplikasi tidak membuka DB kosong.
5. Buka DB (SQLCipher atau biasa) dengan `version: 1`, lalu `onConfigure` (foreign_keys ON, busy_timeout 5000), `onCreate` (`createCleanSchema` + `app_meta` awal), `onOpen` (`createOperationalSchema`), `onUpgrade` (hanya `createOperationalSchema`), `onDowngrade` (`_resetIncompatibleVersion`: hapus semua tabel, trigger, dan indeks lalu buat ulang).
6. Tulis berkas penanda versi, aktifkan WAL, lalu `_syncRegistryLabel` (nama toko di registry disamakan dengan `bengkel.nama`).

### 2.2 Mode aman (`openSafeMode`)
DB beserta berkas -wal, -shm, -journal, dan .schema_version dipindahkan ke `<db>.corrupt-<stamp>`, lalu DB baru dibuka. Data lama tidak dihapus.

### 2.3 Pindah toko
`StoreService.switchStore` antre lewat `_switchQueue`, menghentikan SyncScheduler, menunggu sync idle, lalu memanggil `AppDatabase.switchStore(record)`. Fungsi ini menutup DB, membuka path baru, dan bila gagal mengembalikan path serta storeId lama dan membuka ulang. Setelah itu UI memanggil `AppState.reloadStore()`: `storeRevision++`, `load()` (setting toko baru), dan `refreshOperatorAccess()`. Selama proses, `beginStoreSwitch`/`endStoreSwitch` menampilkan overlay. Switch ditolak di mode viewer.

### 2.4 `createTransaction` (nota baru)
Validasi di luar transaksi DB:
1. `jenis` = `jual_sparepart` bila `sparepartOnly`. Estimasi ditolak. Jenis harus dikenal. Minimal satu jasa atau part. Penjualan sparepart tidak boleh memuat jasa. Diskon dan bayar tidak boleh negatif. Metode hanya CASH atau TRANSFER.
2. `StoreSettings`: jenis harus aktif dan peran boleh memilih jenis tersebut. Bila ada part, butuh izin `stok_keluar`. Bila ada diskon, butuh izin `diskon`.
3. Persetujuan: owner otomatis disetujui. Non-owner yang mengisi PIN atau secret diverifikasi oleh `ApprovalService` sebelum transaksi DB dimulai, supaya penghitung gagal tetap tersimpan. Bila diskon wajib disetujui tetapi tidak ada grant, transaksi ditolak. `allowBelowMinimum = owner || grant`.
4. `request_payload_hash` = sha256 dari JSON kanonik input (idempotensi).

Di dalam `db.transaction`:
5. Bila `request_id` sudah ada dengan hash sama, id lama dikembalikan (enqueue ulang). Bila hash berbeda, ditolak `request_payload_berbeda`.
6. Per jasa:
   - jumlah minimal 1;
   - harga 0 hanya boleh dengan persetujuan dan wajib beralasan;
   - bila jasa dari katalog: harga di atas tarif ditolak ("muat ulang") kecuali hargaBebas. Modal diambil dari katalog dan harga acuan diambil dari tarif;
   - jasa bebas memakai `hargaBebas = 1`;
   - harga di bawah acuan butuh izin `ubah_harga_jasa` (non-owner) dan wajib beralasan.
7. Per part:
   - qty > 0 dan merupakan kelipatan skala desimal;
   - harga di atas harga jual ditolak;
   - harga di bawah harga jual wajib beralasan;
   - **stok tidak boleh kurang dari total qty yang diminta per barang** (jadi kasir tidak bisa menjual sampai stok negatif);
   - modal diisi dari `StockLedger.averageCostMilli`. Nilainya sebenarnya HPP rata-rata dalam sen per unit; nama "milli" menyesatkan.
8. `PriceRules.allocate` membagi diskon ke baris. Pelanggaran batas oleh non-owner tanpa grant diubah menjadi `persetujuan_diperlukan`.
9. Total dihitung sebagai berikut:
   - bruto = Σ subtotal jasa + Σ subtotal part;
   - basis pajak = bruto − diskon;
   - `PajakSnapshot.hitung`, atau validasi snapshot estimasi (`_validatePajakSnapshot`) bila snapshot dikirim;
   - total = `pajak.totalCents`;
   - TRANSFER tidak boleh melebihi total;
   - `dibayar = clamp(bayar, 0, total)`, kembalian hanya untuk CASH, `sisa = total − dibayar`, status LUNAS atau KREDIT.
10. Nomor nota dari `allocateDocumentNumber` dengan format `{cabang}{kodePerangkat}-{S|O|P|N}{yyyymmdd}-{0001}`.
11. Pelanggan dicari dari customerId atau dari pemilik unit. Unit harus ada.
12. Kredit (`sisa > 0`):
    - non-owner butuh izin `beri_kredit` dan peran harus mengizinkan;
    - jatuh tempo wajib;
    - pelanggan wajib terdaftar;
    - bila limit > 0 dan (outstanding + sisa) > limit, wajib ada persetujuan.
13. Mekanik: akun aktif dari `mechanicEmployeeSyncIds`. Garansi dihitung oleh `_warrantyFields` (bulan dihitung 30 hari per bulan; tanggal akhir tidak boleh lewat).
14. INSERT `service_records` dengan snapshot nama, HP, dan nopol, snapshot mode/diskon/pajak, `total_efektif = total`, `total_kas_diterima = dibayar`, `sisa_bayar = sisa`, dan HLC. Setelah itu INSERT `service_jobs` dan `service_parts` (sebagai snapshot), lalu `StockLedger.apply(KELUAR, -qty)` per part.
15. Bila dibayar > 0: 1 baris `service_payments` (DP atau PELUNASAN, `request_id = '${requestId ?? noNota}-bayar'`) dan 1 baris `cash_ledger`.
16. Audit: `permission_audits` (diskon atau di bawah modal, kredit), `AuditService` (harga di bawah modal).
17. Komisi (`_insertMechanicsAndCommissions`). Basis = nilai jasa neto (diskalakan DPP) dan margin part (harga×faktorDPP − HPP)×qty − diskon. Basis dibagi rata dengan `_splitShare`. Mode PERSEN: share×nilai/100. Mode NOMINAL: setiap mekanik menerima nilai penuh. Snapshot tarif disimpan di `commission_snapshot_json`.
18. Work order dihubungkan (`nota_sync_id`). Estimasi diubah dari `aktif` menjadi `dikonversi` lewat update bersyarat; bila tidak tepat satu baris yang berubah, transaksi ditolak.

**Invarian**: komponen biaya nota dibekukan oleh trigger. Stok berkurang lewat ledger dengan movement unik per (store, sumber, sync, jenis). Kas masuk = `dibayar` (bukan `bayar`).

### 2.5 `voidRecord`
1. Alasan wajib, actor wajib, dan butuh izin `void`. Bila sudah void, fungsi langsung selesai (idempoten).
2. Ditolak bila masih ada retur AKTIF.
3. Untuk setiap part: sisa = qty − `qty_retur_milli`. Bila > 0, `StockLedger.apply(MASUK, sisa, sumber 'void')`.
4. Refund dihitung: `paid` (pembayaran positif non-REFUND) − total_refund retur AKTIF (praktis 0 karena langkah 2) − Σ REFUND. Bila > 0, ditulis 1 baris REFUND (nominal negatif, `request_id = void-<sync>`) plus cash_ledger negatif, dengan metode = `metode_bayar` nota.
5. Update nota: status VOID, voided_at, sisa 0, total_efektif 0, void_refund, version+1, HLC.
6. Komisi AKTIF diubah ke VOID dengan nominal 0. Estimasi dibuka kembali (`aktif`) bila memang dikonversi oleh nota ini. Work order dilepas. Audit dicatat.
7. Trigger `trg_service_records_void_final` membuat VOID terminal.

### 2.6 `settleReceivable`
Actor wajib dan harus `canWriteMoney`. Nominal > 0 dan metode valid. Nota tidak boleh void. Idempotensi lewat `request_id`. Sisa = `total_efektif − Σ semua service_payments` (net, REFUND ikut dihitung). Nominal tidak boleh melebihi sisa. INSERT payment (PELUNASAN bila nominal ≥ sisa, selain itu DP) dan cash_ledger. `total_kas_diterima` ditambah, version+1, lalu `recalculateRecordTotals`.

### 2.7 `recalculateRecordTotals`
Fungsi ini tidak berbuat apa pun untuk nota VOID. Rumusnya:
- `paid = Σ service_payments` (semua baris);
- `retur = Σ sale_returns.total` (AKTIF);
- `adjustment = nilai_baru koreksi terakhir menurut HLC − total_servis`;
- `total_efektif = max(0, total + adj − retur)`;
- `sisa = max(0, total_efektif − paid)`.

Bila pembayaran melebihi total, dibuat `sync_conflicts` `pembayaran_melebihi_total` (status review).

### 2.8 `reportSummary(from, to)`
Filter memakai `waktu_service` dalam rentang [isoStartOfDay, isoEndOfDay] (zona toko) dan status ≠ VOID.
- Per nota: jasa/part/diskon setelah koreksi terakhir, `total = Σ(total_efektif + total_retur)` (nilai sebelum retur), dibayar, piutang, DPP, PPN, dan pajak diserap.
- Omzet part dan jasa memakai `marginRevenueSql` (porsi DPP efektif). Modal part = HPP×qty/1000. Modal jasa = batas×jumlah.
- Kas per metode = Σ `service_payments` berdasarkan `waktu` (termasuk pembayaran nota yang kemudian di-void, karena REFUND tercatat sebagai baris negatif) ditambah cash_ledger `archive_return`.
- Komisi = Σ (override ?? nominal) untuk nota yang tidak VOID. Gaji = Σ(nominal − potongan_hutang) berdasarkan `tanggal`.
- Retur (difilter menurut `created_at` retur): DPP jasa, DPP part, modal kembali, nilai ditagih, dan PPN, dari `sale_returns` dan `archive_returns` yang AKTIF. DPP, PPN, dan diserap neto = nilai nota − nilai retur (minimal 0).

### 2.9 `dashboard()`
`reportSummary(now, now)`, jumlah stok rendah, piutang (Σ sisa_bayar nota ditambah saldo awal piutang), stok negatif (`jumlah_milli < 0` ditambah konflik `stok_negatif` yang belum selesai), `listRecords` hari ini dan 8 terbaru. `todayRevenue = totalNet`, `todayCash = Σ kas per metode`.

### 2.10 `mergeCustomers(source → target)`
Dalam satu transaksi:
1. Target harus aktif. Source cukup ada (tidak harus aktif).
2. `estimates`, `work_orders`, dan `opening_receivables` dengan `customer_sync_id` milik source dipindahkan ke target (snapshot nama piutang ikut diganti).
3. Semua unit source, nota dengan customer_id source atau unit source, `followup_items`, dan `wa_message_logs` dipindahkan ke target (nota memakai HLC baru; snapshot `customer_nama` pada nota tidak berubah).
4. Source di-soft-delete.
5. Callback enqueue dipanggil untuk pelanggan, unit, nota, estimasi, order, dan saldo awal. Tidak ada callback untuk followup.

### 2.11 Stok (`saveStockItem`, `stockIn`, `stockOut`, `opname`)
- Hanya owner yang boleh menetapkan atau mengubah harga. Karyawan tidak bisa membuat barang baru.
- Edit stok lewat formulir memakai delta terhadap `stokAwalMilli` yang dilihat pengguna, sehingga penjualan yang terjadi selama formulir terbuka tidak tertimpa. Delta dicatat sebagai movement `KOREKSI`.
- Barang baru dibuat dengan stok 0, lalu movement `MASUK` sebesar stok awal dengan biaya = harga modal.
- Opname disimpan sebagai delta terhadap basis (stok saat hitung) dan menyimpan `opname_absolut_milli` serta `opname_basis_milli`.

### 2.12 Penomoran dokumen
`document_counters (device_id, doc_type, tanggal)` dinaikkan di dalam transaksi pemanggil. Kode perangkat terdiri dari 6 karakter acak (`device.kode_lokal`). Kode lama yang lemah dibuat ulang.

---

## 3. Skema utama dan relasi

Konvensi: setiap entitas tersinkron punya `sync_id UNIQUE`, `store_id`, `device_id`, `sync_hlc_wall/counter`, `created_at/updated_at/deleted_at`.

**Identitas dan akses**: `app_meta(key,value)`, `owner_identity(id=1)`, `licenses(id=1)`, `login_guards`, `employee_accounts` (username unik bila tidak dihapus), `employee_store_access (store_id, employee_sync_id) UNIQUE`, `permission_audits`, `devices`, `business_audits`, `audit_events`, `feature_audits`.

**Master**:
- `customers`
- `vehicle_or_units.customer_id → customers.id` (ON DELETE SET NULL)
- `stock_items`: kode unik bila aktif, barcode unik bila aktif, CHECK harga ≥ 0
- `harga_jasa`
- `suppliers`
- `supplier_items` dan `supplier_followups` (FK ke suppliers dan stock_items, CASCADE)
- `followup_items` (item_key unik bila status ≠ ARSIP) dan `followup_events` (CASCADE)
- `wa_message_logs`

**Transaksi penjualan**:
- `service_records`: `no_nota UNIQUE`, `request_id UNIQUE`. FK unit dan pelanggan memakai SET NULL. CHECK: semua nilai ≥ 0, `status ∈ {AKTIF, VOID}`, VOID wajib punya voided_at, `pajak_mode` dan `penanggung` harus valid.
- `service_jobs` / `service_parts`: FK `service_record_id` (CASCADE). CHECK: `diskon_alokasi ≤ subtotal`, `qty_retur_milli ≤ qty`.
- `service_payments`: `request_id UNIQUE`. `jenis ∈ {DP, PELUNASAN, REFUND}`. REFUND harus negatif, selain itu positif.
- `cash_ledger`: unik pada (store, sumber_entity, sumber_sync_id). `nominal ≠ 0`.
- `stock_movements`: unik pada (store, sumber_entity, sumber_sync_id, jenis) bila sumber tidak kosong.
- `stock_balances`, `stock_cost_state`: saldo turunan dan HPP rata-rata.
- `nota_adjustments`: koreksi absolut (`nilai_baru`). Yang dipakai adalah koreksi terakhir menurut HLC.
- `sale_returns`: request_id UNIQUE. `sale_return_items`: unik pada (return, line_type, line_sync_id). `sale_return_reversals`: satu reversal per retur.
- `service_record_mechanics`, `service_record_commissions` (unik pada record dan karyawan), `employee_debts` (terbayar ≤ nominal), `salary_payments` (unik pada (employee, cycle_start) dan pada cycle_key).
- `store_settings`, `store_features`, `estimates` (unik pada (store, nomor, versi)), `estimate_items`, `work_orders`, `work_order_status_log`, `document_counters`.
- Pembelian: `supplier_purchases` (FK supplier RESTRICT; total_dibayar ≤ total), `supplier_purchase_items` (unik pada (purchase, stock_sync)), `supplier_payments`, `supplier_purchase_returns`, `supplier_purchase_return_items`, `purchase_return_reversals`.
- Saldo awal: `opening_balances` (satu yang AKTIF per toko), `opening_balance_items`, `opening_payables` + `payable_payments`, `opening_receivables` + `receivable_payments`, `debt_reminder_logs`.
- PPN: `pajak_pembayaran` (masa sepanjang 7 karakter, `YYYY-MM`).
- Sinkronisasi: `sync_outbox`, `sync_inbox`, `sync_cursor`, `applied_deltas`, `sync_compensations`, `sync_conflicts` (satu baris open/review per entitas+alasan), `device_sync_status`, `day_digests`, `reconciliation_requests`.
- Arsip: `purged_documents`, `period_closings`, `archive_receipts`, `archive_documents`, `archive_index_tokens`, `archive_returns`, `archive_return_items`, `print_jobs`.

**Trigger pengunci**:
| Trigger | Fungsi |
|---|---|
| `trg_service_records_komponen_immutable` | Komponen biaya, pajak, snapshot JSON, hash request, dan snapshot nama/HP/nopol tidak boleh berubah |
| `trg_service_records_void_final` | VOID terminal: status, voided_at, reason, refund, total_efektif, koreksi, retur, dan sisa dikunci |
| `trg_service_jobs_snapshot_immutable` / `trg_service_parts_snapshot_immutable` | Snapshot baris dibekukan; hanya `qty_retur_milli` yang boleh berubah |
| `trg_sale_returns_immutable` | Hanya transisi AKTIF→VOID (beserta kolom void) yang diizinkan |
| `trg_sale_returns_refund_sekali` | `total_refund` hanya boleh diisi sekali dari 0 |
| `trg_sale_return_items_immutable` | Baris retur final |
| `trg_sale_return_items_batas` | Σ qty retur AKTIF per baris nota ≤ `qty_asal_milli` |
| `trg_purchase_void_final`, `trg_purchase_return_batas`, `trg_purchase_return_status_transition`, `trg_purchase_return_void_final` | Mekanisme yang sama untuk pembelian |
| `trg_pajak_pembayaran_void_final` | Pembayaran PPN VOID final |

Catatan: `archive_return_items` tidak punya trigger batas seperti `sale_return_items`. Batas qty retur atas nota yang sudah dipurge harus dijaga di kode service.

---

## 4. Ketergantungan ke modul lain

`app_database.dart` mengimpor `sync/crypto.dart` (`Hlc`, `nextHlc`, `sha256Hex`, `canonicalJson`), `approval_service`, `audit_service`, `backup_manifest`, `bengkel_profiles`, `backup_platform_*`, `feature_flags` (`FeatureGate.require`), `pajak`, `price_rules`, `secure_store`, `stock_ledger`, `store_settings`, dan `store_registry`. Enqueue sinkronisasi diinjeksi lewat callback (`SyncService` di UI).
`startup.dart` bergantung pada `dev/dummy_seed`, `backup_scheduler`, dan `sync_scheduler`.
`app_state.dart` bergantung pada `feature_flags`, `license_service`, `pin_service`, `restore_lock`, dan `store_settings`.
`main.dart` bergantung pada `ui/startup_recovery`. `app.dart` bergantung pada `ui/entry_gate`, `ui/theme`, dan `restore_lock`.
Pemanggil utama: `ui/screens/pos_screen.dart`, `history_screen.dart`, `data/order_service.dart` (konversi estimasi), `data/sale_return_service.dart`, `data/note_sync.dart`, dan `data/store_service.dart`.

---

## 5. Dugaan bug / cacat logika (sudah diverifikasi dari kode)

### B1. Komisi tetap terpotong setelah retur dibatalkan (reversal). Tingkat: sedang
- Lokasi: `data/app_database.dart:3329-3333` dan `3357-3361`.
- Masalah: subquery jumlah retur hanya memfilter `sr.deleted_at IS NULL` dan tidak memfilter `sr.status = 'AKTIF'`.
- Pemicu: `data/sale_return_service.dart:502-512` mengubah retur menjadi `VOID`, lalu `:622` memanggil `recalculateRecordCommissions`. Qty dari retur yang sudah VOID masih dianggap "returned".
- Skenario: nota jasa Rp100.000, mekanik PERSEN 10% (komisi Rp10.000). Retur jasa penuh menurunkan komisi ke Rp0. Retur itu kemudian dibatalkan, dan komisi seharusnya kembali Rp10.000, tetapi tetap Rp0.
- Pembanding: trigger `trg_sale_return_items_batas` (`schema.dart:1190`) dan `recalculateRecordTotals` (`app_database.dart:3600`) sudah memfilter `status = 'AKTIF'`.

### B2. Izin operator dari toko lama terbawa saat pindah toko gagal di tengah jalan. Tingkat: sedang
- Lokasi: `state/app_state.dart:147-158`.
- Masalah: `refreshOperatorAccess` melempar `StateError` ("tidak memiliki akses" / "akses sudah dicabut") tanpa mengosongkan `operator`. Hanya kasus akun nonaktif (`:132-135`) yang mengosongkannya.
- Pemicu: di `ui/home_shell.dart:236-254` dan `ui/screens/stores_screen.dart:71-87`, `StoreService.switchStore` sudah sukses mengganti DB sebelum `reloadStore()` melempar error. Blok `catch` hanya menampilkan snackbar.
- Skenario: karyawan punya akses toko A dan B. Pemilik mencabut akses B (`aktif = 0`), tetapi `operator.storeIds` di sesi masih memuat B. Karyawan memilih B: DB beralih ke B, refresh melempar error, dan sesi tetap aktif dengan izin dari toko A di atas data toko B.

### B3. Refund void memakai satu metode untuk seluruh pembayaran. Tingkat: sedang (rekonsiliasi kas)
- Lokasi: `data/app_database.dart:4371` dan `4388`.
- Masalah: REFUND dan cash_ledger memakai `metode_bayar` nota.
- Skenario: nota DP Rp100.000 TRANSFER (`metode_bayar = TRANSFER`), lalu pelunasan Rp200.000 CASH lewat `settleReceivable`, lalu void. REFUND −Rp300.000 tercatat TRANSFER. Laporan kas per metode menunjukkan CASH +Rp200.000 dan TRANSFER −Rp200.000, padahal kas laci seharusnya 0.

### B4. Komisi NOMINAL berubah tidak konsisten saat dihitung ulang. Tingkat: rendah
- Lokasi: saat dibuat (`app_database.dart:3241-3242`), komponen jasa diberikan bila `jobs.isNotEmpty`. Saat dihitung ulang (`:3448`), syaratnya `netJasa > 0`.
- Skenario: nota berisi jasa gratis (harga 0 dengan alasan) dan part, mekanik NOMINAL jasa Rp10.000 dan barang Rp5.000. Saat dibuat, komisi Rp15.000. Setelah retur sebagian part, komisi dihitung ulang menjadi Rp5.000; komponen jasa hilang walaupun jasanya tidak diretur.

### B5. Tanggal "hari ini" dan nomor nota memakai tanggal perangkat, bukan zona toko. Tingkat: rendah
- Lokasi: `dashboard()` `app_database.dart:5046-5047`, `5080` (`DateTime.now()` diteruskan ke `isoStartOfDay`, yang membaca field year/month/day lokal perangkat), `allocateDocumentNumber` `:3681`, `allocateQueueNumber` `:3719`, `_warrantyFields` `:3806`, `claimWarranty` `:3913`.
- Pembanding: `todayKey()` (`core/dates.dart:39`) memakai `storeWallTime`.
- Skenario: toko diset WITA, perangkat diset WIB. Pukul 00:30 WITA perangkat masih menunjukkan tanggal kemarin, sehingga dashboard "hari ini" menampilkan data kemarin dan nomor nota memakai tanggal kemarin.

### B6. Downgrade aplikasi menghapus seluruh data. Tingkat: tinggi bila sudah ada pengguna produksi; saat ini disengaja (komentar menyebut "belum ada pengguna")
- Lokasi: `app_database.dart:692-700` menghapus berkas DB bila penanda versi > 1. `:542-569` (`onDowngrade`) men-DROP semua tabel. `_upgradeSchema` (`:713-719`) tidak memigrasi kolom, hanya `CREATE IF NOT EXISTS`.
- Akibat: memasang APK lama di atas APK baru (yang skemanya v2) menghapus semua data lokal tanpa konfirmasi. Ini perlu diganti dengan migrasi nyata sebelum rilis.

### B7. Laten: `request_id` pembayaran bisa bentrok. Tingkat: rendah
- Lokasi: `app_database.dart:3021`, `'${requestId ?? noNota}-bayar'`.
- Masalah: bila pemanggil mengirim `requestId: ''`, hasilnya `-bayar` untuk setiap nota, sehingga nota berbayar kedua gagal karena UNIQUE. Selain itu nilainya tidak di-trim, berbeda dengan `request_id` nota (`:2828`).
- Pemanggil saat ini (`pos_screen.dart:1007`, `order_service.dart:828`) selalu mengirim nilai non-kosong, jadi belum memicu bug.

### B8. Laten: `claimWarranty` dengan `actor == null`. Tingkat: rendah
- Lokasi: `app_database.dart:3876` (`_requireStatusChange` lolos bila actor null) dan `:3934` (`actor!.label`).
- Akibat: Null-check error setelah UPDATE, sehingga transaksi di-rollback. UI meneruskan `AppState.instance.operator` (`history_screen.dart:598`). Bug ini hanya terjadi bila sesi kosong.

### B9. `createTransaction` menerima `customerId` yang sudah dihapus atau tidak ada. Tingkat: rendah
- Lokasi: `app_database.dart:2687-2700` dan `2825-2826`.
- Akibat: bila baris pelanggan tidak ditemukan, `customer_id` tetap diisi `customerId` sehingga INSERT gagal oleh FK (pesan SQLite mentah). Pelanggan yang sudah soft-delete tetap diterima tanpa pemeriksaan `deleted_at`.

### Perlu dicek (belum dapat dipastikan dari file yang saya baca)
- **mergeCustomers dan followup**: `followup_items` dan `wa_message_logs` dipindahkan (`:1423-1439`) tetapi tidak ada callback enqueue. Grep `sync/` tidak menemukan `followup_items`. Sinkronisasi followup mungkin ditangani `FollowupService.scheduleSync`; perlu dicek apakah perangkat lain menerima perpindahan ini.
- **HLC nota untuk klaim garansi dan unit diambil**: `claimWarranty` (`:3922`) dan `markUnitTaken` (`:3978`) memperbarui `service_records` tanpa menaikkan `sync_hlc_*`. Perlu dicek di `sync_service`/`note_sync` apakah aksi `warranty`/`taken` membutuhkan HLC baris yang lebih baru agar menang di perangkat lain.
- **Komisi mode NOMINAL**: setiap mekanik menerima nilai penuh, tidak dibagi (`:3240-3243`). Mungkin memang disengaja; perlu konfirmasi aturan bisnis.
- **Ringkasan `service_payments` tanpa filter**: `recalculateRecordTotals` (`:3592`), `settleReceivable` (`:4579`), dan laporan kas (`:4716`) menjumlahkan `service_payments` tanpa filter `deleted_at`/`voided_at`. Saat ini tidak ada kode di lib yang mengisi kolom tersebut, jadi aman; bila kelak ada soft-delete pembayaran, angka akan salah.
- **`deleteLocalDatabases`**: berkas semua toko dihapus, tetapi entri `StoreRegistry` tidak dibersihkan (`:276-299`). Perlu dicek apakah toko "hantu" muncul setelah logout.
- **Restore ke perangkat lain**: `device.kode_lokal` dan `document_counters` ikut tersalin. Bila dua perangkat aktif memakai salinan yang sama, nomor nota bisa sama dan `no_nota UNIQUE` bentrok saat sinkronisasi. Perlu dicek apakah alur restore membuat ulang kode perangkat.
- **Kinerja `nextSyncHlc`**: setiap pemanggilan menjalankan 20 query `MAX(...)` tanpa indeks di kolom HLC (`:1103-1128`), dan fungsi ini dipanggil berulang per part, per komisi, dan seterusnya di dalam satu transaksi. Dengan data dua tahun, transaksi bisa terasa lambat.
- **`StockItem.jumlah`** (`models.dart:139`) memakai `~/ 1000`, yang membulatkan ke arah nol, sehingga stok −0,5 tampil sebagai 0. Berbeda dengan `wholeQuantity` di `core/quantity.dart`. Dampaknya kecil karena label memakai `jumlahMilli`.
- **`jatuhTempoLewat` dan `warrantyActive`** (`models.dart:285-310`) memakai `DateTime.now()` perangkat, bukan zona toko (sama dengan B5).
