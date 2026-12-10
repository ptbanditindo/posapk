# 02 — Modul Sinkronisasi (`lib/sync/`)

Catatan pemahaman hasil membaca seluruh baris di `pusatkupos/lib/sync/`
(15 berkas, 10.054 baris). Tidak ada kode yang diubah.

| Berkas | Baris |
|---|---|
| sync_service.dart | 6469 |
| archive_service.dart | 812 |
| snapshot_sync.dart | 555 |
| relay_client.dart | 447 |
| sync_conflict_rules.dart | 448 |
| protocol.dart | 272 |
| crypto.dart | 236 |
| sync_scheduler.dart | 156 |
| compensation_service.dart | 154 |
| archive_client.dart | 130 |
| shamir.dart | 121 |
| snapshot_platform_io.dart | 104 |
| store_key_ring.dart | 65 |
| sync_secrets.dart | 63 |
| snapshot_platform_stub.dart | 22 |

---

## 1. Ringkasan tujuan tiap berkas

- **crypto.dart** — primitif kriptografi: base64url, SHA-256, `keyIdFor`
  (16 hex pertama SHA-256 kunci toko), `canonicalJson` (kunci map diurutkan),
  pasangan kunci Ed25519 (tanda tangan) dan X25519 (enkripsi), `wrapStoreKey`/
  `unwrapStoreKey` (ECDH X25519 efemeral → HKDF-SHA256 info
  `pusatkupos-store-key-v1` → AES-256-GCM), `deriveEscrowStoreKey` (HKDF per
  `store_id`), `deriveSearchKey` + `searchToken` (HMAC blind index arsip),
  `encryptPayload`/`decryptPayload` (AES-256-GCM, nonce acak 12 byte, tag 16
  byte ditempel di ciphertext), `newToken`, dan HLC sederhana (`nextHlc`: wall =
  max(now, prev.wall), counter naik bila jam tidak maju).
- **protocol.dart** — format amplop delta. `buildEnvelope` mengenkripsi
  plaintext kanonik (entity, action, entity_id, payload, seq, HLC,
  idempotency_key, key_id, key_version) dengan kunci toko, lalu
  menandatangani (Ed25519 perangkat) field luar (`envelopeFields`) dan
  terpisah "petunjuk" terang (`envelopeHints`: store, sender, entity, action,
  entity_id, idempotency_key) agar relay bisa membatasi karyawan tanpa membaca
  isi. `verifyEnvelope` memeriksa key_id tersedia, versi protokol,
  tanda tangan (dengan fallback v1 tanpa `protocol_version`/`key_version`),
  tanda tangan petunjuk (wajib), dekripsi, lalu mencocokkan key_id,
  key_version, entity, action, entity_id luar vs dalam. `snapshotFields`
  hanya helper (tidak dipakai di modul ini).
- **store_key_ring.dart** — `StoreKeyRing`: peta versi→kunci + versi aktif;
  `byKeyId()` untuk dekripsi riwayat, `withKey`, serialisasi JSON.
- **sync_secrets.dart** — pembungkus `SecureStore` yang men-scope rahasia per
  toko (`key@storeId`) untuk daftar kunci tertentu, dengan migrasi nilai global
  lama ke toko aktif.
- **shamir.dart** — Shamir Secret Sharing GF(256) (polinomial 0x11B), default
  2-dari-3, untuk master recovery key admin/escrow. Format share
  `shamir:v1:<index>:<b64>`.
- **relay_client.dart** — klien HTTP relay (timeout 30 dtk, header
  `X-Protocol-Version`, `X-Device-Token`): health, followup quota, login
  Google/karyawan, ganti password karyawan, enroll perangkat, put key-wrap,
  kirim amplop (tunggal/batch), pairing, undangan, cabut perangkat, feed + ack,
  sync round (buat/lihat/open/ack), daftar perangkat, bootstrap, unggah
  snapshot, klaim undangan, izin saya. `_json` juga mencatat `server_time` ke
  `LicenseService`.
- **archive_client.dart** — klien HTTP arsip (timeout 60 dtk): put/get dokumen,
  search token, export berhalaman. Tidak ada endpoint hapus.
- **archive_service.dart** — arsip nota terenkripsi end-to-end: bangun bundel
  kanonik per nota (record, pelanggan, unit, jasa, part, pembayaran, mekanik,
  komisi, koreksi, retur, pajak, teks struk), hash, enkripsi kunci toko aktif,
  token indeks HMAC (nota, nopol, tiap kata nama), unggah, verifikasi receipt
  bertanda tangan kunci server lisensi, pencarian, buka, ekspor.
- **snapshot_platform_io.dart / _stub.dart** — ekspor database ke byte
  (`VACUUM INTO` → buang tabel lokal → sanitasi → hapus setelan lokal) dan
  impor byte ke database target dalam satu transaksi (hapus urut terbalik,
  insert replace, salin `app_meta` non-lokal, hook `afterImport`). Stub untuk web.
- **snapshot_sync.dart** — urutan tabel bersama diturunkan dari skema (topologi
  foreign key), `createSnapshotPayload` (ekspor, checksum, enkripsi, HLC baru,
  tanda tangan perangkat) dan `applySnapshotPayload` (validasi versi skema,
  toko, HLC floor, manifest perangkat aktif, duplikat, stale, outbox/inbox
  harus bersih, tanda tangan, checksum, impor, pertahankan counter dokumen,
  kredensial lokal, remap id akun, turunkan peran `owner`, set cursor, tandai
  `applied_deltas`).
- **sync_conflict_rules.dart** — kelas eksepsi (`RetryableSyncException`,
  `ProtocolVersionException`, `CompensationRequired`), `SenderProfile`
  (peran/izin pengirim dari relay), aturan konflik: himpunan alasan
  superseded/review/final/permanent, `compareHlc` (HLC lalu device_id),
  `senderViolation` (izin per entity/aksi), backoff 1,2,4..240 menit,
  `reasonFor` (klasifikasi galat dari teks), `relayHistoryPruned`.
- **compensation_service.dart** — memproses `sync_compensations` (D25): bila
  perangkat ini asal retur yang kalah oleh void, jalankan
  `SaleReturnService.reverseReturn` otomatis lalu tandai konflik `void_menang`.
- **sync_scheduler.dart** — penjadwal foreground: debounce 3 detik setelah
  enqueue, cadangan tiap 15 menit, saat resume. Satu `tick` berurutan:
  kompensasi → day digest rekonsiliasi → `syncNow` → arsip → tutup periode
  otomatis → purge.
- **sync_service.dart** — inti: konfigurasi, identitas relay, key ring,
  key-wrap, rotasi kunci, pembagian kunci, undangan, cabut perangkat,
  bootstrap/snapshot, sync round (cek kelengkapan sebelum unggah snapshot),
  registrasi perangkat, statistik/konflik, `enqueue*` untuk ±25 jenis entitas,
  `syncNow` (push → retry inbox → pull feed → ack), `_applyOnce`/`_apply`
  per entitas, inbox/dead-letter/kompensasi, pembersihan riwayat.

---

## 2. Alur sinkron lengkap

### 2.1 Identitas & pendaftaran perangkat
1. `configure` menyimpan `sync.relay_url`, `sync.store_id` (default `utama`);
   enroll token ke `SecureStore` (bukan DB).
2. `registerRelayDevice` (owner/viewer): butuh premium, owner id + public key
   owner (dari `LicenseService`), private key owner kecuali viewer. Membuat
   perangkat lokal (`DeviceService.registerDevice`) bila belum ada, lalu
   `POST /relay/devices` dengan public key Ed25519 & X25519 perangkat. Simpan
   `sync.relay_device_id`, `sync.local_device_id`, token (scoped per toko).
   Bila id relay berubah (re-enroll), outbox `pending` dipindah ke id baru dan
   `device.seq_floor` dihapus.
3. Setelah enroll: `bootstrap` → bila ada `wrapped_key` untuk perangkat ini,
   verifikasi tanda tangan key-wrap dengan **kunci owner yang dipin**
   (`owner_identity.public_key`), unwrap dengan kunci X25519 perangkat, simpan
   ke ring. Bila owner dan relay melaporkan belum ada kunci toko, owner
   membuat kunci baru (v1) dan mengunggah wrap untuk dirinya sendiri.
4. Karyawan/pairing owner kedua lewat `claimInvite`/`employeeLogin`/
   `createPairing` (dipanggil dari `data/pairing_service.dart`,
   `data/employee_auth_service.dart`).

### 2.2 Kunci toko & rotasi
- Kunci toko 32 byte acak. Ring menyimpan semua versi; amplop membawa
  `key_id` + `key_version` sehingga riwayat tetap terbaca.
- Pembagian: `wrapStoreKeyForDevice` (owner menandatangani
  `{store_id, device_id, wrapped_key, key_version}` dengan
  `owner.signing.private`). `syncStoreKeysToDevices` membungkus untuk perangkat
  aktif yang belum punya kunci / versinya lama; dipanggil otomatis tiap ≥10
  menit oleh owner di akhir `syncNow` (`_shareKeysIfNeeded`).
- `refreshStoreKey` (dipanggil tiap sync): ambil wrap dari bootstrap,
  verifikasi tanda tangan owner yang dipin, unwrap, gabungkan ke ring; versi
  lebih tinggi menjadi aktif.
- `rotateStoreKey`: buat kunci baru versi max+1, wrap ke semua perangkat aktif
  (tidak dicabut), bila gagal di tengah coba wrap ulang kunci lama ke perangkat
  yang sudah dirotasi; terakhir simpan ring lokal (aktifkan versi baru) dan
  audit `key.rotate`.
- Escrow: `deriveEscrowStoreKey` + Shamir 2-dari-3 (`installRecoveredStoreKey`
  memasang kunci hasil pemulihan).

### 2.3 Enqueue / outbox
- Setiap perubahan lokal memanggil `enqueueX(...)` di dalam transaksi bisnis
  yang sama (`txn`). `enqueue` membaca device id (`sync.relay_device_id` atau
  `device.current_id`), `seq = max(MAX(seq) outbox device ini, device.seq_floor)+1`,
  HLC = HLC baris entitas bila diberikan (`sync_hlc_wall/counter`), kalau tidak
  `nextHlc(MAX outbox)`. `idempotency_key = newSyncId()`. Payload JSON polos
  di `sync_outbox` (status `pending`). Memicu `SyncScheduler.requestSync()`.
- Amplop **dibangun saat kirim**, bukan saat enqueue: ditandatangani dengan
  kunci perangkat dan kunci toko aktif saat itu.
- `cleanupSyncHistory` menghapus outbox `sent` > 90 hari setelah menyimpan
  `device.seq_floor` agar seq tetap monoton. `applied_deltas` tidak pernah
  dihapus.

### 2.4 Push
`_syncNowBody`: cek premium, tidak dicabut, tidak butuh bootstrap pasca-restore,
`refreshEmployeePermission` (izin karyawan ditandatangani owner yang dipin),
`refreshStoreKey`. Outbox `pending` yang jatuh tempo diurutkan `seq`, dibangun
jadi amplop, dikirim `_sendBatches` (batch adaptif: jumlah awal 5, naik 1,5×
saat sukses, dibatasi `max_batch` relay; bytes 256 KB). 426 → tandai
"perbarui aplikasi", tunda 1 jam. 429/503 → batch dibagi dua, tunda
`retry_after`. 4xx lain pada batch >1 → kirim satu-satu. 409 mengandung "seq"
→ seq diberi nomor baru. Outbox tidak pernah menjadi dead-letter; selalu
`pending` dengan backoff.

### 2.5 Pull / feed
1. Ambil daftar perangkat relay → peta public key dan `SenderProfile`.
2. `_retryInbox`: amplop yang sebelumnya gagal (`sync_inbox` `pending`) dicoba
   ulang bila backoff habis; yang masih backoff langsung menjadi `blockedSeq`.
3. Feed berhalaman dari cursor (`sync_cursor` per store+device). Periksa
   pemangkasan (`relayHistoryPruned`) dan `snapshot_required`.
4. Per amplop: lewati milik sendiri, lewati `relay_seq <= pageCursor`, lewati
   yang sudah dicoba di inbox; pengirim tak dikenal → `blockedSeq`.
5. `_applyOnce` → gagal: `_rememberFailure` (inbox + konflik), backoff; setelah
   8 percobaan atau galat permanen → dead-letter (`failed`) yang tidak menahan
   cursor. `CompensationRequired` tidak menahan cursor.
6. Ack ke relay + `_setCursor` sampai `blockedSeq-1` (atau halaman terakhir).
   Amplop sesudah celah tetap diterapkan (idempoten) dan akan diakui setelah
   celah terisi.
7. `_ackOpenRound`, `cleanupSyncHistory`; bila tidak tertahan:
   `OpnameService.processPending`, `_shareKeysIfNeeded`.

### 2.6 Apply remote per entitas (`_applyOnce` → `_apply`)
- `_applyOnce`: verifikasi amplop (di luar transaksi), lalu dalam satu
  transaksi: cek `applied_deltas` (idempotensi), cek `store_id` (lain toko →
  konflik final `toko_tidak_cocok`), `_apply`, lalu periksa konflik baru
  (`id > conflictFloor`): alasan yang bukan superseded/review/final membuat
  seluruh transaksi di-rollback (`_ApplyRejected` → `RetryableSyncException`).
  Sukses → insert `applied_deltas`, `noteRemoteHlc` (naikkan `sync.hlc_floor`),
  `sync.last_success_at`.
- `_apply`: `senderViolation` (dicabut, akun nonaktif, viewer, owner-only,
  harga, izin per entity) → konflik final. Gerbang fitur opsional
  (`FeatureGate.acceptsRemote`) → konflik `fitur_nonaktif` (review).
- Per entitas:
  - **customer, unit, harga_jasa, supplier, supplier_followup, work_order,
    estimate, debt, commission, employee, salary**: LWW HLC lewat `_remoteWins`
    (HLC lebih besar menang; sama → lokal dipertahankan kecuali lokal 0:0).
    Unit/followup/komisi/status order melempar retryable bila induk belum ada.
    Supplier: tombstone hanya via `delete`, relasi barang diganti penuh.
    Employee: hanya diperbarui bila akun sudah ada lokal, izin diterapkan bila
    `permission_version` tidak turun, peran `owner` diturunkan
    (`employeeRole`). Salary: satu pembayaran per siklus; yang kedua jadi
    konflik `gaji_ganda` + catat arus kas.
  - **stock**: LWW + validasi harga ≥0; karyawan tidak boleh mengubah harga
    (`harga_dikunci_owner`); barang baru dengan kode bentrok diberi kode
    turunan (konflik review); saldo awal negatif ditolak.
  - **stock_movement**: append-only per `sync_id`; delta selalu dijumlahkan;
    opname absolut hanya bila HLC lebih baru dari HLC barang; HLC barang
    dinaikkan; stok negatif dicatat review.
  - **nota**: didelegasikan ke `AppDatabase.applyNotePayloadTx`
    (`data/note_sync.dart`); setelahnya tandai estimasi dikonversi, tautkan
    work order, cek harga di bawah batas, dan bila terjadi renumber
    (`no_nota_bentrok`) umumkan nomor baru lewat enqueue.
  - **supplier_purchase/payment/return**: gerbang fitur → `PurchaseService`.
  - **opening_balance** → `OpeningBalanceService`; **pajak_pembayaran** →
    `PajakPaymentService` (tolakan → konflik rejected); **store_feature** →
    `FeatureFlagsService`; **store_settings** → `StoreSettingsService`.
  - **work_order_status**: log append-only, validasi transisi untuk non-owner,
    status order = log HLC terbesar.
  - **nota_adjustment**: koreksi pada nota VOID → konflik review (void menang);
    selain itu `NotaAdjustmentService.applyRemote` + cek di bawah modal.
  - **day_digest**: simpan, bandingkan hash dengan digest lokal; beda →
    `reconciliation_requests` + (owner) `data_request` + konflik review.
  - **period_closing**: insert-once per (store, periode, rev); hash beda →
    `tutup_buku_bentrok`.
  - **archive_return**: insert-once + item + kas refund sekali.
  - **data_request**: hanya target; balas `data_response` berisi payload
    nota (dan estimasi) hari itu. **data_response**: menerapkan tiap payload
    bersarang lewat `_apply` dengan profil pengirim.
  - Lainnya → konflik `entity_belum_didukung`.

### 2.7 Konflik
- Tabel `sync_conflicts` (status `open`/`review`/`rejected`/`retrying`/
  `failed`/`ignored`), `sync_inbox` menyimpan amplop gagal untuk "Coba lagi".
- `retryConflict` mengembalikan inbox ke `pending` (retry 0);
  `ignoreConflict` menandai inbox `ignored` + menulis `applied_deltas`.
- `blockingConflictCount` menahan unggah snapshot.
- Kompensasi D25: `note_sync` melempar `CompensationRequired` bila void menang
  atas retur milik perangkat ini → `_queueCompensation` → `sync_compensations`
  → `CompensationService` membalik retur → void diterapkan di percobaan
  berikutnya.

### 2.8 Snapshot / bootstrap
- Unggah (owner): `startUploadCheck` (outbox/inbox/konflik bersih, cursor =
  latest, buat sync round, ack round) → perangkat lain meng-ack round saat
  sync → `uploadSnapshot` (round `complete`, ekspor + enkripsi + tanda tangan,
  `store_seq = latest`).
- Terapkan: `bootstrapNow` (manual) atau saat feed `snapshot_required`.
  Kunci pengirim diambil dari daftar perangkat relay. `applySnapshotPayload`
  menolak snapshot lebih tua dari `sync.hlc_floor`, tidak mencakup semua
  perangkat penulis aktif, atau saat outbox/inbox belum bersih. Setelah impor:
  cursor = `store_seq`, ack relay, hapus `sync.restore_requires_bootstrap`.

### 2.9 Arsip
Scheduler → `ArchiveService.processPending`: pindai nota berubah
(`updated_at > archive.scan_cursor`), antrekan nota yang belum punya arsip,
unggah ≤10 per putaran, simpan receipt bertanda tangan server (wajib cocok
`serverLicensePublicKey`). Purge lokal hanya boleh setelah
`verifyStoredReceipt`.

### 2.10 Putaran sinkron (scheduler)
`SyncScheduler.tick` hanya saat foreground; satu `tick` pada satu waktu;
`SyncService.syncNow` juga single-flight (`_inflight`). Semua penulisan sync
lewat `AppDatabase.runViewerSyncWrite`.

### 2.11 Pencabutan perangkat
- Owner: `revokeRelayDevice` (`/relay/manage/devices/<id>/revoke`). Penerima
  menolak amplop dari profil `revoked` (`pengirim_dicabut`, final).
- Perangkat yang dicabut: relay membalas `device_revoked`/403 "dicabut" →
  `sync.device_revoked_at`, sync berhenti, outbox tidak dibuang
  (`exportOutboxJson`).
- `purgeDeviceIdentity`: cabut di relay (best-effort), hapus kunci perangkat,
  token, kunci toko, setelan identitas, cursor.
- Rotasi kunci sesudah pencabutan tidak otomatis; owner harus menjalankan
  `rotateStoreKey`.

### 2.12 Invarian
- **Urutan**: `seq` per pengirim monoton (`device.seq_floor`); relay memberi
  `relay_seq` global. Cursor hanya boleh maju sampai sebelum amplop pertama
  yang tertahan.
- **HLC**: LWW untuk data master; append-only untuk log/movement/koreksi;
  `sync.hlc_floor` dinaikkan setiap delta remote diterapkan; snapshot harus
  ≥ floor.
- **Idempotensi**: `idempotency_key` unik per baris outbox; `applied_deltas`
  permanen; snapshot ditandai `snapshot:<id>`.
- **Enkripsi**: payload AES-256-GCM dengan kunci toko; relay hanya melihat
  petunjuk (entity/action/entity_id). Key-wrap X25519+HKDF+AES-GCM.
- **Tanda tangan**: amplop + petunjuk (Ed25519 perangkat), key-wrap & izin
  karyawan (kunci owner yang dipin), snapshot (perangkat pengirim), receipt
  arsip (kunci server lisensi).

---

## 3. Ketergantungan ke modul lain
- `core/`: `app_config` (protocolVersion, serviceConfigured, appVersion,
  archiveBaseUrl), `app_log`, `dates` (nowIso UTC), `ids` (newSyncId),
  `relay_url`.
- `auth/`: `operator`, `permissions` (konstanta izin).
- `data/`: `app_database` (db, setting, `runViewerSyncWrite`,
  `noteSyncPayload`, `applyNotePayloadTx`, `nextSyncHlc`, `noteRemoteHlc`,
  `recordModalSql`, `schemaVersion`), `secure_store`, `license_service`,
  `license_verifier` (`serverLicensePublicKey`, `isTrustedPermissionSigner`),
  `device_service`, `account_service`, `access_control`, `audit_service`,
  `feature_flags`, `note_sync`, `nota_adjustment_service`, `opname_service`,
  `opening_balance_service`, `pajak`, `pajak_payment_service`,
  `purchase_service`, `stock_ledger`, `store_settings`, `models`,
  `sale_return_service`, `receipt_service`, `reconciliation_service`,
  `period_closing_service`, `purge_service`, `restore_lock`.
- Paket: `cryptography`, `crypto`, `http`, `sqflite`, `path`, Flutter widgets.
- Dipanggil dari UI (`premium_screen`, `upload_backup_dialog`,
  `owner_viewer`, `sync_conflicts_screen`) dan `pairing_service`,
  `employee_auth_service`.

---

## 4. Dugaan bug / cacat logika

### B1 — Key ring kunci toko tidak di-scope per toko (TINGGI)
- **Lokasi**: `sync_service.dart:123-170` (`_keyRingSecret =
  'sync.store_key_ring'`), `sync_secrets.dart:15-22, 33`.
- **Bukti**: `SyncSecrets._scopedKeys` memuat `sync.store_key` tetapi **tidak**
  `sync.store_key_ring`; untuk kunci di luar daftar, `read/write/delete`
  langsung ke `SecureStore` global (`sync_secrets.dart:33,48-49,55-56`).
  `storeKeyRing()` membaca ring dulu, jadi parameter `storeId` diabaikan.
  `SecureStore` sendiri tidak men-scope (`data/secure_store.dart`).
- **Skenario**: satu HP membuka toko A dan B (kasus yang justru disebut di
  komentar `sync_secrets.dart:4-6`). Di toko B `refreshStoreKey` menemukan
  ring milik A → `withKey(keyVersion, kunciB)` menimpa versi yang sama milik A
  (`sync_service.dart:315`). Kembali ke toko A, amplop A gagal "kunci belum
  tersedia"/dekripsi; refresh A menimpa lagi. Toko B juga bisa mengenkripsi
  amplop/arsip dengan kunci A bila wrap B belum ada (`ensureStoreKeyRing`
  mengembalikan ring A). `purgeDeviceIdentity` satu toko menghapus ring semua
  toko (`:587`).

### B2 — Antrean kompensasi void-vs-retur tidak pernah terisi (TINGGI)
- **Lokasi**: `sync_service.dart:3786-3798`.
- **Bukti**: query `sale_returns` hanya `columns: ['sync_id']`, lalu
  membandingkan `row['device_id']` (selalu `null` → `''`) dengan
  `localDevice`. `ownReturns` selalu kosong → `return` sebelum insert.
- **Skenario**: HP-A membuat retur atas nota X; HP-B mem-void nota X dengan
  HLC lebih awal. Di HP-A `note_sync.dart:512-524` melempar
  `CompensationRequired` → `_queueCompensation` tidak menulis apa pun →
  `CompensationService` tidak punya pekerjaan → amplop void dicoba ulang setiap
  putaran (`next_retry_at = now`, tidak pernah permanen,
  `sync_service.dart:3723-3737, 3845-3848`) dan nota X di HP-A tidak pernah
  void. Data HP-A berbeda selamanya dari perangkat lain.

### B3 — Alasan konflik yang tidak terdaftar membuat delta di-rollback berulang lalu dead-letter (TINGGI/SEDANG)
- **Lokasi**: `sync_service.dart:3537-3554` dengan himpunan di
  `sync_conflict_rules.dart:159-214`.
- **Bukti**: konflik baru yang alasannya tidak ada di superseded/review/final
  membuat transaksi di-rollback. Alasan yang dicatat sebagai "review/diterima"
  tetapi tidak terdaftar:
  - `ppn_tanpa_snapshot` (`data/note_sync.dart:410-420`, komentarnya "tetap
    diterima agar antrean tidak macet");
  - `void_menang` untuk perangkat yang **bukan** asal retur
    (`note_sync.dart:491-503`, tanpa throw → maksudnya void diterapkan);
  - `transisi_status_dilarang` (`sync_service.dart:5774-5782`, status review);
  - `tutup_buku_bentrok` (`sync_service.dart:5983-5997`, status review);
  - `entity_belum_didukung` (`:6178-6184`).
  Karena insert konflik ikut ter-rollback, setiap percobaan menyisipkan lagi →
  ditolak lagi. Alasan retryable ini menahan cursor (backoff 1+2+…+128 menit)
  dan setelah 8 kali menjadi dead-letter.
- **Skenario**: nota dari aplikasi versi lama dengan PPN tanpa snapshot, atau
  karyawan mengubah status order lewat transisi yang tidak diizinkan → seluruh
  sinkron toko di perangkat penerima tertahan ±4 jam, lalu dokumen itu tidak
  pernah diterapkan.

### B4 — Cursor bisa mundur setelah "Coba lagi" pada dead-letter lama (SEDANG/TINGGI)
- **Lokasi**: `sync_service.dart:3178-3185` (tanpa pengecekan `> cursor`),
  bandingkan dengan `:2980-2985` yang memakai `if (halt > cursor)`; sumber
  `blockedSeq` di `:3630-3635, 3759`; `retryConflict` `:1188-1198`.
- **Skenario**: amplop seq 100 dead-letter; cursor maju ke 5000; relay
  memangkas sampai 4000. Owner menekan "Coba lagi"; percobaan gagal lagi
  (retryable) → `blockedSeq = 100` → `ackSeq = 99` → `_setCursor(99)` dan ack
  mundur. Putaran berikutnya feed mulai dari 99, `relayHistoryPruned` benar →
  sinkron berhenti dengan galat "Riwayat relay sudah dipangkas" sampai ada
  snapshot baru. Tanpa pemangkasan pun seluruh riwayat diunduh ulang.

### B5 — Snapshot didekripsi hanya dengan kunci aktif (SEDANG)
- **Lokasi**: `sync_service.dart:623, 663-670, 3024-3031`;
  `snapshot_sync.dart:151-158, 312`.
- **Bukti**: `applySnapshotPayload` menerima satu `storeKey` (aktif) dan tidak
  membaca `key_id`; snapshot tidak menyimpan versi kunci.
- **Skenario**: owner membuat snapshot, lalu merotasi kunci (misal setelah
  mencabut HP hilang). Perangkat baru hanya menerima wrap versi baru →
  bootstrap gagal "dekripsi" sampai owner membuat snapshot baru (padahal
  `snapshot_required` bisa memblokir sinkron).

### B6 — Pengirim snapshot tidak diverifikasi sebagai owner / kunci dipin (SEDANG, keamanan)
- **Lokasi**: `sync_service.dart:652-662, 3017-3022`; `snapshot_sync.dart:306-311`.
- **Bukti**: public key pengirim diambil dari daftar perangkat relay, tidak
  ada cek `kind == owner` atau kecocokan dengan kunci owner yang dipin
  (berbeda dengan key-wrap dan izin karyawan). Snapshot menimpa seluruh tabel
  bersama (harga, setelan, akun).
- **Perlu dicek**: apakah relay hanya menerima `/relay/snapshots` dari owner.
  Jika relay disusupi atau perangkat karyawan memegang kunci toko, snapshot
  palsu bisa menimpa data.

### B7 — Ekspor snapshot memakai `VACUUM INTO` pada database SQLCipher (PERLU DICEK, berpotensi tinggi)
- **Lokasi**: `snapshot_platform_io.dart:16-17`.
- **Bukti**: modul backup sengaja menghindari `VACUUM INTO` di SQLCipher dan
  memakai `sqlcipher_export` (`data/app_database.dart:767-783`,
  `backup_service.dart:310-313`). Snapshot memakai `VACUUM INTO` tanpa syarat
  lalu membuka salinan dengan `databaseFactory` biasa tanpa password.
- **Risiko**: di Android (SQLCipher) salinan kemungkinan terenkripsi dengan
  kunci perangkat → gagal dibuka ("file is not a database"), jadi unggah
  snapshot owner gagal. Perlu diuji di perangkat SQLCipher.

### B8 — Opname absolut tidak komutatif dengan delta stok (SEDANG)
- **Lokasi**: `sync_service.dart:4548-4553`.
- **Skenario**: HP-B menjual 1 pcs pada T4 (delta −1). HP-A melakukan opname
  absolut = 10 pada T5. Di HP-A: opname lokal 10, lalu delta −1 datang → 9
  (delta selalu dijumlahkan). Di HP-B: −1 dulu, lalu opname T5 lebih baru → 10.
  Saldo akhir berbeda (9 vs 10). `opname_basis_milli` hanya diteruskan ke
  ledger, tidak dipakai untuk rebase.

### B9 — Perubahan harga barang bisa hilang karena HLC barang dinaikkan oleh pergerakan stok (SEDANG)
- **Lokasi**: `sync_service.dart:4554-4559, 4605-4606` (HLC barang = max dengan
  HLC movement) dan `:4326-4341` (`_remoteWins` atas `stock_items`).
- **Skenario**: owner (HP-A, lama offline) mengubah harga pada T1; kasir HP-B
  menjual barang itu pada T2 > T1. HP-C menerima movement T2 lebih dulu (HLC
  barang = T2), lalu amplop harga T1 → `versi_lokal_lebih_baru`, harga lama
  tetap di HP-C, sedangkan HP-A memakai harga baru. Divergensi permanen.

### B10 — LWW tanpa tie-break device_id (RENDAH)
- **Lokasi**: `sync_service.dart:4045-4047`.
- **Bukti**: HLC sama → lokal dipertahankan; aturan `compareHlc` dengan
  device_id (`sync_conflict_rules.dart:246-258`) tidak dipakai. Dua HP yang
  menyunting baris yang sama pada milidetik & counter sama akan menyimpan
  versinya masing-masing.

### B11 — Arus kas "gaji ganda" bisa tercatat berulang (RENDAH, perlu dicek)
- **Lokasi**: `sync_service.dart:5157-5176`.
- **Bukti**: insert `cash_ledger` dengan `sync_id` acak di luar blok
  `if (existing.isEmpty)`, tanpa cek `sumber_sync_id` (berbeda dengan
  `archive_return` di `:6112-6119`). Setiap amplop baru untuk salary yang sama
  (enqueue ulang dengan idempotency key baru) menambah satu baris kas negatif.
  Perlu dicek kapan `enqueueSalary` dipanggil ulang.

### B12 — HLC amplop dari `enqueue` tidak memakai `sync.hlc_floor` (RENDAH)
- **Lokasi**: `sync_service.dart:1392-1413` vs `AppDatabase.nextSyncHlc`.
- **Bukti**: entitas tanpa HLC baris (nota, day_digest, data_request/
  response, pengumuman renumber) memakai `nextHlc(MAX outbox)`, tidak menimbang
  HLC remote. Untuk nota keputusan memakai `record.sync_hlc_wall`
  (`note_sync.dart:392`), jadi dampaknya terbatas pada `hlc_wall` amplop/floor.
  HP dengan jam mundur bisa menghasilkan HLC amplop lebih kecil.

### B13 — Pengumuman renumber nota mengirim payload parsial (PERLU DICEK)
- **Lokasi**: `sync_service.dart:5353-5377`.
- **Bukti**: enqueue `nota`/`upsert` dengan `record` hanya `{sync_id, no_nota}`.
  Perlu dicek di `applyNotePayloadTx` bahwa payload parsial tidak menimpa field
  lain dengan null/0, dan HLC-nya (dari outbox, B12) tidak kalah sehingga
  diabaikan.

### B14 — Hash arsip tidak stabil (RENDAH)
- **Lokasi**: `archive_service.dart:199-209, 403`.
- **Bukti**: bundel memuat `generated_at: nowIso()`, jadi `content_hash` selalu
  baru; deduplikasi "hash sama" tidak pernah terpicu. Setiap pemindaian ulang
  nota yang `updated_at`-nya berubah tanpa perubahan isi membuat versi arsip
  baru (unggah dan penyimpanan berlebih).

### B15 — Paginasi pemindaian arsip memakai `updated_at > cursor` (RENDAH)
- **Lokasi**: `archive_service.dart:138-159`.
- **Skenario**: >10 nota memiliki `updated_at` identik (mis. impor/snapshot);
  setelah 10 pertama cursor = nilai itu, sisanya tidak pernah terpindai
  (`_queueMissingNotes` hanya menangkap nota yang belum punya arsip sama
  sekali, bukan perubahan).

### B16 — Outbox yang ditolak permanen oleh relay tidak pernah selesai (RENDAH/SEDANG)
- **Lokasi**: `sync_service.dart:3247-3299`; `snapshot_sync.dart:276-283`;
  `:1280-1283`.
- **Bukti**: `_failOutbox` selalu menyisakan `pending` (backoff ≤240 menit),
  tidak ada dead-letter outbox. Satu amplop yang selalu ditolak 4xx membuat
  `pendingCount() > 0` selamanya → unggah snapshot/backup dan penerapan snapshot
  di perangkat itu terblokir.

### B17 — Lain-lain (RENDAH)
- `protocol.dart:189-199` masih menerima tanda tangan legacy v1 walau komentar
  `:126-129` menyatakan tidak ada toleransi amplop lama.
- `relay_client.dart:390` men-decode JSON sebelum cek status (respons error
  non-JSON → `FormatException`), dan `:98-99` meng-cast `detail` ke `String`
  (detail berupa list/map → `TypeError`).
- `rotateStoreKey` (`sync_service.dart:400-429`): bila aplikasi mati setelah
  wrap terunggah tetapi sebelum ring lokal disimpan, perangkat lain sudah
  memakai kunci baru; owner hanya pulih bila wrap untuk perangkatnya sendiri
  ada di relay (perlu dicek).
- `bootstrapNow` memakai `client.devices()` default limit 100
  (`sync_service.dart:653`): pengirim snapshot di luar 100 perangkat pertama
  tidak ditemukan.
- `wrapStoreKey` tidak mengikat identitas penerima/pengirim ke HKDF; keaslian
  bergantung pada tanda tangan owner di luar wrap (sudah diverifikasi saat
  pakai).
