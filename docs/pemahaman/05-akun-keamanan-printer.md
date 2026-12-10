# 05 — Akun, Keamanan, Lisensi, Pemulihan Kunci, dan Printer

Cakupan: `lib/data/` (account_service, employee_service, employee_auth_service,
license_service, license_verifier, pin_service, session_service, escrow_service,
google_auth_service, google_drive_escrow, device_service, pairing_service,
approval_service, access_control, secure_store, login_guard, recovery_words,
owner_access_api, owner_summary_service, diagnostics_service, audit_service),
`lib/dev/dummy_seed.dart`, seluruh `lib/printer/`, seluruh `.kt` di
`android/app/src/main/kotlin/` dan `AndroidManifest.xml`.
Semua file dibaca sampai baris terakhir. Tidak ada kode yang diubah.

---

## 1. Ringkasan tujuan tiap file

### Data / keamanan

| File | Baris | Tujuan |
|---|---|---|
| `account_service.dart` | 832 | CRUD akun karyawan lokal (hanya pemilik), hash password/PIN PBKDF2-SHA256 600k, penyelarasan `employee_store_access`, pemasangan akun dari relay (`installRemoteAccount`, `applyRemotePermissions`), tiga varian login (`loginHub`, `loginLocal`, `loginDevice`), audit izin (`permission_audits`). |
| `employee_service.dart` | 604 | Kompensasi karyawan (gaji/komisi, data bank), utang karyawan, siklus payroll mingguan/bulanan, ringkasan & pembayaran gaji (memotong utang, menulis `cash_ledger` dan `business_audits`), override komisi per nota, estimasi komisi. |
| `employee_auth_service.dart` | 392 | Login karyawan di perangkat karyawan lewat relay (`employeeLogin`), atau login lokal pada build uji. Memasang owner/lisensi dari relay, membuat/memakai ulang kunci perangkat, menyimpan salinan akun lokal, membangun `SessionProfile`. Ganti password via relay. |
| `license_service.dart` | 278 | Identitas owner (`owner_identity`: owner_id 8 karakter, kunci tanda tangan Ed25519, kode pemulihan 12 karakter PBKDF2), pasang token lisensi, verifikasi klaim, "jam efektif" berbasis `server_time` relay, status lisensi. |
| `license_verifier.dart` | 126 | Verifikasi token lisensi `payload.signature` (Ed25519, kunci publik server ditanam via `--dart-define`), model `LicenseClaims`, `isTrustedPermissionSigner`. |
| `pin_service.dart` | 164 | PIN pemilik perangkat: PBKDF2 600k di secure storage, migrasi dari `app_meta` lama, dukungan hash SHA-256 lama, upgrade otomatis, lockout via `LoginGuard` scope `owner`, status `weakLegacyPin` (<6 digit). |
| `session_service.dart` | 269 | `SessionProfile` (mode free/premium/employee/viewer) di secure storage, identitas yang terikat PIN, penyimpanan hash PIN, token perangkat, flag `allowOwnerRebind`. |
| `escrow_service.dart` | 637 | Escrow kunci: master key acak membungkus kunci privat owner + kunci tiap toko (HKDF per store_id); master dibungkus frasa 12 kata (Argon2id) dan dibagi Shamir 2-dari-3. Ekspor/impor, unggah/unduh Drive, verifikasi, restore. |
| `google_auth_service.dart` | 136 | Login Google (ID token) → relay `googleLogin` → pasang owner + lisensi + URL relay. |
| `google_drive_escrow.dart` | 222 | Simpan/ambil berkas escrow di Drive `appDataFolder` (scope `drive.appdata`) via REST. |
| `device_service.dart` | 152 | Daftar/registrasi perangkat lokal (kunci tanda tangan + enkripsi, token acak, hash SHA-256 token), cabut perangkat (hapus rahasia bila perangkat sendiri), autentikasi token. |
| `pairing_service.dart` | 173 | Klaim kode undangan relay: verifikasi tanda tangan izin, pin kunci publik owner, pasang akun & perangkat karyawan, pasang lisensi, tolak bila lisensi tidak premium. |
| `approval_service.dart` | 160 | Persetujuan pengecualian (diskon di bawah batas, dsb.): PIN pemilik, atau PIN/password penanggung jawab yang ditunjuk (mode `approverEmployee`) dengan lockout per approver. |
| `access_control.dart` | 362 | Katalog peran bawaan (KASIR, GUDANG, MEKANIK, SUPERVISOR, VIEWER), alias `KEDUANYA→SUPERVISOR`, label akses menu/aksi/jenis transaksi, matriks akses default, `canonicalRole`, `employeeRole` (menurunkan `owner` ke fallback). |
| `secure_store.dart` | 50 | Pembungkus `flutter_secure_storage` yang melempar `SecureStoreException` (tidak pernah jatuh ke DB biasa). |
| `login_guard.dart` | 71 | Lockout bertingkat di tabel `login_guards`: 5 gagal → 30 s, berlipat dua per gagal, maks 3600 s. |
| `recovery_words.dart` | 283 | 256 kata Indonesia (tidak ada duplikat, terverifikasi), 1 kata = 8 bit → 12 kata = 96 bit; normalisasi frasa; validasi bentuk minimal 6 kata. |
| `owner_access_api.dart` | 252 | Klien HTTP `/relay/manage/*` (akun, undangan, perangkat, hapus akun) memakai `X-Device-Token`; payload izin akun ditandatangani kunci privat owner. |
| `owner_summary_service.dart` | 131 | Ringkasan owner bertanda tangan (keuangan semua data, toko, perangkat) dan ekspor ke berkas setelah PIN valid ≥6 digit. |
| `diagnostics_service.dart` | 330 | Ekspor diagnostik: integrity_check, ukuran DB/WAL, status outbox/inbox/konflik, audit terakhir, duplikat, selisih stok/kas, stok negatif, log terakhir; redaksi pola rahasia. |
| `audit_service.dart` | 105 | Satu jalur tulis `business_audits` (append-only) dengan store_id & kode perangkat. |

### Dev
| File | Baris | Tujuan |
|---|---|---|
| `lib/dev/dummy_seed.dart` | 467 | Seed data uji (owner `OWNERDUMMY`, 4 akun dengan password/PIN tetap, pelanggan, kendaraan, stok, jasa, 2 nota). Aktif hanya bila `!kReleaseMode && PUSATKU_DUMMY_SEED`. |

### Printer (Dart)
| File | Baris | Tujuan |
|---|---|---|
| `printer_adapter.dart` | 47 | `PrinterException`, `PrintPayload` (text + bytes), kontrak `PrinterAdapter`. |
| `printer_device.dart` | 41 | Model hasil pencarian printer. |
| `printer_channel.dart` | 118 | MethodChannel `pusatkupos/printer` ke native (SPP, USB, NSD, cetak sistem, izin). |
| `printer_config.dart` | 517 | `PrinterConfig` + validasi (MAC, IP, port, mode per jenis), `PrinterStore` (maks 8 printer, berkas terpisah dari DB, cadangan `.bak`, migrasi `printer.daftar`). |
| `printer_manager.dart` | 124 | Memilih adapter per jenis, status runtime (CONNECTED/CONNECTING tidak pernah dipersist). |
| `printer_service.dart` | 280 | Cetak struk/teks/tes: bangun payload ESC/POS (logo raster, baris bergaya, feed, cut) atau teks; salinan 1–3; rebuild struk bila lebar tidak cocok. |
| `escpos_builder.dart` | 294 | Penyusun perintah ESC/POS, bungkus baris, encode CP437/CP850/CP1252/LATIN1/ASCII + transliterasi (tabel 96 entri terverifikasi). Karakter kontrol (termasuk ESC 0x1B) dari teks diganti `?` sehingga tidak ada injeksi perintah. |
| `receipt_builder.dart` | 164 | Penyusun baris struk lebar tetap (`add`, `center`, `field`, `amount`, `item`) dan `wrapText`. |
| `ble_printer_adapter.dart` | 213 | BLE via flutter_blue_plus: scan 8 s, cari karakteristik tulis (prioritas layanan FFE0/FF00/FF10/FF20/18F0), kirim per chunk sesuai MTU. |
| `bluetooth_classic_adapter.dart` | 40 | SPP via channel native. |
| `usb_printer_adapter.dart` | 35 | USB OTG via channel native. |
| `network_printer_adapter.dart` | 30 | TCP raw (port 9100) via `dart:io` Socket; discovery via NSD native. |
| `system_print_adapter.dart` | 22 | Android Print Framework via channel. |
| `web_printer_adapter.dart` | 12 | Dialog cetak browser. |
| `browser_print*.dart` | 4/5/21 | Conditional import; versi web membuka jendela, menaruh `<pre>`, lalu `window.print()`. |
| `logo_platform*.dart` | 2/13/1 | Baca berkas logo (io) / null (stub). |
| `printer_storage*.dart` | 28/49/7/21 | Penyimpanan konfigurasi printer: memori, berkas (`printer_config.json` + `.tmp` + `.bak`), web localStorage, stub. |
| `printer_transport_io/stub.dart` | 16/5 | `sendNetwork` (connect timeout 6 s, flush 15 s). |

### Android native
| File | Baris | Tujuan |
|---|---|---|
| `MainActivity.kt` | 30 | Membuat `PrinterBridge`, meneruskan hasil izin, dispose saat destroy. |
| `printer/PrinterBridge.kt` | 294 | Handler MethodChannel; semua operasi di satu thread latar; izin runtime; NSD `_pdl-datastream._tcp` 6 s; status. |
| `printer/BluetoothPrinter.kt` | 362 | SPP RFCOMM (UUID 1101), wajib sudah di-pair, discovery 8 s, kirim chunk 128 B jeda 20 ms, timeout via thread pekerja, batas 512 KiB. |
| `printer/UsbPrinter.kt` | 340 | USB Host: identitas `usb:vvvv:pppp[:sSERIAL|:dID]`, izin via PendingIntent (timeout 60 s), pilih endpoint BULK OUT (prioritas kelas printer), bulkTransfer chunk 8 KiB. |
| `printer/SystemPrinter.kt` | 247 | PrintDocumentAdapter yang menggambar teks monospace ke PDF ukuran 58/80 mm × 100 mm per halaman. |
| `AndroidManifest.xml` | 61 | Izin INTERNET, Bluetooth (lama ≤30, CONNECT/SCAN `neverForLocation`), FINE_LOCATION ≤30; fitur bluetooth/usb opsional; `allowBackup=false`, `usesCleartextTraffic=false`. |

---

## 2. Alur penting

### 2.1 Pemilik & identitas
- `LicenseService.ensureOwner()` (license_service.dart:99-126): bila belum ada `owner_identity`, buat owner_id 8 karakter (alfabet 57 simbol tanpa huruf mirip), kunci Ed25519 (`generateSigningKey`), kode pemulihan 12 karakter. Kunci privat & kode pemulihan → secure storage (`owner.signing.private`, `owner.recovery.code`); hash kode (PBKDF2 600k) + salt → DB.
- Perangkat non-pemilik (karyawan, ringkasan) memasang owner dari relay lewat `installRemoteOwner` (TOFU: kunci publik dipercaya pertama kali; bila sudah ada, owner_id/kunci yang berbeda ditolak).
- `verifyRecoveryCode` mendukung hash lama SHA-256 (`salt:code`) dan PBKDF2.
- Ringkasan owner (`OwnerSummaryService`) ditandatangani kunci privat owner; ekspor mensyaratkan PIN `ok` (bukan PIN lemah).

### 2.2 PIN pemilik
- Simpan: `PinService.setup` → hanya angka, ≥6 digit → salt 16 B → PBKDF2-HMAC-SHA256 600.000 iterasi, 256 bit → `SessionService.savePin` (secure storage). Identitas profil yang terikat PIN disimpan terpisah (`session.pin_identity`).
- Verifikasi (`_verifyDetailed`, pin_service.dart:52-84): kosong → wrong; `LoginGuard.check('owner')` → locked; bandingkan hash (iterations ≤0 = hash lama SHA-256 `salt:pin`); gagal → `LoginGuard.fail`; sukses → `clear`, lalu bila iterasi < 600k disimpan ulang dengan 600k (upgrade); PIN < 6 digit → `weakLegacyPin` (diterima `verify()`, ditolak persetujuan & ekspor).
- PIN lama di `app_meta` (`auth.pin_*`) dipindah ke secure storage lalu dihapus (`_migrateLegacy`).
- Lockout (`login_guard.dart`): gagal ke-5 → 30 s, ke-6 → 60 s, … dibatasi 3600 s. Dihitung dengan `DateTime.now()` lokal.

### 2.3 Sesi
- `SessionService.save` menulis profil JSON ke secure storage, cache di memori, set `app.mode`, `app.role`, dan `app.owner_id` (hanya bila cocok owner lokal).
- `clearProfile` = keluar tanpa menghapus PIN; `clear` = hapus profil, PIN, identitas PIN, token perangkat.
- `SessionProfile.isOwner` = mode bukan `employee`/`viewer`. `toOperator()` membangun `Operator` (owner mendapat semua izin lewat `Operator.can`).
- `allowOwnerRebind` hanya berlaku dalam proses yang sama (dipakai onboarding/entry_gate).

### 2.4 Akun & izin karyawan
- Peran hanyalah label; izin nyata dari peta akses per peran di `store_settings` + `extra_permissions` per akun. `employeeRole()` menurunkan `owner` ke `VIEWER`/fallback agar data relay/snapshot tidak dapat memberi akses pemilik.
- `createAccount/updateAccount/resetPassword/resetPin` mensyaratkan `actor.isOwner` + izin `kelola_akun`. `updateAccount` menaikkan `permission_version` dan HLC; `syncStoreAccess` menonaktifkan (bukan menghapus) akses toko yang dicabut.
- Dari relay: `installRemoteAccount` (pairing) dan `applyRemotePermissions` (versi lebih rendah diabaikan). `_remoteExtras` memprioritaskan `permission_grants` bila `permissions_explicit`.
- Mode ringkasan (viewer) mengelola akun di relay lewat `OwnerApi.saveAccount`; payload izin ditandatangani kunci owner (perangkat tanpa kunci privat ditolak).

### 2.5 Login karyawan
- Produksi (`EmployeeAuthService.login`): pakai ulang kunci perangkat lama bila ada, kirim username/password + kunci publik ke relay → terima owner_id, kunci publik owner, akun, perangkat, token, token lisensi → `installRemoteOwner` + `installToken(expectedOwnerId)` → simpan URL relay, store_id, baris `devices`, kunci privat & token ke secure storage, salinan akun (`password_hash='relay'`) dan `employee_store_access` → profil `employee`.
- Build uji tanpa layanan: `loginLocal` dengan `LoginGuard` scope `local:<username>`.
- `loginHub` dan `loginDevice` di account_service tidak dipanggil dari mana pun (kode mati, terverifikasi dengan grep).
- Ganti password karyawan dilakukan di relay.

### 2.6 Persetujuan diskon / pengecualian
- `ApprovalService.verify`: mode default → PIN pemilik wajib `ok`; mode penanggung jawab → akun `approverEmployeeSyncId` harus aktif dan perannya `roleAllows(…,'setujui')`, lalu PIN (atau password bila PIN kosong) diverifikasi dengan lockout scope `approver:<sync_id>`. Hasil = `ApprovalGrant` (label + isOwner). Dipanggil dari `nota_adjustment_service.dart:131` dan `order_service.dart:305` tanpa `executor`.

### 2.7 Lisensi Premium & jam server
- Token `base64url(payload).base64url(sig)`, Ed25519 dengan kunci publik server (`PUSATKU_LICENSE_PUBLIC_KEY`). Kosong → semua verifikasi gagal.
- `installToken` menolak lisensi milik owner lain (bila owner diketahui), simpan di `licenses` (id=1). `verifiedClaims` memverifikasi ulang (cache per token) dan memakai `effectiveNowUtc()`.
- `effectiveNowUtc`: bila relay pernah memberi `server_time`, waktu = server + (jam lokal − jam lokal saat anchor); bila selisih negatif → waktu server anchor. `noteServerTime` tidak pernah mundur.
- `isTrustedPermissionSigner`: penanda tangan izin boleh kunci owner yang dipin atau kunci server lisensi.

### 2.8 Pemulihan kunci (frasa 12 kata, Shamir, Drive)
- `EscrowService.create`: master 32 B acak. Payload (kunci privat+publik owner) dienkripsi AES-GCM dengan master (AAD `payload`). Tiap toko: kunci toko aktif dienkripsi dengan `deriveEscrowStoreKey(master, store_id)` (AAD `store:<id>:<key_id>`). Frasa 12 kata (96 bit) → Argon2id (64 MiB, 3 iterasi, paralel 2) → membungkus master dengan AAD = header kanonik (v, kind, owner_id, created_at, argon). Master juga dipecah Shamir 2-dari-3. Bundle, frasa, dan share disimpan di `SyncSecrets`; `recovery.escrow_verified='0'`.
- Verifikasi: `verifyPhrase`/`verifyShares` membuka bundle lokal → `escrow_verified='1'` (gerbang purge di `purge_service.dart:50`). UI menghapus frasa & share tertunda setelah verifikasi.
- Restore: buka bundle → cek owner_id & kunci publik terhadap yang dipin → pasang owner, kunci privat, kunci toko (`installRecoveredStoreKey`).
- Drive: `appDataFolder`, berkas `pusatkupos-escrow.json`, PATCH bila fileId tersimpan, multipart POST bila baru. Unduh → `importBundleText` → `escrow_verified='0'`.
- Parameter Argon2 dari bundle dibatasi (8–512 MiB, 1–20 iterasi, 1–8 paralel, 16–64 B) sehingga bundle jahat tidak bisa memaksa KDF lemah/berat ekstrem.

### 2.9 Perangkat & pairing
- `DeviceService.registerDevice` (butuh lisensi premium): kunci tanda tangan + enkripsi, token acak, simpan hash token di `devices`, privat di secure storage. `revokeDevice` menandai `revoked_at` + audit; bila perangkat sendiri, hapus token, kunci, store key, cursor sync.
- `PairingService.claim`: kode undangan → relay `claimInvite` → wajib ada `owner_public_key`; bila sudah dipin harus sama; penanda tangan izin harus terpercaya dan tanda tangan valid → pasang akun, perangkat, token, setting, owner, lisensi → wajib premium.

### 2.10 Gaji, komisi, utang karyawan
- Kompensasi: `KOMISI` (persen/nominal untuk barang & jasa) atau `GAJI` bulanan; periode MINGGUAN (hari 1–7) atau BULANAN (tanggal 1–31, di-clamp ke akhir bulan).
- `payrollSummary`: siklus dari `cycleStartFor`; komisi = SUM(`nominal_override` ?? `nominal`) nota non-VOID di rentang siklus; gaji mingguan = gaji bulanan × 7/30; potongan = min(total utang, bruto); neto = bruto − potongan; `paid` bila ada `salary_payments` di `cycle_start` sama.
- `paySalary` (izin `bayar_gaji`): cek ulang di transaksi, potong utang FIFO (`_applyDebtPayment`), insert `salary_payments` (`cycle_key` unik), `cash_ledger` negatif sebesar neto, `business_audits`. Pembaruan utang ikut tersinkron lewat payload `debt_updates` (sync_service.dart:5246-5270).
- `setCommissionOverride`: hanya pemilik; nota VOID ditolak.
- `estimateRecordCommissions`: bagi rata jasa & margin antar mekanik (sisa dibagi ke indeks awal).

### 2.11 Diagnostik & audit
- `DiagnosticsService.collect()` merangkum kesehatan DB/sync/integritas; teks bebas diredaksi (pola `token|password|pin|...=` dan string panjang ≥32 karakter). Ekspor ke folder `diagnostics` di samping folder backup otomatis.
- `AuditService.record` menulis `business_audits` dalam executor yang sama (bisa di transaksi bisnis); `recordNow` membuka transaksi sendiri.
- `AccountService.recordAudit` terpisah: tabel `permission_audits`.

### 2.12 Cetak struk
- `PrinterService.printReceipt`: printer utama → bila lebar dokumen ≠ lebar printer, bangun ulang struk lewat `ReceiptService.build(recordId, width)` → payload per mode:
  - `ESCPOS`: `ESC @`, `ESC t n` (kecuali LATIN1/ASCII), logo raster `GS v 0` (luma < 160 = hitam, lebar ≤ kolom×12 dot), baris dengan `ESC a`/`ESC E`/`GS !`, feed, `GS V 66 0` (cut).
  - `TEXT`: teks polos ter-encode; `SYSTEM`/`BROWSER`: teks saja.
  - Salinan 1–3 hanya untuk ESCPOS/TEXT.
- Bluetooth/USB: bila status runtime bukan CONNECTED → connect dulu.
- Transport: BLE (flutter_blue_plus, MTU 247 → chunk ≤244), SPP (native, wajib pair), USB (native BULK OUT), jaringan (Socket TCP 9100), sistem (Android Print), web (`window.print`).
- Konfigurasi printer di `printer_config.json` (tidak ikut backup/sync), tulis atomik via `.tmp` + `.bak`.

### 2.13 Sisi native Android
- `PrinterBridge` memakai satu `SingleThreadExecutor` untuk semua perintah; hasil dikembalikan via `runOnUiThread`. Izin runtime: Android 12+ `BLUETOOTH_CONNECT` (+`BLUETOOTH_SCAN` untuk discovery); ≤11 `ACCESS_FINE_LOCATION` untuk discovery.
- `BluetoothPrinter`: satu socket aktif, `withTimeout` menjalankan aksi di thread daemon dan menutup socket saat timeout.
- `UsbPrinter`: identitas stabil dari serial (atau deviceId), fallback ke vendor:product; izin via broadcast `RECEIVER_NOT_EXPORTED` (API 33+).
- `SystemPrinter`: PDF per halaman 100 mm, teks monospace 6–9 pt, maks 10 job dicatat.

---

## 3. Ketergantungan ke modul lain
- `lib/auth/operator.dart`, `lib/auth/permissions.dart`: `Operator`, `Permissions.can/require`, konstanta izin (`permissionManageAccounts`, `permissionPaySalary`).
- `lib/data/app_database.dart`: `db`, `getSetting/setSetting/deleteSetting`, `nextSyncHlc`, `activeStoreId`, `deviceCode`, `reportSummary`, `databasePath`, `schemaVersion`.
- `lib/data/store_settings.dart`: `accessFor`, `roleAllows`, `roleNames`, `approverMode`, `approverEmployeeSyncId`.
- `lib/sync/`: `crypto.dart` (Ed25519 sign/verify, X25519 key, `canonicalJson`, `b64e/b64d`, `sha256Hex`, `keyIdFor`, `deriveEscrowStoreKey`), `shamir.dart`, `sync_secrets.dart`, `sync_service.dart` (`enqueueEmployee`, `storeId`, `ensureStoreKey`, `storeKeyRing`, `installRecoveredStoreKey`), `relay_client.dart`.
- `lib/core/`: `app_config` (`serviceConfigured`, `normalizedServiceUrl`, `appVersion`), `app_log`, `dates`, `ids`, `money`, `relay_url`.
- Lain: `store_registry.dart`, `store_service.dart`, `receipt_service.dart`, `purge_service.dart` (membaca `recovery.escrow_verified`), `backup_platform_*`.
- Paket: `cryptography` (PBKDF2, Argon2id, AES-GCM), `crypto` (SHA-256), `flutter_secure_storage`, `google_sign_in`, `http`, `flutter_blue_plus`, `file_picker`, `path_provider`, `sqflite`.
- UI pemanggil yang relevan: `ui/screens/escrow_screen.dart`, `ui/screens/employees_screen.dart`, `ui/onboarding.dart`, `ui/entry_gate.dart`, `ui/pin_gate.dart`, `ui/screens/premium_screen.dart`.

---

## 4. Dugaan bug / cacat logika / celah keamanan

Hanya yang diverifikasi dari kode. "Perlu dicek" = bergantung pada kode di luar cakupan atau perilaku platform.

### Tingkat sedang

1. **Impor berkas escrow tidak mereset status "terverifikasi"** — `escrow_service.dart:263-275` (bandingkan `:295-305`).
   `importBundleText` mengganti bundle lokal tetapi tidak menulis `recovery.escrow_verified='0'`; hanya `downloadFromDrive` yang meresetnya. UI `_importFile` (`ui/screens/escrow_screen.dart:258-268`) memanggil `importBundleText` langsung.
   Skenario: pemilik pernah memverifikasi escrow A (flag `1`), lalu mengimpor berkas B (rusak, milik owner lain, atau frasanya tidak diketahui). Flag tetap `1`, sehingga gerbang purge (`purge_service.dart:50`) menganggap ada escrow terverifikasi dan purge data diizinkan dengan cadangan kunci yang tidak bisa dibuka. `_parseBundle` juga tidak mencocokkan `owner_id` bundle dengan owner lokal.

2. **Data akun dari pairing tidak dikaitkan dengan payload izin yang ditandatangani** — `pairing_service.dart:46-83`.
   Tanda tangan diverifikasi atas `permission.payload`, tetapi yang dipasang ke DB adalah `response['account']` (role, extra, store_ids, aktif, owner_id), yang tidak ditandatangani dan tidak dibandingkan dengan payload. Di perangkat yang belum memin kunci owner, `ownerPublic` juga diambil dari respons yang sama (TOFU), sehingga relay yang disusupi bisa menandatangani dengan kuncinya sendiri. Akibatnya pemeriksaan tanda tangan tidak melindungi peran/akses yang benar-benar dipasang. Payload yang ditandatangani di `owner_access_api.dart:151-164` juga tidak memuat `aktif`, sehingga penonaktifan akun tidak ikut ditandatangani. (Batas: lisensi tetap harus ditandatangani server, jadi relay tidak bisa memalsukan owner yang berlisensi.)

3. **Pairing atau login yang gagal meninggalkan kondisi setengah jadi** — `pairing_service.dart:83-161`, `employee_auth_service.dart:193-262`.
   Pairing menulis akun, `devices`, token di secure storage, `app.role='employee'`, `sync.relay_url`, dan `owner_identity`, baru kemudian memeriksa lisensi premium (baris 155-161) lalu melempar error. Login karyawan menyimpan token, kunci, dan setelan relay, baru kemudian menolak akun nonaktif (baris 258-262). Perangkat tertinggal dengan token relay dan `app.role` karyawan meskipun prosesnya ditolak.

4. **Jam lisensi bisa "dibekukan" saat offline** — `license_service.dart:35-46`.
   `effectiveNowUtc` = `server + (local − anchorLocal)`. Bila jam lokal dimundurkan ke sekitar `anchorLocal` (atau lebih awal, karena selisih negatif mengembalikan `server`), waktu efektif tetap di waktu server terakhir. Perangkat yang tidak pernah online lagi dan jamnya terus disetel mundur tidak akan pernah melihat lisensinya kedaluwarsa. Komentar "memundurkan jam perangkat tidak memperpanjang lisensi" hanya benar untuk mundur melewati anchor, bukan untuk membekukan. Tidak ada jam monotonik atau batas offline maksimum.

5. **Lockout PIN/login memakai jam perangkat** — `login_guard.dart:36-37, 56-58`.
   `lock_until` dibandingkan dengan `DateTime.now()`. Orang yang memegang perangkat bisa memajukan jam sistem untuk melewati penguncian 1 jam, lalu menebak PIN 6 digit (10^6 kemungkinan) jauh lebih cepat daripada yang dirancang (dibatasi hanya oleh PBKDF2 600k per percobaan). Berlaku juga untuk PIN penanggung jawab (`approval_service.dart:109-136`).

6. **Escrow hanya membungkus kunci toko yang aktif** — `escrow_service.dart:126-154`.
   Untuk setiap toko hanya `ring.active` / `ensureStoreKey()` yang dienkripsi. Bila kunci toko pernah dirotasi, data atau backup yang masih terenkripsi dengan kunci lama tidak dapat dibuka setelah restore dari escrow. Perlu dicek: apakah relay/backup selalu dienkripsi ulang ke kunci aktif (kode di `sync_service.dart` di luar cakupan).

7. **`GoogleSignIn.instance.initialize` bisa dipanggil dua kali** — `google_auth_service.dart:55-62` dan `google_drive_escrow.dart:56-63`.
   Masing-masing kelas punya flag `_initialized` sendiri untuk singleton yang sama. Pada google_sign_in 7.x, `initialize` seharusnya dipanggil sekali saja. Login Google lalu unggah Drive dalam satu sesi akan memanggilnya dua kali. Perlu dicek: perilaku versi paket yang dipakai (bisa melempar error atau assert).

### Tingkat rendah

8. **Kemungkinan deadlock PIN di dalam transaksi** — `pin_service.dart:73-75, 80, 116, 135-139`.
   Meskipun `executor` diteruskan untuk `LoginGuard`, upgrade hash (`_store` → `_deleteLegacySettings`) dan `_migrateLegacy` memakai `AppDatabase.instance` (koneksi utama). Bila `verifyDetailed(executor: txn)` dipanggil di dalam transaksi saat PIN masih berhash lama, terjadi deadlock (lihat peringatan di `login_guard.dart:21-23`). Saat ini pemanggil (`nota_adjustment_service.dart:131`, `order_service.dart:305`) tidak meneruskan executor, jadi belum terpicu. Ini bom waktu.

9. **Overflow lockout setelah ±64 kegagalan** — `login_guard.dart:54-55`.
   `30 * (1 << tier)` meluap di int 64-bit sekitar tier ≥ 59 dan `clamp(30, 3600)` lalu menghasilkan 30 s. Dampaknya kecil karena butuh lebih dari 50 jam penguncian, tetapi batas atasnya tidak monoton.

10. **Akun salinan relay memakai salt `'relay'` yang bukan base64 valid** — `employee_auth_service.dart:279-280` dengan `approval_service.dart:125-129, 156` / `account_service.dart:796-797, 785`.
    `base64Url.decode('relay')` (5 karakter) melempar `FormatException`. Bila akun salinan relay ditunjuk sebagai penanggung jawab tanpa PIN lokal, `ApprovalService.verify` gagal dengan `FormatException` (bukan `ApprovalException`), tanpa `LoginGuard.fail` dan dengan pesan tidak ramah. Begitu juga `loginLocal` untuk akun tersebut.

11. **`employee_store_access` di login karyawan tidak mencabut toko lama** — `employee_auth_service.dart:312-343`.
    Hanya meng-insert/update toko yang dikirim relay. Toko yang sudah dicabut tetap `aktif=1` secara lokal (berbeda dengan `AccountService.syncStoreAccess` yang menonaktifkan). `AccountService.storeIdsFor` akan tetap mengembalikannya. Perlu dicek: apakah sesi karyawan memakai tabel ini atau hanya `profile.storeIds`.

12. **`AccountService._operator` memakai `role_base` mentah untuk izin** — `account_service.dart:712-715`.
    `accessFor(account['role_base'])` tanpa `employeeRole()`. Bila `role_base='owner'` masuk ke DB, akun mendapat semua kunci akses (`store_settings.dart:233-234`). Semua jalur tulis yang dibaca memang menyaring (`sync_service.dart:5006-5017` memakai `employeeRole`), jadi ini hanya kelemahan pertahanan berlapis. `effectivePermissions` (baris 82) sudah benar.

13. **Tidak ada kebijakan panjang password** — `account_service.dart:160-190, 458-465, 504-520`; `owner_access_api.dart:146-149`. Password kosong pun diterima.

14. **Reset password/PIN tidak tersinkron** — `account_service.dart:458-502`. Tidak menaikkan HLC, `permission_version`, ataupun memanggil enqueue. Perlu dicek: apakah reset seharusnya menyebar ke perangkat lain.

15. **`createAccount` tidak atomik** — `account_service.dart:194-227`. Insert akun, akses toko, audit, dan enqueue berjalan tanpa transaksi (enqueue diberi `db`, bukan txn). Bila gagal di tengah, akun bisa tercipta tanpa akses toko atau tanpa masuk antrean sync.

16. **Layanan karyawan tidak memeriksa aktor** — `employee_service.dart:73-141` (`updateCompensation`, termasuk nomor rekening bank) dan `:161-190` (`addDebt`). Tidak ada parameter `Operator`/izin; proteksi sepenuhnya bergantung pada UI (`ui/screens/employees_screen.dart:97, 229`). Perlu dicek di UI.

17. **Query komisi payroll tidak menyaring `deleted_at` maupun toko** — `employee_service.dart:232-242`. Hanya `status != 'VOID'`. Nota yang di-soft-delete atau milik toko lain bisa ikut terhitung. Perlu dicek: skema soft-delete `service_records`.

18. **Gaji mingguan dihitung ×7/30** — `employee_service.dart:246-248`. Setahun = 52×7/30 ≈ 12,13 bulan gaji, kelebihan sekitar 1%. Bisa jadi keputusan desain.

19. **`setCommissionOverride` tidak memperbarui `updated_at`** — `employee_service.dart:485-491` (hanya HLC).

20. **`SessionProfile.isOwner` gagal-terbuka** — `session_service.dart:52`. Mode apa pun selain `employee`/`viewer` (termasuk nilai tak dikenal) dianggap owner. Data ada di secure storage, jadi risikonya kecil.

21. **`SessionService.save` tidak menunggu `setSetting('app.owner_id')`** — `session_service.dart:183` (tanpa `await`). Error tidak tertangkap dan urutan tulis tidak terjamin.

22. **`installToken` menerima lisensi owner mana pun bila owner lokal dan `expectedOwnerId` kosong** — `license_service.dart:185-188`. Pemanggil yang dibaca selalu memberi `expectedOwnerId`. Perlu dicek pemanggil lain.

23. **Shamir hanya memakai dua share pertama** — `escrow_service.dart:413-420` dengan `sync/shamir.dart:65`. Bila tiga share dimasukkan dan salah satu dari dua pertama salah ketik, pemulihan gagal walaupun share ke-3 valid. Selain itu, pada jalur share, header bundle (`owner_id`) tidak diautentikasi (AAD payload hanya `'payload'`, `escrow_service.dart:179-188, 429-435`), sehingga `owner_id` di berkas bisa diubah tanpa terdeteksi. Pemasangan tetap dicek terhadap owner yang sudah dipin.

24. **Drive: fileId lama tidak di-fallback** — `google_drive_escrow.dart:121-140, 176-184`. PATCH/GET ke fileId tersimpan yang sudah dihapus atau milik akun Google lain akan gagal (404) tanpa mencoba `findFileId`/buat baru.

25. **`SystemPrinter.covers` salah basis indeks** — `SystemPrinter.kt:231-236`. `PageRange` Android memakai indeks berbasis 0, sedangkan kode membandingkan `pageIndex + 1`. Bila pengguna memilih rentang halaman tertentu di dialog cetak, halaman yang salah dirender (atau `drawn == 0` → gagal). `onWriteFinished(ALL_PAGES)` (baris 221) juga melaporkan semua halaman walaupun hanya sebagian yang ditulis.

26. **NSD: resolve paralel & map tidak thread-safe** — `PrinterBridge.kt:197-221`. `resolveService` dipanggil untuk tiap layanan tanpa antre (sebelum API 34 resolve kedua gagal `FAILURE_ALREADY_ACTIVE`, jadi hanya sebagian printer yang muncul). `found` (`LinkedHashMap`) ditulis dari thread callback NSD dan dibaca dari thread executor. `port` hasil NSD (baris 217) juga diabaikan oleh `PrinterDevice.fromMap`, sehingga port non-9100 harus diketik manual.

27. **Permintaan izin USB memblokir semua perintah printer hingga 60 s** — `UsbPrinter.kt:285, 335` dan `PrinterBridge.kt:30`. Executor-nya single-thread.

28. **Penerima broadcast Bluetooth didaftarkan `exported=true`** — `BluetoothPrinter.kt:235`. `ACTION_FOUND`/`DISCOVERY_FINISHED` adalah broadcast sistem terproteksi, jadi `RECEIVER_NOT_EXPORTED` cukup. Risikonya kecil, tetapi tidak perlu exported. Di bawah API 33, receiver izin USB (`UsbPrinter.kt:305-307`) terdaftar tanpa flag (exported), sehingga aplikasi lain bisa mengirim "granted" palsu. Dampaknya terbatas karena `openDevice` tetap butuh izin nyata.

29. **Cetak banyak salinan bisa menggandakan struk saat dicoba ulang** — `printer_service.dart:59-64`. Bila salinan ke-2 gagal, hasilnya error padahal salinan ke-1 sudah tercetak.

30. **Encoding default `LATIN1` tidak mengirim `ESC t`** — `escpos_builder.dart:21-26, 193-194`. Byte 0xA0–0xFF dikirim mentah, padahal kebanyakan printer default CP437, sehingga karakter seperti "é" tercetak salah. Perlu dicek di printer nyata.

31. **Validasi alamat BLE memakai pola MAC** — `printer_config.dart:70, 234`. Di iOS/macOS, `remoteId` BLE berupa UUID sehingga printer BLE tidak bisa disimpan di platform tersebut (Android aman).

32. **Manifest: `allowBackup=false` tanpa `dataExtractionRules`** — `AndroidManifest.xml:16`. Di Android 12+, transfer perangkat-ke-perangkat tidak otomatis dimatikan oleh `allowBackup=false`. Perlu dicek; secure storage biasanya terikat Keystore, tetapi DB/berkas lain bisa ikut tersalin.

33. **Diagnostik menyertakan nama aktor tanpa redaksi** — `diagnostics_service.dart:110-120`, walaupun komentar menyebut "tanpa data pribadi lengkap". Selain itu `_cashDifferences` (baris 234-247) mengasumsikan satu baris ledger bertanda sama per pembayaran. Perlu dicek untuk jenis pembayaran refund/negatif dan potensi false positive.

34. **Kode mati** — `AccountService.loginHub` dan `loginDevice` (`account_service.dart:540-677`) tidak punya pemanggil. `loginHub` juga menetapkan PIN pada login pertama tanpa verifikasi tambahan (TOFU). Bila kelak dipakai, alur itu perlu ditinjau.

35. **Dummy seed** — `dummy_seed.dart:17-18`. Aktif di build profile (bukan hanya debug) bila flag terpasang. Pembayaran demo tidak menulis `cash_ledger`, sehingga diagnostik akan melaporkan selisih kas pada data uji.

### Hal yang dicek dan tidak bermasalah
- Daftar kata pemulihan: tepat 256 kata, tanpa duplikat.
- Tabel CP437/CP850: masing-masing 96 entri; pemetaan CP437 dicek per baris.
- ESC/POS: byte kontrol dari teks pengguna (termasuk 0x1B/0x1D) diganti `?`, jadi tidak ada injeksi perintah printer.
- Pembaruan utang saat bayar gaji tersinkron via `debt_updates` (sync_service.dart:5246-5270).
- `combineShares` menolak indeks share ganda.
- Parameter Argon2 dari bundle dibatasi.
