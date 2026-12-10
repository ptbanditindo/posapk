import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:pusatkupos/core/crash_reporter.dart';

void main() {
  tearDown(() => CrashReporter.instance.clear());

  test('data pribadi disamarkan dari pesan error', () {
    final text = CrashReporter.sanitize(
      'Gagal kirim WA ke 0812-3456-7890 / +62 812 3456 7890 untuk '
      'budi.santoso@gmail.com, nota 12',
    );
    expect(text, isNot(contains('3456')));
    expect(text, isNot(contains('gmail')));
    expect(text, contains('[angka]'));
    expect(text, contains('[email]'));
    // Angka pendek (mis. jumlah) tetap terbaca untuk diagnosis.
    expect(text, contains('nota 12'));
  });

  test('laporan memuat jenis error, stack, dan tanda fatal', () {
    final report = CrashReporter.buildReport(
      StateError('stok habis'),
      StackTrace.fromString('#0 kasir\n#1 simpan'),
      fatal: true,
      context: 'startup',
    );
    expect(report['error_type'], 'StateError');
    expect(report['fatal'], true);
    expect(report['message'], contains('startup'));
    expect(report['stack'], contains('#0 kasir'));
    expect((report['id'] as String).isNotEmpty, isTrue);
  });

  test('laporan terkirim dihapus; gagal kirim tetap disimpan', () async {
    final reporter = CrashReporter.instance;
    reporter.record(StateError('a'), StackTrace.empty);
    reporter.record(StateError('b'), StackTrace.empty);
    expect(reporter.pendingCount, 2);

    await reporter.upload(
      baseUrlOverride: 'https://relay.contoh.id',
      client: MockClient((_) async => http.Response('gagal', 500)),
    );
    expect(reporter.pendingCount, 2);

    late Map<String, Object?> body;
    await reporter.upload(
      baseUrlOverride: 'https://relay.contoh.id',
      client: MockClient((request) async {
        expect(request.url.path, '/relay/crash');
        body = jsonDecode(request.body) as Map<String, Object?>;
        return http.Response('{"ok":true}', 200);
      }),
    );
    expect((body['reports'] as List).length, 2);
    expect(reporter.pendingCount, 0);
  });

  test('antrean dibatasi agar tidak membengkak', () {
    final reporter = CrashReporter.instance;
    for (var i = 0; i < CrashReporter.maxPending + 5; i++) {
      reporter.record(StateError('$i'), StackTrace.empty);
    }
    expect(reporter.pendingCount, CrashReporter.maxPending);
  });
}
