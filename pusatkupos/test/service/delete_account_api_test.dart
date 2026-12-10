import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:pusatkupos/data/owner_access_api.dart';

void main() {
  final api = OwnerApi(
    baseUrl: 'https://relay.contoh.id',
    deviceToken: 'token-perangkat',
    ownerId: 'OWNER123',
  );

  test(
    'hapus akun mengirim owner_id, konfirmasi, dan token perangkat',
    () async {
      late http.Request sent;
      await http.runWithClient(
        api.deleteAccount,
        () => MockClient((request) async {
          sent = request;
          return http.Response('{"ok":true,"deleted":true}', 200);
        }),
      );
      expect(sent.method, 'POST');
      expect(sent.url.path, '/relay/account/delete');
      expect(sent.headers['X-Device-Token'], 'token-perangkat');
      expect(jsonDecode(sent.body), {
        'owner_id': 'OWNER123',
        'confirm': 'OWNER123',
      });
    },
  );

  test('penolakan relay diteruskan sebagai pesan yang bisa dibaca', () async {
    await expectLater(
      http.runWithClient(
        api.deleteAccount,
        () => MockClient(
          (_) async => http.Response(
            '{"detail":"Sesi perangkat pemilik tidak valid."}',
            401,
          ),
        ),
      ),
      throwsA(
        isA<OwnerApiException>().having(
          (e) => e.message,
          'message',
          'Sesi perangkat pemilik tidak valid.',
        ),
      ),
    );
  });
}
