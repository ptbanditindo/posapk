# 03 — Transaksi, Stok, dan PPN

Cakupan: `pusatkupos/lib/data/` — `note_sync.dart`, `purchase_service.dart`,
`sale_return_service.dart`, `archive_return_service.dart`,
`nota_adjustment_service.dart`, `stock_ledger.dart`, `opname_service.dart`,
`opening_balance_service.dart`, `price_rules.dart`, `pajak.dart`,
`pajak_payment_service.dart`, `pajak_report_service.dart`.

Semua file dibaca penuh, baris pertama sampai terakhir. Satuan uang di kode
disebut "cents" tetapi dipakai sebagai rupiah bulat (integer). Kuantitas
selalu dalam milli (1 pcs = 1000).

---

## 1. Ringkasan tujuan tiap file

| File | Baris | Tujuan |
|---|---|---|
| `note_sync.dart` | 2004 | Extension `NoteSyncDatabase` pada `AppDatabase`: membuat payload nota lengkap (`noteSyncPayload`) dan menerapkan payload nota dari perangkat lain (`applyNotePayloadTx`) untuk aksi `upsert`, `void`, `payment`, `warranty`, `taken`. Termasuk retur, pembatalan retur, pembayaran, komisi, konflik HLC void-vs-retur, auto-batal nota bila stok kurang (BD-13). |
| `purchase_service.dart` | 2367 | Pembelian ke supplier (utang/tunai), pembayaran utang, void pembelian, retur pembelian dan reversal-nya, laporan (utang, aging, pengingat jatuh tempo, margin, nilai persediaan), serta penerapan remote semua dokumen tersebut. |
| `sale_return_service.dart` | 784 | Retur penjualan per baris nota (jasa/part), perhitungan DPP/PPN retur, refund tunai, dan reversal (pembatalan) retur. |
| `archive_return_service.dart` | 514 | Retur atas nota yang sudah dipurge, berdasarkan bundel arsip terdekripsi; membuat dokumen `archive_returns` baru tanpa menyentuh tabel nota. |
| `nota_adjustment_service.dart` | 469 | Koreksi nilai nota append-only (`nota_adjustments`): nilai baru absolut (koreksi terakhir menurut HLC menang), alokasi jasa/part, snapshot PPN yang diskalakan, persetujuan PIN bila di bawah modal; penerapan remote. |
| `stock_ledger.dart` | 469 | Satu-satunya jalur mutasi stok: memperbarui `stock_items.jumlah_milli`, menulis `stock_movements`, `stock_cost_state` (HPP rata-rata) dan `stock_balances` (nilai persediaan). Idempoten per `movementSyncId`. Ada `rebuild` dari riwayat. |
| `opname_service.dart` | 406 | Gerbang opname (BD-03): opname ditahan bila ada perangkat yang belum sinkron; setelah 7 hari diterapkan sebagai opname sementara. |
| `opening_balance_service.dart` | 1263 | Saldo awal toko (BD-22): stok awal, utang supplier awal, piutang pelanggan awal; pembayaran/penagihan; void; penerapan remote. |
| `price_rules.dart` | 273 | Aturan harga minimum (modal sebagai lantai) dan alokasi diskon nota ke baris; validasi nilai koreksi. |
| `pajak.dart` | 321 | Konstanta dan model PPN: `PajakConfig`, `PajakSnapshot.hitung` (eksklusif/inklusif, penanggung pembeli/bengkel), alokasi per baris, helper proporsional retur. |
| `pajak_payment_service.dart` | 505 | Pencatatan setoran PPN per masa (hanya pemilik), void setoran, penerapan remote dengan penolakan kelebihan bayar. |
| `pajak_report_service.dart` | 449 | Rekap PPN per masa: keluaran, retur keluaran, masukan pembelian, retur masukan, setoran, sisa kewajiban; rincian per mode/tarif/penanggung; ekspor CSV. |

---

## 2. Alur penting

### 2.1 Penerapan nota dari perangkat lain (`note_sync.dart`)

**Payload** (`noteSyncPayload`, 12–333): baris `service_records` + master
pelanggan/unit (LEFT JOIN), `service_jobs`, `service_parts` (dengan snapshot
master barang), `service_payments`, `sale_returns` yang `deleted_at IS NULL`
(termasuk yang berstatus VOID) beserta item, dan mekanik. Payload dibuat saat
enqueue (snapshot keadaan saat itu), juga oleh jalur kirim ulang per tanggal
di `sync_service.dart:6303`.

**`applyNotePayloadTx`** (358–1318), urutan:
1. Parse record/customer/unit/jobs/parts/payments/returns/mechanics. Wajib
   `sync_id`. HLC record dari payload, fallback amplop; device dari payload,
   fallback pengirim.
2. Bila `pajak > 0` tanpa `pajak_snapshot_json` → konflik `ppn_tanpa_snapshot`
   (tetap diterapkan).
3. **`void`** (422–616): nota belum ada → `RetryableSyncException`. Sudah VOID
   → `duplicate`. Bandingkan HLC setiap retur AKTIF dengan HLC void:
   - ada retur lebih awal → void ditolak, konflik `void_setelah_retur`, hasil
     `conflict`;
   - retur lebih lambat (kalah) → konflik `void_menang`; bila retur itu milik
     perangkat ini, lempar `CompensationRequired(cancel_return)` agar perangkat
     ini membatalkan retur dulu;
   - kembalikan seluruh qty part (MASUK, kunci `void-<part_sync>`), komisi
     AKTIF → VOID nominal 0, upsert semua pembayaran (termasuk REFUND), set
     status VOID, `_syncVoidTotals`.
4. **`payment`** (617–638): upsert pembayaran; pada nota VOID hanya REFUND.
   Lalu `recalculateRecordTotals` atau `_syncVoidTotals`.
5. **`warranty` / `taken`** (639–670): `_applyPostSaleFields` monoton (klaim
   garansi, `garansi_sampai`, `diambil_at`, `unit_ditinggal` hanya maju).
6. **Nota sudah ada** (671–833): nilai final tidak ditulis ulang. Diperbarui:
   snapshot komisi/mekanik (bila kosong), perbaikan referensi pelanggan yang
   terhapus/digabung, nomor nota (bentrok → nomor baru + konflik), field pasca
   jual, retur baru/void retur, pembayaran baru (refund dari retur yang ditolak
   dilewati), lalu hitung ulang total dan komisi.
7. **Nota baru** (834–1317): buat/isi pelanggan dan unit (hanya kolom kosong
   yang diisi). Cek `request_id` ganda → konflik dan `duplicate`. Nomor nota
   bentrok → nomor lokal baru + konflik. **BD-13**: jumlahkan kebutuhan qty per
   barang; bila stok lokal kurang → `autoCancel` (nota disimpan VOID, total
   efektif/kas/sisa 0, stok/retur/pembayaran tidak diterapkan, konflik
   `stok_negatif`). Bila tidak, untuk tiap part: barang yang belum ada dibuat
   dengan stok `postSale + qty` lalu KELUAR `-qty` (kunci `sale-<part_sync>`,
   `allowNegative: true`, stok negatif → konflik). Lalu retur, pembayaran,
   hitung ulang total dari ledger, komisi.

**`_upsertPayment`** (1416–1476): idempoten via `sync_id` lalu `request_id`;
menulis `service_payments` + `cash_ledger`.

**`_upsertReturn`** (1480–1756): retur sudah ada → `_applyReturnVoidRemote`.
Nota VOID → konflik `retur_pada_nota_void` (pemenang menurut HLC), `rejected`.
Validasi baris (line_sync & qty > 0), qty retur ≤ terjual − sudah diretur
(retur AKTIF). Insert `sale_returns` dengan status **selalu `AKTIF`**,
`total_refund` di-clamp ke [0, total], item, `qty_retur_milli` naik, stok MASUK
(kunci `retur-<ret>-<item>`).

**`_applyReturnVoidRemote`** (1761–1857): hanya bila payload VOID dan lokal
belum VOID. Set VOID, kurangi `qty_retur_milli` (MAX 0), tarik stok (KELUAR)
dibatasi stok tersedia; kekurangan → konflik `stok_negatif`.

**`_syncVoidTotals`** (1984–2003): `total_dibayar = max(0, SUM(nominal))`,
total efektif/kas/sisa = 0.

### 2.2 Pembelian (`purchase_service.dart`)

**Buat** (`createPurchase`, 94–359): butuh flag fitur utang pembelian dan izin.
Validasi jenis bayar (TUNAI/KREDIT), angka tidak negatif, metode CASH/TRANSFER.
Idempoten via `request_id` + hash payload kanonik. Dalam transaksi: subtotal
baris = `round(qty_milli × harga / 1000)`; diskon ≤ subtotal; `total =
subtotal − diskon + ongkir + ppn`; TUNAI wajib dibayar penuh; bayar awal ≤
total. `_allocateCosts` membagi diskon & ongkir proporsional (sisa ke baris
terakhir) dan menghitung `harga_pokok_satuan = round((subtotal − diskon_alok +
ongkir_alok) × 1000 / qty)`. Nomor `PB-<kodePerangkat>-NNNN`. Insert header,
item, stok MASUK dengan unit cost = harga pokok (PPN tidak masuk HPP), DP
(`supplier_payments` jenis DP + kas negatif `PEMBELIAN`), hitung ulang total,
audit.

**Bayar utang** (`addPayment`, 361–451): nominal > 0, ≤ `sisa_utang`, pembelian
AKTIF. Insert pembayaran PELUNASAN + kas negatif `BAYAR_UTANG`, hitung ulang.

**Void** (`voidPurchase`, 453–580): hanya bila belum ada pembayaran, tidak ada
retur AKTIF, dan stok setiap barang ≥ qty dibeli. Stok KELUAR (nilai pada
HPP rata-rata, bukan HPP pembelian), status VOID, `sisa_utang = 0`.

**Retur pembelian** (`createReturn`, 582–847): idempoten via `request_id` +
hash. Pembelian harus AKTIF. Metode refund eksplisit atau metode pembayaran
terakhir. Per baris: qty ≤ dibeli − sudah diretur, stok cukup; nilai = `round(
qty × harga_pokok / 1000)`; PPN = `round(nilai × ppn / (total − ppn))`.
Nomor `RPB-…`. Insert dokumen + item, naikkan `qty_retur_milli`, stok KELUAR.
Refund kas = kenaikan `max(0, dibayar − (total − Σretur))` dibanding
`refund_accumulated_cents`; bila > 0 → `total_kas_kembali`, akumulasi naik,
kas positif `RETUR_PEMBELIAN`.

**Reversal retur pembelian** (`reverseReturn`, 849–1022): hanya pemilik.
Idempoten via `purchase_return_reversals.request_id`. Kembalikan qty retur,
stok MASUK pada harga pokok baris, retur → VOID, akumulasi refund dikurangi
`total_kas_kembali` retur ini, kas negatif `REVERSAL_RETUR_PEMBELIAN`, hitung
ulang.

**Hitung ulang** (`_recalculateTotals`, 2252–2288): `net = total − Σretur
AKTIF`, `sisa_utang = max(0, net − dibayar)`, kembalian ke pemanggil
`refund = max(0, dibayar − net)`. Tidak memperhitungkan refund yang sudah
diterima.

**Remote**: `applyPurchaseRemote` (1302–1494) membuat ulang pembelian, item,
stok MASUK, pembayaran (barang belum ada → retry; supplier dibuat bila belum
ada; nomor bentrok → suffix 4 karakter sync_id). `applyPaymentRemote`
(1496–1592) memotong nominal ke sisa (konflik). `applyReturnRemote`
(1594–1871) memotong qty ke sisa dibeli dan ke stok tersedia (konflik),
menghitung ulang nilai/PPN lokal, refund dari selisih akumulasi.
`_applyPurchaseReturnVoidRemote` dan `_applyPurchaseVoidRemote` (void ditolak
sebagai konflik `pembelian_void_final` bila ada bayar/retur/stok kurang).

Laporan: `listDebts`, `agingBySupplier` (0–30/31–60/61–90/>90 hari dari
tanggal pembelian, plus utang awal), `dueReminders` (H-3 dan lewat, dicatat di
`debt_reminder_logs` per level+tanggal), `purchaseTotals`, `marginReport`
(dari snapshot `harga_modal` baris nota AKTIF, net retur), `stockValuation`.

### 2.3 Retur penjualan dan pembatalannya (`sale_return_service.dart`)

**`createReturn`** (50–436):
1. Alasan, minimal satu baris, `request_id` wajib. Izin `permissionRetur` dan
   peran diizinkan pengaturan toko.
2. Idempoten: `request_id` sudah ada → kembalikan id (dan enqueue ulang).
3. Nota VOID ditolak. Metode refund = parameter atau `metode_bayar` nota.
4. `_returnableLines`: baris jasa (`jumlah × 1000`) dan part (`jumlah_milli`),
   modal part dari movement penjualan (`harga_pokok_satuan_cents`) atau
   snapshot, qty yang sudah diretur AKTIF.
5. Per baris: qty ≤ sisa; `refund = round(net × qtyRetur / qtyAsal)` dengan
   `net = subtotal − diskon_alokasi`.
6. PPN: tanpa PPN → `dpp = total`, `pajak = 0`. Retur terakhir (semua baris
   habis) → DPP/PPN = sisa nota (menyerap pembulatan). Selain itu proporsional
   `round(dppNota × total / baseNota)` dan `round(pajakNota × total /
   baseNota)`, dibatasi sisa. Nilai ditagih: penanggung BENGKEL → DPP;
   INKLUSIF → total; EKSKLUSIF pembeli → DPP + PPN.
7. Alokasi DPP/PPN/ditagih per baris (`_allocateByWeight`, floor, sisa ke baris
   terakhir).
8. Insert dokumen (`R…`), item, `qty_retur_milli` naik, stok MASUK untuk part.
9. Refund kas = `clamp(dibayar − max(0, totalKoreksi − Σretur), 0, totalRetur)`
   — refund tidak boleh melebihi kas yang diterima. Bila > 0 →
   `service_payments` REFUND negatif (`request_id = retur-<sync>`) + kas.
10. Hitung ulang total nota dan komisi; audit.

**`reverseReturn`** (441–645): pemilik (kecuali `automatic`). Idempoten via
`sale_return_reversals.request_id`. Retur harus AKTIF. Cek stok cukup untuk
semua part dulu (tolak bila sudah terjual lagi). Retur → VOID, qty retur
turun, stok KELUAR, bila ada refund → `service_payments` PELUNASAN positif
(`reversal-<sync>`, kategori `REVERSAL_RETUR`) + kas positif. Hitung ulang
total & komisi, audit, enqueue nota.

### 2.4 Retur atas nota arsip (`archive_return_service.dart`)

`create` (34–304): dokumen arsip wajib punya `doc_id`; status VOID ditolak.
Baris dari bundel (`jobs`, `parts`), sudah-diretur dihitung dari
`archive_returns` AKTIF dengan `ref_doc_id` sama. Rumus refund per baris dan
PPN (`_taxFor`) sama dengan retur biasa. Insert `archive_returns` + item, stok
MASUK untuk part yang barangnya masih ada. Refund kas = `clamp(Σpembayaran
bundel − max(0, total_servis − Σretur arsip), 0, total)`, ditulis langsung ke
`cash_ledger` (nota sudah tidak ada). Purge hanya mengizinkan nota tanpa retur
AKTIF (`purge_service.dart:93–96`), jadi retur sebelum purge tidak terhitung
ganda.

### 2.5 Koreksi nota (`nota_adjustment_service.dart`)

`create` (71–231): isi salah satu (nilai baru atau selisih), alasan, operator
berhak. Nota VOID ditolak. Total modal nota dihitung; `validateCorrection`:
nilai < 0 ditolak; < modal butuh pemilik atau PIN/secret approver (verifikasi
di luar transaksi agar hitungan gagal tersimpan). Di transaksi: total saat ini
= `nilai_baru` koreksi terakhir menurut HLC (bukan jumlah selisih), target,
alokasi jasa/part proporsional terhadap komponen nota asli
(`_splitAdjustment`), PPN diskalakan `round(x × target / total_servis)`
(`_scaledTaxSnapshot`). Insert baris koreksi, hitung ulang total, audit.
`applyRemote`: nota belum ada → retry; nota VOID → diabaikan; pakai alokasi/
pajak dari payload bila ada.

### 2.6 Kartu stok & modal rata-rata (`stock_ledger.dart`)

`apply` (57–199):
1. Idempoten: movement `sync_id` sudah ada → kembalikan hasil lama
   (`existing: true`).
2. Barang dicari via id atau sync_id; barang terhapus dianggap tidak ada.
3. `after = before + delta`; negatif ditolak kecuali `allowNegative`.
4. `_applyValuation` (313–402):
   - `avg` = rata-rata tersimpan; bila saldo sebelum ≤ 0 atau rata-rata 0 →
     `harga_modal` master.
   - `value = before × avg / 1000` (bila before ≤ 0 → 0).
   - Masuk: `value += delta × (unitCost ?? avg ?? master) / 1000`.
   - Keluar: `value −= |delta| × avg / 1000` (selalu pada rata-rata).
   - `afterQty = max(0, before + delta)`; 0 → value & avg = 0; selain itu
     `avg = round(value × 1000 / afterQty)`.
   - Upsert `stock_balances` dan `stock_cost_state`.
5. Update saldo `stock_items`, insert `stock_movements` (sebelum/sesudah,
   harga pokok satuan, jejak opname).

`rebuild` (231–311) membangun ulang nilai dari movement berurutan
`created_at, id`, tetapi menjepit qty ke 0 saat negatif (berbeda dari jalur
inkremental) dan menyimpan `qty_milli` dari saldo barang.

### 2.7 Opname (`opname_service.dart` + `AppDatabase.applyOpnameTx`)

`record` (68–160): idempoten via `requestId` di `opname_holds`. Tidak ada
perangkat `pending` di `device_sync_status` → `applyOpnameTx` langsung. Bila
ada → simpan hold TERTUNDA dengan `basis_milli` = saldo saat hitung.
`applyOpnameTx` (`app_database.dart:1958–2011`) menerapkan **delta**
`fisik − basis` (bukan nilai absolut) sebagai movement KOREKSI.
`processPending` (196–315): TERTUNDA + semua sinkron → terapkan (DITERAPKAN);
TERTUNDA + umur ≥ 7 hari → terapkan sebagai SEMENTARA; SEMENTARA + semua
sinkron → hanya ditandai DITERAPKAN (tanpa rekonsiliasi). Galat per hold
ditelan.

### 2.8 Saldo awal (`opening_balance_service.dart`)

`post` (66–296): hanya pemilik, satu saldo AKTIF per toko. Baris STOK → stok
MASUK dengan modal input atau master; UTANG_SUPPLIER → `opening_payables`;
PIUTANG_PELANGGAN → `opening_receivables`. `voidActive` (298–393): ditolak bila
sudah ada pembayaran; stok ditarik (ditolak bila stok sudah berkurang); header
dan payables/receivables → VOID. `payPayable`/`collectReceivable`
(768–946): nominal ≤ sisa, status LUNAS bila penuh, kas hanya untuk CASH.
`applyRemote` (397–587): saldo ganda → konflik; barang belum ada → retry;
pembayaran ikut di payload (`_applyPaymentRemote` memotong ke sisa).

### 2.9 Aturan harga & alokasi diskon (`price_rules.dart`)

`PriceLine.subtotal = round(hargaInput × qty / 1000)`, `batasTotal =
round(modal × qty / 1000)`. Part, atau jasa yang punya modal, kena lantai modal.
`allocate` (94–251): validasi qty > 0, harga ≥ 0, diskon ≤ bruto; non-pemilik:
harga input ≥ modal dan diskon ≤ margin total. Kapasitas tiap baris = subtotal
(pemilik/jasa tanpa modal) atau subtotal − batas. Diskon dibagi proporsional
(floor), dijepit kapasitas, sisa dialirkan dari baris terakhir ke depan; tidak
tertampung → error. `hargaFinal = round((subtotal − alokasi) × 1000 / qty)`.
Di bawah lantai hanya untuk pemilik dan baris diberi `disetujuiOleh`.
`validateCorrection`: nilai ≥ 0 dan ≥ modal kecuali disetujui.

### 2.10 PPN

**Hitung** (`pajak.dart:156–196`): basis = nilai setelah diskon (min 0).
Eksklusif: DPP = basis, PPN = half-up(basis × bp / 10000), ditagih = DPP+PPN
(pembeli) atau DPP (bengkel). Inklusif: DPP = half-up(basis × 10000 / (10000 +
bp)), PPN = basis − DPP, ditagih = basis (pembeli) atau DPP (bengkel). PPN
yang ditanggung bengkel dicatat `diserap`, tetap kewajiban setor.

**Rekap** (`pajak_report_service.dart:151–232`): keluaran dari
`service_records` non-VOID di masa (`waktu_service`), memakai snapshot
koreksi terakhir bila ada; retur keluaran dari `sale_returns` AKTIF menurut
`created_at`; masukan dari `supplier_purchases.ppn` AKTIF menurut `tanggal`;
retur masukan dihitung inkremental per pembelian (`_ppnProporsional` kumulatif
sesudah − sebelum masa); setoran dari `pajak_pembayaran` AKTIF. `pajakNeto =
keluaran − retur − (masukan − retur masukan)`, `sisa = pajakNeto − setoran`.

**Setor** (`pajak_payment_service.dart`): hanya pemilik, masa `YYYY-MM`,
nominal > 0 dan ≤ sisa kewajiban (dibaca di transaksi yang sama). Kas negatif
`BAYAR_PPN` hanya untuk CASH. Void → kas positif `BAYAR_PPN_VOID`. Remote:
pembayaran melebihi sisa lokal dilempar `PajakPaymentRejected` (konflik final).

### Invarian uang dan stok

- Semua mutasi stok lewat `StockLedger.apply`, di dalam transaksi, idempoten
  per `movementSyncId`; stok tidak boleh negatif kecuali penjualan remote
  (`allowNegative`) — kasus itu dicatat konflik.
- Nota final tidak ditulis ulang; koreksi dan retur adalah dokumen terpisah.
  `total_efektif = max(0, total_servis + koreksi − Σretur AKTIF)`, `sisa_bayar =
  max(0, total_efektif − Σpembayaran)` (`app_database.dart:3576–3668`).
- Refund kas retur penjualan ≤ kas yang benar-benar diterima dan ≤ nilai retur.
- Qty retur per baris ≤ qty terjual/dibeli (dicek kode dan trigger
  `trg_purchase_return_batas`). Status retur hanya AKTIF → VOID, final.
- Pembayaran utang ≤ sisa; pembelian/saldo awal yang sudah dibayar tidak bisa
  di-void.
- Setiap pembayaran menulis `cash_ledger`; void/reversal menulis entri kas
  berlawanan, bukan menghapus.
- Idempotensi lewat `request_id`/`sync_id` di semua dokumen.

---

## 3. Ketergantungan ke modul lain

- `app_database.dart`: `db`, `nextSyncHlc`, `allocateNextNota`,
  `allocateDocumentNumber`, `deviceCode`, `recalculateRecordTotals`,
  `recalculateRecordCommissions`, `applyOpnameTx`, `latestAdjustmentTotalSql`,
  `latestAdjustmentJoinSql`, `recordModalSql`, `roundDivideSql`, `activeStoreId`.
- `schema.dart`: indeks unik (`ux_purchase_no_aktif`, `ux_purchase_return_no`,
  `ux_sale_return_line`) dan trigger status/batas qty.
- `sync/sync_conflict_rules.dart`: `SyncConflictRules.compareHlc`,
  `RetryableSyncException`, `CompensationRequired`.
- `sync/sync_service.dart`: pembentukan payload dan pemanggil `apply*Remote`.
- `sync/crypto.dart`: `sha256Hex`, `canonicalJson` (hash request).
- `auth/operator.dart`, `auth/permissions.dart`: `Operator`, `Permissions`.
- `store_settings.dart`, `approval_service.dart`, `audit_service.dart`,
  `feature_flags.dart`, `models.dart`, `purge_service.dart` (syarat purge),
  `core/dates.dart`, `core/ids.dart`, `core/quantity.dart`, `core/money.dart`,
  `backup_platform_*.dart` (ekspor CSV).

---

## 4. Dugaan bug / cacat logika

### B1 — Nomor pembelian/retur pembelian bentrok mulai hari kedua (TINGGI)
`purchase_service.dart:2320–2353` (`_nextNumber`). Counter disimpan per
`(device, doc_type, tanggal)`, tetapi nomor yang dihasilkan
`'$prefix-$device-NNNN'` **tidak memuat tanggal**. Bandingkan
`app_database.dart:3707` yang memuat `$tanggal`. Indeks unik
`ux_purchase_no_aktif (store_id, no_pembelian)` (`schema.dart:1918`) dan
`ux_purchase_return_no` (`schema.dart:2057`).
Skenario: 1 Des dibuat `PB-AB12-0001`. 2 Des, counter tanggal baru = 1 →
`PB-AB12-0001` lagi → insert gagal UNIQUE, transaksi rollback (counter ikut
rollback) → setiap pembelian pada hari lain gagal selamanya. Sama untuk retur
pembelian (`RPB-…`). Juga berlaku bila pembelian diberi tanggal mundur.

### B2 — Retur yang sudah VOID diterapkan sebagai AKTIF di perangkat penerima (TINGGI)
`note_sync.dart:1663–1670` dan `1741–1753`. `_upsertReturn` untuk retur yang
belum dikenal lokal selalu insert `status: 'AKTIF'`, menaikkan
`qty_retur_milli`, dan menambah stok, tanpa membaca `retur['status']`.
Payload memuat retur VOID (`note_sync.dart:54–58` hanya menyaring
`deleted_at`). Status VOID hanya diproses bila retur sudah ada lokal (1503).
Skenario: di A, nota part 2 pcs, retur 2 pcs lalu dibatalkan (VOID). Perangkat
C yang baru bergabung, atau perangkat yang menerima kirim ulang per tanggal
(`sync_service.dart:6303`, action `upsert`) tanpa pernah menerima retur saat
AKTIF: retur masuk AKTIF, stok C +2 padahal seharusnya 0, `total_retur` nota
= nilai retur sehingga `total_efektif` turun, pembayaran `retur-…` (−) dan
`reversal-…` (+) dua-duanya masuk (kas netral) tetapi nota tampak diretur.

### B3 — Opname tertunda menghitung ganda penjualan perangkat lain sebelum hitung fisik (TINGGI/SEDANG)
`opname_service.dart:122–140, 237–257` + `app_database.dart:1989–1990`. Delta
selalu `fisik − basis`, dengan basis = saldo lokal saat hitung. Menunda
penerapan tidak mengubah delta.
Skenario: stok A 10. Perangkat B (offline) menjual 2 pukul 09.00. Pukul 10.00
di A dihitung fisik 8 → hold, basis 10. B sinkron → stok A 8. `processPending`
menerapkan delta 8 − 10 = −2 → stok 6, padahal fisik 8. Opname sementara
(7 hari) sama, dan saat perangkat kembali hold hanya ditandai DITERAPKAN
(293–305) tanpa rekonsiliasi, bertentangan dengan dokumentasi kelas (49–54).
Catatan: penjualan B setelah jam hitung justru benar dengan pendekatan delta;
kode tidak membedakan keduanya (tidak memakai waktu penjualan).

### B4 — Modal rata-rata melonjak setelah stok minus (SEDANG)
`stock_ledger.dart:327–347`. Bila `before ≤ 0`, `value = 0`, lalu barang masuk
menambah nilai penuh tetapi dibagi `afterQty = before + delta` yang lebih kecil.
Skenario: stok −5 (penjualan remote `allowNegative`), beli 10 @1.000 →
`value = 10.000`, `afterQty = 5`, `avg = 2.000`. HPP penjualan berikutnya
2× lipat. `rebuild` (264–290) menjepit qty ke 0 sehingga memberi avg 1.000 →
hasil rebuild berbeda dari jalur inkremental, dan `rebuild` menyimpan
`qty_milli` dari saldo barang (5) bersama `value` dari qty movement (10).

### B5 — Void/retur pembelian tidak membalik modal rata-rata (SEDANG)
`stock_ledger.dart:335–337` (keluar selalu pada `avg`), dipanggil
`purchase_service.dart:2151–2179` tanpa unit cost.
Skenario: stok 10 @1.000, beli 10 @3.000 → avg 2.000. Pembelian di-void → 10
keluar @2.000 → sisa 10 bernilai 20.000 (avg 2.000), seharusnya 10.000
(avg 1.000). Sama untuk retur pembelian: supplier mengembalikan uang pada HPP
pembelian, persediaan berkurang pada rata-rata.

### B6 — `sisa_utang` mengabaikan refund yang sudah diterima dari supplier (SEDANG)
`purchase_service.dart:2252–2288`. `sisa = max(0, (total − Σretur) − Σbayar)`,
`refund_accumulated_cents` tidak ikut.
Skenario: total 100, bayar 50. R1 retur 40 → net 60, refund 0. R2 retur 30 →
net 30, refund 20 (kas +20, akumulasi 20). Reversal R1 (`total_kas_kembali`
0, tidak ada kas dibalik) → net 70, sisa = 70 − 50 = 20. Sebenarnya bersih
dibayar 50 − 20 = 30, sisa seharusnya 40. Utang tercatat kurang 20.

### B7 — Retur pembelian penuh bisa memberi "refund" tanpa pembayaran (SEDANG)
`purchase_service.dart:2312–2316` (HPP per unit dibulatkan) dan `697`
(nilai retur = qty × HPP bulat), `797–828`.
Skenario: kredit, belum dibayar; 1.000 pcs, subtotal setelah diskon 1.000.500 →
HPP = round(1.000,5) = 1.001. Retur 1.000 pcs → nilai 1.001.000 > total.
`net = −500`, `refund = 0 − (−500) = 500` → kas `RETUR_PEMBELIAN` +500 padahal
tidak ada uang dibayar. Pada pembelian lunas, refund melebihi pembayaran.
Kesalahan per baris bisa sampai ±0,5 × qty unit.

### B8 — Void saldo awal dari perangkat lain tidak mem-VOID utang/piutang awal (SEDANG)
`opening_balance_service.dart:649–715` hanya update `opening_balances`;
jalur lokal juga mem-VOID `opening_payables`/`opening_receivables` (380–390).
Payload void (`sync_service.dart:2576–2695`) tidak membawa status baris itu.
Skenario: owner void saldo awal di A (utang awal 5 jt). Di B utang 5 jt tetap
AKTIF, tampil di `financeTotals`, `purchaseTotals`, `agingBySupplier`, dan
`payPayable` di B lolos cek status (864) → kas keluar untuk utang yang sudah
dibatalkan. Juga: bila stok kurang, baris stok dilewati (673–685) tetapi
header tetap VOID → stok awal tetap tercatat.

### B9 — PPN retur memakai PPN nota asli, padahal keluaran memakai PPN koreksi (SEDANG)
`sale_return_service.dart:159–213` (dan `archive_return_service.dart:417–451`)
memakai `record.pajak`/`pajak_dpp` asli; `nota_adjustment_service.dart:185–203`
menyimpan PPN terskala; rekap keluaran memakai snapshot koreksi
(`pajak_report_service.dart:161–163`). `recalculateRecordTotals` tidak mengubah
kolom `pajak`.
Skenario: nota DPP 1.000.000, PPN 110.000. Koreksi ke 555.000 → PPN koreksi
55.000. Retur seluruh baris (retur terakhir) → PPN retur 110.000. Rekap:
55.000 − 110.000 = −55.000. Nilai retur juga 1.000.000 (dari subtotal baris)
melebihi total efektif 555.000; kas aman karena clamp, tetapi `total_retur`
> total nota.

### B10 — Rekap PPN tidak memuat retur arsip dan berubah setelah purge (SEDANG)
`pajak_report_service.dart:158–184` hanya membaca `service_records` dan
`sale_returns`. `archive_returns` (yang menyimpan `dpp`/`pajak`) tidak
dikurangkan. Purge menghapus `service_records` (`purge_service.dart:255`)
untuk masa yang sudah FINAL → rekap masa itu turun (keluaran nota yang dipurge
hilang), `sisaKewajiban` bisa negatif terhadap setoran yang sudah tercatat.

### B11 — Retur arsip mengabaikan koreksi nota (SEDANG)
`archive_return_service.dart:257` memakai `record.total_servis`, padahal bundel
membawa `adjustments` (`sync/archive_service.dart:335, 412`). Jalur nota aktif
memakai total koreksi (`sale_return_service.dart:358–365`).
Skenario: nota 100 dikoreksi 60, dibayar 60, dipurge. Retur setengah (nilai
50): jalur arsip `owedAfter = 100 − 50 = 50`, refund `60 − 50 = 10`; jalur
nota aktif `owedAfter = 60 − 50 = 10`, refund 50. Hasil berbeda untuk transaksi
yang sama.

### B12 — Setoran PPN dari perangkat lain ditolak final bila nota belum tiba (SEDANG, perlu dicek urutan sinkron)
`pajak_payment_service.dart:320–338`. Sisa kewajiban dihitung dari data lokal;
bila nota penjualan masa itu belum sinkron, sisa lokal lebih kecil →
`PajakPaymentRejected` (konflik final, tidak dicoba ulang). Uang sudah keluar
di perangkat asal, perangkat penerima tidak mencatat kas → saldo kas berbeda.
Perlu dicek apakah `sync_service` menjamin nota diterapkan lebih dulu.

### B13 — Pembulatan retur berulang tanpa PPN (RENDAH)
`sale_return_service.dart:144–146`. Hanya jalur PPN yang punya penyerap sisa
pada retur terakhir. Nota tanpa PPN, baris 3 pcs net 100, retur 1+1+1 → 33 ×
3 = 99; nota tersisa efektif 1 setelah semua barang kembali. Net 200 / 3 pcs →
67 × 3 = 201 > 200. Sama di `archive_return_service.dart:120–122`.

### B14 — Alasan movement memakai nomor nota sebelum realokasi (RENDAH)
`note_sync.dart:1217` memakai `record['no_nota']`, bukan `noNota` yang bisa
sudah diganti (981–991). Kartu stok menampilkan nomor lama yang bentrok.

### Perlu dicek
- `sale_return_service.dart:540–547`: pembatalan retur ditolak bila stok
  kurang. Bila dipanggil sebagai kompensasi otomatis
  (`CompensationRequired` di `note_sync.dart:515`), void nota bisa terhambat
  terus. Tergantung penanganan di `sync_service`.
- `note_sync.dart:997–1037` (BD-13): auto-batal hanya di perangkat penerima;
  perangkat asal tetap AKTIF (kas/stok/piutang berbeda) sampai pemilik
  menyelesaikan konflik.
- Pemotongan nilai di jalur remote (`note_sync.dart:1826–1841`,
  `purchase_service.dart:1550, 1717–1761`,
  `opening_balance_service.dart:1040`) membuat perangkat berbeda dari asal;
  semuanya dicatat konflik, tetapi tidak ada koreksi otomatis.
- `opening_balance_service.dart:441–446`: void untuk saldo awal yang belum
  pernah diterima selalu retry; bila amplop `upsert` hilang/terkompaksi, antrean
  bisa macet.
- `opname_service.dart:309–312`: galat `processPending` ditelan tanpa log.
- `stock_ledger.dart:330`: `value` dihitung ulang dari `before × avg`, bukan
  dari `value_cents` tersimpan; drift pembulatan per mutasi.
