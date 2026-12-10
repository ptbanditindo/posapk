# 09 — Server relay (`relay/`)

Cakupan baca (setiap baris, berurutan sampai baris terakhir):

| File | Baris |
|---|---|
| `relay/lib/server.dart` | 3461 |
| `relay/lib/db.dart` | 497 |
| `relay/lib/google.dart` | 360 |
| `relay/lib/config.dart` | 141 |
| `relay/lib/auth_rules.dart` | 109 |
| `relay/lib/license.dart` | 97 |
| `relay/lib/sync_round.dart` | 57 |
| `relay/lib/canonical.dart` | 13 |
| `relay/bin/relay.dart` | 494 |
| `relay/README.md` | 269 |

Untuk memastikan perilaku transaksi, sumber paket `postgres-3.5.20`
(`~/.pub-cache/.../lib/src/v3/connection.dart`) juga dibaca seperlunya.

---

## 1. Tujuan tiap file

- **`bin/relay.dart`**: titik masuk CLI (`package:args`). Membaca config, membuka DB
  (otomatis menjalankan migrasi), lalu menjalankan subperintah (lihat bagian 3.4).
  `serve` memasang `RelayServer.handler` lewat `shelf_io.serve` dan hanya berhenti pada SIGINT.
- **`lib/config.dart`**: `RelayConfig.fromEnv()` membaca env proses, lalu `.env` di direktori
  kerja (env proses menang). `RELAY_DATABASE_URL` dan `RELAY_ADMIN_TOKEN` wajib ada. Default:
  host `0.0.0.0`, port 8787, batas simpan amplop 256 MB per toko, rasio peringatan 0,8,
  protokol minimum 1, perangkat dianggap aktif 30 hari, batas arsip 2 GB per owner, dan
  daftar CORS kosong. `DbParts.parse` mengurai URL postgres. `sslmode` selain `disable`
  dipetakan ke `require`.
- **`lib/db.dart`**: pembungkus **satu** `Connection` postgres (bukan pool). Berisi
  `query/one/execute`, `tx` (runTx), migrasi idempoten (CREATE/ALTER IF NOT EXISTS, termasuk
  backfill `archive_envelopes` dari `envelopes` yang dijalankan **setiap kali start**), serta
  helper JSONB `stringList/jsonList/jsonMap`.
- **`lib/license.dart`**: kunci Ed25519 server (`server_keys.name='license'`), dibuat saat
  pertama dipakai. Seed privat disimpan **plaintext** di DB. Juga berisi `issueToken`
  (token lisensi `base64url(canonicalJson).sig`), `verifyPayload` (verifikasi Ed25519 umum yang
  dipakai untuk tanda tangan perangkat dan owner), serta `signSummary` (ringkasan/kuitansi
  bertanda tangan server).
- **`lib/canonical.dart`**: `canonicalJson`, yaitu JSON dengan kunci map diurutkan rekursif.
  Harus identik dengan klien.
- **`lib/auth_rules.dart`**: aturan murni. Viewer tidak boleh mengirim amplop, field
  `hints_signature`, tabel izin dasar per peran (KASIR/MEKANIK/SUPERVISOR/KEDUANYA), dan
  `employeeEntityAllowed` (pemetaan entity/action ke izin). `store_feature`,
  `opening_balance`, dan `harga_jasa` hanya dari owner.
- **`lib/sync_round.dart`**: `evaluateSyncRound`. Putaran lengkap bila semua perangkat tercatat
  yang belum dicabut sudah ack dengan `last_seq >= latestSeq`, `pending == 0`, dan tidak ada
  data baru (`currentLatestSeq > latestSeq` berarti basi).
- **`lib/google.dart`**: verifikasi Google ID token manual. Prosesnya: ambil JWKS (cache 1 jam,
  dipaksa refresh bila `kid` tidak dikenal), verifikasi RS256 PKCS#1 v1.5 dengan BigInt, lalu
  periksa `iss`, `aud`, `exp` dan `iat` (leeway 30 detik), `sub`, `email`, dan
  `email_verified==true`. Berkas ini juga memuat `RateLimiter` in-memory (jendela geser per kunci).
- **`lib/server.dart`**: `RelayServer`, berisi semua endpoint, middleware (`logRequests`,
  CORS, penangkap error, penghitung beban), autentikasi, prune, dan putaran sinkron.

## 2. Middleware & autentikasi umum

- Urutan pipeline: `logRequests()` → `_cors` → `_errors` → `_load` → router (`server.dart:98-103`).
- `_cors`: OPTIONS dari origin yang tidak terdaftar dijawab 403. Respons biasa tetap dilayani,
  hanya tanpa header ACAO.
- `_errors`: `_BodyTooLarge` → 413, `_DeviceRevoked` → 403 `device_revoked`,
  `FormatException` → 400 `invalid_body`, selain itu 500 `internal_error` (stack di-`print`).
- `_body` (`222-251`): batas default 16 MB. Bila melebihi batas, server tetap menguras body
  sampai `maxBytes`, lalu 413. Body harus berupa objek JSON.
- Jenis autentikasi:
  - **Device token** `X-Device-Token` (`_deviceAuth`, `322-360`): dicocokkan lewat
    `sha256(token)` dengan `devices.token_hash`, JOIN `owners`. Perangkat yang dicabut memicu
    `_DeviceRevoked`. Perangkat `employee` yang akunnya nonaktif atau hilang langsung dicabut
    (`revoked_at=now()`). Setiap panggilan meng-update `last_seen_at`.
  - **Enroll token** `X-Relay-Enroll-Token` (`_ownerAuth`, `362-378`): baris `enroll_tokens`
    yang belum dicabut dan belum kedaluwarsa untuk `owner_id` di body.
  - **Admin** `Authorization: Bearer <RELAY_ADMIN_TOKEN>`, dibandingkan dengan perbandingan
    waktu-konstan (`380-396`).
  - **`_manageAuth`** (`416-432`): admin (untuk owner_id apa pun) **atau** perangkat dengan
    `owner_id` yang sama dan `kind=='owner'`. Kind `viewer` hanya diterima bila
    `allowViewer:true`.
- Lisensi: `_licenseState` (`297-309`). `active` = plan `premium` dan `period_end` di masa
  depan. Bila `period_end` NULL, nilainya dianggap **sekarang + 30 hari** (jadi tidak pernah
  habis).
- `_protocolRejection`: header `x-protocol-version` < minimum → 426.
- `_guardOverload` (`1146-1153`) hanya untuk endpoint amplop: >40 request aktif, antrean tulis
  >20, atau latensi terakhir >1,5 detik → 429 `relay_sibuk`.

## 3. Endpoint

Singkatan: **DT** = device token, **ET** = enroll token, **ADM** = admin, **MA** = `_manageAuth`.

| Endpoint | Auth | Validasi utama | Efek DB | Respons |
|---|---|---|---|---|
| `GET /relay/health` | tanpa | – | `SELECT 1`, `COUNT(*) envelopes` (global), jumlah round open | ok, license_public_key, google_login, uptime, active_requests, write_queue, latency, backlog global |
| `POST /relay/devices` (enroll) | ET untuk `owner_id` | owner ada; `owner_public_key` TOFU (diisi bila kosong, 409 bila beda); `store_ids` regex `[A-Za-z0-9._:-]{1,64}`, jumlah ≤ `license_store_limit`; `kind` hanya `owner`/`viewer`, dipilih **klien**; `employee_account_id` dilarang | INSERT devices; **ET dicabut setelah dipakai** (`642-647`); device_events `enroll` | device, token (sekali tampil), license_token, license |
| `POST /relay/pairing` | MA tanpa viewer | ttl 5-20 menit | INSERT enroll_tokens | code (=ET baru), expires_at |
| `POST /relay/keys` | DT + lisensi aktif | store milik pengirim dan target, target milik owner yang sama, tanda tangan owner atas `{store_id,device_id,wrapped_key,key_version}` (fallback v1 tanpa key_version); versi tidak boleh turun (409 `stale_key`) | UPSERT store_keys; device_events `key_wrap` | ok |
| `POST /relay/envelopes` | DT + lisensi aktif + protokol | lihat `_ingestEnvelope` di bawah | prune lalu tx(advisory lock per store, INSERT envelopes + archive_envelopes) | id, relay_seq, duplicate?, max_batch, storage |
| `POST /relay/envelopes/batch` | idem | `envelopes` non-kosong; lock semua store terurut; semua amplop dalam satu tx (gagal satu, gagal semua) | idem | results[], accepted |
| `GET /relay/feed` | DT + protokol | store milik perangkat; limit 1-500 | hanya baca | envelopes (`relay_seq > since`, broadcast atau ditujukan ke perangkat ini), next_seq, latest_seq, log_start_seq, pruned_through, snapshot_required (bila cursor server < store_seq snapshot) |
| `POST /relay/feed/ack` | DT + protokol | store milik perangkat; `last_seq` di-clamp ke `[0, latest]` | UPSERT cursors (GREATEST) | cursor |
| `GET /relay/devices` | DT (kind apa pun, termasuk employee) | limit/offset | – | semua perangkat owner + izin akun + has_key |
| `GET /relay/bootstrap` | DT + protokol | store milik perangkat | – | wrapped_key milik perangkat, store_key_exists, snapshot penuh (ciphertext), cursor, latest |
| `POST /relay/sync/rounds` | DT kind=owner | store milik perangkat | UPDATE round open → `superseded`; INSERT sync_rounds(devices manifest) | payload round |
| `GET /relay/sync/rounds/open` | DT | store milik perangkat; perangkat tercatat di manifest | – | round atau null |
| `GET /relay/sync/rounds/<id>` | DT | owner sama (store **tidak** dicek) | – | payload round |
| `POST /relay/sync/rounds/<id>/ack` | DT | owner+store cocok, perangkat ada di manifest; last_seq di-clamp ke latest round; pending di-clamp 0..1e6 | UPSERT sync_round_acks; bila lengkap → status `complete` | payload |
| `POST /relay/snapshots` | DT + lisensi; body ≤ storageLimit+8 MB | store milik perangkat; kind=owner; round milik owner/store dan `complete`; `store_seq == round.latest_seq`; tanda tangan perangkat atas metadata | UPSERT snapshots (satu per owner+store) | id, complete |
| `POST /archive/documents` | DT + lisensi (kind apa pun) | store milik perangkat; doc_type/doc_id regex ≤120; kuota arsip owner (SUM ciphertext) | tx: INSERT archive_documents + archive_index_tokens (tanpa batas jumlah) | kuitansi bertanda tangan server |
| `GET /archive/documents` | DT | store milik perangkat | – | satu dokumen (ciphertext) |
| `GET /archive/search` | DT | token atau rentang tanggal; limit ≤200 | – | daftar metadata |
| `GET /archive/export` | DT | store milik perangkat; `since` dicast ke timestamptz (format salah → 500) | – | dokumen + ciphertext, paginasi |
| `POST /relay/invites/claim` | tanpa token; rate limit 10/10 menit/IP | public_key & encryption_key wajib; kode ada, belum diklaim, belum kedaluwarsa; akun aktif; store sah | tx: INSERT device `employee` + UPDATE invites claimed | device, token, **account beserta password_hash/salt/iterations**, permission, license |
| `GET /relay/permissions/me` | DT | – | – | akun (tanpa rahasia) + permission bertanda tangan |
| `GET /relay/manage/accounts` | MA + viewer | – | – | daftar akun (tanpa hash) |
| `POST /relay/manage/accounts` | MA tanpa viewer | owner_public_key terdaftar; `permission_signer_public_key == owner key`; payload owner_id/account_sync_id cocok; tanda tangan valid; store regex; version>0; iterasi 120k-2M; hash wajib untuk akun baru. `aktif`, `password_*` **tidak** termasuk payload bertanda tangan | UPSERT accounts; bila `aktif==false` semua perangkat akun dicabut | akun |
| `GET /relay/manage/invites` | MA + viewer | – | – | 50 undangan terakhir **termasuk kode aktif** |
| `POST /relay/manage/invites` | MA tanpa viewer | ttl 1-1440 menit; akun aktif; store sah dan diizinkan akun | INSERT invites (kode 6 karakter dari alfabet 32) | code |
| `GET /relay/manage/devices` | MA + viewer | – | – | perangkat |
| `POST /relay/manage/devices/<id>/revoke` | MA tanpa viewer, `owner_id` di query | perangkat milik owner | UPDATE revoked_at; DELETE store_keys perangkat itu; event `revoke` | ok |
| `POST /relay/account/delete` | MA tanpa viewer | `confirm == owner_id` | tx: DELETE owner_identities, followup_quota, owners (cascade ke tabel lain) | ok |
| `POST /relay/crash` | tanpa; 30/5 menit/IP | maks 20 laporan, kolom dipotong | INSERT crash_reports; DELETE laporan >90 hari | stored |
| `GET /relay/admin/license-public-key` | ADM | – | – | kunci publik |
| `POST /relay/admin/owners` | ADM | owner_id non-kosong | UPSERT owners (premium, period_end = now+days); INSERT ET 15 menit | enroll_token, license_token |
| `GET/POST /relay/admin/identities` | ADM | email regex; owner ada; subject tidak dipakai email lain | UPSERT owner_identities (email bisa dipindah ke owner lain) | identitas |
| `POST /relay/auth/google` | tanpa; 20/5 menit/IP | verifikasi ID token; identitas dicari via subject lalu email; email harus sama; subject di-bind saat pertama login; lisensi aktif (402 bila tidak) | UPDATE subject/last_login; INSERT ET 15 menit | enroll_token, license_token, summary bertanda tangan, stores |
| `POST /relay/auth/employee` | tanpa; 15/5 menit/IP | owner + username + password (PBKDF2 dari DB) | bila `device.public_key` ada: UPDATE device yang public_key-nya sama (rotasi token, ganti encryption_key dan store_ids) atau INSERT device employee baru | token, akun publik, permission, license, stores |
| `POST /relay/auth/employee/password` | tanpa; 10/10 menit/IP | password lama benar; password baru ≥8 | UPDATE hash (600k iterasi), must_change=false | ok |
| `POST /relay/followup/quota` | DT | `code` 8-96 karakter | UPSERT followup_quota per `owner:<id>`, used = GREATEST(laporan klien), consume atomik `used < 20` | used, limit, allowed |

### `_ingestEnvelope` (`server.dart:897-1144`)
1. `sender_device_id` harus sama dengan perangkat token, dan store harus milik perangkat.
2. `protocol_version` amplop ≥ minimum.
3. Field wajib: store, idempotency_key, ciphertext, nonce, key_id, seq>0, signature.
4. Ed25519 perangkat atas `fields` kanonik (v, store, sender, recipient, seq, hlc, idem, ciphertext, nonce, key_id, entity, action, entity_id, [protocol_version], [key_version bila protokol ≥2]).
5. `hints_signature` wajib dan valid (ditandatangani **perangkat itu sendiri**).
6. Viewer → 403. Employee → `_employeeCanSend` (izin berdasarkan `accounts.extra_permissions` + peran dasar).
7. Dedup berdasarkan `(owner, idempotency_key)` atau `(owner, store, sender, seq)`. Idempotency sama → `duplicate:true`. Seq sama dengan kunci lain → 409 `seq_conflict`.
8. Kuota: SUM(octet_length) amplop toko + amplop baru > `storageLimitBytes` → 413 `storage_full`.
9. INSERT ke envelopes dan archive_envelopes (permanen).

---

## 3.1 Skema tabel & relasi (`db.dart:64-425`)

- `server_keys(name PK, private_key, public_key)`: kunci lisensi server.
- `owners(owner_id PK, owner_public_key, license_plan, license_period_end, license_store_limit)`: akar dari semua tabel lain.
- Tabel berikut memakai FK `owner_id → owners ON DELETE CASCADE`:
  - `enroll_tokens(token PK plaintext, expires_at, revoked)`
  - `devices(id PK, kind owner|viewer|employee, employee_account_id, public_key, encryption_key, owner_public_key, store_ids JSONB, token_hash, last_seen_at, revoked_at)`
  - `store_keys(PK owner,store,device; device_id → devices CASCADE; wrapped_key, signature, key_version)`
  - `envelopes(id PK, relay_seq BIGSERIAL global UNIQUE, UNIQUE(owner,store,sender,seq), UNIQUE(owner,idempotency_key), ...)` + index (owner,store,relay_seq)
  - `snapshots(PK owner,store)`: hanya satu snapshot terbaru per toko
  - `sync_rounds(id PK, latest_seq, devices JSONB, status open|superseded|complete)` → `sync_round_acks(PK round,device; FK ke sync_rounds dan devices, CASCADE)`
  - `accounts(PK owner,sync_id; UNIQUE owner,username; izin, hash password, payload/signature izin)` → `account_store_access` (FK (owner,sync_id) CASCADE; **tidak dipakai sama sekali oleh server**)
  - `device_events` (audit), `invites(code PK, account_sync_id, store_id, expires_at, claimed_*)`
  - `cursors(PK owner,device,store; device FK CASCADE)`, `retention(PK owner,store, pruned_through)`
  - `owner_identities(email PK, subject UNIQUE, owner_id)`
  - `archive_documents(PK owner,store,doc_type,doc_id,content_hash)`, `archive_index_tokens`, `archive_envelopes(archive_seq PK, UNIQUE owner,idempotency_key)`
- Tanpa owner: `crash_reports(id PK)` dan `followup_quota(user_code PK)`. Isi `user_code` = `owner:<id>`, dan baris ini dihapus eksplisit saat akun dihapus.

## 3.2 Pruning / retensi

- **Amplop** (`_pruneAcknowledged`, `1244-1291`) dipanggil sebelum setiap submit amplop.
  Perangkat relevan adalah perangkat yang belum dicabut, memegang store itu, dan terlihat dalam
  `deviceActiveDays` (30) hari, yaitu semua kind `owner` ditambah perangkat employee terbaru per
  akun. Viewer tidak dihitung. Bila semua perangkat relevan punya cursor, amplop dengan
  `relay_seq ≤ MIN(cursor)` dihapus, lalu `retention.pruned_through` dinaikkan.
  `archive_envelopes` tidak pernah dipangkas.
- **Crash reports**: dihapus bila >90 hari, tetapi hanya saat ada kiriman crash baru.
- **CLI `maintenance`** memangkas enroll_tokens kedaluwarsa, invites kedaluwarsa atau sudah lama
  diklaim, dan sync_rounds non-open yang lebih tua dari N hari (default 90). Opsional
  `VACUUM ANALYZE`.
- **Tidak pernah dipangkas**: `device_events`, `archive_documents`, `archive_index_tokens`,
  `archive_envelopes`, perangkat yang dicabut, `cursors`, dan `sync_round_acks` (kecuali via
  cascade).

## 3.3 Batas ukuran & rate limit

- Body 16 MB (default). Snapshot `storageLimitBytes + 8 MB` (default 264 MB).
- Amplop per toko 256 MB (ciphertext+nonce). Arsip per owner 2 GB (SUM `length(ciphertext)`).
  Index token arsip tidak dihitung.
- Feed 1-500, devices 1-500, archive search 1-200, archive export 1-500.
- Rate limit in-memory per IP (diambil dari `X-Forwarded-For` bila ada): Google 20/5 menit,
  crash 30/5 menit, login karyawan 15/5 menit, ganti password 10/10 menit, klaim undangan
  10/10 menit. Tidak ada rate limit global. Overload guard hanya untuk amplop.
- `_batchLimits` memberi saran batch (5-100 item, 128 KB-4 MB) ke klien.

## 3.4 Perintah CLI (`bin/relay.dart`)

| Perintah | Fungsi |
|---|---|
| `serve` | menjalankan HTTP server; berhenti hanya pada SIGINT |
| `migrate` | membuka DB (migrasi otomatis), mencetak URL tersamarkan |
| `key` | mencetak kunci publik lisensi + string dart-define |
| `list-owners` | daftar owner + lisensi |
| `owner --owner-id --public-key --days --stores [--force]` | upsert owner premium; ganti kunci owner butuh `--force`; ET **365 hari** |
| `seed-demo` | owner `owner_demo` (lisensi 10 tahun, 3 toko), akun `kasir`/`mekanik` dengan password tetap dan PBKDF2 10.000 iterasi |
| `crashes --limit` | ringkasan crash per error_type/versi + laporan terbaru (message, stack) |
| `identity --email --owner-id [--subject]` | kaitkan email Google ke owner |
| `license --owner-id [--days] [--stores]` | ubah masa/batas lalu cetak token lisensi |
| `token --owner-id` | ET baru 365 hari |
| `maintenance [--days] [--dry-run] [--vacuum]` | pembersihan (bagian 3.2) |

---

## 4. Dugaan bug / celah keamanan / cacat logika

Hanya temuan yang saya verifikasi langsung dari kode. Untuk yang bergantung pada perilaku
di luar repo, alasannya ditulis.

### T1. Rate limit per IP dapat dilewati dengan memalsukan `X-Forwarded-For` (TINGGI)
- **Lokasi:** `server.dart:3215-3221`, dipakai di 2316, 2537, 2671, 3120, 3244.
- **Bukti:** `_clientIp` mengambil nilai **pertama** dari header `x-forwarded-for` tanpa
  syarat. Nilai itu sepenuhnya dikendalikan klien. Reverse proxy umumnya *menambahkan* IP di
  akhir, sehingga entri pertama tetap palsu walaupun relay berada di belakang proxy.
- **Skenario:** penyerang mengirim setiap request dengan `X-Forwarded-For: <acak>`. Akibatnya:
  - `POST /relay/invites/claim` bisa ditebak tanpa batas. Ruang kode hanya 32^6 ≈ 1,07×10⁹
    (`2988-2992`) dan TTL bisa sampai 24 jam. Klaim yang berhasil memberi token perangkat
    employee, akses feed/arsip toko, dan **hash + salt password akun** (`2419`, `secrets:true`).
  - `POST /relay/auth/employee` memungkinkan brute force password karyawan (`owner_id` dan
    username perlu diketahui).
  - Map `RateLimiter._hits` tumbuh dengan kunci unik. Pembersihan hanya membuang kunci yang
    lewat jendela, dan saat >1000 kunci setiap `allow()` melakukan `removeWhere` O(n)
    (`google.dart:345-357`).

### T2. Kemungkinan besar 500 massal saat ada transaksi berjalan (TINGGI, keandalan — perlu uji beban untuk konfirmasi)
- **Lokasi:** `db.dart:7-62`. Semua request memakai **satu** `Connection`.
- **Bukti:** di `postgres-3.5.20/lib/src/v3/connection.dart:118`, `_verifyStateBeforeQuery`
  melempar `PgException('Attempting to execute query on connection while inside a runTx call')`
  bila `this == _connection && _connection._activeTransaction != null`. `_activeTransaction`
  di-set selama `runTx` berlangsung (baris 676). Pemeriksaan ini terjadi **sebelum** menunggu
  lock.
- **Skenario:** perangkat A mengirim `/relay/envelopes/batch` (tx panjang: verifikasi Ed25519
  ×2 per amplop + SUM ukuran per amplop). Selama itu perangkat B memanggil `/relay/feed`.
  `_deviceAuth` → `db.one` melempar exception → 500 `internal_error`. Hal yang sama berlaku
  untuk tx di `_followupQuota`, `_archivePutDocument`, `_claimInvite`, dan `_deleteAccount`.
  Selain itu, karena hanya ada satu koneksi, semua query terserialisasi sehingga satu query
  lambat menahan seluruh relay.

### T3. Snapshot/body besar dibaca penuh sebelum cek kind (SEDANG, DoS memori)
- **Lokasi:** `server.dart:1814-1828`.
- **Bukti:** `_body(maxBytes: storageLimit + 8 MB)` (default ±264 MB) dipanggil sebelum
  pemeriksaan `kind == 'owner'` dan store. Body lalu di-`utf8.decode` dan di-`jsonDecode`,
  sehingga ada beberapa salinan di memori.
- **Skenario:** perangkat employee atau viewer yang sah (lisensi aktif) mengirim beberapa
  snapshot paralel berukuran ±260 MB. Proses Dart kehabisan memori, padahal request itu toh
  akan ditolak 403.
- **Terkait:** endpoint tanpa autentikasi (`/relay/crash`, `/relay/auth/*`,
  `/relay/invites/claim`, `/relay/devices`) juga membaca body sampai 16 MB sebelum validasi
  apa pun. Hanya ada rate limit (yang bisa dilewati, T1) dan tidak ada batas konkurensi.

### T4. Login karyawan: PBKDF2 600k iterasi di isolate tunggal, plus enumerasi via waktu (SEDANG)
- **Lokasi:** `server.dart:2556-2572`, `2467-2500`, `2705`.
- **Bukti:** `Pbkdf2(Hmac.sha256)` dari paket `cryptography` berjalan di isolate server yang
  sama. Owner atau username yang tidak ada langsung mengembalikan 401 tanpa PBKDF2, sedangkan
  yang ada menjalankan 600.000 iterasi.
- **Skenario:** beberapa request paralel (dengan XFF palsu, T1) membuat seluruh relay lambat
  dan memicu `_guardOverload`. Selisih waktu respons juga membocorkan pasangan owner_id dan
  username mana yang valid. Perbandingan hash di `2496` memakai `==` biasa (tidak
  waktu-konstan), tetapi dampaknya rendah.

### T5. Klaim undangan tidak atomik, sehingga satu kode bisa dipakai dua perangkat (SEDANG-RENDAH)
- **Lokasi:** `server.dart:2336-2399`.
- **Bukti:** `claimed_at` diperiksa lewat SELECT di luar tx. UPDATE di `2396` tidak
  menyertakan `AND claimed_at IS NULL` dan jumlah baris terdampak tidak diperiksa.
- **Skenario:** dua request klaim kode yang sama hampir bersamaan, dan keduanya lolos cek.
  Hasilnya dua perangkat employee terdaftar, padahal kode dimaksudkan sekali pakai.
- **Serupa:** `_enroll` (`568` cek ET, `642-647` cabut ET), `_createSyncRound` (`1687-1706`,
  superseded lalu insert tidak dalam tx), dan kuota arsip (`2002-2015` di luar tx).

### T6. Izin karyawan di relay hanya berdasarkan petunjuk yang ditandatangani karyawan sendiri (SEDANG, desain)
- **Lokasi:** `server.dart:967-1010`, `auth_rules.dart:63-109`.
- **Bukti:** `entity` dan `action` dikirim terang dan ditandatangani **kunci perangkat
  pengirim**. Relay tidak dapat mencocokkannya dengan isi ciphertext.
- **Skenario:** perangkat MEKANIK mengirim amplop dengan hint `entity: customer` (selalu
  diizinkan), tetapi isinya perubahan `harga_jasa` atau `stock`. Relay menerima dan
  meneruskannya. Keamanan sepenuhnya bergantung pada pemeriksaan ulang di penerima saat
  apply. **Perlu dicek di klien** bahwa penerima memvalidasi entity di dalam plaintext
  terhadap izin pengirim.

### T7. Server memakai `extra_permissions`, bukan `permission_grants` (perlu dicek)
- **Lokasi:** `server.dart:446-460` dan `2797-2803, 2853-2854`.
- **Bukti:** `_saveAccount` menyimpan `permission_grants` terpisah (dari payload atau fallback
  `extra_permissions`). `_employeeCanSend` hanya membaca `extra_permissions`, lalu dengan
  `explicit=true` mengabaikan izin dasar peran.
- **Risiko:** bila klien mengirim `extra_permissions` yang berbeda dari `permission_grants` pada
  mode eksplisit, relay menilai izin dari daftar yang salah (terlalu longgar atau terlalu
  ketat). Perlu dicek semantik kedua field di klien.

### T8. Kind `owner` vs `viewer` dipilih klien saat enroll (RENDAH-SEDANG)
- **Lokasi:** `server.dart:610-617`, `3337-3349`.
- **Bukti:** ET dari Google login (dipakai juga untuk mode "Ringkasan read-only") bisa dipakai
  `POST /relay/devices` dengan `kind:'owner'`.
- **Dampak:** pembatasan viewer bukan batas keamanan server, karena pemegang akun Google
  pembeli selalu bisa menjadi perangkat owner. Wajar bila viewer memang pemilik sendiri.
  Viewer juga bisa membaca **kode undangan aktif** (`_manageInvites` `allowViewer:true`,
  `2916-2944`), lalu mengklaimnya untuk mendapat perangkat employee yang bisa menulis, dan bisa
  menulis arsip (`_archivePutDocument` tanpa cek kind, `1946-1956`).

### T9. Kuota arsip dapat dilewati lewat `indexes` (RENDAH-SEDANG, DoS disk)
- **Lokasi:** `server.dart:2048-2070`.
- **Bukti:** jumlah dan panjang entri `indexes` tidak dibatasi dan tidak dihitung dalam
  `archiveLimitBytes` (yang hanya menjumlah `ciphertext`). Tabel arsip tidak pernah dipangkas.
- **Skenario:** perangkat sah mana pun (termasuk employee) mengirim dokumen kecil dengan
  `indexes` berisi ratusan ribu token per request (body 16 MB), berulang-ulang, sehingga DB
  terus membesar.

### T10. Replay atau penurunan izin akun tidak dicegah (RENDAH)
- **Lokasi:** `server.dart:2811-2815`, `2868-2898`.
- **Bukti:** tidak ada pemeriksaan `version >= permission_version` yang tersimpan. Field
  `aktif`, `password_hash/salt/iterations` diambil dari body tanpa tanda tangan.
- **Dampak:** hanya perangkat owner atau admin yang bisa memanggil, sehingga risikonya rendah.
  Namun payload lama bertanda tangan valid dapat dipasang ulang (misalnya mengembalikan izin
  yang sudah dicabut).

### T11. Dokumentasi README tidak sesuai kode (RENDAH, menyesatkan operasional)
- README 202-204 dan 261-264 menyebut ET "berlaku 365 hari dan dapat dipakai beberapa
  perangkat". Kode `server.dart:642-647` **mencabut ET setelah sekali dipakai**.
- README 157-160 dan 257-260 menyebut mode ringkasan bisa mengelola akun dengan tanda tangan
  kunci server. Kode `2755` (tanpa viewer) dan `2774-2780` hanya menerima penandatangan kunci
  owner, dan kode errornya `owner_signature_required` 403 (README 198 menyebut
  `409 owner_signer_required`).
- README tidak mencantumkan `/relay/pairing`, `/relay/envelopes/batch`, `/archive/*`,
  `/relay/auth/employee*`, dan `/relay/followup/quota`, sementara beberapa baris lain
  terduplikasi (191-194).

### T12. Lain-lain (RENDAH)
- **`seed-demo`** (`relay.dart:161-237`): password tetap `kasir123456`/`mekanik123456`, 10.000
  iterasi, lisensi 10 tahun. Bila tidak sengaja dijalankan di produksi, ada akun yang
  kredensialnya diketahui publik. Login di server tidak menolak iterasi rendah.
- **Lisensi tanpa `period_end`** dianggap aktif terus (`server.dart:299-301, 468-470`).
  Semua jalur pembuatan owner saat ini mengisi `period_end`, jadi ini hanya cacat laten.
- **Kunci privat lisensi dan ET disimpan plaintext** di DB (`license.dart:22-30`,
  `enroll_tokens.token`). Siapa pun yang bisa membaca DB atau backup dapat memalsukan lisensi
  dan kuitansi arsip, atau mendaftarkan perangkat.
- **`GET /relay/health` tanpa autentikasi** menjalankan `COUNT(*)` atas seluruh `envelopes` dan
  membocorkan backlog global serta jumlah request aktif (`479-511`).
- **`GET /archive/export?since=xyz`**: cast `CAST(@since AS TIMESTAMPTZ)` gagal, menghasilkan
  500, bukan 400 (`2266`).
- **`_saveAccount`**: username dari payload yang bentrok dengan akun lain (UNIQUE owner,username)
  menghasilkan 500 (`2850`, `2868`).
- **`GET /relay/sync/rounds/<id>`** dan **`GET /relay/devices`** tidak membatasi store atau
  kind. Employee bisa melihat semua perangkat owner, izin akun lain, dan round toko lain
  (`1437-1469`, `1737-1747`).
- **Log**: `logRequests()` mencatat path + query (berisi `owner_id`, `store_id`, token
  pencarian arsip). `print('relay error: $error\n$stack')` (`182`) dapat memuat teks query.
  Token perangkat dan admin ada di header, jadi tidak tercatat. Pesan error JWKS
  (`google.dart:60-63`) dengan `$error` diteruskan ke klien.
- **`_pruneAcknowledged`** berjalan di luar lock/tx (`814`, `850`). Saya tidak menemukan jalur
  yang menghapus amplop belum di-ack (cursor di-clamp ke MAX yang sudah commit dan insert
  diserialisasi advisory lock). Namun perangkat yang tidak aktif >30 hari dikeluarkan dari
  perhitungan, sehingga amplopnya bisa terpangkas walau **belum ada snapshot**. Feed lalu
  hanya memberi `pruned_through` (`1386-1398`) tanpa `snapshot_required`. **Perlu dicek** bahwa
  klien mendeteksi `since < pruned_through` dan berhenti.
- **`serve`** hanya menangani SIGINT (`relay.dart:483`). SIGTERM (systemd/docker) mematikan
  proses tanpa menutup koneksi dengan rapi.
- **`account_store_access`** dibuat oleh migrasi tetapi tidak pernah dibaca atau ditulis server
  (kode mati).
- **Akses lintas owner**: semua query yang saya periksa memfilter `owner_id` dari perangkat
  atau `_manageAuth`. Contohnya `_putKeyWrap` 716, `_syncRound` 1743, `_ackSyncRound` 1760,
  `_createSnapshot` 1835, `_revokeDevice` 1055, dan semua arsip. **Tidak ditemukan** kebocoran
  lintas owner. Eskalasi employee→owner juga **tidak ditemukan**: semua jalur tulis
  pengelolaan mensyaratkan kind `owner` atau admin, dan key-wrap/izin akun mensyaratkan tanda
  tangan kunci owner.
