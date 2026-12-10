// Uji relay tambahan: isolasi antar pemilik, kuota follow up, penghapusan
// akun yang tuntas, dan batas laporan crash.
//
// Jalankan terhadap relay uji (bukan produksi):
//   dart run --define=RELAY_URL=http://127.0.0.1:18787 \
//     --define=RELAY_ADMIN_TOKEN=... --define=RELAY_DB=postgresql://... \
//     tool/isolation_test.dart
// RELAY_DB dipakai untuk memeriksa langsung bahwa data pemilik terhapus.
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:postgres/postgres.dart';

const _base = String.fromEnvironment(
  'RELAY_URL',
  defaultValue: 'http://127.0.0.1:8787',
);
const _adminToken = String.fromEnvironment('RELAY_ADMIN_TOKEN');
const _dbUrl = String.fromEnvironment('RELAY_DB');

final _run = DateTime.now().millisecondsSinceEpoch.toRadixString(36);
var _pass = 0;
var _fail = 0;

void _check(String name, bool ok, [Object? detail]) {
  ok ? _pass++ : _fail++;
  print('${ok ? 'PASS' : 'FAIL'} | $name${detail == null ? '' : ' | $detail'}');
}

String _canonical(Object? value) => jsonEncode(_sorted(value));

Object? _sorted(Object? value) {
  if (value is Map) {
    final keys = value.keys.map((key) => '$key').toList()..sort();
    return {for (final key in keys) key: _sorted(value[key])};
  }
  if (value is List) return value.map(_sorted).toList();
  return value;
}

String _randomKey() => base64Url.encode(
      List<int>.generate(32, (_) => Random.secure().nextInt(256)),
    );

class Signer {
  Signer(this.pair, this.pub);
  final KeyPair pair;
  final String pub;

  static Future<Signer> create() async {
    final pair = await Ed25519().newKeyPair();
    final public = await pair.extractPublicKey();
    return Signer(pair, base64Url.encode(public.bytes));
  }

  Future<String> sign(String text) async {
    final signature = await Ed25519().sign(utf8.encode(text), keyPair: pair);
    return base64Url.encode(signature.bytes);
  }
}

class Resp {
  Resp(this.status, this.body);
  final int status;
  final Object? body;
  Map<String, Object?> get map =>
      body is Map<String, Object?> ? body as Map<String, Object?> : const {};
  @override
  String toString() => '$status ${jsonEncode(body)}'.substring(
        0,
        min(200, '$status ${jsonEncode(body)}'.length),
      );
}

Future<Resp> _req(
  String method,
  String path, {
  String? token,
  bool admin = false,
  String? enrollment,
  Object? body,
}) async {
  final client = HttpClient();
  try {
    final request = await client.openUrl(method, Uri.parse('$_base$path'));
    if (token != null) request.headers.set('x-device-token', token);
    if (admin) request.headers.set('authorization', 'Bearer $_adminToken');
    if (enrollment != null) {
      request.headers.set('x-relay-enroll-token', enrollment);
    }
    if (body != null) {
      request.headers.contentType = ContentType.json;
      request.add(utf8.encode(jsonEncode(body)));
    }
    final response = await request.close();
    final text = await utf8.decoder.bind(response).join();
    Object? json;
    try {
      json = text.isEmpty ? null : jsonDecode(text);
    } catch (_) {
      json = text;
    }
    return Resp(response.statusCode, json);
  } finally {
    client.close(force: true);
  }
}

class Owner {
  Owner(this.id, this.key, this.device, this.deviceId, this.token);
  final String id;
  final Signer key;
  final Signer device;
  final String deviceId;
  final String token;
}

/// Pemilik baru dengan satu perangkat pemilik di toko 'utama'. Semua pemilik
/// sengaja memakai ID toko yang sama untuk menguji isolasi.
Future<Owner> _newOwner(String label) async {
  final ownerKey = await Signer.create();
  final device = await Signer.create();
  final ownerId = 'iso_${label}_$_run';
  var r = await _req('POST', '/relay/admin/owners', admin: true, body: {
    'owner_id': ownerId,
    'owner_public_key': ownerKey.pub,
    'days': 30,
    'store_limit': 2,
  });
  if (r.status != 200) throw StateError('owner $label: $r');
  final enroll = r.map['enroll_token'] as String;
  r = await _req('POST', '/relay/devices', enrollment: enroll, body: {
    'owner_id': ownerId,
    'owner_public_key': ownerKey.pub,
    'nama': 'HP $label',
    'public_key': device.pub,
    'encryption_key': _randomKey(),
    'kind': 'owner',
    'store_ids': ['utama'],
  });
  if (r.status != 200) throw StateError('enroll $label: $r');
  return Owner(
    ownerId,
    ownerKey,
    device,
    (r.map['device'] as Map)['id'] as String,
    r.map['token'] as String,
  );
}

Future<Map<String, Object?>> _envelope(
  Owner owner, {
  required int seq,
  required String idem,
  String? senderId,
  String store = 'utama',
}) async {
  final sender = senderId ?? owner.deviceId;
  final fields = <String, Object?>{
    'v': 1,
    'store_id': store,
    'sender_device_id': sender,
    'recipient_device_id': '',
    'seq': seq,
    'hlc_wall': DateTime.now().millisecondsSinceEpoch,
    'hlc_counter': 0,
    'idempotency_key': idem,
    'ciphertext': 'rahasia-$idem',
    'nonce': 'nonce-123',
    'key_id': 'keyid-1',
    'entity': 'nota',
    'action': 'create',
    'entity_id': 'nota-$idem',
  };
  final hints = <String, Object?>{
    'store_id': store,
    'sender_device_id': sender,
    'entity': 'nota',
    'action': 'create',
    'entity_id': 'nota-$idem',
    'idempotency_key': idem,
  };
  return {
    ...fields,
    'signature': await owner.device.sign(_canonical(fields)),
    'hints_signature': await owner.device.sign(_canonical(hints)),
  };
}

Future<void> main() async {
  print('Relay isolation test $_run -> $_base');
  final a = await _newOwner('a');
  final b = await _newOwner('b');

  // 1. Toko dengan ID sama milik dua pemilik tidak saling bocor.
  var r = await _req(
    'POST',
    '/relay/envelopes',
    token: a.token,
    body: await _envelope(a, seq: 1, idem: 'a-1'),
  );
  _check('A mengirim amplop', r.status == 200, r);
  r = await _req('GET', '/relay/feed?store_id=utama&since_seq=0', token: b.token);
  final bFeed = jsonEncode(r.body);
  _check(
    'B tidak melihat amplop A walau ID toko sama',
    r.status == 200 && !bFeed.contains('rahasia-a-1'),
    r,
  );

  // 2. B tidak bisa mengirim atas nama perangkat A.
  r = await _req(
    'POST',
    '/relay/envelopes',
    token: b.token,
    body: await _envelope(b, seq: 1, idem: 'b-spoof', senderId: a.deviceId),
  );
  _check('B tidak bisa memalsukan pengirim A', r.status == 403, r);

  // 3. Kunci idempotensi tidak bentrok antar pemilik.
  r = await _req(
    'POST',
    '/relay/envelopes',
    token: b.token,
    body: await _envelope(b, seq: 1, idem: 'a-1'),
  );
  _check('Kunci idempotensi sama di pemilik lain tetap diterima', r.status == 200, r);
  r = await _req('GET', '/relay/feed?store_id=utama&since_seq=0', token: a.token);
  final aFeed = jsonEncode(r.body);
  _check(
    'Amplop B dengan kunci sama tidak menimpa milik A',
    aFeed.contains('rahasia-a-1') && !aFeed.contains('nota-a-1","sender_device_id":"${b.deviceId}'),
  );

  // 4. Putaran sinkron A tidak bisa dibaca atau di-ack B.
  r = await _req('POST', '/relay/sync/rounds', token: a.token, body: {'store_id': 'utama'});
  final roundId = ((r.map['round'] as Map?) ?? r.map)['id'];
  _check('A membuat putaran sinkron', r.status == 200 && roundId != null, r);
  r = await _req('GET', '/relay/sync/rounds/$roundId', token: b.token);
  _check('B tidak bisa membaca putaran A', r.status == 404, r);
  r = await _req('POST', '/relay/sync/rounds/$roundId/ack', token: b.token, body: {
    'store_id': 'utama',
    'last_seq': 999,
    'pending_count': 0,
  });
  _check('B tidak bisa mengakui putaran A', r.status == 404, r);

  // 5. Pengelolaan perangkat lintas pemilik.
  r = await _req(
    'POST',
    '/relay/manage/devices/${a.deviceId}/revoke?owner_id=${a.id}',
    token: b.token,
  );
  _check('B tidak bisa mencabut perangkat A (owner_id A)', r.status == 401, r);
  r = await _req(
    'POST',
    '/relay/manage/devices/${a.deviceId}/revoke?owner_id=${b.id}',
    token: b.token,
  );
  _check('B tidak bisa mencabut perangkat A (owner_id B)', r.status == 404, r);
  r = await _req('GET', '/relay/manage/devices?owner_id=${a.id}', token: b.token);
  _check('B tidak bisa melihat daftar perangkat A', r.status == 401, r);

  // 6. Arsip nota.
  final archive = {
    'store_id': 'utama',
    'doc_type': 'nota',
    'doc_id': 'nota-arsip-1',
    'no_nota': 'INV-1',
    'tanggal': '2026-12-01',
    'schema_version': 1,
    'key_id': 'keyid-1',
    'key_version': 1,
    'content_hash': 'hash-a-1',
    'ciphertext': 'arsip-rahasia-a',
    'nonce': 'nonce-1',
    'index_tokens': ['tok-a-1'],
  };
  r = await _req('POST', '/archive/documents', token: a.token, body: archive);
  _check('A mengarsipkan nota', r.status == 200, r);
  r = await _req(
    'GET',
    '/archive/documents?store_id=utama&doc_type=nota&doc_id=nota-arsip-1',
    token: b.token,
  );
  _check('B tidak bisa membuka arsip A', r.status == 404, r);
  r = await _req(
    'GET',
    '/archive/search?store_id=utama&token=tok-a-1',
    token: b.token,
  );
  _check(
    'Pencarian arsip B tidak menemukan arsip A',
    !jsonEncode(r.body).contains('nota-arsip-1'),
    r,
  );
  r = await _req('GET', '/archive/export?store_id=utama', token: b.token);
  _check(
    'Ekspor arsip B tidak memuat arsip A',
    !jsonEncode(r.body).contains('arsip-rahasia-a'),
    r,
  );

  // 7. Kuota follow up gratis harus terikat ke akun, bukan kode acak di HP.
  for (var i = 0; i < 20; i++) {
    await _req('POST', '/relay/followup/quota', token: a.token, body: {
      'code': 'kode-hp-lama-$_run',
      'used': 0,
      'consume': true,
    });
  }
  r = await _req('POST', '/relay/followup/quota', token: a.token, body: {
    'code': 'kode-hp-lama-$_run',
    'used': 0,
    'consume': true,
  });
  _check('Kuota habis setelah 20 pesan', r.map['consumed'] == false, r);
  r = await _req('POST', '/relay/followup/quota', token: a.token, body: {
    'code': 'kode-hp-baru-$_run',
    'used': 0,
    'consume': true,
  });
  _check(
    'Instal ulang (kode baru) tidak mereset kuota akun yang sama',
    r.map['consumed'] == false,
    r,
  );
  r = await _req('POST', '/relay/followup/quota', token: b.token, body: {
    'code': 'kode-hp-lama-$_run',
    'used': 0,
    'consume': true,
  });
  _check(
    'Pemilik lain tidak terkena kuota A walau kodenya sama',
    r.map['consumed'] == true,
    r,
  );

  // 8. Laporan crash: batas jumlah dan ukuran.
  final many = [
    for (var i = 0; i < 50; i++)
      {
        'id': 'crash-$_run-$i',
        'time': DateTime.now().toUtc().toIso8601String(),
        'app_version': '1.0.0',
        'platform': 'android',
        'fatal': false,
        'error_type': 'StateError',
        'message': 'x' * 5000,
        'stack': 'y' * 50000,
        'logs': List.generate(200, (i) => 'log.$i'),
      },
  ];
  r = await _req('POST', '/relay/crash', body: {'reports': many});
  _check(
    'Relay menyimpan paling banyak 20 laporan per kiriman',
    r.status == 200 && ((r.map['stored'] as num?) ?? 99) <= 20,
    r,
  );

  // 9. Hapus akun A: semua baris milik A hilang, B tetap utuh.
  r = await _req('POST', '/relay/account/delete', token: a.token, body: {
    'owner_id': a.id,
    'confirm': a.id,
  });
  _check('A menghapus akunnya', r.status == 200, r);
  if (_dbUrl.isNotEmpty) {
    final conn = await Connection.open(
      Endpoint(
        host: Uri.parse(_dbUrl).host,
        port: Uri.parse(_dbUrl).port,
        database: Uri.parse(_dbUrl).path.substring(1),
        username: Uri.parse(_dbUrl).userInfo.split(':').first,
        password: Uri.parse(_dbUrl).userInfo.split(':').last,
      ),
      settings: const ConnectionSettings(sslMode: SslMode.disable),
    );
    try {
      final tables = await conn.execute(
        "SELECT table_name FROM information_schema.columns "
        "WHERE column_name = 'owner_id' AND table_schema = 'public'",
      );
      final leftovers = <String>[];
      var bRows = 0;
      for (final row in tables) {
        final table = row[0] as String;
        final count = await conn.execute(
          Sql.named('SELECT count(*) FROM "$table" WHERE owner_id = @o'),
          parameters: {'o': a.id},
        );
        if ((count.first[0] as int) > 0) leftovers.add(table);
        final countB = await conn.execute(
          Sql.named('SELECT count(*) FROM "$table" WHERE owner_id = @o'),
          parameters: {'o': b.id},
        );
        bRows += countB.first[0] as int;
      }
      _check('Tidak ada baris A tersisa di tabel mana pun', leftovers.isEmpty, leftovers);
      _check('Data B tidak ikut terhapus', bRows > 0, bRows);
    } finally {
      await conn.close();
    }
  }
  r = await _req('GET', '/relay/feed?store_id=utama&since_seq=0', token: b.token);
  _check('B masih bisa sinkron setelah A dihapus', r.status == 200, r);

  print('\nSUMMARY $_pass/${_pass + _fail} passed, $_fail failed');
  exit(_fail == 0 ? 0 : 1);
}
