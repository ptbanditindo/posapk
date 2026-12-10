import 'dart:convert';
import 'dart:io' show HttpConnectionInfo, stdout;
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'auth_rules.dart';
import 'canonical.dart';
import 'config.dart';
import 'db.dart';
import 'google.dart';
import 'license.dart';
import 'sync_round.dart';

const _followupQuotaLimit = 20;

class RelayServer {
  RelayServer(this.db, this.config, {GoogleTokenVerifier? google})
      : license = LicenseService(db),
        google = google ??
            (config.googleClientId.trim().isEmpty
                ? null
                : GoogleTokenVerifier(clientId: config.googleClientId)),
        _router = Router();

  final Database db;
  final RelayConfig config;
  final LicenseService license;
  final GoogleTokenVerifier? google;
  final RateLimiter _googleRateLimit = RateLimiter(
    max: 20,
    window: const Duration(minutes: 5),
  );
  final RateLimiter _crashRateLimit = RateLimiter(
    max: 30,
    window: const Duration(minutes: 5),
  );
  final RateLimiter _employeeRateLimit = RateLimiter(
    max: 15,
    window: const Duration(minutes: 5),
  );
  final RateLimiter _passwordRateLimit = RateLimiter(
    max: 10,
    window: const Duration(minutes: 10),
  );
  final RateLimiter _inviteRateLimit = RateLimiter(
    max: 10,
    window: const Duration(minutes: 10),
  );
  final Router _router;
  final DateTime _startedAt = DateTime.now().toUtc();
  int _activeRequests = 0;
  int _writeQueue = 0;
  int _lastLatencyMs = 0;

  Handler get handler {
    _router.get('/relay/health', _health);
    _router.post('/relay/devices', _enroll);
    _router.post('/relay/pairing', _createPairing);
    _router.post('/relay/keys', _putKeyWrap);
    _router.post('/relay/envelopes', _submitEnvelope);
    _router.post('/relay/envelopes/batch', _submitEnvelopeBatch);
    _router.get('/relay/feed', _feed);
    _router.post('/relay/feed/ack', _ack);
    _router.get('/relay/devices', _devices);
    _router.get('/relay/bootstrap', _bootstrap);
    _router.post('/relay/sync/rounds', _createSyncRound);
    _router.get('/relay/sync/rounds/open', _openSyncRound);
    _router.get('/relay/sync/rounds/<id>', _syncRound);
    _router.post('/relay/sync/rounds/<id>/ack', _ackSyncRound);
    _router.post('/relay/snapshots', _createSnapshot);
    _router.post('/archive/documents', _archivePutDocument);
    _router.get('/archive/documents', _archiveGetDocument);
    _router.get('/archive/search', _archiveSearch);
    _router.get('/archive/export', _archiveExport);
    _router.post('/relay/invites/claim', _claimInvite);
    _router.get('/relay/permissions/me', _permissionsMe);
    _router.get('/relay/manage/accounts', _manageAccounts);
    _router.post('/relay/manage/accounts', _saveAccount);
    _router.get('/relay/manage/invites', _manageInvites);
    _router.post('/relay/manage/invites', _createInvite);
    _router.get('/relay/manage/devices', _manageDevices);
    _router.post('/relay/manage/devices/<id>/revoke', _revokeDevice);
    _router.post('/relay/account/delete', _deleteAccount);
    _router.post('/relay/crash', _crashReports);
    _router.get('/relay/admin/license-public-key', _licensePublicKey);
    _router.post('/relay/admin/owners', _adminCreateOwner);
    _router.get('/relay/admin/identities', _adminIdentities);
    _router.post('/relay/admin/identities', _adminBindIdentity);
    _router.post('/relay/auth/google', _googleLogin);
    _router.post('/relay/auth/employee', _employeeLogin);
    _router.post('/relay/auth/employee/password', _employeeChangePassword);
    _router.post('/relay/followup/quota', _followupQuota);
    return const Pipeline()
        .addMiddleware(logRequests())
        .addMiddleware(_cors)
        .addMiddleware(_errors)
        .addMiddleware(_load)
        .addHandler(_router.call);
  }

  Middleware get _load => (inner) {
        return (request) async {
          _activeRequests++;
          final watch = Stopwatch()..start();
          try {
            return await inner(request);
          } finally {
            _activeRequests--;
            watch.stop();
            _lastLatencyMs = watch.elapsedMilliseconds;
          }
        };
      };

  Middleware get _cors => (inner) {
        const baseHeaders = {
          'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
          'Access-Control-Allow-Headers':
              'content-type, x-device-token, x-relay-enroll-token, '
                  'x-protocol-version, authorization',
          'Access-Control-Max-Age': '600',
          'Vary': 'Origin',
        };
        final allowed = config.allowedOrigins.toSet();
        return (request) async {
          final origin = request.headers['origin'] ?? '';
          final originAllowed = origin.isNotEmpty && allowed.contains(origin);
          if (request.method == 'OPTIONS') {
            if (!originAllowed) {
              return Response.forbidden(
                jsonEncode({
                  'detail': 'Origin tidak diizinkan.',
                  'code': 'origin_denied',
                }),
                headers: {'content-type': 'application/json'},
              );
            }
            return Response.ok(
              '',
              headers: {...baseHeaders, 'Access-Control-Allow-Origin': origin},
            );
          }
          final response = await inner(request);
          // Tanpa origin yang terdaftar, respons tetap dilayani untuk aplikasi
          // native tetapi browser tidak diberi izin lintas origin.
          if (!originAllowed) return response;
          return response.change(
            headers: {...baseHeaders, 'Access-Control-Allow-Origin': origin},
          );
        };
      };

  Middleware get _errors => (inner) {
        return (request) async {
          try {
            return await inner(request);
          } on _BodyTooLarge {
            return _error(
              413,
              'Body permintaan terlalu besar.',
              code: 'body_too_large',
            );
          } on _DeviceRevoked {
            return _error(
              403,
              'Perangkat ini sudah dicabut pemilik. Ekspor data lokal lalu '
              'pasangkan ulang perangkat.',
              code: 'device_revoked',
            );
          } on FormatException catch (error) {
            return _error(
              400,
              'Body tidak valid: ${error.message}',
              code: 'invalid_body',
            );
          } catch (error, stack) {
            print('relay error: $error\n$stack');
            // Rincian internal hanya masuk log server; klien menerima pesan
            // umum agar tidak membocorkan struktur database/stack.
            return _error(
              500,
              'Terjadi kesalahan pada server.',
              code: 'internal_error',
            );
          }
        };
      };

  Response _json(int status, Object? body) => Response(
        status,
        body: jsonEncode(body),
        headers: {'content-type': 'application/json'},
      );

  Response _error(int status, String detail, {String code = ''}) =>
      _json(status, {'detail': detail, 'code': code});

  /// Klien yang lebih tua dari `min_supported` dihentikan dengan 426 agar
  /// pengguna memperbarui aplikasi; operasi lokal tetap berjalan.
  Response? _protocolRejection(Request request) {
    final raw = request.headers['x-protocol-version'] ?? '';
    final version = int.tryParse(raw.trim());
    if (version != null && version < config.minSupportedProtocol) {
      return _json(426, {
        'detail': 'Versi aplikasi ini tidak lagi didukung. Perbarui aplikasi '
            'untuk melanjutkan sinkronisasi.',
        'code': 'protocol_unsupported',
        'min_supported': config.minSupportedProtocol,
      });
    }
    return null;
  }

  static const int _defaultMaxBodyBytes = 16 * 1024 * 1024;
  static const int _bodyOverheadBytes = 8 * 1024 * 1024;

  Future<Map<String, Object?>> _body(
    Request request, {
    int maxBytes = _defaultMaxBodyBytes,
  }) async {
    final builder = BytesBuilder(copy: false);
    var tooLarge =
        request.contentLength != null && request.contentLength! > maxBytes;
    var drained = 0;
    await for (final chunk in request.read()) {
      if (tooLarge) {
        // Tetap baca sisa body agar klien dapat menerima respons 413, bukan
        // koneksi yang diputus saat unggah.
        drained += chunk.length;
        if (drained > maxBytes) break;
        continue;
      }
      if (builder.length + chunk.length > maxBytes) {
        tooLarge = true;
        builder.clear();
        continue;
      }
      builder.add(chunk);
    }
    if (tooLarge) throw const _BodyTooLarge();
    final raw = utf8.decode(builder.takeBytes());
    if (raw.trim().isEmpty) return {};
    final decoded = jsonDecode(raw);
    if (decoded is! Map) throw FormatException('Body harus objek JSON.');
    return decoded.map((key, value) => MapEntry('$key', value));
  }

  String _token() {
    final random = Random.secure();
    return base64Url.encode(List<int>.generate(32, (_) => random.nextInt(256)));
  }

  String _id(String prefix) {
    final random = Random.secure();
    final bytes = List<int>.generate(12, (_) => random.nextInt(256));
    return '${prefix}_${base64Url.encode(bytes).replaceAll('=', '')}';
  }

  String _hash(String token) => crypto.sha256.convert(utf8.encode(token)).toString();

  /// Audit siklus perangkat disimpan di relay agar tetap tersedia ketika
  /// perangkat asal sudah hilang atau dicabut.
  Future<void> _logDeviceEvent(
    String ownerId,
    String deviceId, {
    required String action,
    String actorDeviceId = '',
    Map<String, Object?> detail = const {},
  }) async {
    await db.execute(
      '''
INSERT INTO device_events (owner_id, device_id, actor_device_id, action, detail)
VALUES (@owner, @device, @actor, @action, CAST(@detail AS jsonb))
''',
      {
        'owner': ownerId,
        'device': deviceId,
        'actor': actorDeviceId,
        'action': action,
        'detail': jsonEncode(detail),
      },
    );
  }

  String? _iso(Object? value) =>
      value is DateTime ? value.toUtc().toIso8601String() : value?.toString();

  String _serverTimeIso() => DateTime.now().toUtc().toIso8601String();

  /// Status lisensi ikut dikirim bersama respons sinkronisasi agar perangkat
  /// dapat menilai masa berlaku dengan acuan waktu server, bukan jam lokal.
  Map<String, Object?> _licenseState(Map<String, Object?> ownerRow) {
    final end = ownerRow['license_period_end'];
    final periodEnd = end is DateTime
        ? end.toUtc()
        : DateTime.now().toUtc().add(const Duration(days: 30));
    final plan = '${ownerRow['license_plan'] ?? 'free'}';
    return {
      'plan': plan,
      'period_end': periodEnd.toIso8601String(),
      'store_limit': (ownerRow['license_store_limit'] as num?)?.toInt() ?? 1,
      'active': plan == 'premium' && periodEnd.isAfter(DateTime.now().toUtc()),
    };
  }

  bool _licenseActive(Map<String, Object?> row) =>
      _licenseState(row)['active'] == true;

  Response _licenseExpired(Map<String, Object?> row) => _json(403, {
        'detail': 'Masa lisensi owner sudah berakhir. Perpanjang lisensi '
            'untuk melanjutkan sinkronisasi.',
        'code': 'license_expired',
        'server_time': _serverTimeIso(),
        'license': _licenseState(row),
      });

  Future<Map<String, Object?>?> _deviceAuth(Request request) async {
    final token = request.headers['x-device-token'] ?? '';
    if (token.isEmpty) return null;
    final row = await db.one(
      '''
SELECT d.*, o.owner_public_key AS owner_public_key_registered,
       o.license_plan, o.license_period_end, o.license_store_limit
FROM devices d JOIN owners o ON o.owner_id = d.owner_id
WHERE d.token_hash = @hash
''',
      {'hash': _hash(token)},
    );
    if (row == null) return null;
    if (row['revoked_at'] != null) throw const _DeviceRevoked();
    final kind = '${row['kind'] ?? ''}';
    final accountId = '${row['employee_account_id'] ?? ''}';
    if (kind == 'employee') {
      final account = accountId.isEmpty
          ? null
          : await db.one(
              'SELECT aktif FROM accounts WHERE owner_id = @owner AND sync_id = @sync',
              {'owner': row['owner_id'], 'sync': accountId},
            );
      if (account == null || account['aktif'] != true) {
        // Akun nonaktif tidak boleh menulis lagi: cabut perangkatnya agar
        // token lama tidak dapat dipakai sampai pemilik memakainya ulang.
        await db.execute(
          'UPDATE devices SET revoked_at = now() WHERE id = @id',
          {'id': row['id']},
        );
        throw const _DeviceRevoked();
      }
    }
    await db.execute(
      'UPDATE devices SET last_seen_at = now() WHERE id = @id',
      {'id': row['id']},
    );
    return row;
  }

  Future<Map<String, Object?>?> _ownerAuth(
    Request request,
    String ownerId,
  ) async {
    final token = request.headers['x-relay-enroll-token'] ?? '';
    if (token.isEmpty || ownerId.isEmpty) return null;
    return db.one(
      '''
SELECT t.*, o.owner_public_key, o.license_plan, o.license_period_end,
       o.license_store_limit
FROM enroll_tokens t JOIN owners o ON o.owner_id = t.owner_id
WHERE t.token = @token AND t.owner_id = @owner AND t.revoked = false
  AND t.expires_at > now()
''',
      {'token': token, 'owner': ownerId},
    );
  }

  bool _admin(Request request) {
    final header = request.headers['authorization'] ?? '';
    return _constantTimeEquals(header, 'Bearer ${config.adminToken}');
  }

  bool _constantTimeEquals(String left, String right) {
    final a = utf8.encode(left);
    final b = utf8.encode(right);
    var diff = a.length ^ b.length;
    final length = a.length > b.length ? a.length : b.length;
    for (var i = 0; i < length; i++) {
      final x = i < a.length ? a[i] : 0;
      final y = i < b.length ? b[i] : 0;
      diff |= x ^ y;
    }
    return diff == 0;
  }

  /// Serialisasi nomor `relay_seq` per toko. `BIGSERIAL` dapat commit tidak
  /// berurutan antar transaksi; tanpa kunci ini perangkat bisa melewati
  /// amplop yang commit belakangan dengan nomor lebih kecil.
  Future<void> _lockStore(
    DatabaseSession tx,
    String ownerId,
    String storeId,
  ) async {
    await tx.execute(
      'SELECT pg_advisory_xact_lock(hashtext(@owner), hashtext(@store))',
      {'owner': ownerId, 'store': storeId},
    );
  }

  /// Kelola akun/perangkat memakai token perangkat pemilik, bukan token
  /// pendaftaran yang hanya dipakai sekali saat pairing. Perangkat ringkasan
  /// (`viewer`) hanya boleh membaca; semua perubahan wajib dari perangkat
  /// `owner` agar tidak ada eskalasi hak akses.
  Future<Map<String, Object?>?> _manageAuth(
    Request request,
    String ownerId, {
    bool allowViewer = false,
  }) async {
    if (ownerId.isEmpty) return null;
    if (_admin(request)) {
      return {'kind': 'admin', 'owner_id': ownerId};
    }
    final device = await _deviceAuth(request);
    if (device == null) return null;
    if (device['owner_id'] != ownerId) return null;
    final kind = '${device['kind'] ?? ''}';
    if (kind == 'owner') return device;
    if (allowViewer && kind == 'viewer') return device;
    return null;
  }

  /// Batas kasar untuk amplop dari perangkat karyawan. Isi amplop tetap
  /// terenkripsi, jadi pemeriksaan ini memakai petunjuk `entity`/`action`
  /// yang dikirim client; aturan konflik tetap ditegakkan saat apply.
  Future<bool> _employeeCanSend(
    DatabaseSession tx,
    Map<String, Object?> device,
    String entity,
    String action,
  ) async {
    if (entity.isEmpty || action.isEmpty) return false;
    const direct = {'customer', 'unit'};
    if (direct.contains(entity)) return true;
    final accountId = device['employee_account_id'] as String? ?? '';
    final account = accountId.isEmpty
        ? null
        : await tx.one(
            'SELECT role_base, extra_permissions, permissions_explicit, aktif FROM accounts WHERE owner_id = @owner AND sync_id = @sync',
            {'owner': device['owner_id'], 'sync': accountId},
          );
    if (account == null || account['aktif'] != true) return false;
    return employeeEntityAllowed(
      entity: entity,
      action: action,
      roleBase: '${account['role_base'] ?? ''}',
      extras: stringList(account['extra_permissions']).toSet(),
      explicit: account['permissions_explicit'] == true,
    );
  }

  Future<Map<String, Object?>?> _owner(String ownerId) =>
      db.one('SELECT * FROM owners WHERE owner_id = @id', {'id': ownerId});

  Future<String> _licenseFor(Map<String, Object?> owner) {
    final end = owner['license_period_end'];
    final periodEnd = end is DateTime
        ? end.toUtc()
        : DateTime.now().toUtc().add(const Duration(days: 30));
    return license.issueToken(
      ownerId: owner['owner_id'] as String,
      periodEnd: periodEnd,
      plan: owner['license_plan'] as String? ?? 'premium',
      storeLimit: (owner['license_store_limit'] as num?)?.toInt() ?? 1,
    );
  }

  Future<Response> _health(Request request) async {
    var databaseOk = false;
    var envelopeBacklog = 0;
    var openRounds = 0;
    try {
      final probe = await db.one('SELECT 1 AS ok');
      databaseOk = (probe?['ok'] as num?)?.toInt() == 1;
      final backlog = await db.one(
        'SELECT COUNT(*) AS total FROM envelopes',
      );
      envelopeBacklog = (backlog?['total'] as num?)?.toInt() ?? 0;
      final rounds = await db.one(
        "SELECT COUNT(*) AS total FROM sync_rounds WHERE status = 'open'",
      );
      openRounds = (rounds?['total'] as num?)?.toInt() ?? 0;
    } catch (_) {
      databaseOk = false;
    }
    return _json(databaseOk ? 200 : 503, {
      'ok': databaseOk,
      'database': databaseOk ? 'ok' : 'unavailable',
      'license_public_key': await license.publicKey(),
      'google_login': google != null,
      'server_time': DateTime.now().toUtc().toIso8601String(),
      'uptime_seconds':
          DateTime.now().toUtc().difference(_startedAt).inSeconds,
      'active_requests': _activeRequests,
      'write_queue': _writeQueue,
      'last_latency_ms': _lastLatencyMs,
      'envelope_backlog': envelopeBacklog,
      'open_sync_rounds': openRounds,
    });
  }

  Future<Response> _followupQuota(Request request) async {
    final device = await _deviceAuth(request);
    if (device == null) return _error(401, 'Token perangkat tidak valid.');
    final body = await _body(request);
    final code = '${body['code'] ?? ''}'.trim();
    if (code.length < 8 || code.length > 96) {
      return _error(400, 'Kode tidak valid.', code: 'invalid_code');
    }
    // Kuota dihitung per akun pemilik, bukan per kode acak di HP: kode
    // berganti saat aplikasi diinstal ulang sehingga kuota bisa di-reset,
    // dan kode yang sama di pemilik lain tidak boleh berbagi kuota.
    final quotaKey = 'owner:${device['owner_id']}';
    final reported =
        ((body['used'] as num?)?.toInt() ?? 0).clamp(0, _followupQuotaLimit);
    final consume = body['consume'] == true;
    final result = await db.tx((tx) async {
      await tx.execute(
        '''
INSERT INTO followup_quota (user_code, used, updated_at)
VALUES (@code, @used, now())
ON CONFLICT (user_code) DO UPDATE
SET used = GREATEST(followup_quota.used, EXCLUDED.used), updated_at = now()
''',
        {'code': quotaKey, 'used': reported},
      );
      var consumed = false;
      if (consume) {
        final rows = await tx.query(
          '''
UPDATE followup_quota SET used = used + 1, updated_at = now()
WHERE user_code = @code AND used < @limit
RETURNING used
''',
          {'code': quotaKey, 'limit': _followupQuotaLimit},
        );
        consumed = rows.isNotEmpty;
      }
      final row = await tx.one(
        'SELECT used FROM followup_quota WHERE user_code = @code',
        {'code': quotaKey},
      );
      final used = (row?['used'] as num?)?.toInt() ?? reported;
      return (used: used, consumed: consumed);
    });
    return _json(200, {
      'used': result.used,
      'limit': _followupQuotaLimit,
      'allowed': consume ? result.consumed : result.used < _followupQuotaLimit,
      'consumed': result.consumed,
    });
  }

  Future<Response> _enroll(Request request) async {
    final body = await _body(request);
    final ownerId = '${body['owner_id'] ?? ''}';
    final auth = await _ownerAuth(request, ownerId);
    if (auth == null) {
      return _error(401, 'Token pendaftaran tidak valid atau kedaluwarsa.');
    }
    final owner = await _owner(ownerId);
    if (owner == null) return _error(404, 'Owner belum terdaftar.');
    final ownerPublic = '${body['owner_public_key'] ?? ''}';
    final registered = owner['owner_public_key'] as String? ?? '';
    if (registered.isEmpty && ownerPublic.isNotEmpty) {
      await db.execute(
        'UPDATE owners SET owner_public_key = @key WHERE owner_id = @id',
        {'key': ownerPublic, 'id': ownerId},
      );
    } else if (registered.isNotEmpty && ownerPublic.isNotEmpty &&
        registered != ownerPublic) {
      return _error(409, 'Kunci owner tidak cocok dengan yang terdaftar.');
    }
    final deviceId = _id('dev');
    final token = _token();
    final requestedStores = body['store_ids'];
    final storeIds = requestedStores is List
        ? requestedStores
            .map((item) => '$item'.trim())
            .where((item) => item.isNotEmpty)
            .toSet()
            .toList()
        : <String>['utama'];
    if (storeIds.isEmpty) storeIds.add('utama');
    if (storeIds.any(
      (item) => !RegExp(r'^[A-Za-z0-9._:-]{1,64}$').hasMatch(item),
    )) {
      return _error(400, 'ID toko tidak valid.');
    }
    final storeLimit =
        max(1, (owner['license_store_limit'] as num?)?.toInt() ?? 1);
    if (storeIds.length > storeLimit) {
      return _error(
        403,
        'Lisensi hanya mengizinkan $storeLimit toko per perangkat.',
        code: 'store_limit',
      );
    }
    final kind = '${body['kind'] ?? 'owner'}';
    if (kind != 'owner' && kind != 'viewer') {
      return _error(
        400,
        'Perangkat karyawan hanya dapat didaftarkan lewat kode undangan.',
        code: 'invalid_device_kind',
      );
    }
    if (body['employee_account_id'] != null) {
      return _error(400, 'Perangkat owner/viewer tidak boleh memakai akun.');
    }
    const String? employeeAccountId = null;
    await db.execute(
      '''
INSERT INTO devices (id, owner_id, nama, kind, employee_account_id, public_key,
  encryption_key, owner_public_key, store_ids, token_hash)
VALUES (@id, @owner, @nama, @kind, @account, @public, @encrypt, @ownerPublic,
  CAST(@stores AS jsonb), @hash)
''',
      {
        'id': deviceId,
        'owner': ownerId,
        'nama': '${body['nama'] ?? 'Perangkat'}',
        'kind': kind,
        'account': employeeAccountId,
        'public': '${body['public_key'] ?? ''}',
        'encrypt': '${body['encryption_key'] ?? ''}',
        'ownerPublic': ownerPublic.isEmpty ? registered : ownerPublic,
        'stores': jsonEncode(storeIds),
        'hash': _hash(token),
      },
    );
    if (auth['token'] != null) {
      await db.execute(
        'UPDATE enroll_tokens SET revoked = true WHERE token = @token',
        {'token': auth['token']},
      );
    }
    await _logDeviceEvent(
      ownerId,
      deviceId,
      action: 'enroll',
      detail: {'kind': kind, 'stores': storeIds},
    );
    return _json(200, {
      'device': {
        'id': deviceId,
        'owner_id': ownerId,
        'nama': body['nama'] ?? 'Perangkat',
        'kind': kind,
        'store_ids': storeIds,
        'created_at': DateTime.now().toUtc().toIso8601String(),
      },
      'token': token,
      'license_token': await _licenseFor(owner),
      'license': _licenseState(owner),
      'server_time': _serverTimeIso(),
    });
  }

  /// Membuat kode pairing berumur pendek (10-15 menit) untuk satu perangkat.
  /// Kode hanya dapat dipakai sekali dan token perangkat hasil pairing dapat
  /// dicabut kapan saja.
  Future<Response> _createPairing(Request request) async {
    final body = await _body(request);
    final ownerId = '${body['owner_id'] ?? ''}';
    final auth = await _manageAuth(request, ownerId);
    if (auth == null) return _error(401, 'Sesi perangkat tidak valid.');
    final ttl = ((body['ttl_minutes'] as num?)?.toInt() ?? 15).clamp(5, 20);
    final code = _token();
    final expires = DateTime.now().toUtc().add(Duration(minutes: ttl));
    await db.execute(
      '''
INSERT INTO enroll_tokens (token, owner_id, expires_at)
VALUES (@token, @owner, @expires)
''',
      {'token': code, 'owner': ownerId, 'expires': expires},
    );
    return _json(200, {
      'code': code,
      'owner_id': ownerId,
      'expires_at': expires.toIso8601String(),
      'ttl_minutes': ttl,
    });
  }

  Future<Response> _putKeyWrap(Request request) async {
    final device = await _deviceAuth(request);
    if (device == null) return _error(401, 'Token perangkat tidak valid.');
    if (!_licenseActive(device)) return _licenseExpired(device);
    final body = await _body(request);
    final store = '${body['store_id'] ?? ''}';
    final target = '${body['device_id'] ?? ''}';
    final wrapped = '${body['wrapped_key'] ?? ''}';
    final signature = '${body['signature'] ?? ''}';
    final keyVersion = (body['key_version'] as num?)?.toInt() ?? 1;
    if (store.isEmpty || target.isEmpty || wrapped.isEmpty || signature.isEmpty) {
      return _error(400, 'Data key-wrap tidak lengkap.');
    }
    if (keyVersion < 1) {
      return _error(400, 'Versi kunci toko tidak valid.');
    }
    final targetRow = await db.one(
      'SELECT id, owner_id, store_ids FROM devices WHERE id = @id',
      {'id': target},
    );
    if (targetRow == null || targetRow['owner_id'] != device['owner_id']) {
      return _error(404, 'Perangkat tujuan tidak ditemukan.');
    }
    final senderStores = stringList(device['store_ids']);
    if (!senderStores.contains(store)) {
      return _error(403, 'Perangkat pengirim tidak terdaftar pada toko $store.');
    }
    final targetStores = stringList(targetRow['store_ids']);
    if (!targetStores.contains(store)) {
      return _error(
        403,
        'Perangkat tujuan tidak terdaftar pada toko $store.',
      );
    }
    final ownerPublic =
        device['owner_public_key_registered'] as String? ?? '';
    if (ownerPublic.isEmpty) {
      return _error(409, 'Kunci owner belum terdaftar.');
    }
    var valid = await license.verifyPayload(
      publicKey: ownerPublic,
      payload: canonicalJson({
        'store_id': store,
        'device_id': target,
        'wrapped_key': wrapped,
        'key_version': keyVersion,
      }),
      signature: signature,
    );
    if (!valid && keyVersion == 1) {
      // Hanya amplop versi 1 yang ditandatangani tanpa key_version.
      valid = await license.verifyPayload(
        publicKey: ownerPublic,
        payload: canonicalJson({
          'store_id': store,
          'device_id': target,
          'wrapped_key': wrapped,
        }),
        signature: signature,
      );
    }
    if (!valid) return _error(400, 'Tanda tangan key-wrap tidak valid.');
    final existing = await db.one(
      'SELECT key_version FROM store_keys WHERE owner_id = @owner '
      'AND store_id = @store AND device_id = @device',
      {'owner': device['owner_id'], 'store': store, 'device': target},
    );
    final storedVersion = (existing?['key_version'] as num?)?.toInt() ?? 0;
    if (existing != null && keyVersion < storedVersion) {
      return _error(
        409,
        'Versi kunci toko ($keyVersion) lebih lama dari yang tersimpan '
        'di server ($storedVersion).',
        code: 'stale_key',
      );
    }
    await db.execute(
      '''
INSERT INTO store_keys (owner_id, store_id, device_id, wrapped_key, signature,
  key_version)
VALUES (@owner, @store, @device, @wrapped, @signature, @version)
ON CONFLICT (owner_id, store_id, device_id) DO UPDATE SET
  wrapped_key = EXCLUDED.wrapped_key,
  signature = EXCLUDED.signature,
  key_version = EXCLUDED.key_version,
  created_at = now()
''',
      {
        'owner': device['owner_id'],
        'store': store,
        'device': target,
        'wrapped': wrapped,
        'signature': signature,
        'version': keyVersion,
      },
    );
    await _logDeviceEvent(
      '${device['owner_id']}',
      target,
      action: 'key_wrap',
      actorDeviceId: '${device['id']}',
      detail: {'store_id': store, 'key_version': keyVersion},
    );
    return _json(200, {'ok': true});
  }

  Future<Response> _submitEnvelope(Request request) async {
    final rejected = _protocolRejection(request);
    if (rejected != null) return rejected;
    final device = await _deviceAuth(request);
    if (device == null) return _error(401, 'Token perangkat tidak valid.');
    if (!_licenseActive(device)) return _licenseExpired(device);
    final body = await _body(request);
    final store = '${body['store_id'] ?? ''}';
    try {
      _guardOverload();
      // Pangkas amplop yang sudah diakui semua perangkat sebelum memeriksa
      // batas penyimpanan agar toko tidak terkunci oleh data lama.
      await _pruneAcknowledged(device['owner_id'] as String, store);
      final saved = await db.tx((tx) async {
        await _lockStore(tx, device['owner_id'] as String, store);
        return _ingestEnvelope(tx, device, body);
      });
      return _json(200, {
        ...saved,
        ..._batchLimits(),
        'storage': await _storageStatus(device['owner_id'] as String, store),
      });
    } on _BusyRejection catch (error) {
      return _busy(error);
    } on _EnvelopeRejection catch (error) {
      return _json(error.status, {
        'detail': error.detail,
        'code': error.code,
        ...error.extra,
      });
    }
  }

  Future<Response> _submitEnvelopeBatch(Request request) async {
    final rejected = _protocolRejection(request);
    if (rejected != null) return rejected;
    final device = await _deviceAuth(request);
    if (device == null) return _error(401, 'Token perangkat tidak valid.');
    if (!_licenseActive(device)) return _licenseExpired(device);
    final body = await _body(request);
    final store = '${body['store_id'] ?? ''}';
    final raw = body['envelopes'];
    if (raw is! List || raw.isEmpty) {
      return _error(400, 'Batch amplop kosong.');
    }
    try {
      _guardOverload();
      _writeQueue++;
      await _pruneAcknowledged(device['owner_id'] as String, store);
      final results = await db.tx((tx) async {
        final stores = <String>{store};
        for (final item in raw) {
          if (item is Map) stores.add('${item['store_id'] ?? ''}');
        }
        stores.remove('');
        final ordered = stores.toList()..sort();
        for (final value in ordered) {
          await _lockStore(tx, device['owner_id'] as String, value);
        }
        final output = <Map<String, Object?>>[];
        for (final item in raw) {
          if (item is! Map) {
            throw _EnvelopeRejection(400, 'Amplop tidak valid.');
          }
          output.add(
            await _ingestEnvelope(
              tx,
              device,
              item.map((key, value) => MapEntry('$key', value)),
            ),
          );
        }
        return output;
      });
      return _json(200, {
        'results': results,
        'accepted': results.length,
        ..._batchLimits(),
        'storage': await _storageStatus(device['owner_id'] as String, store),
      });
    } on _BusyRejection catch (error) {
      return _busy(error);
    } on _EnvelopeRejection catch (error) {
      return _json(error.status, {
        'detail': error.detail,
        'code': error.code,
        ...error.extra,
      });
    } finally {
      if (_writeQueue > 0) _writeQueue--;
    }
  }

  /// Validasi dan simpan satu amplop. Dipakai baik oleh endpoint tunggal
  /// maupun batch sehingga aturan tanda tangan dan peran tidak berbeda.
  Future<Map<String, Object?>> _ingestEnvelope(
    DatabaseSession tx,
    Map<String, Object?> device,
    Map<String, Object?> body,
  ) async {
    final sender = '${body['sender_device_id'] ?? ''}';
    if (sender.isEmpty || sender != device['id']) {
      throw _EnvelopeRejection(403, 'Pengirim amplop bukan perangkat ini.');
    }
    final store = '${body['store_id'] ?? ''}';
    final stores = stringList(device['store_ids']);
    if (!stores.contains(store)) {
      throw _EnvelopeRejection(
        403,
        'Perangkat tidak terdaftar pada toko $store.',
      );
    }
    final entity = '${body['entity'] ?? ''}';
    final action = '${body['action'] ?? ''}';
    final entityId = '${body['entity_id'] ?? ''}';
    final keyId = '${body['key_id'] ?? ''}';
    final keyVersion = (body['key_version'] as num?)?.toInt() ?? 1;
    final envelopeProtocol = (body['protocol_version'] as num?)?.toInt() ?? 1;
    if (envelopeProtocol < config.minSupportedProtocol) {
      throw _EnvelopeRejection(
        426,
        'Versi aplikasi ini tidak lagi didukung. Perbarui aplikasi untuk '
        'melanjutkan sinkronisasi.',
        code: 'protocol_unsupported',
        extra: {'min_supported': config.minSupportedProtocol},
      );
    }
    final fields = {
      'v': 1,
      'store_id': store,
      'sender_device_id': sender,
      'recipient_device_id': '${body['recipient_device_id'] ?? ''}',
      'seq': (body['seq'] as num?)?.toInt() ?? 0,
      'hlc_wall': (body['hlc_wall'] as num?)?.toInt() ?? 0,
      'hlc_counter': (body['hlc_counter'] as num?)?.toInt() ?? 0,
      'idempotency_key': '${body['idempotency_key'] ?? ''}',
      'ciphertext': '${body['ciphertext'] ?? ''}',
      'nonce': '${body['nonce'] ?? ''}',
      'key_id': keyId,
      'entity': entity,
      'action': action,
      'entity_id': entityId,
      if (((body['protocol_version'] as num?)?.toInt() ?? 0) > 0)
        'protocol_version': (body['protocol_version'] as num).toInt(),
      if (envelopeProtocol >= 2) 'key_version': keyVersion,
    };
    final signature = '${body['signature'] ?? ''}';
    final hintsSignature = '${body['hints_signature'] ?? ''}';
    if (store.isEmpty ||
        fields['idempotency_key'] == '' ||
        fields['ciphertext'] == '' ||
        fields['nonce'] == '' ||
        keyId.isEmpty ||
        (fields['seq'] as int) <= 0 ||
        signature.isEmpty) {
      throw _EnvelopeRejection(400, 'Amplop tidak lengkap.');
    }
    final valid = await license.verifyPayload(
      publicKey: device['public_key'] as String,
      payload: canonicalJson(fields),
      signature: signature,
    );
    if (!valid) {
      throw _EnvelopeRejection(400, 'Tanda tangan amplop tidak valid.');
    }
    if (hintsSignature.isEmpty) {
      throw _EnvelopeRejection(
        400,
        'Tanda tangan petunjuk amplop wajib ada.',
        code: 'hints_required',
      );
    }
    final hintsValid = await license.verifyPayload(
      publicKey: device['public_key'] as String,
      payload: canonicalJson(
        envelopeHintFields(
          storeId: store,
          senderDeviceId: sender,
          entity: entity,
          action: action,
          entityId: entityId,
          idempotencyKey: fields['idempotency_key'] as String,
        ),
      ),
      signature: hintsSignature,
    );
    if (!hintsValid) {
      throw _EnvelopeRejection(
        400,
        'Tanda tangan petunjuk amplop tidak valid.',
        code: 'hints_invalid',
      );
    }
    final kind = '${device['kind'] ?? ''}';
    if (!canDeviceSubmitEnvelope(kind)) {
      throw _EnvelopeRejection(
        403,
        'Perangkat ringkasan hanya dapat membaca data.',
      );
    }
    if (kind == 'employee') {
      if (!await _employeeCanSend(tx, device, entity, action)) {
        throw _EnvelopeRejection(
          403,
          'Perangkat ini tidak berwenang mengirim perubahan tersebut.',
          code: 'permission_denied',
        );
      }
    }

    final existing = await tx.one(
      '''
SELECT id, relay_seq, idempotency_key FROM envelopes
WHERE owner_id = @owner
  AND (idempotency_key = @key
       OR (store_id = @store AND sender_device_id = @sender AND seq = @seq))
''',
      {
        'owner': device['owner_id'],
        'key': fields['idempotency_key'],
        'store': store,
        'sender': sender,
        'seq': fields['seq'],
      },
    );
    if (existing != null) {
      if ('${existing['idempotency_key'] ?? ''}' != fields['idempotency_key']) {
        throw _EnvelopeRejection(
          409,
          'Nomor seq sudah dipakai amplop lain.',
          code: 'seq_conflict',
        );
      }
      return {
        'id': existing['id'],
        'relay_seq': existing['relay_seq'],
        'duplicate': true,
      };
    }
    final usedBytes = await _storeBytes(
      tx,
      device['owner_id'] as String,
      store,
    );
    final incomingBytes =
        '${fields['ciphertext']}'.length + '${fields['nonce']}'.length;
    if (usedBytes + incomingBytes > config.storageLimitBytes) {
      throw _EnvelopeRejection(
        413,
        'Penyimpanan relay toko ini penuh. Tunggu perangkat lain mengakui '
        'data lama sebelum mengirim data baru.',
        code: 'storage_full',
      );
    }
    final id = _id('env');
    await tx.execute(
      '''
INSERT INTO envelopes (id, owner_id, store_id, sender_device_id,
  recipient_device_id, seq, hlc_wall, hlc_counter, idempotency_key,
  ciphertext, nonce, signature, entity, action, entity_id, hints_signature,
  key_id, key_version)
VALUES (@id, @owner, @store, @sender, @recipient, @seq, @wall, @counter, @key,
  @ciphertext, @nonce, @signature, @entity, @action, @entityId, @hints,
  @keyId, @keyVersion)
ON CONFLICT DO NOTHING
''',
      {
        'id': id,
        'owner': device['owner_id'],
        'store': store,
        'sender': sender,
        'recipient': fields['recipient_device_id'],
        'seq': fields['seq'],
        'wall': fields['hlc_wall'],
        'counter': fields['hlc_counter'],
        'key': fields['idempotency_key'],
        'ciphertext': fields['ciphertext'],
        'nonce': fields['nonce'],
        'signature': signature,
        'entity': entity,
        'action': action,
        'entityId': entityId,
        'hints': hintsSignature,
        'keyId': keyId,
        'keyVersion': keyVersion,
      },
    );
    // Stream arsip: salinan amplop ciphertext disimpan permanen untuk ekspor
    // dan pemulihan, terpisah dari antrean relay yang dipangkas.
    await tx.execute(
      '''
INSERT INTO archive_envelopes (owner_id, store_id, sender_device_id, seq,
  idempotency_key, entity, action, entity_id, hlc_wall, hlc_counter,
  ciphertext, nonce, signature)
VALUES (@owner, @store, @sender, @seq, @key, @entity, @action, @entityId,
  @wall, @counter, @ciphertext, @nonce, @signature)
ON CONFLICT DO NOTHING
''',
      {
        'owner': device['owner_id'],
        'store': store,
        'sender': sender,
        'seq': fields['seq'],
        'key': fields['idempotency_key'],
        'entity': entity,
        'action': action,
        'entityId': entityId,
        'wall': fields['hlc_wall'],
        'counter': fields['hlc_counter'],
        'ciphertext': fields['ciphertext'],
        'nonce': fields['nonce'],
        'signature': signature,
      },
    );
    final saved = await tx.one(
      'SELECT id, relay_seq FROM envelopes '
      'WHERE idempotency_key = @key AND owner_id = @owner',
      {'key': fields['idempotency_key'], 'owner': device['owner_id']},
    );
    if (saved != null) return saved;
    final clash = await tx.one(
      'SELECT id FROM envelopes WHERE owner_id = @owner AND store_id = @store '
      'AND sender_device_id = @sender AND seq = @seq',
      {
        'owner': device['owner_id'],
        'store': store,
        'sender': sender,
        'seq': fields['seq'],
      },
    );
    if (clash != null) {
      throw _EnvelopeRejection(
        409,
        'Nomor seq sudah dipakai amplop lain.',
        code: 'seq_conflict',
      );
    }
    throw _EnvelopeRejection(
      409,
      'Amplop gagal disimpan; kirim ulang.',
      code: 'envelope_not_saved',
    );
  }

  void _guardOverload() {
    if (_activeRequests > 40 ||
        _writeQueue > 20 ||
        _lastLatencyMs > 1500) {
      final seconds = (_lastLatencyMs / 500).ceil().clamp(2, 30);
      throw _BusyRejection(seconds);
    }
  }

  Response _busy(_BusyRejection error) {
    return Response(
      429,
      body: jsonEncode({
        'detail': 'Relay sedang sibuk. Coba lagi sebentar.',
        'code': 'relay_sibuk',
        'retry_after': error.seconds,
      }),
      headers: {
        'content-type': 'application/json',
        'retry-after': '${error.seconds}',
      },
    );
  }

  Map<String, Object?> _batchLimits() {
    final count = (100 - _activeRequests * 5 - _writeQueue * 2).clamp(5, 100);
    final bytes = (4 * 1024 * 1024 -
            _writeQueue * 65536 -
            _lastLatencyMs * 512)
        .clamp(128 * 1024, 4 * 1024 * 1024);
    return {
      'max_batch': {'count': count, 'bytes': bytes},
      'retry_after': null,
    };
  }

  static const String _storeBytesSql = '''
SELECT COALESCE(SUM(octet_length(ciphertext) + octet_length(nonce)), 0) AS bytes
FROM envelopes WHERE owner_id = @owner AND store_id = @store
''';

  Future<int> _storeBytes(
    DatabaseSession tx,
    String ownerId,
    String store,
  ) async {
    final row = await tx.one(
      _storeBytesSql,
      {'owner': ownerId, 'store': store},
    );
    return (row?['bytes'] as num?)?.toInt() ?? 0;
  }

  Future<Map<String, Object?>> _storageStatus(
    String ownerId,
    String store,
  ) async {
    final row = await db.one(
      _storeBytesSql,
      {'owner': ownerId, 'store': store},
    );
    final used = (row?['bytes'] as num?)?.toInt() ?? 0;
    final limit = config.storageLimitBytes;
    return {
      'used_bytes': used,
      'limit_bytes': limit,
      'warning': limit > 0 && used >= limit * config.storageWarnRatio,
    };
  }

  /// Perangkat yang ikut menentukan batas pemangkasan: semua perangkat owner
  /// ditambah satu perangkat karyawan terbaru per akun. Perangkat karyawan
  /// lama yang tidak pernah ack tidak lagi menahan amplop selamanya.
  /// Perangkat yang tidak mengirim heartbeat dalam `deviceActiveDays` hari
  /// dianggap tidak aktif sehingga kantong amplopnya tidak menahan retensi.
  static const String _relevantDevicesCte = '''
relevant AS (
  SELECT d.id FROM devices d
  WHERE d.owner_id = @owner AND d.revoked_at IS NULL
    AND d.store_ids @> CAST(@stores AS jsonb)
    AND COALESCE(d.last_seen_at, d.created_at) >=
        now() - make_interval(days => @active_days)
    AND (
      d.kind = 'owner'
      OR (d.kind = 'employee' AND d.id = (
        SELECT d2.id FROM devices d2
        WHERE d2.owner_id = d.owner_id
          AND d2.employee_account_id = d.employee_account_id
          AND d2.revoked_at IS NULL
          AND d2.store_ids @> CAST(@stores AS jsonb)
        ORDER BY d2.created_at DESC LIMIT 1
      ))
    )
)
''';

  /// Hapus amplop yang sudah diakui SEMUA perangkat relevan pada toko.
  /// Perangkat yang dicabut tidak lagi masuk daftar ack.
  Future<void> _pruneAcknowledged(String ownerId, String store) async {
    if (store.isEmpty) return;
    final activeRow = await db.one(
      'WITH $_relevantDevicesCte SELECT COUNT(*) AS total FROM relevant',
      {
        'owner': ownerId,
        'stores': jsonEncode([store]),
        'active_days': config.deviceActiveDays,
      },
    );
    final active = (activeRow?['total'] as num?)?.toInt() ?? 0;
    if (active <= 0) return;
    final floorRow = await db.one(
      '''
WITH $_relevantDevicesCte
SELECT MIN(c.last_seq) AS seq, COUNT(*) AS total
FROM cursors c
JOIN relevant r ON r.id = c.device_id
WHERE c.owner_id = @owner AND c.store_id = @store
''',
      {
        'owner': ownerId,
        'store': store,
        'stores': jsonEncode([store]),
        'active_days': config.deviceActiveDays,
      },
    );
    final acked = (floorRow?['total'] as num?)?.toInt() ?? 0;
    final seq = (floorRow?['seq'] as num?)?.toInt() ?? 0;
    if (acked < active || seq <= 0) return;
    await db.execute(
      '''
DELETE FROM envelopes
WHERE owner_id = @owner AND store_id = @store AND relay_seq <= @seq
''',
      {'owner': ownerId, 'store': store, 'seq': seq},
    );
    await db.execute(
      '''
INSERT INTO retention (owner_id, store_id, pruned_through, updated_at)
VALUES (@owner, @store, @seq, now())
ON CONFLICT (owner_id, store_id) DO UPDATE SET
  pruned_through = GREATEST(retention.pruned_through, EXCLUDED.pruned_through),
  updated_at = now()
''',
      {'owner': ownerId, 'store': store, 'seq': seq},
    );
  }

  Future<Response> _feed(Request request) async {
    final rejected = _protocolRejection(request);
    if (rejected != null) return rejected;
    final device = await _deviceAuth(request);
    if (device == null) return _error(401, 'Token perangkat tidak valid.');
    final store = request.url.queryParameters['store_id'] ?? '';
    final since = int.tryParse(request.url.queryParameters['since_seq'] ?? '') ?? 0;
    final limit = (int.tryParse(request.url.queryParameters['limit'] ?? '') ?? 200)
        .clamp(1, 500);
    if (!stringList(device['store_ids']).contains(store)) {
      return _error(403, 'Perangkat tidak terdaftar pada toko $store.');
    }
    final snapshot = await db.one(
      'SELECT * FROM snapshots WHERE owner_id = @owner AND store_id = @store',
      {'owner': device['owner_id'], 'store': store},
    );
    final maxRow = await db.one(
      'SELECT COALESCE(MAX(relay_seq), 0) AS latest FROM envelopes WHERE owner_id = @owner AND store_id = @store',
      {'owner': device['owner_id'], 'store': store},
    );
    var latest = (maxRow?['latest'] as num?)?.toInt() ?? 0;
    final snapSeq = (snapshot?['store_seq'] as num?)?.toInt() ?? 0;
    if (snapSeq > latest) latest = snapSeq;
    final cursorRow = await db.one(
      'SELECT last_seq FROM cursors WHERE owner_id = @owner AND device_id = @device AND store_id = @store',
      {'owner': device['owner_id'], 'device': device['id'], 'store': store},
    );
    final cursor = (cursorRow?['last_seq'] as num?)?.toInt() ?? since;
    final firstRow = await db.one(
      'SELECT COALESCE(MIN(relay_seq), 0) AS first '
      'FROM envelopes WHERE owner_id = @owner AND store_id = @store',
      {'owner': device['owner_id'], 'store': store},
    );
    final logStart = (firstRow?['first'] as num?)?.toInt() ?? 0;
    final retentionRow = await db.one(
      'SELECT pruned_through FROM retention '
      'WHERE owner_id = @owner AND store_id = @store',
      {'owner': device['owner_id'], 'store': store},
    );
    final prunedThrough =
        (retentionRow?['pruned_through'] as num?)?.toInt() ?? 0;
    if (snapshot != null && cursor < snapSeq) {
      return _json(200, {
        'envelopes': [],
        'next_seq': cursor,
        'latest_seq': latest,
        'log_start_seq': logStart,
        'pruned_through': prunedThrough,
        'snapshot_required': true,
        'server_time': _serverTimeIso(),
        'license': _licenseState(device),
      });
    }
    final rows = await db.query(
      '''
SELECT * FROM envelopes
WHERE owner_id = @owner AND store_id = @store AND relay_seq > @since
  AND (recipient_device_id = '' OR recipient_device_id = @device)
ORDER BY relay_seq ASC LIMIT @limit
''',
      {
        'owner': device['owner_id'],
        'store': store,
        'since': since,
        'device': device['id'],
        'limit': limit,
      },
    );
    final envelopes = rows
        .map(
          (row) => {
            'v': 1,
            'id': row['id'],
            'store_id': row['store_id'],
            'sender_device_id': row['sender_device_id'],
            'recipient_device_id': row['recipient_device_id'],
            'seq': (row['seq'] as num?)?.toInt() ?? 0,
            'hlc_wall': (row['hlc_wall'] as num?)?.toInt() ?? 0,
            'hlc_counter': (row['hlc_counter'] as num?)?.toInt() ?? 0,
            'idempotency_key': row['idempotency_key'],
            'ciphertext': row['ciphertext'],
            'nonce': row['nonce'],
            'signature': row['signature'],
            'entity': row['entity'],
            'action': row['action'],
            'entity_id': row['entity_id'],
            'hints_signature': row['hints_signature'],
            'key_id': row['key_id'] ?? '',
            'key_version': (row['key_version'] as num?)?.toInt() ?? 1,
            'relay_seq': (row['relay_seq'] as num?)?.toInt() ?? 0,
          },
        )
        .toList();
    final next = envelopes.isEmpty
        ? (latest > since ? latest : since)
        : (envelopes.last['relay_seq'] as int);
    return _json(200, {
      'envelopes': envelopes,
      'next_seq': next,
      'latest_seq': latest,
      'log_start_seq': logStart,
      'pruned_through': prunedThrough,
      'snapshot_required': false,
      'server_time': _serverTimeIso(),
      'license': _licenseState(device),
    });
  }

  Future<Response> _ack(Request request) async {
    final rejected = _protocolRejection(request);
    if (rejected != null) return rejected;
    final device = await _deviceAuth(request);
    if (device == null) return _error(401, 'Token perangkat tidak valid.');
    final body = await _body(request);
    final store = '${body['store_id'] ?? ''}';
    if (!stringList(device['store_ids']).contains(store)) {
      return _error(403, 'Perangkat tidak terdaftar pada toko $store.');
    }
    final latestSeq = await _storeLatestSeq(device['owner_id'] as String, store);
    final lastSeq =
        ((body['last_seq'] as num?)?.toInt() ?? 0).clamp(0, latestSeq);
    await db.execute(
      '''
INSERT INTO cursors (owner_id, device_id, store_id, last_seq, updated_at)
VALUES (@owner, @device, @store, @seq, now())
ON CONFLICT (owner_id, device_id, store_id) DO UPDATE SET
  last_seq = GREATEST(cursors.last_seq, EXCLUDED.last_seq),
  updated_at = now()
''',
      {
        'owner': device['owner_id'],
        'device': device['id'],
        'store': store,
        'seq': lastSeq,
      },
    );
    return _json(200, {
      'ok': true,
      'cursor': lastSeq,
      'server_time': _serverTimeIso(),
      'license': _licenseState(device),
    });
  }

  Future<Response> _devices(Request request) async {
    final device = await _deviceAuth(request);
    if (device == null) return _error(401, 'Token perangkat tidak valid.');
    final query = request.url.queryParameters;
    final store = query['store_id'] ?? '';
    final limit = (int.tryParse(query['limit'] ?? '') ?? 100).clamp(1, 500);
    final offset = (int.tryParse(query['offset'] ?? '') ?? 0).clamp(0, 1 << 30);
    final rows = await db.query(
      '''
SELECT d.id, d.owner_id, d.nama, d.kind, d.public_key, d.encryption_key,
       d.store_ids, d.created_at, d.revoked_at, d.last_seen_at,
       d.employee_account_id,
       a.role_base, a.extra_permissions, a.permissions_explicit,
       a.aktif AS akun_aktif,
       (sk.device_id IS NOT NULL) AS has_key,
       COALESCE(sk.key_version, 0) AS key_version
FROM devices d
LEFT JOIN accounts a ON a.owner_id = d.owner_id
  AND a.sync_id = d.employee_account_id
LEFT JOIN store_keys sk ON sk.owner_id = d.owner_id
  AND sk.device_id = d.id AND sk.store_id = @store
WHERE d.owner_id = @owner ORDER BY d.created_at, d.id
LIMIT @limit OFFSET @offset
''',
      {
        'owner': device['owner_id'],
        'store': store,
        'limit': limit,
        'offset': offset,
      },
    );
    return _json(200, rows.map(_deviceJson).toList());
  }

  Map<String, Object?> _deviceJson(Map<String, Object?> row) => {
        'id': row['id'],
        'owner_id': row['owner_id'],
        'nama': row['nama'],
        'kind': row['kind'],
        'role_base': row['role_base'] ?? '',
        'extra_permissions': stringList(row['extra_permissions']),
        'permissions_explicit': row['permissions_explicit'] == true,
        'public_key': row['public_key'],
        'encryption_key': row['encryption_key'],
        'store_ids': stringList(row['store_ids']),
        'employee_account_id': row['employee_account_id'],
        // Perangkat pemilik tidak terikat akun karyawan dan selalu aktif.
        'akun_aktif': '${row['employee_account_id'] ?? ''}'.isEmpty
            ? true
            : row['akun_aktif'] == true,
        'created_at': _iso(row['created_at']),
        'last_seen_at': _iso(row['last_seen_at']),
        'revoked_at': _iso(row['revoked_at']),
        'has_key': row['has_key'] == true,
        'key_version': (row['key_version'] as num?)?.toInt() ?? 0,
      };

  Future<Response> _bootstrap(Request request) async {
    final rejected = _protocolRejection(request);
    if (rejected != null) return rejected;
    final device = await _deviceAuth(request);
    if (device == null) return _error(401, 'Token perangkat tidak valid.');
    final store = request.url.queryParameters['store_id'] ?? '';
    if (store.isEmpty ||
        !stringList(device['store_ids']).contains(store)) {
      return _error(403, 'Perangkat tidak terdaftar pada toko $store.');
    }
    final wrap = await db.one(
      'SELECT wrapped_key, signature, key_version FROM store_keys WHERE owner_id = @owner AND store_id = @store AND device_id = @device',
      {'owner': device['owner_id'], 'store': store, 'device': device['id']},
    );
    final exists = await db.one(
      'SELECT 1 AS ok FROM store_keys WHERE owner_id = @owner AND store_id = @store LIMIT 1',
      {'owner': device['owner_id'], 'store': store},
    );
    final snapshot = await db.one(
      'SELECT * FROM snapshots WHERE owner_id = @owner AND store_id = @store',
      {'owner': device['owner_id'], 'store': store},
    );
    final maxRow = await db.one(
      'SELECT COALESCE(MAX(relay_seq), 0) AS latest FROM envelopes WHERE owner_id = @owner AND store_id = @store',
      {'owner': device['owner_id'], 'store': store},
    );
    var latest = (maxRow?['latest'] as num?)?.toInt() ?? 0;
    final snapSeq = (snapshot?['store_seq'] as num?)?.toInt() ?? 0;
    if (snapSeq > latest) latest = snapSeq;
    final cursorRow = await db.one(
      'SELECT last_seq FROM cursors WHERE owner_id = @owner AND device_id = @device AND store_id = @store',
      {'owner': device['owner_id'], 'device': device['id'], 'store': store},
    );
    final cursor = (cursorRow?['last_seq'] as num?)?.toInt() ?? 0;
    final body = {
      'store_id': store,
      'store_key_exists': exists != null,
      'wrapped_key': wrap?['wrapped_key'] ?? '',
      'wrapped_key_signature': wrap?['signature'] ?? '',
      'key_version': (wrap?['key_version'] as num?)?.toInt() ?? 1,
      'latest_seq': latest,
      'cursor': cursor,
      'snapshot_required': snapshot != null && cursor < snapSeq,
      'snapshot': snapshot == null ? null : _snapshotJson(snapshot),
      'server_time': _serverTimeIso(),
      'license': _licenseState(device),
    };
    return _json(200, body);
  }

  Map<String, Object?> _snapshotJson(Map<String, Object?> row) => {
        'id': row['id'],
        'store_id': row['store_id'],
        'device_id': row['device_id'],
        'store_seq': (row['store_seq'] as num?)?.toInt() ?? 0,
        'ciphertext': row['ciphertext'],
        'nonce': row['nonce'],
        'signature': row['signature'],
        'checksum': row['checksum'],
        'hlc_wall': (row['hlc_wall'] as num?)?.toInt() ?? 0,
        'hlc_counter': (row['hlc_counter'] as num?)?.toInt() ?? 0,
        'schema_version': (row['schema_version'] as num?)?.toInt() ?? 0,
        'schema_contract_version':
            (row['schema_contract_version'] as num?)?.toInt() ?? 0,
        'app_version': '${row['app_version'] ?? ''}',
        'created_at': _iso(row['created_at']),
        'round_id': '${row['round_id'] ?? ''}',
        'complete': row['complete'] != false,
        'device_manifest': jsonList(row['device_manifest']),
      };

  Future<int> _storeLatestSeq(String owner, String store) async {
    final maxRow = await db.one(
      'SELECT COALESCE(MAX(relay_seq), 0) AS latest FROM envelopes '
      'WHERE owner_id = @owner AND store_id = @store',
      {'owner': owner, 'store': store},
    );
    var latest = (maxRow?['latest'] as num?)?.toInt() ?? 0;
    final snapshot = await db.one(
      'SELECT store_seq FROM snapshots WHERE owner_id = @owner AND store_id = @store',
      {'owner': owner, 'store': store},
    );
    final snapSeq = (snapshot?['store_seq'] as num?)?.toInt() ?? 0;
    if (snapSeq > latest) latest = snapSeq;
    return latest;
  }

  /// Perangkat yang wajib ikut dalam putaran: semua perangkat owner yang
  /// menulis, ditambah satu perangkat terbaru per akun karyawan. Perangkat
  /// ringkasan dan perangkat yang sudah dicabut tidak dihitung.
  Future<List<Map<String, Object?>>> _roundDevices(
    String owner,
    String store,
    Map<String, Object?> requester,
  ) async {
    final rows = await db.query(
      '''
SELECT id, nama, kind, employee_account_id, created_at
FROM devices
WHERE owner_id = @owner AND revoked_at IS NULL
  AND store_ids @> jsonb_build_array(CAST(@store AS text))
ORDER BY created_at DESC
''',
      {'owner': owner, 'store': store},
    );
    final ownerDevices = <Map<String, Object?>>[];
    final employeeDevices = <String, Map<String, Object?>>{};
    for (final row in rows) {
      final kind = '${row['kind']}';
      if (kind == 'viewer') continue;
      final entry = {
        'id': '${row['id']}',
        'nama': '${row['nama']}',
        'kind': kind,
      };
      if (kind == 'employee') {
        final account = '${row['employee_account_id'] ?? ''}';
        final key = account.isEmpty ? 'device:${row['id']}' : account;
        employeeDevices.putIfAbsent(key, () => entry);
      } else {
        ownerDevices.add(entry);
      }
    }
    final devices = [...ownerDevices, ...employeeDevices.values];
    if ('${requester['kind']}' != 'viewer' &&
        !devices.any((item) => item['id'] == requester['id'])) {
      devices.add({
        'id': '${requester['id']}',
        'nama': '${requester['nama']}',
        'kind': '${requester['kind']}',
      });
    }
    return devices;
  }

  Future<Map<String, Object?>> _roundPayload(Map<String, Object?> round) async {
    final owner = '${round['owner_id']}';
    final store = '${round['store_id']}';
    final ackRows = await db.query(
      'SELECT device_id, last_seq, pending_count, acked_at '
      'FROM sync_round_acks WHERE round_id = @id',
      {'id': round['id']},
    );
    final acks = ackRows
        .map(
          (row) => {
            'device_id': row['device_id'],
            'last_seq': row['last_seq'],
            'pending_count': row['pending_count'],
            'acked_at': _iso(row['acked_at']),
          },
        )
        .toList();
    final revokedRows = await db.query(
      'SELECT id FROM devices WHERE owner_id = @owner AND revoked_at IS NOT NULL',
      {'owner': owner},
    );
    final revoked = revokedRows.map((row) => '${row['id']}').toSet();
    final evaluation = evaluateSyncRound(
      latestSeq: (round['latest_seq'] as num?)?.toInt() ?? 0,
      currentLatestSeq: await _storeLatestSeq(owner, store),
      devices: jsonList(round['devices']),
      acks: acks,
      revokedDeviceIds: revoked,
    );
    return {
      'id': '${round['id']}',
      'store_id': store,
      'status': '${round['status']}',
      'created_at': _iso(round['created_at']),
      'completed_at': _iso(round['completed_at']),
      ...evaluation,
    };
  }

  Future<Response> _createSyncRound(Request request) async {
    final device = await _deviceAuth(request);
    if (device == null) return _error(401, 'Token perangkat tidak valid.');
    final body = await _body(request);
    final store = '${body['store_id'] ?? ''}';
    if (!stringList(device['store_ids']).contains(store)) {
      return _error(403, 'Perangkat tidak terdaftar pada toko $store.');
    }
    if ('${device['kind']}' != 'owner') {
      return _error(
        403,
        'Hanya perangkat owner yang dapat memeriksa kelengkapan cadangan.',
        code: 'owner_device_required',
      );
    }
    final owner = '${device['owner_id']}';
    final latest = await _storeLatestSeq(owner, store);
    final devices = await _roundDevices(owner, store, device);
    await db.execute(
      "UPDATE sync_rounds SET status = 'superseded' "
      "WHERE owner_id = @owner AND store_id = @store AND status = 'open'",
      {'owner': owner, 'store': store},
    );
    final id = _id('rnd');
    await db.execute(
      '''
INSERT INTO sync_rounds (id, owner_id, store_id, requested_by, latest_seq, devices)
VALUES (@id, @owner, @store, @device, @latest, CAST(@devices AS jsonb))
''',
      {
        'id': id,
        'owner': owner,
        'store': store,
        'device': device['id'],
        'latest': latest,
        'devices': jsonEncode(devices),
      },
    );
    final round = await db.one('SELECT * FROM sync_rounds WHERE id = @id', {
      'id': id,
    });
    if (round == null) return _error(500, 'Putaran sinkron gagal dibuat.');
    return _json(200, await _roundPayload(round));
  }

  Future<Response> _openSyncRound(Request request) async {
    final device = await _deviceAuth(request);
    if (device == null) return _error(401, 'Token perangkat tidak valid.');
    final store = request.url.queryParameters['store_id'] ?? '';
    if (!stringList(device['store_ids']).contains(store)) {
      return _error(403, 'Perangkat tidak terdaftar pada toko $store.');
    }
    final round = await db.one(
      '''
SELECT * FROM sync_rounds
WHERE owner_id = @owner AND store_id = @store AND status = 'open'
ORDER BY created_at DESC LIMIT 1
''',
      {'owner': device['owner_id'], 'store': store},
    );
    if (round == null) return _json(200, {'round': null});
    final listed = jsonList(round['devices']).any(
      (item) => '${item['id']}' == '${device['id']}',
    );
    if (!listed) return _json(200, {'round': null});
    return _json(200, {'round': await _roundPayload(round)});
  }

  Future<Response> _syncRound(Request request, String id) async {
    final device = await _deviceAuth(request);
    if (device == null) return _error(401, 'Token perangkat tidak valid.');
    final round = await db.one('SELECT * FROM sync_rounds WHERE id = @id', {
      'id': id,
    });
    if (round == null || round['owner_id'] != device['owner_id']) {
      return _error(404, 'Putaran sinkron tidak ditemukan.');
    }
    return _json(200, await _roundPayload(round));
  }

  Future<Response> _ackSyncRound(Request request, String id) async {
    final device = await _deviceAuth(request);
    if (device == null) return _error(401, 'Token perangkat tidak valid.');
    final body = await _body(request);
    final store = '${body['store_id'] ?? ''}';
    if (!stringList(device['store_ids']).contains(store)) {
      return _error(403, 'Perangkat tidak terdaftar pada toko $store.');
    }
    final round = await db.one('SELECT * FROM sync_rounds WHERE id = @id', {
      'id': id,
    });
    if (round == null ||
        round['owner_id'] != device['owner_id'] ||
        '${round['store_id']}' != store) {
      return _error(404, 'Putaran sinkron tidak ditemukan.');
    }
    final listed = jsonList(round['devices']).any(
      (item) => '${item['id']}' == '${device['id']}',
    );
    if (!listed) {
      return _error(403, 'Perangkat ini tidak termasuk dalam putaran sinkron.');
    }
    final roundLatest = (round['latest_seq'] as num?)?.toInt() ?? 0;
    final lastSeq =
        ((body['last_seq'] as num?)?.toInt() ?? 0).clamp(0, roundLatest);
    final pending = ((body['pending_count'] as num?)?.toInt() ?? 0)
        .clamp(0, 1000000);
    await db.execute(
      '''
INSERT INTO sync_round_acks (round_id, device_id, last_seq, pending_count)
VALUES (@round, @device, @seq, @pending)
ON CONFLICT (round_id, device_id) DO UPDATE SET
  last_seq = GREATEST(sync_round_acks.last_seq, EXCLUDED.last_seq),
  pending_count = EXCLUDED.pending_count,
  acked_at = now()
''',
      {
        'round': id,
        'device': device['id'],
        'seq': lastSeq,
        'pending': pending,
      },
    );
    var payload = await _roundPayload(round);
    if (payload['complete'] == true && '${round['status']}' != 'complete') {
      await db.execute(
        "UPDATE sync_rounds SET status = 'complete', "
        'completed_at = COALESCE(completed_at, now()) WHERE id = @id',
        {'id': id},
      );
      final refreshed = await db.one(
        'SELECT * FROM sync_rounds WHERE id = @id',
        {'id': id},
      );
      if (refreshed != null) payload = await _roundPayload(refreshed);
    }
    return _json(200, payload);
  }

  Future<Response> _createSnapshot(Request request) async {
    final rejected = _protocolRejection(request);
    if (rejected != null) return rejected;
    final device = await _deviceAuth(request);
    if (device == null) return _error(401, 'Token perangkat tidak valid.');
    if (!_licenseActive(device)) return _licenseExpired(device);
    // Jenis perangkat dicek sebelum body dibaca: body snapshot bisa ratusan
    // MB, dan perangkat karyawan tidak boleh membuat server membacanya.
    if ('${device['kind']}' != 'owner') {
      return _error(
        403,
        'Hanya perangkat owner yang dapat mengunggah cadangan toko.',
        code: 'owner_device_required',
      );
    }
    final body = await _body(
      request,
      maxBytes: config.storageLimitBytes + _bodyOverheadBytes,
    );
    final store = '${body['store_id'] ?? ''}';
    if (!stringList(device['store_ids']).contains(store)) {
      return _error(403, 'Perangkat tidak terdaftar pada toko $store.');
    }
    final roundId = '${body['round_id'] ?? ''}';
    final round = roundId.isEmpty
        ? null
        : await db.one('SELECT * FROM sync_rounds WHERE id = @id', {
            'id': roundId,
          });
    if (round == null ||
        round['owner_id'] != device['owner_id'] ||
        '${round['store_id']}' != store) {
      return _error(
        409,
        'Periksa kelengkapan perangkat sebelum mengunggah cadangan.',
        code: 'sync_round_required',
      );
    }
    final roundStatus = await _roundPayload(round);
    if (roundStatus['complete'] != true) {
      return _json(409, {
        'detail': 'Cadangan belum lengkap: masih ada perangkat yang belum '
            'sinkron atau ada data baru sejak pemeriksaan.',
        'code': 'incomplete_store',
        'round': roundStatus,
      });
    }
    final seq = (body['store_seq'] as num?)?.toInt() ?? 0;
    if (seq != ((roundStatus['latest_seq'] as num?)?.toInt() ?? 0)) {
      return _error(
        409,
        'Urutan cadangan tidak cocok dengan putaran sinkron.',
        code: 'stale_round',
      );
    }
    final checksum = '${body['checksum'] ?? ''}';
    final signature = '${body['signature'] ?? ''}';
    final wall = (body['hlc_wall'] as num?)?.toInt() ?? 0;
    final counter = (body['hlc_counter'] as num?)?.toInt() ?? 0;
    final schemaVersion = (body['schema_version'] as num?)?.toInt() ?? 0;
    final schemaContract =
        (body['schema_contract_version'] as num?)?.toInt() ?? 0;
    final appVersion = '${body['app_version'] ?? ''}'.trim();
    if (checksum.isEmpty ||
        signature.isEmpty ||
        '${body['ciphertext'] ?? ''}'.isEmpty ||
        '${body['nonce'] ?? ''}'.isEmpty) {
      return _error(400, 'Isi snapshot tidak lengkap.');
    }
    final valid = await license.verifyPayload(
      publicKey: '${device['public_key']}',
      payload: canonicalJson({
        'store_id': store,
        'device_id': '${device['id']}',
        'checksum': checksum,
        'store_seq': seq,
        'hlc_wall': wall,
        'hlc_counter': counter,
        if (schemaVersion > 0) 'schema_version': schemaVersion,
        if (schemaContract > 0)
          'schema_contract_version': schemaContract,
        if (appVersion.isNotEmpty) 'app_version': appVersion,
      }),
      signature: signature,
    );
    if (!valid) {
      return _error(400, 'Tanda tangan snapshot tidak valid.');
    }
    final id = _id('snap');
    await db.execute(
      '''
INSERT INTO snapshots (owner_id, store_id, id, device_id, store_seq, ciphertext,
  nonce, signature, checksum, hlc_wall, hlc_counter, round_id, complete,
  device_manifest, schema_version, schema_contract_version, app_version)
VALUES (@owner, @store, @id, @device, @seq, @ciphertext, @nonce, @signature,
  @checksum, @wall, @counter, @round, true, CAST(@manifest AS jsonb),
  @schema_version, @schema_contract_version, @app_version)
ON CONFLICT (owner_id, store_id) DO UPDATE SET
  id = EXCLUDED.id, device_id = EXCLUDED.device_id, store_seq = EXCLUDED.store_seq,
  ciphertext = EXCLUDED.ciphertext, nonce = EXCLUDED.nonce,
  signature = EXCLUDED.signature, checksum = EXCLUDED.checksum,
  hlc_wall = EXCLUDED.hlc_wall, hlc_counter = EXCLUDED.hlc_counter,
  round_id = EXCLUDED.round_id, complete = EXCLUDED.complete,
  device_manifest = EXCLUDED.device_manifest,
  schema_version = EXCLUDED.schema_version,
  schema_contract_version = EXCLUDED.schema_contract_version,
  app_version = EXCLUDED.app_version,
  created_at = now()
''',
      {
        'owner': device['owner_id'],
        'store': store,
        'id': id,
        'device': device['id'],
        'seq': seq,
        'ciphertext': '${body['ciphertext'] ?? ''}',
        'nonce': '${body['nonce'] ?? ''}',
        'signature': signature,
        'checksum': checksum,
        'wall': wall,
        'counter': counter,
        'round': roundId,
        'manifest': jsonEncode(roundStatus['devices'] ?? const []),
        'schema_version': schemaVersion,
        'schema_contract_version': schemaContract,
        'app_version': appVersion,
      },
    );
    return _json(200, {
      'id': id,
      'store_id': store,
      'device_id': device['id'],
      'store_seq': seq,
      'checksum': checksum,
      'round_id': roundId,
      'complete': true,
      'created_at': DateTime.now().toUtc().toIso8601String(),
    });
  }

  Future<Response> _archivePutDocument(Request request) async {
    final rejected = _protocolRejection(request);
    if (rejected != null) return rejected;
    final device = await _deviceAuth(request);
    if (device == null) return _error(401, 'Token perangkat tidak valid.');
    if (!_licenseActive(device)) return _licenseExpired(device);
    final body = await _body(request);
    final store = '${body['store_id'] ?? ''}';
    if (!stringList(device['store_ids']).contains(store)) {
      return _error(403, 'Perangkat tidak terdaftar pada toko $store.');
    }
    final docType = '${body['doc_type'] ?? ''}'.trim();
    final docId = '${body['doc_id'] ?? ''}'.trim();
    final contentHash = '${body['content_hash'] ?? ''}'.trim();
    final ciphertext = '${body['ciphertext'] ?? ''}';
    final nonce = '${body['nonce'] ?? ''}';
    final validId = RegExp(r'^[A-Za-z0-9._:-]{1,120}$');
    if (!validId.hasMatch(docType) ||
        !validId.hasMatch(docId) ||
        contentHash.isEmpty ||
        ciphertext.isEmpty ||
        nonce.isEmpty) {
      return _error(400, 'Bundel arsip tidak lengkap.', code: 'invalid_body');
    }
    final existing = await db.one(
      '''
SELECT object_id, content_hash, schema_version, key_version, received_at
FROM archive_documents
WHERE owner_id = @owner AND store_id = @store AND doc_type = @type
  AND doc_id = @doc AND content_hash = @hash
''',
      {
        'owner': device['owner_id'],
        'store': store,
        'type': docType,
        'doc': docId,
        'hash': contentHash,
      },
    );
    if (existing != null) {
      return _json(
        200,
        await _archiveReceipt(
          device: device,
          store: store,
          docType: docType,
          docId: docId,
          contentHash: contentHash,
          objectId: '${existing['object_id']}',
          schemaVersion: (existing['schema_version'] as num?)?.toInt() ?? 0,
          keyVersion: (existing['key_version'] as num?)?.toInt() ?? 1,
          archivedAt: _iso(existing['received_at']) ??
              DateTime.now().toUtc().toIso8601String(),
        ),
      );
    }
    final usedRow = await db.one(
      'SELECT COALESCE(SUM(length(ciphertext)), 0) AS total '
      'FROM archive_documents WHERE owner_id = @owner',
      {'owner': device['owner_id']},
    );
    final used = (usedRow?['total'] as num?)?.toInt() ?? 0;
    if (used + ciphertext.length > config.archiveLimitBytes) {
      return _error(
        413,
        'Penyimpanan arsip owner ini penuh. Ekspor lalu rapikan arsip lama '
        'tidak dapat dihapus; hubungi admin penyimpanan.',
        code: 'archive_full',
      );
    }
    final objectId = _id('arc');
    final schemaVersion = (body['schema_version'] as num?)?.toInt() ?? 0;
    final keyId = '${body['key_id'] ?? ''}';
    final keyVersion = (body['key_version'] as num?)?.toInt() ?? 1;
    final indexes = body['indexes'];
    await db.tx((tx) async {
      await tx.execute(
        '''
INSERT INTO archive_documents (owner_id, store_id, doc_type, doc_id,
  no_nota, tanggal, schema_version, key_id, key_version, content_hash,
  ciphertext, nonce, object_id, created_at)
VALUES (@owner, @store, @type, @doc, @nota, @tanggal, @schema, @key, @version,
  @hash, @ciphertext, @nonce, @object, @created)
ON CONFLICT DO NOTHING
''',
        {
          'owner': device['owner_id'],
          'store': store,
          'type': docType,
          'doc': docId,
          'nota': '${body['no_nota'] ?? ''}',
          'tanggal': '${body['tanggal'] ?? ''}',
          'schema': schemaVersion,
          'key': keyId,
          'version': keyVersion,
          'hash': contentHash,
          'ciphertext': ciphertext,
          'nonce': nonce,
          'object': objectId,
          'created': DateTime.now().toUtc().toIso8601String(),
        },
      );
      if (indexes is List) {
        for (final entry in indexes.whereType<Map>()) {
          final token = '${entry['token'] ?? ''}'.trim();
          if (token.isEmpty) continue;
          await tx.execute(
            '''
INSERT INTO archive_index_tokens (owner_id, store_id, doc_type, doc_id,
  content_hash, token, kind)
VALUES (@owner, @store, @type, @doc, @hash, @token, @kind)
ON CONFLICT DO NOTHING
''',
            {
              'owner': device['owner_id'],
              'store': store,
              'type': docType,
              'doc': docId,
              'hash': contentHash,
              'token': token,
              'kind': '${entry['kind'] ?? ''}',
            },
          );
        }
      }
    });
    return _json(
      200,
      await _archiveReceipt(
        device: device,
        store: store,
        docType: docType,
        docId: docId,
        contentHash: contentHash,
        objectId: objectId,
        schemaVersion: schemaVersion,
        keyVersion: keyVersion,
        archivedAt: DateTime.now().toUtc().toIso8601String(),
      ),
    );
  }

  Future<Map<String, Object?>> _archiveReceipt({
    required Map<String, Object?> device,
    required String store,
    required String docType,
    required String docId,
    required String contentHash,
    required String objectId,
    required int schemaVersion,
    required int keyVersion,
    required String archivedAt,
  }) async {
    final payload = {
      'v': 1,
      'owner_id': '${device['owner_id']}',
      'store_id': store,
      'doc_type': docType,
      'doc_id': docId,
      'content_hash': contentHash,
      'object_id': objectId,
      'schema_version': schemaVersion,
      'key_version': keyVersion,
      'archived_at': archivedAt,
    };
    final signed = await license.signSummary(payload);
    return {
      'receipt': signed['payload'],
      'signature': signed['signature'],
      'public_key': signed['public_key'],
    };
  }

  Future<Response> _archiveGetDocument(Request request) async {
    final rejected = _protocolRejection(request);
    if (rejected != null) return rejected;
    final device = await _deviceAuth(request);
    if (device == null) return _error(401, 'Token perangkat tidak valid.');
    final query = request.url.queryParameters;
    final store = query['store_id'] ?? '';
    if (!stringList(device['store_ids']).contains(store)) {
      return _error(403, 'Perangkat tidak terdaftar pada toko $store.');
    }
    final docType = query['doc_type'] ?? '';
    final docId = query['doc_id'] ?? '';
    final hash = query['content_hash'] ?? '';
    final row = await db.one(
      '''
SELECT * FROM archive_documents
WHERE owner_id = @owner AND store_id = @store AND doc_type = @type
  AND doc_id = @doc AND (@hash = '' OR content_hash = @hash)
ORDER BY received_at DESC LIMIT 1
''',
      {
        'owner': device['owner_id'],
        'store': store,
        'type': docType,
        'doc': docId,
        'hash': hash,
      },
    );
    if (row == null) return _error(404, 'Dokumen arsip tidak ditemukan.');
    return _json(200, {
      'doc_id': row['doc_id'],
      'doc_type': row['doc_type'],
      'no_nota': row['no_nota'],
      'tanggal': row['tanggal'],
      'schema_version': row['schema_version'],
      'key_id': row['key_id'],
      'key_version': (row['key_version'] as num?)?.toInt() ?? 1,
      'content_hash': row['content_hash'],
      'ciphertext': row['ciphertext'],
      'nonce': row['nonce'],
      'archived_at': _iso(row['received_at']),
    });
  }

  Future<Response> _archiveSearch(Request request) async {
    final rejected = _protocolRejection(request);
    if (rejected != null) return rejected;
    final device = await _deviceAuth(request);
    if (device == null) return _error(401, 'Token perangkat tidak valid.');
    final query = request.url.queryParameters;
    final store = query['store_id'] ?? '';
    if (!stringList(device['store_ids']).contains(store)) {
      return _error(403, 'Perangkat tidak terdaftar pada toko $store.');
    }
    final token = (query['token'] ?? '').trim();
    var dari = (query['dari'] ?? '').trim();
    var sampai = (query['sampai'] ?? '').trim();
    if (token.isEmpty && dari.isEmpty && sampai.isEmpty) {
      return _error(
        400,
        'Pencarian arsip butuh token atau rentang tanggal.',
      );
    }
    if (dari.length == 10) dari = '${dari}T00:00:00.000Z';
    if (sampai.length == 10) sampai = '${sampai}T23:59:59.999Z';
    final limit = (int.tryParse(query['limit'] ?? '') ?? 50).clamp(1, 200);
    final offset = (int.tryParse(query['offset'] ?? '') ?? 0).clamp(0, 1 << 30);
    const columns = '''
SELECT DISTINCT d.doc_id, d.doc_type, d.no_nota, d.tanggal,
  d.schema_version, d.content_hash, d.received_at
''';
    final rows = token.isEmpty
        ? await db.query(
            '$columns FROM archive_documents d '
            'WHERE d.owner_id = @owner AND d.store_id = @store '
            "AND (@dari = '' OR d.tanggal >= @dari) "
            "AND (@sampai = '' OR d.tanggal <= @sampai) "
            'ORDER BY d.tanggal DESC, d.received_at DESC '
            'LIMIT @limit OFFSET @offset',
            {
              'owner': device['owner_id'],
              'store': store,
              'dari': dari,
              'sampai': sampai,
              'limit': limit,
              'offset': offset,
            },
          )
        : await db.query(
            '$columns FROM archive_index_tokens t '
            'JOIN archive_documents d '
            '  ON d.owner_id = t.owner_id AND d.store_id = t.store_id '
            ' AND d.doc_type = t.doc_type AND d.doc_id = t.doc_id '
            ' AND d.content_hash = t.content_hash '
            'WHERE t.owner_id = @owner AND t.store_id = @store '
            '  AND t.token = @token '
            "  AND (@dari = '' OR d.tanggal >= @dari) "
            "  AND (@sampai = '' OR d.tanggal <= @sampai) "
            'ORDER BY d.tanggal DESC, d.received_at DESC '
            'LIMIT @limit OFFSET @offset',
            {
              'owner': device['owner_id'],
              'store': store,
              'token': token,
              'dari': dari,
              'sampai': sampai,
              'limit': limit,
              'offset': offset,
            },
          );
    return _json(200, {
      'documents': [
        for (final row in rows)
          {
            'doc_id': row['doc_id'],
            'doc_type': row['doc_type'],
            'no_nota': row['no_nota'],
            'tanggal': row['tanggal'],
            'schema_version': row['schema_version'],
            'content_hash': row['content_hash'],
            'archived_at': _iso(row['received_at']),
          },
      ],
      'next_offset': offset + rows.length,
      'has_more': rows.length >= limit,
    });
  }

  Future<Response> _archiveExport(Request request) async {
    final rejected = _protocolRejection(request);
    if (rejected != null) return rejected;
    final device = await _deviceAuth(request);
    if (device == null) return _error(401, 'Token perangkat tidak valid.');
    final query = request.url.queryParameters;
    final store = query['store_id'] ?? '';
    if (!stringList(device['store_ids']).contains(store)) {
      return _error(403, 'Perangkat tidak terdaftar pada toko $store.');
    }
    final since = query['since'] ?? '';
    if (since.isNotEmpty && DateTime.tryParse(since) == null) {
      return _error(400, 'Parameter since harus tanggal ISO-8601.');
    }
    final limit = (int.tryParse(query['limit'] ?? '') ?? 100).clamp(1, 500);
    final offset = (int.tryParse(query['offset'] ?? '') ?? 0).clamp(0, 1 << 30);
    final rows = await db.query(
      '''
SELECT doc_id, doc_type, no_nota, tanggal, schema_version, key_id,
  key_version, content_hash, ciphertext, nonce, received_at
FROM archive_documents
WHERE owner_id = @owner AND store_id = @store
  AND (@since = '' OR received_at >= CAST(@since AS TIMESTAMPTZ))
ORDER BY received_at, doc_id LIMIT @limit OFFSET @offset
''',
      {
        'owner': device['owner_id'],
        'store': store,
        'since': since,
        'limit': limit,
        'offset': offset,
      },
    );
    return _json(200, {
      'documents': [
        for (final row in rows)
          {
            'doc_id': row['doc_id'],
            'doc_type': row['doc_type'],
            'no_nota': row['no_nota'],
            'tanggal': row['tanggal'],
            'schema_version': row['schema_version'],
            'key_id': row['key_id'],
            'key_version': (row['key_version'] as num?)?.toInt() ?? 1,
            'content_hash': row['content_hash'],
            'ciphertext': row['ciphertext'],
            'nonce': row['nonce'],
            'archived_at': _iso(row['received_at']),
          },
      ],
      'next_offset': offset + rows.length,
      'has_more': rows.length >= limit,
    });
  }

  /// Toko dianggap sah bila terdaftar pada kunci toko owner. Owner baru yang
  /// belum pernah mengunggah kunci hanya boleh memakai toko bawaan `utama`.
  Future<bool> _ownerStoreAllowed(String ownerId, String storeId) async {
    if (!RegExp(r'^[A-Za-z0-9._:-]{1,64}$').hasMatch(storeId)) return false;
    final any = await db.one(
      'SELECT 1 AS ok FROM store_keys WHERE owner_id = @owner LIMIT 1',
      {'owner': ownerId},
    );
    if (any == null) return storeId == 'utama';
    final match = await db.one(
      'SELECT 1 AS ok FROM store_keys WHERE owner_id = @owner AND store_id = @store LIMIT 1',
      {'owner': ownerId, 'store': storeId},
    );
    return match != null;
  }

  Future<Response> _claimInvite(Request request) async {
    if (!_inviteRateLimit.allow(_clientIp(request))) {
      return _error(
        429,
        'Terlalu banyak percobaan klaim undangan. Coba lagi beberapa menit lagi.',
        code: 'rate_limited',
      );
    }
    final body = await _body(request);
    final publicKey = '${body['public_key'] ?? ''}'.trim();
    final encryptionKey = '${body['encryption_key'] ?? ''}'.trim();
    if (publicKey.isEmpty || encryptionKey.isEmpty) {
      return _error(400, 'Kunci perangkat wajib dikirim.');
    }
    final code = '${body['code'] ?? ''}'.trim().toUpperCase();
    final invite = await db.one(
      'SELECT * FROM invites WHERE code = @code',
      {'code': code},
    );
    if (invite == null) return _error(404, 'Kode undangan tidak ditemukan.');
    final expires = invite['expires_at'];
    if (invite['claimed_at'] != null) {
      return _error(409, 'Kode undangan sudah dipakai.');
    }
    if (expires is DateTime && expires.isBefore(DateTime.now())) {
      return _error(410, 'Kode undangan sudah kedaluwarsa.');
    }
    final ownerId = invite['owner_id'] as String;
    final owner = await _owner(ownerId);
    if (owner == null) return _error(404, 'Owner tidak ditemukan.');
    final account = await db.one(
      'SELECT * FROM accounts WHERE owner_id = @owner AND sync_id = @sync',
      {'owner': ownerId, 'sync': invite['account_sync_id']},
    );
    if (account == null) return _error(404, 'Akun undangan tidak ditemukan.');
    if (account['aktif'] != true) {
      return _error(
        403,
        'Akun undangan tidak aktif.',
        code: 'account_inactive',
      );
    }
    final storeId = '${invite['store_id'] ?? ''}';
    if (!await _ownerStoreAllowed(ownerId, storeId)) {
      return _error(
        400,
        'Toko undangan tidak terdaftar pada owner.',
        code: 'store_invalid',
      );
    }
    final accountStores = stringList(account['store_ids']);
    if (accountStores.isNotEmpty && !accountStores.contains(storeId)) {
      return _error(
        403,
        'Akun tidak berhak pada toko undangan.',
        code: 'store_denied',
      );
    }
    final deviceId = _id('dev');
    final token = _token();
    // Kode ditandai terpakai lebih dulu dengan syarat belum pernah diklaim.
    // Dua klaim bersamaan: hanya satu yang mengubah baris, yang lain ditolak.
    final claimed = await db.tx((tx) async {
      final updated = await tx.execute(
        'UPDATE invites SET claimed_at = now(), claimed_device_id = @device '
        'WHERE code = @code AND claimed_at IS NULL',
        {'device': deviceId, 'code': code},
      );
      if (updated != 1) return false;
      await tx.execute(
        '''
INSERT INTO devices (id, owner_id, nama, kind, employee_account_id, public_key,
  encryption_key, owner_public_key, store_ids, token_hash)
VALUES (@id, @owner, @nama, 'employee', @account, @public, @encrypt,
  @ownerPublic, CAST(@stores AS jsonb), @hash)
''',
        {
          'id': deviceId,
          'owner': ownerId,
          'nama': '${body['nama'] ?? 'Perangkat karyawan'}',
          'account': account['sync_id'],
          'public': publicKey,
          'encrypt': encryptionKey,
          'ownerPublic': owner['owner_public_key'],
          'stores': jsonEncode([storeId]),
          'hash': _hash(token),
        },
      );
      return true;
    });
    if (!claimed) return _error(409, 'Kode undangan sudah dipakai.');
    await _logDeviceEvent(
      ownerId,
      deviceId,
      action: 'invite_claim',
      detail: {
        'store_id': storeId,
        'account_sync_id': '${account['sync_id']}',
      },
    );
    return _json(200, {
      'device': {
        'id': deviceId,
        'owner_id': ownerId,
        'nama': body['nama'] ?? 'Perangkat karyawan',
        'kind': 'employee',
        'store_ids': [storeId],
      },
      'token': token,
      'store_id': storeId,
      'account': _accountJson(account, secrets: true),
      'permission': _permissionJson(account),
      'owner_public_key': owner['owner_public_key'],
      'license_token': await _licenseFor(owner),
      'license': _licenseState(owner),
      'server_time': _serverTimeIso(),
    });
  }

  /// Data akun untuk perangkat yang berhak. Hash password hanya dikirim ke
  /// pemanggil yang membutuhkannya untuk login offline (klaim undangan).
  Map<String, Object?> _accountJson(
    Map<String, Object?> row, {
    bool secrets = false,
  }) {
    final json = <String, Object?>{
      'owner_id': row['owner_id'],
      'sync_id': row['sync_id'],
      'username': row['username'],
      'nama': row['nama'],
      'role_base': row['role_base'],
      'extra_permissions': stringList(row['extra_permissions']),
      'permission_grants': stringList(row['permission_grants']),
      'store_ids': stringList(row['store_ids']),
      'has_password': '${row['password_hash'] ?? ''}'.isNotEmpty,
      'must_change_password': row['must_change_password'] == true ? 1 : 0,
      'aktif': row['aktif'] == true ? 1 : 0,
      'permission_version': (row['permission_version'] as num?)?.toInt() ?? 1,
      'permissions_explicit': row['permissions_explicit'] == true,
    };
    if (secrets) {
      json['password_hash'] = row['password_hash'];
      json['password_salt'] = row['password_salt'];
      json['password_iterations'] =
          (row['password_iterations'] as num?)?.toInt() ?? 600000;
    }
    return json;
  }

  Map<String, Object?> _permissionJson(Map<String, Object?> row) => {
        'payload': jsonMap(row['permission_payload']) ?? const {},
        'signature': row['permission_signature'] ?? '',
        'signer_public_key': row['permission_signer_public_key'] ?? '',
      };

  String _pad64(String value) =>
      value + '=' * ((4 - value.length % 4) % 4);

  Future<String> _derivePassword(
    String password,
    String salt,
    int iterations,
  ) async {
    final key = await Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: iterations <= 0 ? 600000 : iterations,
      bits: 256,
    ).deriveKey(
      secretKey: SecretKey(utf8.encode(password)),
      nonce: base64Url.decode(_pad64(salt)),
    );
    return base64Url.encode(await key.extractBytes());
  }

  Future<bool> _verifyPassword(
    String password,
    Map<String, Object?> account,
  ) async {
    final hash = account['password_hash'] as String? ?? '';
    final salt = account['password_salt'] as String? ?? '';
    if (hash.isEmpty || salt.isEmpty || password.isEmpty) return false;
    try {
      final derived = await _derivePassword(
        password,
        salt,
        (account['password_iterations'] as num?)?.toInt() ?? 600000,
      );
      return _constantTimeEquals(
        derived.replaceAll('=', ''),
        hash.replaceAll('=', ''),
      );
    } catch (_) {
      return false;
    }
  }

  Map<String, Object?> _publicAccountJson(Map<String, Object?> row) => {
        'owner_id': row['owner_id'],
        'sync_id': row['sync_id'],
        'username': row['username'],
        'nama': row['nama'],
        'role_base': row['role_base'],
        'extra_permissions': stringList(row['extra_permissions']),
        'store_ids': stringList(row['store_ids']),
        'aktif': row['aktif'] == true,
        'must_change_password': row['must_change_password'] == true,
        'permission_version':
            (row['permission_version'] as num?)?.toInt() ?? 1,
      };

  Future<List<Map<String, Object?>>> _ownerStores(String ownerId) async {
    final rows = await db.query(
      'SELECT DISTINCT store_id FROM store_keys WHERE owner_id = @owner ORDER BY store_id',
      {'owner': ownerId},
    );
    final ids = rows
        .map((row) => '${row['store_id'] ?? ''}')
        .where((value) => value.isNotEmpty)
        .toList();
    if (ids.isEmpty) ids.add('utama');
    return ids
        .map(
          (id) => {
            'store_id': id,
            'nama': id == 'utama' ? 'Toko Utama' : id,
          },
        )
        .toList();
  }

  Future<Response> _employeeLogin(Request request) async {
    if (!_employeeRateLimit.allow(_clientIp(request))) {
      return _error(
        429,
        'Terlalu banyak percobaan masuk. Coba lagi beberapa menit lagi.',
        code: 'rate_limited',
      );
    }
    final body = await _body(request);
    final ownerId = '${body['owner_id'] ?? ''}'.trim();
    final username = '${body['username'] ?? ''}'.trim().toLowerCase();
    final password = '${body['password'] ?? ''}';
    final device = jsonMap(body['device']);
    if (ownerId.isEmpty || username.isEmpty || password.isEmpty) {
      return _error(
        400,
        'ID owner, nama pengguna, dan password wajib diisi.',
        code: 'missing_fields',
      );
    }
    final owner = await _owner(ownerId);
    final account = owner == null
        ? null
        : await db.one(
            'SELECT * FROM accounts WHERE owner_id = @owner AND username = @username',
            {'owner': ownerId, 'username': username},
          );
    // Akun yang tidak ada tetap menjalankan PBKDF2 dengan beban yang sama,
    // supaya lama respons tidak membocorkan pasangan owner/username yang sah.
    final passwordOk = account == null
        ? await _verifyPassword(password, const {
            'password_hash': 'x',
            'password_salt': 'AAAAAAAAAAAAAAAAAAAAAA',
            'password_iterations': 600000,
          }) &&
            false
        : await _verifyPassword(password, account);
    if (owner == null ||
        account == null ||
        account['aktif'] != true ||
        !passwordOk) {
      return _error(
        401,
        'ID owner, nama pengguna, atau password salah.',
        code: 'invalid_credentials',
      );
    }

    final accountSyncId = '${account['sync_id']}';
    var storeIds = stringList(account['store_ids']);
    if (storeIds.isEmpty) storeIds = const ['utama'];
    final requestedStore = '${body['store_id'] ?? ''}'.trim();
    if (requestedStore.isNotEmpty && storeIds.contains(requestedStore)) {
      storeIds = [requestedStore];
    }

    String? token;
    String? deviceId;
    if (device != null && '${device['public_key'] ?? ''}'.isNotEmpty) {
      final publicKey = '${device['public_key']}';
      final existing = await db.one(
        '''
SELECT id FROM devices
WHERE owner_id = @owner AND employee_account_id = @account
  AND public_key = @key AND revoked_at IS NULL
ORDER BY created_at DESC LIMIT 1
''',
        {'owner': ownerId, 'account': accountSyncId, 'key': publicKey},
      );
      token = _token();
      if (existing != null) {
        // Login ulang dari perangkat yang sama tidak membuat baris baru.
        deviceId = existing['id'] as String;
        await db.execute(
          '''
UPDATE devices SET nama = @nama, encryption_key = @encrypt,
  store_ids = CAST(@stores AS jsonb), token_hash = @hash,
  owner_public_key = COALESCE(NULLIF(@ownerPublic, ''), owner_public_key),
  last_seen_at = now()
WHERE id = @id
''',
          {
            'id': deviceId,
            'nama': '${device['nama'] ?? 'Perangkat karyawan'}',
            'encrypt': '${device['encryption_key'] ?? ''}',
            'ownerPublic': owner['owner_public_key'] ?? '',
            'stores': jsonEncode(storeIds),
            'hash': _hash(token),
          },
        );
      } else {
        deviceId = _id('dev');
        await db.execute(
          '''
INSERT INTO devices (id, owner_id, nama, kind, employee_account_id, public_key,
  encryption_key, owner_public_key, store_ids, token_hash)
VALUES (@id, @owner, @nama, 'employee', @account, @public, @encrypt,
  @ownerPublic, CAST(@stores AS jsonb), @hash)
''',
          {
            'id': deviceId,
            'owner': ownerId,
            'nama': '${device['nama'] ?? 'Perangkat karyawan'}',
            'account': accountSyncId,
            'public': publicKey,
            'encrypt': '${device['encryption_key'] ?? ''}',
            'ownerPublic': owner['owner_public_key'] ?? '',
            'stores': jsonEncode(storeIds),
            'hash': _hash(token),
          },
        );
      }
    } else {
      final existing = await db.one(
        '''
SELECT * FROM devices
WHERE owner_id = @owner AND employee_account_id = @account
  AND revoked_at IS NULL
ORDER BY created_at DESC LIMIT 1
''',
        {'owner': ownerId, 'account': accountSyncId},
      );
      deviceId = existing?['id'] as String?;
      final existingStores = stringList(existing?['store_ids']);
      if (existingStores.isNotEmpty) storeIds = existingStores;
    }

    return _json(200, {
      'owner_id': ownerId,
      'owner_public_key': owner['owner_public_key'] ?? '',
      'plan': owner['license_plan'] ?? 'free',
      'period_end': _iso(owner['license_period_end']),
      'store_limit': (owner['license_store_limit'] as num?)?.toInt() ?? 1,
      'license_token': await _licenseFor(owner),
      'license': _licenseState(owner),
      'server_time': _serverTimeIso(),
      'account': _publicAccountJson(account),
      'permission': _permissionJson(account),
      'stores': await _ownerStores(ownerId),
      'device': {'id': deviceId, 'store_ids': storeIds},
      'token': token,
    });
  }

  Future<Response> _employeeChangePassword(Request request) async {
    if (!_passwordRateLimit.allow(_clientIp(request))) {
      return _error(
        429,
        'Terlalu banyak percobaan. Coba lagi beberapa menit lagi.',
        code: 'rate_limited',
      );
    }
    final body = await _body(request);
    final ownerId = '${body['owner_id'] ?? ''}'.trim();
    final username = '${body['username'] ?? ''}'.trim().toLowerCase();
    final oldPassword = '${body['old_password'] ?? ''}';
    final newPassword = '${body['new_password'] ?? ''}';
    if (ownerId.isEmpty || username.isEmpty || oldPassword.isEmpty) {
      return _error(400, 'Data akun tidak lengkap.', code: 'missing_fields');
    }
    if (newPassword.length < 8) {
      return _error(
        400,
        'Password baru minimal 8 karakter.',
        code: 'weak_password',
      );
    }
    final account = await db.one(
      'SELECT * FROM accounts WHERE owner_id = @owner AND username = @username',
      {'owner': ownerId, 'username': username},
    );
    if (account == null ||
        account['aktif'] != true ||
        !await _verifyPassword(oldPassword, account)) {
      return _error(401, 'Password lama salah.', code: 'invalid_credentials');
    }
    final saltBytes =
        List<int>.generate(16, (_) => Random.secure().nextInt(256));
    final salt = base64Url.encode(saltBytes);
    final hash = await _derivePassword(newPassword, salt, 600000);
    await db.execute(
      '''
UPDATE accounts SET password_hash = @hash, password_salt = @salt,
  password_iterations = 600000, must_change_password = false,
  password_updated_at = now(), updated_at = now()
WHERE owner_id = @owner AND sync_id = @sync
''',
      {
        'hash': hash,
        'salt': salt,
        'owner': ownerId,
        'sync': '${account['sync_id']}',
      },
    );
    return _json(200, {'ok': true});
  }

  Future<Response> _permissionsMe(Request request) async {
    final device = await _deviceAuth(request);
    if (device == null) return _error(401, 'Token perangkat tidak valid.');
    final accountId = device['employee_account_id'] as String? ?? '';
    if (accountId.isEmpty) {
      return _json(200, {'account': const {}, 'permission': const {}});
    }
    final account = await db.one(
      'SELECT * FROM accounts WHERE owner_id = @owner AND sync_id = @sync',
      {'owner': device['owner_id'], 'sync': accountId},
    );
    if (account == null) return _error(404, 'Akun perangkat tidak ditemukan.');
    return _json(200, {
      'account': _accountJson(account),
      'permission': _permissionJson(account),
    });
  }

  Future<Response> _manageAccounts(Request request) async {
    final ownerId = request.url.queryParameters['owner_id'] ?? '';
    final auth = await _manageAuth(request, ownerId, allowViewer: true);
    if (auth == null) return _error(401, 'Sesi perangkat tidak valid.');
    final rows = await db.query(
      'SELECT * FROM accounts WHERE owner_id = @owner ORDER BY username',
      {'owner': ownerId},
    );
    return _json(200, rows.map((row) => _accountJson(row)).toList());
  }

  Future<Response> _saveAccount(Request request) async {
    final body = await _body(request);
    final ownerId = '${body['owner_id'] ?? ''}';
    final auth = await _manageAuth(request, ownerId);
    if (auth == null) return _error(401, 'Sesi perangkat tidak valid.');
    final owner = await _owner(ownerId);
    if (owner == null) return _error(404, 'Owner tidak ditemukan.');
    final syncId = '${body['sync_id'] ?? ''}';
    final username = '${body['username'] ?? ''}'.trim().toLowerCase();
    if (syncId.isEmpty || username.isEmpty) {
      return _error(400, 'sync_id dan username wajib.');
    }
    final payload = jsonMap(body['permission_payload']);
    final signature = '${body['permission_signature'] ?? ''}';
    final signer = '${body['permission_signer_public_key'] ?? ''}';
    final ownerPublic = owner['owner_public_key'] as String? ?? '';
    if (ownerPublic.isEmpty) {
      return _error(409, 'Kunci owner belum terdaftar.');
    }
    if (payload == null || signature.isEmpty) {
      return _error(400, 'Izin akun harus ditandatangani owner.');
    }
    if (signer != ownerPublic) {
      return _error(
        403,
        'Perubahan akun hanya boleh ditandatangani kunci owner.',
        code: 'owner_signature_required',
      );
    }
    if ('${payload['owner_id'] ?? ''}' != ownerId ||
        '${payload['account_sync_id'] ?? ''}' != syncId) {
      return _error(400, 'Payload izin tidak cocok dengan akun.');
    }
    final valid = await license.verifyPayload(
      publicKey: ownerPublic,
      payload: canonicalJson(payload),
      signature: signature,
    );
    if (!valid) return _error(400, 'Tanda tangan izin tidak valid.');
    final role = '${payload['role_base'] ?? 'KASIR'}';
    final permissions = payload['extra_permissions'];
    final storeIds = payload['store_ids'];
    if (permissions is! List || storeIds is! List) {
      return _error(400, 'Payload izin tidak lengkap.');
    }
    final grantsPayload = payload['permission_grants'];
    final grantsSource = grantsPayload is List ? grantsPayload : permissions;
    final grants = grantsSource
        .map((item) => '$item'.trim())
        .where((item) => item.isNotEmpty)
        .toSet()
        .toList();
    final stores = storeIds.map((item) => '$item'.trim()).toSet().toList();
    if (stores.isEmpty ||
        stores.any(
          (item) => !RegExp(r'^[A-Za-z0-9._:-]{1,64}$').hasMatch(item),
        )) {
      return _error(400, 'Daftar toko pada izin tidak valid.');
    }
    final version =
        (payload['permission_version'] as num?)?.toInt() ?? 0;
    if (version <= 0) {
      return _error(400, 'Versi izin tidak valid.');
    }
    final permissionsExplicit = payload['permissions_explicit'] == true;
    final existing = await db.one(
      'SELECT * FROM accounts WHERE owner_id = @owner AND sync_id = @sync',
      {'owner': ownerId, 'sync': syncId},
    );
    // HP pemilik dengan data basi tidak boleh mengembalikan izin yang sudah
    // dicabut atau mengaktifkan lagi akun yang sudah dimatikan.
    final storedVersion =
        (existing?['permission_version'] as num?)?.toInt() ?? 0;
    if (version < storedVersion) {
      return _error(
        409,
        'Versi izin akun lebih lama daripada yang tersimpan di server.',
        code: 'permission_version_stale',
      );
    }
    final hash = '${body['password_hash'] ?? ''}';
    final salt = '${body['password_salt'] ?? ''}';
    final iterations =
        (body['password_iterations'] as num?)?.toInt() ??
            (existing?['password_iterations'] as num?)?.toInt() ??
            600000;
    final resolvedHash =
        hash.isEmpty ? (existing?['password_hash'] as String? ?? '') : hash;
    final resolvedSalt =
        hash.isEmpty ? (existing?['password_salt'] as String? ?? '') : salt;
    if (resolvedHash.isEmpty || resolvedSalt.isEmpty) {
      return _error(
        400,
        'Password awal akun wajib dikirim untuk akun baru.',
        code: 'password_required',
      );
    }
    if (iterations < 120000 || iterations > 2000000) {
      return _error(400, 'Jumlah iterasi password tidak wajar.');
    }
    final hashChanged = hash.isNotEmpty &&
        (existing == null ||
            hash != '${existing['password_hash'] ?? ''}' ||
            salt != '${existing['password_salt'] ?? ''}' ||
            iterations !=
                ((existing['password_iterations'] as num?)?.toInt() ?? 0));
    final values = {
      'owner': ownerId,
      'sync': syncId,
      'username': '${payload['username'] ?? username}'.trim().toLowerCase(),
      'nama': '${payload['nama'] ?? username}',
      'role': role,
      'permissions': jsonEncode(permissions),
      'grants': jsonEncode(grants),
      'stores': jsonEncode(stores),
      'hash': resolvedHash,
      'salt': resolvedSalt,
      'iterations': iterations,
      // Status aktif ikut ditandatangani pemilik; body hanya cadangan untuk
      // aplikasi versi lama.
      'aktif': payload.containsKey('aktif')
          ? payload['aktif'] != false
          : body['aktif'] != false,
      'must_change': hashChanged ||
          (existing?['must_change_password'] == true),
      'version': version,
      'explicit': permissionsExplicit,
      'payload': jsonEncode(payload),
      'signature': signature,
      'signer': signer,
    };
    await db.execute(
      '''
INSERT INTO accounts (owner_id, sync_id, username, nama, role_base,
  extra_permissions, permission_grants, store_ids, password_hash, password_salt,
  password_iterations, aktif, must_change_password, permission_version,
  permissions_explicit, permission_payload, permission_signature,
  permission_signer_public_key)
VALUES (@owner, @sync, @username, @nama, @role, CAST(@permissions AS jsonb),
  CAST(@grants AS jsonb), CAST(@stores AS jsonb), @hash, @salt, @iterations,
  @aktif, @must_change, @version, @explicit, CAST(@payload AS jsonb), @signature,
  @signer)
ON CONFLICT (owner_id, sync_id) DO UPDATE SET
  username = EXCLUDED.username, nama = EXCLUDED.nama,
  role_base = EXCLUDED.role_base,
  extra_permissions = EXCLUDED.extra_permissions,
  permission_grants = EXCLUDED.permission_grants,
  store_ids = EXCLUDED.store_ids,
  password_hash = EXCLUDED.password_hash,
  password_salt = EXCLUDED.password_salt,
  password_iterations = EXCLUDED.password_iterations,
  aktif = EXCLUDED.aktif,
  must_change_password = EXCLUDED.must_change_password,
  permission_version = EXCLUDED.permission_version,
  permissions_explicit = EXCLUDED.permissions_explicit,
  permission_payload = EXCLUDED.permission_payload,
  permission_signature = EXCLUDED.permission_signature,
  permission_signer_public_key = EXCLUDED.permission_signer_public_key,
  updated_at = now()
''',
      values,
    );
    if (body['aktif'] == false) {
      await db.execute(
        '''
UPDATE devices SET revoked_at = now()
WHERE owner_id = @owner AND employee_account_id = @sync
  AND revoked_at IS NULL
''',
        {'owner': ownerId, 'sync': syncId},
      );
    }
    final row = await db.one(
      'SELECT * FROM accounts WHERE owner_id = @owner AND sync_id = @sync',
      {'owner': ownerId, 'sync': syncId},
    );
    return _json(200, _accountJson(row!));
  }

  Future<Response> _manageInvites(Request request) async {
    final ownerId = request.url.queryParameters['owner_id'] ?? '';
    final auth = await _manageAuth(request, ownerId, allowViewer: true);
    if (auth == null) return _error(401, 'Sesi perangkat tidak valid.');
    final rows = await db.query(
      '''
SELECT i.*, a.username FROM invites i
LEFT JOIN accounts a ON a.owner_id = i.owner_id AND a.sync_id = i.account_sync_id
WHERE i.owner_id = @owner ORDER BY i.created_at DESC LIMIT 50
''',
      {'owner': ownerId},
    );
    return _json(
      200,
      rows
          .map(
            (row) => {
              'code': row['code'],
              'owner_id': row['owner_id'],
              'account_sync_id': row['account_sync_id'],
              'username': row['username'],
              'store_id': row['store_id'],
              'expires_at': _iso(row['expires_at']),
              'claimed_at': _iso(row['claimed_at']),
            },
          )
          .toList(),
    );
  }

  Future<Response> _createInvite(Request request) async {
    final body = await _body(request);
    final ownerId = '${body['owner_id'] ?? ''}';
    final auth = await _manageAuth(request, ownerId);
    if (auth == null) return _error(401, 'Sesi perangkat tidak valid.');
    final accountSync = '${body['account_sync_id'] ?? ''}';
    final store = '${body['store_id'] ?? 'utama'}'.trim();
    final ttl = (body['ttl_minutes'] as num?)?.toInt() ?? 10;
    if (ttl < 1 || ttl > 1440) {
      return _error(
        400,
        'Masa berlaku undangan harus antara 1 dan 1440 menit.',
        code: 'ttl_invalid',
      );
    }
    final account = await db.one(
      'SELECT sync_id, store_ids, aktif FROM accounts WHERE owner_id = @owner AND sync_id = @sync',
      {'owner': ownerId, 'sync': accountSync},
    );
    if (account == null) return _error(404, 'Akun tidak ditemukan.');
    if (account['aktif'] != true) {
      return _error(
        403,
        'Akun tidak aktif; aktifkan akun sebelum membuat undangan.',
        code: 'account_inactive',
      );
    }
    if (!await _ownerStoreAllowed(ownerId, store)) {
      return _error(
        400,
        'Toko undangan tidak terdaftar pada owner.',
        code: 'store_invalid',
      );
    }
    final accountStores = stringList(account['store_ids']);
    if (accountStores.isNotEmpty && !accountStores.contains(store)) {
      return _error(
        403,
        'Akun tidak berhak pada toko undangan.',
        code: 'store_denied',
      );
    }
    const alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final random = Random.secure();
    var code = '';
    for (var attempt = 0; attempt < 10; attempt++) {
      code = List.generate(6, (_) => alphabet[random.nextInt(alphabet.length)]).join();
      final clash = await db.one('SELECT 1 AS ok FROM invites WHERE code = @code', {'code': code});
      if (clash == null) break;
      code = '';
    }
    if (code.isEmpty) return _error(500, 'Gagal membuat kode undangan.');
    final expires = DateTime.now().toUtc().add(Duration(minutes: ttl));
    await db.execute(
      'INSERT INTO invites (code, owner_id, account_sync_id, store_id, expires_at) VALUES (@code, @owner, @sync, @store, @expires)',
      {
        'code': code,
        'owner': ownerId,
        'sync': accountSync,
        'store': store,
        'expires': expires,
      },
    );
    return _json(200, {
      'code': code,
      'owner_id': ownerId,
      'account_sync_id': accountSync,
      'store_id': store,
      'expires_at': expires.toIso8601String(),
    });
  }

  Future<Response> _manageDevices(Request request) async {
    final ownerId = request.url.queryParameters['owner_id'] ?? '';
    final auth = await _manageAuth(request, ownerId, allowViewer: true);
    if (auth == null) return _error(401, 'Sesi perangkat tidak valid.');
    final query = request.url.queryParameters;
    final store = query['store_id'] ?? '';
    final limit = (int.tryParse(query['limit'] ?? '') ?? 100).clamp(1, 500);
    final offset = (int.tryParse(query['offset'] ?? '') ?? 0).clamp(0, 1 << 30);
    final rows = await db.query(
      '''
SELECT d.*, a.role_base, a.extra_permissions, a.permissions_explicit,
       a.aktif AS akun_aktif,
       (sk.device_id IS NOT NULL) AS has_key,
       COALESCE(sk.key_version, 0) AS key_version
FROM devices d
LEFT JOIN accounts a ON a.owner_id = d.owner_id
  AND a.sync_id = d.employee_account_id
LEFT JOIN store_keys sk ON sk.owner_id = d.owner_id
  AND sk.device_id = d.id AND sk.store_id = @store
WHERE d.owner_id = @owner ORDER BY d.created_at, d.id
LIMIT @limit OFFSET @offset
''',
      {
        'owner': ownerId,
        'store': store,
        'limit': limit,
        'offset': offset,
      },
    );
    return _json(200, rows.map(_deviceJson).toList());
  }

  Future<Response> _revokeDevice(Request request, String id) async {
    final ownerId = request.url.queryParameters['owner_id'] ?? '';
    final auth = await _manageAuth(request, ownerId);
    if (auth == null) return _error(401, 'Sesi perangkat tidak valid.');
    final count = await db.execute(
      'UPDATE devices SET revoked_at = now() WHERE id = @id AND owner_id = @owner AND revoked_at IS NULL',
      {'id': id, 'owner': ownerId},
    );
    if (count == 0) return _error(404, 'Perangkat tidak ditemukan.');
    await db.execute(
      'DELETE FROM store_keys WHERE owner_id = @owner AND device_id = @id',
      {'owner': ownerId, 'id': id},
    );
    await _logDeviceEvent(
      ownerId,
      id,
      action: 'revoke',
      actorDeviceId: '${auth['id'] ?? ''}',
    );
    return _json(200, {'ok': true});
  }

  /// Menghapus akun pemilik beserta seluruh datanya di relay (syarat Play
  /// Store): lisensi, perangkat, kunci toko, amplop sinkron, snapshot, arsip,
  /// akun karyawan, dan kaitan email Google. Hanya perangkat pemilik yang sah
  /// atau admin. `confirm` wajib sama dengan `owner_id` agar tidak terpanggil
  /// tanpa sengaja. Data di perangkat pengguna tidak disentuh.
  Future<Response> _deleteAccount(Request request) async {
    final body = await _body(request);
    final ownerId = '${body['owner_id'] ?? ''}'.trim();
    final auth = await _manageAuth(request, ownerId);
    if (auth == null) {
      return _error(401, 'Sesi perangkat pemilik tidak valid.');
    }
    if ('${body['confirm'] ?? ''}'.trim() != ownerId) {
      return _error(
        400,
        'Konfirmasi penghapusan tidak cocok.',
        code: 'confirm_mismatch',
      );
    }
    final deleted = await db.tx((tx) async {
      // owner_identities juga ikut terhapus lewat cascade; dihapus eksplisit
      // agar email tidak tertinggal bila skema lama belum punya cascade.
      await tx.execute(
        'DELETE FROM owner_identities WHERE owner_id = @owner',
        {'owner': ownerId},
      );
      await tx.execute(
        'DELETE FROM followup_quota WHERE user_code = @code',
        {'code': 'owner:$ownerId'},
      );
      return tx.execute(
        'DELETE FROM owners WHERE owner_id = @owner',
        {'owner': ownerId},
      );
    });
    if (deleted == 0) {
      return _error(404, 'Akun tidak ditemukan.', code: 'not_found');
    }
    stdout.writeln(
      'account.deleted owner=${_maskId(ownerId)} by=${auth['kind']}',
    );
    return _json(200, {'ok': true, 'deleted': true});
  }

  /// Laporan crash anonim dari aplikasi. Tidak memerlukan token (crash bisa
  /// terjadi sebelum perangkat terdaftar), jadi dibatasi per IP dan ukuran
  /// setiap kolom dipotong. Laporan lebih dari 90 hari dibuang.
  Future<Response> _crashReports(Request request) async {
    if (!_crashRateLimit.allow(_clientIp(request))) {
      return _error(429, 'Terlalu banyak laporan.', code: 'rate_limited');
    }
    final body = await _body(request);
    final raw = body['reports'];
    if (raw is! List || raw.isEmpty) {
      return _error(400, 'reports wajib berupa daftar.', code: 'invalid');
    }
    String cut(Object? value, int max) {
      final text = '${value ?? ''}';
      return text.length <= max ? text : text.substring(0, max);
    }

    var stored = 0;
    for (final item in raw.take(20)) {
      if (item is! Map) continue;
      final id = cut(item['id'], 64).trim();
      if (id.isEmpty) continue;
      final logs = item['logs'] is List
          ? [for (final log in (item['logs'] as List).take(30)) cut(log, 120)]
          : const <String>[];
      stored += await db.execute(
        '''
INSERT INTO crash_reports (id, occurred_at, app_version, platform, fatal,
  error_type, message, stack, logs)
VALUES (@id, @occurred, @version, @platform, @fatal, @type, @message, @stack,
  @logs::jsonb)
ON CONFLICT (id) DO NOTHING
''',
        {
          'id': id,
          'occurred': DateTime.tryParse(cut(item['time'], 40))?.toUtc(),
          'version': cut(item['app_version'], 32),
          'platform': cut(item['platform'], 16),
          'fatal': item['fatal'] == true,
          'type': cut(item['error_type'], 120),
          'message': cut(item['message'], 1000),
          'stack': cut(item['stack'], 8000),
          'logs': jsonEncode(logs),
        },
      );
    }
    await db.execute(
      "DELETE FROM crash_reports WHERE received_at < now() - interval '90 days'",
    );
    return _json(200, {'ok': true, 'stored': stored});
  }

  String _maskId(String id) =>
      id.length <= 4 ? '****' : '${id.substring(0, 4)}****';

  Future<Response> _licensePublicKey(Request request) async {
    if (!_admin(request)) return _error(401, 'Admin token diperlukan.');
    return _json(200, {'license_public_key': await license.publicKey()});
  }

  Future<Response> _adminCreateOwner(Request request) async {
    if (!_admin(request)) return _error(401, 'Admin token diperlukan.');
    final body = await _body(request);
    final ownerId = '${body['owner_id'] ?? ''}';
    if (ownerId.isEmpty) return _error(400, 'owner_id wajib.');
    final days = (body['days'] as num?)?.toInt() ?? 30;
    final stores = (body['store_limit'] as num?)?.toInt() ?? 1;
    final publicKey = '${body['owner_public_key'] ?? ''}';
    final end = DateTime.now().toUtc().add(Duration(days: days));
    await db.execute(
      '''
INSERT INTO owners (owner_id, owner_public_key, license_plan, license_period_end,
  license_store_limit)
VALUES (@id, @public, 'premium', @end, @stores)
ON CONFLICT (owner_id) DO UPDATE SET
  owner_public_key = CASE WHEN EXCLUDED.owner_public_key = '' THEN owners.owner_public_key ELSE EXCLUDED.owner_public_key END,
  license_plan = 'premium', license_period_end = EXCLUDED.license_period_end,
  license_store_limit = EXCLUDED.license_store_limit
''',
      {'id': ownerId, 'public': publicKey, 'end': end, 'stores': stores},
    );
    final owner = (await _owner(ownerId))!;
    final enroll = _token();
    await db.execute(
      'INSERT INTO enroll_tokens (token, owner_id, expires_at) VALUES (@token, @owner, @expires)',
      {
        'token': enroll,
        'owner': ownerId,
        'expires': DateTime.now().toUtc().add(const Duration(minutes: 15)),
      },
    );
    return _json(200, {
      'owner_id': ownerId,
      'enroll_token': enroll,
      'license_token': await _licenseFor(owner),
      'license_public_key': await license.publicKey(),
    });
  }

  String _clientIp(Request request) {
    final info = request.context['shelf.io.connection_info'];
    final peer =
        info is HttpConnectionInfo ? info.remoteAddress.address : 'unknown';
    if (!config.trustProxy) return peer;
    // Proxy sendiri menambahkan alamat klien di ujung kanan. Entri di
    // kirinya dikirim klien dan tidak bisa dipercaya.
    final forwarded = (request.headers['x-forwarded-for'] ?? '')
        .split(',')
        .map((part) => part.trim())
        .where((part) => part.isNotEmpty)
        .toList();
    return forwarded.isEmpty ? peer : forwarded.last;
  }

  bool _looksLikeEmail(String value) =>
      RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(value);

  Map<String, Object?> _identityJson(Map<String, Object?> row) => {
        'email': row['email'],
        'subject': row['subject'],
        'owner_id': row['owner_id'],
        'created_at': _iso(row['created_at']),
        'updated_at': _iso(row['updated_at']),
        'last_login_at': _iso(row['last_login_at']),
      };

  Future<Response> _googleLogin(Request request) async {
    final verifier = google;
    if (verifier == null) {
      return _error(
        503,
        'Login Google belum diaktifkan di relay ini.',
        code: 'google_login_disabled',
      );
    }
    if (!_googleRateLimit.allow(_clientIp(request))) {
      return _error(
        429,
        'Terlalu banyak percobaan masuk. Coba lagi beberapa menit lagi.',
        code: 'rate_limited',
      );
    }
    final body = await _body(request);
    final idToken = '${body['id_token'] ?? ''}'.trim();
    if (idToken.isEmpty) {
      return _error(400, 'id_token wajib diisi.', code: 'missing_token');
    }
    GoogleIdentity identity;
    try {
      identity = await verifier.verify(idToken);
    } on GoogleAuthException catch (error) {
      return _error(error.status, error.message, code: error.code);
    }
    var row = await db.one(
      'SELECT * FROM owner_identities WHERE subject = @subject',
      {'subject': identity.subject},
    );
    row ??= await db.one(
      'SELECT * FROM owner_identities WHERE email = @email',
      {'email': identity.email},
    );
    if (row == null) {
      return _error(
        403,
        'Akun Google ini belum terhubung ke langganan premium. Hubungi '
        'penjual untuk mengaitkan email Anda.',
        code: 'identity_not_linked',
      );
    }
    final boundEmail = '${row['email']}'.trim().toLowerCase();
    if (boundEmail != identity.email) {
      return _error(
        409,
        'Email akun Google berbeda dari yang terdaftar. Hubungi penjual.',
        code: 'identity_email_mismatch',
      );
    }
    final boundSubject = row['subject'] as String? ?? '';
    if (boundSubject.isEmpty) {
      await db.execute(
        'UPDATE owner_identities SET subject = @subject, updated_at = now() WHERE email = @email',
        {'subject': identity.subject, 'email': identity.email},
      );
    } else if (boundSubject != identity.subject) {
      return _error(
        409,
        'Akun Google ini sudah terhubung ke identitas lain.',
        code: 'identity_subject_mismatch',
      );
    }
    final owner = await _owner(row['owner_id'] as String);
    if (owner == null) {
      return _error(404, 'Owner tidak ditemukan.', code: 'owner_not_found');
    }
    final plan = owner['license_plan'] as String? ?? 'free';
    final end = owner['license_period_end'];
    final active = plan == 'premium' &&
        end is DateTime &&
        end.isAfter(DateTime.now().toUtc());
    if (!active) {
      return _json(402, {
        'detail': 'Langganan premium belum aktif atau sudah berakhir.',
        'code': 'license_inactive',
        'owner_id': owner['owner_id'],
        'email': identity.email,
        'plan': plan,
        'period_end': _iso(end),
        'license': _licenseState(owner),
        'server_time': _serverTimeIso(),
      });
    }
    await db.execute(
      'UPDATE owner_identities SET last_login_at = now() WHERE email = @email',
      {'email': identity.email},
    );
    final licenseToken = await _licenseFor(owner);
    final stores = await _ownerStores(owner['owner_id'] as String);
    final summary = await license.signSummary({
      'v': 1,
      'owner_id': owner['owner_id'],
      'plan': plan,
      'period_end': _iso(end),
      'store_limit': (owner['license_store_limit'] as num?)?.toInt() ?? 1,
      'license_token': licenseToken,
      'owner_public_key': owner['owner_public_key'] ?? '',
      'stores': stores,
      'generated_at': DateTime.now().toUtc().toIso8601String(),
    });
    final enroll = _token();
    await db.execute(
      'INSERT INTO enroll_tokens (token, owner_id, expires_at) VALUES (@token, @owner, @expires)',
      {
        'token': enroll,
        'owner': owner['owner_id'],
        'expires': DateTime.now().toUtc().add(const Duration(minutes: 15)),
      },
    );
    return _json(200, {
      'owner_id': owner['owner_id'],
      'email': identity.email,
      'enroll_token': enroll,
      'plan': plan,
      'period_end': _iso(end),
      'store_limit': (owner['license_store_limit'] as num?)?.toInt() ?? 1,
      'license_token': licenseToken,
      'license_public_key': await license.publicKey(),
      'owner_public_key': owner['owner_public_key'] ?? '',
      'stores': stores,
      'summary': summary,
      'license': _licenseState(owner),
      'server_time': _serverTimeIso(),
    });
  }

  Future<Response> _adminIdentities(Request request) async {
    if (!_admin(request)) return _error(401, 'Admin token diperlukan.');
    final ownerId = request.url.queryParameters['owner_id'] ?? '';
    final rows = ownerId.isEmpty
        ? await db.query('SELECT * FROM owner_identities ORDER BY created_at')
        : await db.query(
            'SELECT * FROM owner_identities WHERE owner_id = @owner '
            'ORDER BY created_at',
            {'owner': ownerId},
          );
    return _json(200, rows.map(_identityJson).toList());
  }

  Future<Response> _adminBindIdentity(Request request) async {
    if (!_admin(request)) return _error(401, 'Admin token diperlukan.');
    final body = await _body(request);
    final email = '${body['email'] ?? ''}'.trim().toLowerCase();
    final ownerId = '${body['owner_id'] ?? ''}'.trim();
    final subject = '${body['subject'] ?? ''}'.trim();
    if (!_looksLikeEmail(email)) {
      return _error(400, 'Email tidak valid.', code: 'invalid_email');
    }
    if (ownerId.isEmpty) {
      return _error(400, 'owner_id wajib.', code: 'missing_owner');
    }
    final owner = await _owner(ownerId);
    if (owner == null) {
      return _error(
        404,
        'Owner belum terdaftar. Buat owner terlebih dahulu.',
        code: 'owner_not_found',
      );
    }
    if (subject.isNotEmpty) {
      final clash = await db.one(
        'SELECT email FROM owner_identities WHERE subject = @subject',
        {'subject': subject},
      );
      if (clash != null && '${clash['email']}' != email) {
        return _error(
          409,
          'Identitas Google itu sudah terhubung ke email lain.',
          code: 'subject_taken',
        );
      }
    }
    await db.execute(
      '''
INSERT INTO owner_identities (email, subject, owner_id)
VALUES (@email, @subject, @owner)
ON CONFLICT (email) DO UPDATE SET
  owner_id = EXCLUDED.owner_id,
  subject = CASE WHEN EXCLUDED.subject IS NULL THEN owner_identities.subject
                 ELSE EXCLUDED.subject END,
  updated_at = now()
''',
      {
        'email': email,
        'subject': subject.isEmpty ? null : subject,
        'owner': ownerId,
      },
    );
    final row = await db.one(
      'SELECT * FROM owner_identities WHERE email = @email',
      {'email': email},
    );
    return _json(200, _identityJson(row!));
  }
}

class _BodyTooLarge implements Exception {
  const _BodyTooLarge();
}

/// Token perangkat cocok tetapi perangkat sudah dicabut. Dibedakan dari 401
/// agar aplikasi dapat masuk mode terkunci dan menawarkan ekspor antrean.
class _DeviceRevoked implements Exception {
  const _DeviceRevoked();
}

class _EnvelopeRejection implements Exception {
  _EnvelopeRejection(
    this.status,
    this.detail, {
    this.code = '',
    this.extra = const {},
  });

  final int status;
  final String detail;
  final String code;
  final Map<String, Object?> extra;
}

class _BusyRejection implements Exception {
  _BusyRejection(this.seconds);

  final int seconds;
}
