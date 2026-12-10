# 04 — Order, Pengingat, Cadangan, Toko

Cakupan: 24 file di `pusatkupos/lib/data/` (total 9.845 baris), semuanya dibaca sampai baris terakhir.
Referensi baris memakai format `file:baris`. Fungsi bantu tanggal yang sering disebut ada di `lib/core/dates.dart`:
`nowIso()` = UTC ISO; `isoStartOfDay/isoEndOfDay` = batas hari **zona toko** dalam UTC;
`localTime()` = waktu dinding toko (DateTime ber-flag UTC yang sudah digeser offset toko);
`startOfDay()` = mengambil field y/m/d lalu membuat DateTime **lokal perangkat**.

---

## 1. Ringkasan tujuan tiap file

| File | Baris | Tujuan |
|---|---|---|
| `order_service.dart` | 1302 | Estimasi (buat, revisi, batal, konversi ke nota), order kerja (buat, ubah status, log status), laporan selisih estimasi vs nota, estimasi kedaluwarsa. |
| `followup_service.dart` | 1765 | Pengingat pelanggan via WhatsApp: membangun item dari nota (prospek, servis berkala, garansi, piutang, unit selesai), aturan boleh/tidak follow up, kuota WA gratis 20 kredit, pesan WA, arsip otomatis. |
| `backup_service.dart` | 1592 | Backup manual (passphrase/portable) dan otomatis (folder app + Telegram), enkripsi AES-256-GCM/PBKDF2, restore format 1/2 (satu toko) dan 3 (multi-toko), audit restore. |
| `backup_platform.dart` | 3 | Re-export `readFile`, `fileExists` dari implementasi io/stub. |
| `backup_platform_io.dart` | 359 | Operasi berkas nyata: tulis/baca DB, ruang disk (`df`/PowerShell), salinan pengaman `.bak-*`, pertukaran atomik `.old` + penanda `.restore.ok`, pemulihan restore terputus, folder & rotasi backup. |
| `backup_platform_stub.dart` | 67 | Versi web: hampir semua operasi melempar `UnsupportedError` atau no-op. |
| `backup_manifest.dart` | 138 | Struktur manifest & inventaris tabel (rows + sha256), validasi versi skema/kontrak, pembanding inventaris. |
| `backup_scheduler.dart` | 85 | Timer 1 menit; menjalankan backup harian setelah jam yang diatur, menyusulkan bila terlewat, retry Telegram tiap ≥10 menit. |
| `restore_lock.dart` | 30 | Kunci tunggal (ChangeNotifier) selama restore. |
| `purge_service.dart` | 276 | Purge nota lama (>365 hari, lunas/void, sudah tersinkron, periode FINAL, receipt arsip valid); dimatikan default lewat `purge.enabled`. |
| `period_closing_service.dart` | 226 | Tutup buku bulanan (snapshot agregat + hash), otomatis untuk bulan lalu setelah tanggal 8, hanya perangkat owner. |
| `reconciliation_service.dart` | 228 | Digest harian nota+pembayaran (hash) untuk dibandingkan antar perangkat; publish 30 hari tiap 6 jam, hari ini setiap kali. |
| `receipt_service.dart` | 595 | Merender struk (blok header/meta/items/totals/payment/warranty/bank/footer), struk contoh, banner VOID/pelunasan. |
| `receipt_settings.dart` | 87 | Muat/simpan template struk v2 (JSON di `app_meta`), migrasi dari 25 kunci `receipt.*` lama. |
| `receipt_template.dart` | 522 | Model template struk, default, (de)serialisasi, validasi & sanitasi. |
| `print_queue_service.dart` | 221 | Antrean cetak per nota (`print_jobs`): PENDING/FAILED/PRINTED/SUPERSEDED. |
| `store_registry.dart` | 227 | `registry.db` di luar DB toko: daftar toko, path DB, toko aktif. |
| `store_service.dart` | 226 | Daftar/aktif/buat toko (Premium + Google + batas lisensi), pindah toko diserialkan. |
| `store_settings.dart` | 668 | Konstanta jenis transaksi/tahap/status order, transisi status, `StoreSettings` (izin peran, pajak, zona waktu, spesialisasi), simpan & terapkan remote (HLC). |
| `store_platform_io.dart` | 8 | Buat folder toko, cek berkas toko. |
| `store_platform_stub.dart` | 3 | Versi web (no-op / selalu true). |
| `feature_flags.dart` | 405 | Katalog fitur opsional per toko, cache fail-closed, set/terapkan remote (HLC + tie-break device_id), audit. |
| `bengkel_profiles.dart` | 462 | Katalog jenis bengkel (10 spesialisasi), contoh jasa + interval, jenis unit/komponen dan pilihan formulir. |
| `supplier_service.dart` | 350 | CRUD supplier, relasi barang–supplier (tombstone), daftar stok menipis, status tindak lanjut pemesanan. |

---

## 2. Alur penting

### 2.1 Estimasi → revisi → nota (`order_service.dart`)
1. **Buat** `createEstimate` (238): gerbang fitur `estimasi`, jenis `estimasi_saja` aktif, izin `buat_estimasi`, `roleCanSelect`. Bila `simpanEstimasiLepas` mati → return `null` (hanya dicetak, 265).
2. Validasi per baris (329–432): qty > 0, part wajib dari stok, harga nol butuh persetujuan + alasan, harga di atas tarif katalog ditolak (tarif basi), di bawah tarif wajib alasan. Modal diambil dari katalog/stok, bukan dari input.
3. Persetujuan: owner langsung; non-owner pakai PIN owner / rahasia penanggung jawab (`ApprovalService`). Diskon + `approvalDiscount` wajib persetujuan (433).
4. `PriceRules.allocate` membagi diskon ke baris; pajak dihitung `PajakSnapshot.hitung` dari total setelah diskon; `total` = total ditagih (termasuk PPN).
5. Nomor `E…` dari `allocateDocumentNumber`; `masa_berlaku` = sekarang + N hari (min 1) sebagai ISO **lokal tanpa Z** (576).
6. **Revisi**: `revisiDariSyncId` → estimasi asal harus `aktif`, cek bentrok `nomor+versi`, asal diubah `direvisi`, baru dibuat dengan nomor sama `versi+1` (466–503).
7. **Batal** `cancelEstimate` (1150): hanya `aktif` & belum punya nota; dicatat di `permission_audits`.
8. **Konversi** `convertEstimateToNote` (654): cek `aktif` dan belum kedaluwarsa; baris estimasi menjadi `JobDraft`/`PartDraft` dengan `harga_input` (harga sebelum diskon) + diskon estimasi; tarif jasa yang berubah ditandai `hargaBebas`; snapshot pajak estimasi dipakai ulang (divalidasi ulang oleh `createTransaction`). Lalu `AppDatabase.createTransaction(requestId: 'estimasi:<syncId>', estimateSyncId, totalEstimasiTerakhir)`.
   - **Perlindungan konversi dua kali** (dicek di `app_database.dart:3146-3163`): di dalam transaksi nota, `UPDATE estimates SET status='dikonversi' … WHERE sync_id=? AND status='aktif'`; bila baris terubah ≠ 1 → lempar error dan seluruh nota di-rollback. `requestId` deterministik juga membuat ketukan ganda idempoten. Jadi dua konversi pada **perangkat yang sama** aman. Dua perangkat offline yang mengonversi estimasi yang sama masing-masing akan membuat nota → perlu dicek di modul sync (bukan cakupan file ini).
9. Laporan: `varianceReport` (selisih `total_servis` – `total_estimasi_terakhir`; keduanya sudah termasuk pajak, konsisten), `unconvertedByCashier`, `expiredEstimates`.

### 2.2 Order kerja & status
- `createWorkOrder` (844): gerbang `order_kerja`, izin `buat_order`. Snapshot mode (`modeSaatDibuat`) disimpan; tahap aktif bila snapshot **dan** pengaturan toko sama-sama aktif. Nomor `WK…` dan nomor antrean opsional per tahap. Status awal `antri` (tahap pengerjaan aktif) atau `dibuka`.
- Log status awal hanya ditulis bila `enqueueStatus != null` (941).
- `changeStatus` (987): status yang sah tergantung snapshot (`workOrderStatuses` vs `workOrderStatusesMinimal`); izin `ubah_status`; status terkini dibaca dari log (HLC terbaru) atau kolom. Transisi di luar `allowedWorkOrderTransitions` (`store_settings.dart:66`) hanya untuk owner dan dicatat ke `sync_conflicts` (`transisi_status_dilarang`). Batal saat sudah dikerjakan hanya owner. `selesai` mengisi `waktu_selesai`.

### 2.3 Pengingat pelanggan (`followup_service.dart`)
**Sumber** (`_buildSources`, 1022) dari nota non-VOID, dikelompokkan per unit (unit `SPAREPART` dilewati), nota terbaru dulu:
- `unit:<unitId>` (satu kunci, jenisnya bergantian):
  - `unit_selesai` bila nota terbaru `unit_ditinggal` & belum diambil (jatuh tempo hari ini).
  - `garansi` bila ada nota bergaransi belum diklaim: aktif dari H-`garansiAkanHabisHari` sampai `expiry + garansiArsipHari`; stage 1 sebelum habis, 2 setelah habis.
  - `prospek` pada milestone 30/60/90 hari (dapat diatur) setelah tanggal ambil/servis; indeks milestone = `stage`.
- `servis:<unit>:<jasa|part>:<id/nama>` — `servis_berkala` dari baris jasa/part ber-`interval_servis_bulan`; jatuh tempo = tanggal servis + interval × (stage+1); dibuat bila jatuh tempo ≤ hari ini + `servisBerkalaAwalHari`.
- `piutang:record:<id>` — sisa bayar > 0, jatuh tempo = tanggal referensi + `piutangJedaHari`.

**Sinkron item** (`syncItems`, 434): item aktif diperbarui; bila sumber berubah (nota/jatuh tempo/jenis) dan status tertutup → siklus baru `BARU`. Sumber baru dibuat kecuali ada arsip manual untuk nota yang sama. Item aktif yang sumbernya hilang → `ARSIP` dengan `autoArchiveReason`.

**Boleh follow up** (`_toRow`, 1381) berurutan: fitur aktif → item tidak tertutup → consent WA → bukan DNC (kecuali piutang) → nomor valid → jeda `cooldownHari` → `tunda_sampai` → jam kirim (`jamMulai–jamSelesai`, mendukung lintas tengah malam) → maks pesan/hari → maks pesan prospek+servis per 30 hari → prioritas: piutang > garansi > servis berkala > prospek → unit masih di bengkel → garansi yang sudah ditanggapi.

**Follow up** (`followUp`, 696): cek kuota lokal, gabungkan item sejenis milik pelanggan yang sama (`_mergeGroup`) jadi satu pesan, buat link `wa.me`. Dalam transaksi: kuota +1 (gratis), status → `SUDAH_FOLLOWUP`, `stage+1`, `no_response_count+1`, log `wa_message_logs`, arsip otomatis bila `no_response_count ≥ maksTidakMerespons` (kecuali piutang/janji). Setelah commit, kuota remote dikonsumsi (relay `followupQuota`, timeout 4 detik).

**Kuota WA**: 20 kredit gratis (`_freeQuotaLimit`), disimpan di `app_meta` `followup.wa_used`; kode identitas kuota disamarkan base64 di `ops.arsip_sesi`. Premium tanpa batas. `quotaStatus()` menyelaraskan dengan relay (server memakai GREATEST).

**Ubah status** (`changeStatus`, 848): aturan per jenis (servis berkala/garansi hanya AKAN_DATANG/MASIH_KENDALA/TIDAK_DATANG/SELESAI/ARSIP dan harus sudah di-follow up; piutang hanya keluar lewat pelunasan; JANJI_BAYAR butuh tanggal; ARSIP butuh alasan; MASIH_KENDALA menunda `belumBisaHari`).

**Jadwal**: tidak ada timer sendiri; `scheduleSync()` (348) dipanggil dari luar dan error diabaikan.

### 2.4 Cadangan & pemulihan
**Backup** (`_buildArchive`, 331): setiap toko di registry diekspor ke SQLite polos (`exportPortableCopy` / `sqlcipher_export` / `VACUUM INTO`; toko nonaktif tanpa SQLCipher: checkpoint lalu salin berkas), dicek total ≤ 512 MB, dienkripsi AES-256-GCM dengan kunci PBKDF2-SHA256 210.000 iterasi (salt/nonce acak per toko), dikemas ZIP `stores/<i>.db.enc` + `manifest.json` (format 3, versi skema/kontrak, `owner_id`, inventaris tabel).
- Manual `createBackup`: passphrase pengguna (≥8, scope `portable`) atau passphrase otomatis (scope `auto`, hanya bisa dipulihkan di perangkat yang punya passphrase di SecureStore). Disimpan via dialog `FilePicker.saveFile`.
- Otomatis `createAutomaticBackup`: ke `<appSupport>/backup/pusatkupos_<stamp>.zip`, simpan 30 terbaru, opsional unggah Telegram (≤50 MB, token di SecureStore, disamarkan di pesan error); gagal unggah → `telegram_pending=1` lalu di-retry scheduler.
- Scheduler (`backup_scheduler.dart`): tiap menit; jika sudah lewat jam backup hari ini, percobaan terakhir > 10 menit lalu, dan backup lokal terakhir sebelum jadwal hari ini → backup; jika sudah, coba ulang Telegram yang tertunda.

**Restore** (`restoreBackup`, 812): ambil `RestoreLock`, hentikan scheduler sync & backup lalu tunggu idle. Validasi: ukuran arsip, manifest, versi skema/kontrak, `owner_id` harus sama dengan owner lokal, **penjaga outbox** (tolak bila ada antrean `pending/failed` lebih baru dari backup pada DB aktif).
- Format 1/2 (satu DB): dekripsi → checksum → header SQLite → tulis staging `.restore.plain` → inspeksi tabel wajib → migrasi salinan → salin/enkripsi ke `.restore.tmp` → validasi → `backupExistingDatabase` (`.bak-<stamp>`) → tutup DB → `replaceDatabase` → `reopen` → integrity_check & user_version → `commitReplacedDatabase`. Setelahnya `device.seq_floor` = max(seq lama, floor lama, seq baru), kode perangkat baru, `sync.restore_requires_bootstrap=1`.
- Format 3 (multi-toko): setiap toko di-staging & divalidasi (termasuk inventaris manifest) dulu; bila satu gagal, semua staging dibuang. Lalu salinan pengaman, tutup DB, `replaceDatabase` semua toko, `commit` semua, `StoreRegistry.replaceAll` (registry diganti total dengan daftar dari arsip), lalu tiap toko dibuka (`switchStore`) untuk set seq floor/kode perangkat/bootstrap, kembali ke toko aktif dari manifest.

**Pemulihan restore terputus** (`backup_platform_io.dart:230 recoverInterruptedRestore`, dipanggil di setiap `AppDatabase._open`, `app_database.dart:632`, dan di awal `replaceDatabase`):
- `.old` ada tanpa `.restore.ok` → kembalikan `.old` (restore dianggap belum terverifikasi).
- `.old` + `.restore.ok` → buang `.old`.
- DB aktif hilang tanpa `.old` → pakai `.bak-*` terbaru.
- Staging `.restore.tmp/.plain` selalu dibuang, tidak pernah dipromosikan.

### 2.5 Purge / arsip
`PurgeService.run` hanya berjalan bila semua gerbang terpenuhi (`purge.enabled`, escrow terverifikasi, uji restore arsip, Premium, sync < 24 jam, snapshot stabil 7 hari). Kandidat: nota > 365 hari, VOID atau LUNAS tanpa sisa, sudah tersinkron, tanpa retur aktif/order terbuka/konflik/outbox tertunda, periodenya FINAL, receipt arsip terverifikasi. `_purgeOne` menghapus anak-anak nota + salinan arsip lokal, mencatat `purged_documents` dan audit. Server arsip tidak pernah dihapus. Batch 5 nota.

### 2.6 Tutup periode
`maybeAutoClose` (perangkat owner, tanggal toko ≥ 8) menutup bulan lalu bila belum ada FINAL. `close(periode)` menghitung agregat dari `reportSummary` (sumber sama dengan layar Laporan), hash kanonis; bila hash sama dengan revisi terakhir → tidak berubah; jika beda → revisi baru `rev+1`, audit, enqueue sync.

### 2.7 Rekonsiliasi
`digestFor(tanggal)` meng-hash keadaan akhir nota (status, void, total, koreksi, retur, efektif, dibayar, sisa) + seluruh baris pembayaran pada hari itu. `publishRecent` menyimpan ke `day_digests` (per store + relay device) dan enqueue hanya bila berubah. `openRequests` membaca permintaan rekonsiliasi yang belum selesai.

### 2.8 Struk & antrean cetak
- Template v2 (`receipt.template.v2` JSON); bila kosong/rusak → migrasi dari kunci lama. Lebar 58 mm → 32 kolom, 80 mm → 48 kolom. Urutan & visibilitas blok, label kustom (≤20 char), baris tambahan (≤5 × 80 char), salinan 1–3, codepage, logo.
- `ReceiptService._render`: variabel `{{no_nota}}` dsb. untuk baris tambahan; harga acuan dicetak bila beda; riwayat pembayaran ditampilkan bila >1 pembayaran atau kredit; kembalian dari kolom tersimpan; banner PELUNASAN/VOID.
- `PrintQueueService`: satu job PENDING/FAILED dipakai ulang per nota; sukses → PRINTED dan job FAILED lain → SUPERSEDED.

### 2.9 Multi-toko & pindah toko
- `registry.db` (sqflite_ffi) di root data: tabel `stores`, `registry_meta.active_store_id`. Toko default `utama` = DB lama.
- `createStore`: Premium + login Google + `storeLimit` lisensi; nama unik; DB baru `stores/<id>.db` dengan menyalin owner/lisensi/akun.
- `switchStore` diserialkan lewat `_switchQueue`; hentikan `SyncScheduler`, tunggu sync idle, `AppDatabase.switchStore` (rollback ke toko lama bila gagal buka), set aktif, bersihkan cache lisensi.

### 2.10 Pengaturan toko & fitur
- `StoreSettings`: jenis transaksi aktif, tahap order, simpan estimasi, persetujuan diskon, kendaraan wajib, approver, izin per peran (`roleAllows` → peta tersimpan, lalu default peran bawaan), preset (`layanan_langsung` mematikan order kerja & status pengerjaan; `order_lengkap` menyalakan semua), PPN, zona waktu, spesialisasi. Hanya owner yang boleh `save`; perubahan PPN diaudit. `applyRemote` memakai HLC (lokal menang bila ≥) dan menolak tarif pajak tidak sah.
- `FeatureFlags`: cache per toko, **fail-closed** (mati sampai `load()` untuk toko aktif). `setEnabled` hanya owner, fitur anak perlu induk aktif, audit ke `business_audits` + `feature_audits`. `acceptsRemoteAt`: data remote yang dibuat sebelum fitur dimatikan tetap diterima.

### 2.11 Supplier
Supplier unik per nama (case-insensitive); hapus = tombstone supplier + relasi + tindak lanjut. `syncItemSuppliers` menghidupkan kembali relasi lama alih-alih menumpuk baris. `lowStockItems`: stok ≤ `stok_minimum` (atau 3 bila 0). `setFollowupStatus`: DIPESAN/DIKIRIM/TIDAK_TERSEDIA/ARSIP.

---

## 3. Ketergantungan ke modul lain

- **`app_database.dart`** (hampir semua file): `db`, `getSetting/setSetting`, `nextSyncHlc`, `allocateDocumentNumber`, `allocateQueueNumber`, `deviceCode`, `createTransaction` (konversi estimasi), `recordDetail` (struk), `reportSummary` (tutup buku), ekspor/inspeksi/migrasi/enkripsi salinan DB, `switchStore`, `checkpoint`, `close/reopen`.
- **auth**: `operator.dart`, `permissions.dart` (izin `buat_estimasi`, `buat_order`, `followup`, supplier); `approval_service.dart`; `access_control.dart` (peran bawaan).
- **Harga & pajak**: `price_rules.dart` (`PriceLine`, `PriceRules.allocate`, `PriceRuleViolation`), `pajak.dart` (`PajakSnapshot`, `PajakConfig`), `models.dart` (`JobDraft`, `PartDraft`, `StockItem`, `RecordDetail`).
- **core**: `dates.dart`, `ids.dart` (`newSyncId`, `newDeviceCode`), `money.dart`, `phone.dart`, `wa_link.dart`, `app_config.dart` (URL relay, versi app), `app_log.dart`.
- **sync**: `sync_service.dart` (store id, relay device token, enqueue tutup buku, `whenIdle`), `sync_scheduler.dart`, `relay_client.dart` (kuota follow up), `archive_service.dart` (receipt arsip untuk purge), `crypto.dart` (`sha256Hex`, `canonicalJson`).
- **Lainnya**: `license_service.dart` (Premium, owner id, klaim batas toko), `secure_store.dart` (passphrase backup, token Telegram, kunci tanda tangan owner), `session_service.dart`, `audit_service.dart`, `printer/` (`receipt_builder.dart`, `printer_service.dart`, `printer_config.dart`).
- Paket: `sqflite`, `sqflite_common_ffi` (registry), `archive`, `crypto`, `cryptography`, `file_picker`, `http`, `path_provider`, `intl`.

---

## 4. Dugaan bug / cacat logika

### B1 — TINGGI: Restore backup format 1/2 diam-diam dibatalkan oleh `reopen()` tetapi dilaporkan sukses
- Lokasi: `backup_service.dart:1044-1063` bersama `app_database.dart:727-730` dan `app_database.dart:632`, `backup_platform_io.dart:236-251`.
- Bukti: `replaceDatabase` (io:151) memindahkan DB lama ke `<path>.old` dan berkas hasil restore ke `<path>`, **tanpa** penanda `.restore.ok`. Baris berikutnya `db.reopen()` → `close()` + `_open()` → `_open` memanggil `recoverInterruptedRestore(_path)` lebih dulu. Fungsi itu melihat `.old` ada dan penanda belum ada → **menghapus berkas hasil restore** (io:246) lalu mengembalikan `.old`. `integrity_check` dan `user_version` lalu dijalankan pada DB **lama** (lolos), `commitReplacedDatabase` menemukan `.old` sudah tidak ada → return false tanpa error. Fungsi mengembalikan `ok: true` "Backup dipulihkan", ditambah kode perangkat baru dan flag bootstrap pada data lama.
- Skenario: pengguna memulihkan arsip lama (format 2, buatan versi sebelum multi-toko) setelah kehilangan data → aplikasi bilang berhasil, tetapi data yang tampil tetap data sebelum restore. Pengguna mengira sudah pulih lalu menghapus berkas backup lain.
- Format 3 (`_restoreMultiStore`) tidak terkena karena semua `commitReplacedDatabase` dijalankan (1421-1423) sebelum DB dibuka lagi. Tidak ada tes `restoreBackup` di `test/` (hanya `baseline_backup_test.dart`, `stage7_backup_test.dart` yang tidak memanggilnya).

### B2 — SEDANG: Restore multi-toko menghapus dari registry toko yang tidak ada di arsip, dan penjaga outbox hanya memeriksa toko aktif
- Lokasi: `store_registry.dart:160-183` (`replaceAll` menghapus semua baris `stores`), dipanggil `backup_service.dart:1476`; penjaga `backup_service.dart:1128-1145` hanya query `AppDatabase.instance.db` (toko aktif).
- Skenario: backup dibuat saat ada 1 toko; sesudahnya pemilik membuat toko ke-2 dan bertransaksi. Restore backup lama → toko ke-2 hilang dari daftar (berkas `stores/<id>.db` tetap di disk tetapi tak bisa diakses dari UI). Antrean sync toko ke-2 yang belum terkirim juga tidak ikut dicek oleh penjaga outbox. Data tidak terhapus fisik, tetapi "hilang" bagi pengguna.

### B3 — SEDANG (perlu dicek di sisi relay): Restore multi-toko tidak mempertahankan `seq` outbox tertinggi sebelum restore
- Lokasi: `backup_service.dart:1507-1511` vs jalur satu toko `backup_service.dart:1032-1034, 1086-1090`.
- Bukti: jalur satu toko sengaja menyimpan `oldMaxSeq`/`oldFloor` dari DB lama sebelum diganti; jalur multi-toko hanya memakai floor & max seq dari DB **hasil restore**. Seq yang sudah terkirim setelah backup dibuat dapat dipakai ulang. Kode perangkat lokal diganti, tetapi `sync.relay_device_id` ikut terpulihkan dari arsip; bila relay mendeduplikasi per (device, seq), amplop baru bisa diabaikan. Perlu dicek semantik seq di relay.

### B4 — SEDANG: Progres stage prospek/servis berkala hilang setelah item diarsip otomatis, sehingga pengingat lama muncul lagi
- Lokasi: `followup_service.dart:1063-1068, 1122-1151, 1165-1178, 542-552`.
- Bukti: stage hanya dibaca dari item **aktif** (`activeByKey` tidak memuat item `ARSIP`, 444-451). Setelah `followUp` menaikkan stage prospek ke 1, `syncItems` berikutnya menghitung milestone 60 hari; karena belum jatuh tempo, sumber tidak dibuat → item diarsip dengan `autoArchiveReason`. Pada hari ke-60, tidak ada item aktif → stage dihitung 0 → sumber prospek stage 0 (jatuh tempo hari ke-30, tampil "terlambat") dibuat sebagai item baru (`no_response_count` kembali 0), karena arsip otomatis tidak dianggap "arsip manual" (511-516). Pola sama untuk `servis_berkala` (stage → `servisStage` 0, jatuh tempo interval pertama yang sudah lewat).
- Skenario: pelanggan di-follow up hari ke-30, lalu hari ke-60 muncul item baru "jatuh tempo 30 hari" yang terlambat; setelah 90 hari siklus berulang karena `stage` kembali 0, dan pembatas "tidak merespons 3 kali" ikut ter-reset. Pembatas pesan per hari/bulan tetap membatasi frekuensi, tetapi daftar dan tanggal yang tampil salah.

### B5 — SEDANG: Prospek 60/90 hari tidak pernah dibuat bila nota bergaransi sudah lewat masa arsip garansi
- Lokasi: `followup_service.dart:1086-1138`.
- Bukti: bila `warranty != null` dan `today.isAfter(archiveAfter)`, blok `if (!today.isAfter(archiveAfter))` dilewati dan tidak ada cabang `else` → tidak ada sumber `prospek`. Cabang prospek hanya ada di dalam blok itu (1122) atau saat tidak ada garansi (1139).
- Skenario: garansi servis 30 hari, `garansiArsipHari` 7 → mulai hari ke-38 kunci `unit:<id>` tidak punya sumber dan diarsip otomatis; milestone prospek hari ke-60 dan ke-90 tidak pernah muncul. Ini terus berlaku sampai ada nota baru (atau nota bergaransi tersebut ditandai "Sudah claim").

### B6 — RENDAH: Toggle "Koreksi nota" dan "Retur" pada template struk tidak tersimpan
- Lokasi: `receipt_template.dart:439-450` (`defaultTotalFields` tanpa `koreksi`/`retur`) dan `receipt_template.dart:240-243, 485-494` (`_flags` hanya menyimpan kunci yang ada di fallback).
- Bukti: `receiptTotalFields` (18-31) menampilkan kedua saklar dan `toJson` menulisnya, tetapi `fromJson` membuangnya. `receipt_service.dart:298` lalu memakai `?? true`. Pemilik mematikan "Retur" → setelah dimuat ulang tetap tercetak.

### B7 — RENDAH: Rentang hari rekonsiliasi memakai zona perangkat, bukan zona toko
- Lokasi: `reconciliation_service.dart:31` (`DateTime.parse('${tanggal}T00:00:00').toUtc()` = zona sistem perangkat) dan `:101, :119-120, :223-227` (`DateTime.now()` lokal).
- Bukti: modul lain memakai zona toko (`isoStartOfDay` di `dates.dart`, `storeWallTime` di `purge_service.dart:119`). Dua perangkat satu toko dengan zona sistem berbeda (mis. laptop WIB, HP WITA) menghitung jendela hari yang berbeda → hash beda → permintaan rekonsiliasi palsu.
- Gejala zona serupa (rendah): jendela jam kirim follow up memakai jam perangkat (`followup_service.dart:1692`); `followup_service.dart:1724` memakai `toLocal()` (zona perangkat) sementara `:1228` memakai `localTime` (zona toko); `masa_berlaku` estimasi disimpan sebagai ISO lokal tanpa `Z` (`order_service.dart:576-578`) dan ditafsirkan ulang dengan zona perangkat penerima saat tersinkron (`:100`).

### B8 — RENDAH: Tutup buku otomatis tercatat sebagai "manual"
- Lokasi: `period_closing_service.dart:68` memanggil `close(periode)` tanpa `manual: false`; parameter default `manual = true` (74) → audit `tutup_buku_manual` (152).
- Tambahan: `maybeAutoClose` hanya menutup bulan tepat sebelumnya (54); bila aplikasi owner tidak dibuka sepanjang satu bulan penuh, bulan yang terlewat tidak pernah ditutup otomatis (kemudian purge untuk periode itu juga tertahan karena butuh FINAL).

### B9 — RENDAH: Restore multi-toko yang terputus di tengah fase commit dapat menghasilkan campuran toko lama/baru
- Lokasi: `backup_service.dart:1416-1423` dan `backup_platform_io.dart:236-251`.
- Bukti: semua toko di-`replace` dulu, baru `commit` satu per satu. Bila proses mati setelah toko A di-commit tetapi sebelum toko B, saat dibuka toko B dikembalikan dari `.old` sedangkan toko A tetap versi backup, dan `replaceAll` registry belum terjadi. Tidak ada `PRAGMA integrity_check` setelah penggantian di jalur multi-toko (berbeda dengan jalur satu toko 1046).

### B10 — RENDAH: Hasil konsumsi kuota remote tidak disimpan lokal
- Lokasi: `followup_service.dart:832-833`: `used = remote.used` hanya untuk nilai kembali; `followup.wa_used` lokal tidak di-update (berbeda dengan `quotaStatus`, 688). Bila relay menolak konsumsi (`consumed=false`), link WA tetap dikembalikan. Dampak kecil; pemeriksaan berikutnya menyelaraskan.

### B11 — RENDAH: Order kerja tanpa log status awal bila dipanggil tanpa `enqueueStatus`
- Lokasi: `order_service.dart:941-950`. Log status awal hanya ditulis bila callback enqueue diberikan; tanpa sync, `statusLog()` tidak punya entri awal (status saat itu tetap ada di kolom `work_orders.status`, jadi `_currentStatus` jatuh ke kolom).
- Terkait: `changeStatus` memperlakukan `actor == null` sebagai owner (`order_service.dart:1017`, `1067`) — perlu dicek apakah ada pemanggil UI yang mengirim `null`.

### Perlu dicek (belum bisa dipastikan dari file ini)
- **Kuantitas pecahan pada jasa saat konversi estimasi**: `estimate_items.jumlah = qtyMilli ~/ 1000` (`order_service.dart:616`), dan `JobDraft` hanya memakai `jumlah` bulat (`:753-755`, `models.dart:418,433`). Jika UI mengizinkan jasa 0,5 atau 1,5 unit, nota hasil konversi lebih kecil dari estimasi (bahkan 0). Part aman karena membawa `qtyMilli`.
- **Konversi estimasi yang sama di dua perangkat offline** menghasilkan dua nota; penyelesaiannya ada di modul sync/konflik.
- `StoreSettingsService.read` mengambil baris pertama `store_settings` tanpa filter `store_id` (`store_settings.dart:433`), sedangkan `applyRemote` dapat menyisipkan baris untuk `store_id` dari payload (`:649-655`). Bila `store_id` lokal dan remote berbeda, toko bisa memakai baris yang salah.
- `PrintQueueService.enqueue` tidak dikunci: dua ketukan cepat bisa memakai job PENDING yang sama dan mencetak dua kali (`print_queue_service.dart:78-86, 128-129`).
- `SupplierService.setFollowupStatus` tidak menerima `actor` dan tidak memeriksa izin (`supplier_service.dart:293-301`), berbeda dengan fungsi supplier lain.
- `StoreService.switchStore` menghentikan `SyncScheduler` tetapi tidak `BackupScheduler` (`store_service.dart:184-197`); backup otomatis yang sedang berjalan bisa gagal karena DB ditutup (akan dicoba lagi 10 menit kemudian).
- Purge (dimatikan default): tidak membersihkan `followup_items`/`estimates.converted_nota_sync_id` yang menunjuk nota terhapus; `remaining` di hasil hanya sisa batch, bukan total kandidat (`purge_service.dart:112-153`).
- Salinan pengaman `.bak-*` dibuat setiap restore dan hanya dihapus saat logout (`backup_platform_io.dart:67-76, 90-120`); pada perangkat dengan DB besar bisa memenuhi penyimpanan.
