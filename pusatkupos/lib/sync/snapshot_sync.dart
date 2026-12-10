import 'dart:convert';
import 'dart:typed_data';

import 'package:sqflite/sqflite.dart';

import '../core/app_config.dart';
import '../core/dates.dart';
import '../data/access_control.dart';
import '../data/app_database.dart';
import 'crypto.dart';
import 'snapshot_platform_stub.dart'
    if (dart.library.io) 'snapshot_platform_io.dart';

/// Tabel yang tidak boleh ikut dipulihkan dari snapshot: identitas perangkat,
/// kunci lokal, antrean sync, dan konflik milik perangkat penerima.
///
/// Daftar tabel bersama tidak ditulis manual. [snapshotSharedTableOrder]
/// menurunkannya dari skema database aktif agar tabel baru (mis. `cash_ledger`,
/// `opname_holds`, `audit_events`) otomatis ikut terbawa.
const snapshotLocalTables = [
  'owner_identity',
  'licenses',
  'permission_audits',
  'devices',
  'login_guards',
  'sync_outbox',
  'sync_inbox',
  'sync_cursor',
  'applied_deltas',
  'sync_compensations',
  'sync_conflicts',
  'device_sync_status',
];

const _snapshotExcludedTables = {
  'app_meta',
  ...snapshotLocalTables,
  'sqlite_sequence',
};

/// Urutan tabel bersama dari skema aktif, induk lebih dulu (aman untuk insert
/// dengan foreign key aktif). Urutan hapus adalah kebalikannya.
Future<List<String>> snapshotSharedTableOrder(Database db) async {
  final rows = await db.rawQuery(
    "SELECT name FROM sqlite_master WHERE type = 'table' "
    "ORDER BY name",
  );
  final tables = [
    for (final row in rows)
      if (!_snapshotExcludedTables.contains('${row['name']}') &&
          !'${row['name']}'.startsWith('sqlite_'))
        '${row['name']}',
  ];
  final known = tables.toSet();
  final parents = <String, Set<String>>{};
  for (final table in tables) {
    final fks = await db.rawQuery('PRAGMA foreign_key_list("$table")');
    parents[table] = {
      for (final fk in fks)
        if ('${fk['table']}' != table && known.contains('${fk['table']}'))
          '${fk['table']}',
    };
  }
  final ordered = <String>[];
  final placed = <String>{};
  while (ordered.length < tables.length) {
    final ready = [
      for (final table in tables)
        if (!placed.contains(table) &&
            parents[table]!.every(placed.contains))
          table,
    ];
    if (ready.isEmpty) {
      // Siklus referensi (tidak ada di skema saat ini); sisanya mengikuti
      // urutan nama agar hasil tetap deterministik.
      ordered.addAll([
        for (final table in tables)
          if (!placed.contains(table)) table,
      ]);
      break;
    }
    ordered.addAll(ready);
    placed.addAll(ready);
  }
  return ordered;
}

const snapshotLocalSettingsWhere =
    "key = 'app.created_at' OR key = 'app.role' "
    "OR key LIKE 'employee.%' OR key LIKE 'sync.%' OR key LIKE 'device.%' "
    "OR key LIKE 'auth.%' OR key LIKE 'license.%' OR key LIKE 'backup.%' "
    "OR key LIKE 'telegram.%' OR key LIKE 'secure.%'";

extension SnapshotDatabase on AppDatabase {
  Future<Map<String, Object?>> createSnapshotPayload({
    required String storeId,
    required String deviceId,
    required String devicePrivateKey,
    required List<int> storeKey,
    required int storeSeq,
  }) async {
    final raw = await exportSnapshotBytes(
      db,
      dropTables: snapshotLocalTables,
      settingsWhere: snapshotLocalSettingsWhere,
      sanitize: const [
        // Akun ikut snapshot untuk komisi/komisi/payroll, tetapi kredensial
        // lokal tidak boleh ikut tersebar.
        "UPDATE employee_accounts SET password_hash = '', "
            "password_salt = '', pin_hash = NULL, pin_salt = NULL",
      ],
    );
    final checksum = sha256Hex(raw);
    final (ciphertext, nonce) = await encryptPayload(storeKey, raw);
    // Snapshot memakai HLC baru yang tidak lebih tua dari lantai HLC lokal,
    // sehingga penerima dapat menolak snapshot basi (aturan §3.5 no. 5).
    final hlc = await nextSyncHlc(db);
    final wall = hlc.wall;
    final counter = hlc.counter;
    final canonical = canonicalJson({
      'store_id': storeId,
      'device_id': deviceId,
      'checksum': checksum,
      'store_seq': storeSeq,
      'hlc_wall': wall,
      'hlc_counter': counter,
      'schema_version': AppDatabase.schemaVersion,
      'schema_contract_version': AppDatabase.schemaContractVersion,
      'app_version': appVersion,
    });
    final signature = await signPayload(
      devicePrivateKey,
      utf8.encode(canonical),
    );
    return {
      'store_id': storeId,
      'device_id': deviceId,
      'store_seq': storeSeq,
      'ciphertext': ciphertext,
      'nonce': nonce,
      'signature': signature,
      'checksum': checksum,
      'hlc_wall': wall,
      'hlc_counter': counter,
      'schema_version': AppDatabase.schemaVersion,
      'schema_contract_version': AppDatabase.schemaContractVersion,
      'app_version': appVersion,
    };
  }

  Future<Map<String, Object?>> applySnapshotPayload(
    Map<String, Object?> snapshot, {
    required String senderPublicKey,
    required List<int> storeKey,
    required String storeId,
    required String deviceId,
    List<String> activeDeviceIds = const [],
    /// Kunci toko versi lama. Snapshot tidak mencatat versi kunci, jadi
    /// setelah rotasi snapshot lama dibuka dengan kunci yang dulu dipakai.
    List<List<int>> olderKeys = const [],
  }) async {
    final nested = snapshot['snapshot'];
    final data = nested is Map
        ? Map<String, Object?>.from(nested)
        : Map<String, Object?>.from(snapshot);
    final ciphertext = data['ciphertext'] as String? ?? '';
    final nonce = data['nonce'] as String? ?? '';
    final checksum = data['checksum'] as String? ?? '';
    final signature = data['signature'] as String? ?? '';
    final storeSeq = (data['store_seq'] as num?)?.toInt() ?? 0;
    final hlcWall = (data['hlc_wall'] as num?)?.toInt() ?? 0;
    final hlcCounter = (data['hlc_counter'] as num?)?.toInt() ?? 0;
    final snapshotVersion = (data['schema_version'] as num?)?.toInt() ?? 0;
    final snapshotContract =
        (data['schema_contract_version'] as num?)?.toInt() ?? 0;
    final snapshotApp = data['app_version'] as String? ?? '';
    final snapshotDevice = data['device_id'] as String? ?? '';
    final snapshotStore = data['store_id'] as String? ?? '';
    final snapshotId = data['id'] as String? ?? 'snapshot-$storeSeq';
    if (ciphertext.isEmpty || nonce.isEmpty || signature.isEmpty) {
      throw StateError('Snapshot tidak lengkap.');
    }
    if (snapshotVersion > AppDatabase.schemaVersion) {
      throw StateError(
        'Snapshot dibuat oleh aplikasi versi lebih baru '
        '(skema v$snapshotVersion). Perbarui aplikasi sebelum menerapkan.',
      );
    }
    if (snapshotContract > AppDatabase.schemaContractVersion) {
      throw StateError(
        'Snapshot memakai kontrak v$snapshotContract yang belum didukung '
        'aplikasi ini (v${AppDatabase.schemaContractVersion}).',
      );
    }
    if (snapshotStore.isNotEmpty && snapshotStore != storeId) {
      throw StateError('Snapshot milik toko lain.');
    }
    if (data['complete'] == false) {
      throw StateError(
        'Snapshot ditandai belum lengkap oleh relay. Minta pemilik membuat '
        'snapshot baru.',
      );
    }
    if (hlcWall <= 0) {
      throw StateError(
        'Snapshot tidak memuat HLC. Minta pemilik mengunggah snapshot baru.',
      );
    }
    final floorRows = await db.query(
      'app_meta',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: ['sync.hlc_floor'],
      limit: 1,
    );
    var floorWall = 0;
    var floorCounter = 0;
    if (floorRows.isNotEmpty) {
      final parts = '${floorRows.first['value'] ?? ''}'.split(':');
      if (parts.length == 2) {
        floorWall = int.tryParse(parts[0]) ?? 0;
        floorCounter = int.tryParse(parts[1]) ?? 0;
      }
    }
    if (hlcWall < floorWall ||
        (hlcWall == floorWall && hlcCounter < floorCounter)) {
      throw StateError(
        'Snapshot lebih tua dari data yang sudah diterapkan di perangkat '
        'ini. Minta pemilik membuat snapshot baru.',
      );
    }
    final manifest = data['device_manifest'];
    final manifestIds = <String>{
      if (manifest is List)
        for (final item in manifest)
          if (item is Map && '${item['id'] ?? ''}'.trim().isNotEmpty)
            '${item['id']}'.trim(),
    };
    if (activeDeviceIds.isNotEmpty) {
      final missing = [
        for (final id in activeDeviceIds)
          if (id.trim().isNotEmpty &&
              id.trim() != deviceId &&
              !manifestIds.contains(id.trim()))
            id.trim(),
      ];
      if (missing.isNotEmpty) {
        throw StateError(
          'Snapshot tidak mencakup semua perangkat aktif '
          '(${missing.length} perangkat). Minta pemilik membuat snapshot baru.',
        );
      }
    }
    final marker = 'snapshot:$snapshotId';
    final existing = await db.query(
      'applied_deltas',
      where: 'idempotency_key = ?',
      whereArgs: [marker],
      limit: 1,
    );
    if (existing.isNotEmpty) {
      return {'applied': false, 'duplicate': true, 'store_seq': storeSeq};
    }
    final cursorRows = await db.rawQuery(
      'SELECT COALESCE(MAX(last_seq), 0) AS last_seq FROM sync_cursor '
      'WHERE store_id = ?',
      [storeId],
    );
    final localSeq = (cursorRows.first['last_seq'] as num?)?.toInt() ?? 0;
    if (storeSeq < localSeq) {
      return {
        'applied': false,
        'duplicate': false,
        'stale': true,
        'store_seq': storeSeq,
        'local_seq': localSeq,
      };
    }
    final pending = await db.rawQuery(
      "SELECT COUNT(*) AS total FROM sync_outbox WHERE status = 'pending'",
    );
    if (((pending.first['total'] as int?) ?? 0) > 0) {
      throw StateError(
        'Kirim perubahan lokal ke relay sebelum menerapkan snapshot.',
      );
    }
    final inbox = await db.rawQuery(
      "SELECT COUNT(*) AS total FROM sync_inbox "
      "WHERE status IN ('pending', 'failed')",
    );
    if (((inbox.first['total'] as int?) ?? 0) > 0) {
      throw StateError(
        'Selesaikan perubahan masuk yang tertunda sebelum menerapkan '
        'snapshot.',
      );
    }
    final canonical = canonicalJson({
      'store_id': storeId,
      'device_id': snapshotDevice,
      'checksum': checksum,
      'store_seq': storeSeq,
      'hlc_wall': hlcWall,
      'hlc_counter': hlcCounter,
      if (snapshotVersion > 0) 'schema_version': snapshotVersion,
      if (snapshotContract > 0)
        'schema_contract_version': snapshotContract,
      if (snapshotApp.isNotEmpty) 'app_version': snapshotApp,
    });
    final valid = await verifyPayload(
      senderPublicKey,
      utf8.encode(canonical),
      signature,
    );
    if (!valid) throw StateError('Tanda tangan snapshot tidak valid.');
    List<int>? raw;
    Object? decryptError;
    for (final key in [storeKey, ...olderKeys]) {
      try {
        raw = await decryptPayload(key, ciphertext, nonce);
        break;
      } catch (error) {
        decryptError ??= error;
      }
    }
    if (raw == null) {
      throw StateError('Snapshot tidak bisa dibuka dengan kunci toko: '
          '$decryptError');
    }
    if (sha256Hex(raw) != checksum) {
      throw StateError('Checksum snapshot tidak cocok.');
    }
    final localCounters = await db.query('document_counters');
    final localAccounts = await db.query(
      'employee_accounts',
      columns: [
        'id',
        'sync_id',
        'password_hash',
        'password_salt',
        'password_iterations',
        'pin_hash',
        'pin_salt',
        'pin_iterations',
        'role_base',
      ],
    );
    final tableOrder = await snapshotSharedTableOrder(db);
    final counts = await importSnapshotBytes(
      Uint8List.fromList(raw),
      db,
      tables: tableOrder,
      deleteOrder: tableOrder.reversed.toList(),
      afterImport: (txn) async {
        await _preserveLocalCounters(txn, localCounters);
        await _preserveLocalCredentials(txn, localAccounts);
        await _remapAccountReferences(txn, localAccounts);
        await _sanitizeImportedRoles(txn, localAccounts);
        // `applied_deltas` tidak dihapus: riwayat kunci idempotensi tetap
        // permanen walau relay memangkas atau snapshot menetapkan baseline.
        await txn.insert(
          'sync_cursor',
          {
            'store_id': storeId,
            'device_id': deviceId,
            'last_seq': storeSeq,
            'updated_at': nowIso(),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        await txn.insert(
          'applied_deltas',
          {
            'idempotency_key': marker,
            'store_id': storeId,
            'envelope_id': snapshotId,
            'entity': 'snapshot',
            'entity_id': storeId,
            'applied_at': nowIso(),
          },
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
      },
    );
    return {
      'applied': true,
      'duplicate': false,
      'store_seq': storeSeq,
      'tables': counts,
    };
  }
}

/// Snapshot menimpa seluruh tabel, termasuk counter dokumen milik perangkat
/// ini. Counter lokal dikembalikan ke nilai tertinggi agar nomor dokumen yang
/// sudah terbit tidak dipakai ulang setelah bootstrap.
Future<void> _preserveLocalCounters(
  DatabaseExecutor txn,
  List<Map<String, Object?>> localCounters,
) async {
  for (final row in localCounters) {
    final deviceId = '${row['device_id'] ?? ''}';
    final docType = '${row['doc_type'] ?? ''}';
    final tanggal = '${row['tanggal'] ?? ''}';
    if (deviceId.isEmpty || docType.isEmpty || tanggal.isEmpty) continue;
    final localLast = (row['terakhir'] as num?)?.toInt() ?? 0;
    final existing = await txn.query(
      'document_counters',
      columns: ['terakhir'],
      where: 'device_id = ? AND doc_type = ? AND tanggal = ?',
      whereArgs: [deviceId, docType, tanggal],
      limit: 1,
    );
    final current = existing.isEmpty
        ? 0
        : (existing.first['terakhir'] as num?)?.toInt() ?? 0;
    if (localLast > current) {
      await txn.insert(
        'document_counters',
        {...row, 'terakhir': localLast},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
  }
}

/// Kredensial akun sengaja dikosongkan di dalam snapshot. Bila perangkat ini
/// masih menyimpan kredensial lokal untuk akun yang sama (password atau PIN),
/// pertahankan agar sesi luring tidak hilang setelah bootstrap.
Future<void> _preserveLocalCredentials(
  DatabaseExecutor txn,
  List<Map<String, Object?>> localAccounts,
) async {
  for (final row in localAccounts) {
    final syncId = '${row['sync_id'] ?? ''}';
    if (syncId.isEmpty) continue;
    final passwordHash = '${row['password_hash'] ?? ''}';
    final pinHash = '${row['pin_hash'] ?? ''}';
    if (passwordHash.isEmpty && pinHash.isEmpty) continue;
    final imported = await txn.query(
      'employee_accounts',
      columns: ['id', 'password_hash'],
      where: 'sync_id = ?',
      whereArgs: [syncId],
      limit: 1,
    );
    if (imported.isEmpty) continue;
    if ('${imported.first['password_hash'] ?? ''}'.isNotEmpty) continue;
    await txn.update(
      'employee_accounts',
      {
        'password_hash': row['password_hash'],
        'password_salt': row['password_salt'],
        'password_iterations': row['password_iterations'],
        'pin_hash': row['pin_hash'],
        'pin_salt': row['pin_salt'],
        'pin_iterations': row['pin_iterations'],
      },
      where: 'id = ?',
      whereArgs: [imported.first['id']],
    );
  }
}

/// Snapshot membawa data akun dari perangkat lain. `owner` tidak pernah sah
/// sebagai peran akun karyawan; bila snapshot memuatnya, pulihkan peran lokal
/// sebelumnya atau turunkan ke VIEWER.
Future<void> _sanitizeImportedRoles(
  DatabaseExecutor txn,
  List<Map<String, Object?>> localAccounts,
) async {
  final previous = <String, String>{};
  for (final row in localAccounts) {
    final syncId = '${row['sync_id'] ?? ''}'.trim();
    if (syncId.isEmpty) continue;
    previous[syncId] = employeeRole('${row['role_base'] ?? ''}');
  }
  final rows = await txn.query(
    'employee_accounts',
    columns: ['id', 'sync_id', 'role_base'],
  );
  for (final row in rows) {
    if (canonicalRole('${row['role_base'] ?? ''}') != 'owner') continue;
    final syncId = '${row['sync_id'] ?? ''}'.trim();
    await txn.update(
      'employee_accounts',
      {'role_base': previous[syncId] ?? 'VIEWER'},
      where: 'id = ?',
      whereArgs: [row['id']],
    );
  }
}

/// `employee_accounts.id` adalah autoincrement lokal yang ikut tersalin dari
/// perangkat sumber. Tabel lokal yang menyimpan referensi integer ke akun
/// (`devices.employee_account_id`, `permission_audits.target_account_id`)
/// dipetakan ulang lewat `sync_id` agar tidak menunjuk akun yang salah
/// setelah snapshot diterapkan.
Future<void> _remapAccountReferences(
  DatabaseExecutor txn,
  List<Map<String, Object?>> localAccounts,
) async {
  final syncIdByLocalId = <int, String>{};
  final newIdBySyncId = <String, int>{};
  for (final row in localAccounts) {
    final id = (row['id'] as num?)?.toInt();
    if (id == null) continue;
    final syncId = '${row['sync_id'] ?? ''}'.trim();
    syncIdByLocalId[id] = syncId;
    if (syncId.isEmpty) continue;
    final imported = await txn.query(
      'employee_accounts',
      columns: ['id'],
      where: 'sync_id = ?',
      whereArgs: [syncId],
      limit: 1,
    );
    if (imported.isEmpty) continue;
    final newId = (imported.first['id'] as num?)?.toInt();
    if (newId != null) newIdBySyncId[syncId] = newId;
  }
  Future<int?> targetFor(int ref, String preferredSyncId) async {
    final syncId = preferredSyncId.isNotEmpty
        ? preferredSyncId
        : syncIdByLocalId[ref] ?? '';
    if (syncId.isEmpty) return null;
    final cached = newIdBySyncId[syncId];
    if (cached != null) return cached;
    final imported = await txn.query(
      'employee_accounts',
      columns: ['id'],
      where: 'sync_id = ?',
      whereArgs: [syncId],
      limit: 1,
    );
    return imported.isEmpty ? null : (imported.first['id'] as num?)?.toInt();
  }

  final devices = await txn.query(
    'devices',
    columns: ['id', 'employee_account_id', 'employee_sync_id'],
  );
  for (final device in devices) {
    final ref = (device['employee_account_id'] as num?)?.toInt();
    if (ref == null) continue;
    final target = await targetFor(ref, '${device['employee_sync_id'] ?? ''}');
    if (target == ref) continue;
    await txn.update(
      'devices',
      {'employee_account_id': target},
      where: 'id = ?',
      whereArgs: [device['id']],
    );
  }

  final audits = await txn.query(
    'permission_audits',
    columns: ['id', 'target_account_id'],
  );
  for (final audit in audits) {
    final ref = (audit['target_account_id'] as num?)?.toInt();
    if (ref == null) continue;
    final target = await targetFor(ref, '');
    if (target == ref) continue;
    await txn.update(
      'permission_audits',
      {'target_account_id': target},
      where: 'id = ?',
      whereArgs: [audit['id']],
    );
  }
}
