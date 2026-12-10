// Uji dari sisi layar: kasir dipakai seperti pengguna (ketuk, isi, simpan),
// lalu isi database diperiksa. Termasuk ketuk "Simpan nota" dua kali cepat,
// yang sering terjadi pada pengguna yang belum terbiasa.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'package:pusatkupos/auth/operator.dart';
import 'package:pusatkupos/data/app_database.dart';
import 'package:pusatkupos/data/feature_flags.dart';
import 'package:pusatkupos/data/store_settings.dart';
import 'package:pusatkupos/state/app_state.dart';
import 'package:pusatkupos/ui/screens/pos_screen.dart';

import '../support/test_harness.dart';

void main() {
  final harness = ServiceTestHarness();
  setUpAll(() => initializeDateFormatting('id_ID'));

  Future<void> settle(WidgetTester tester, [int rounds = 15]) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
  }

  Future<int> pumpPos(WidgetTester tester) async {
    late int stockId;
    await tester.runAsync(() async {
      await harness.setUp();
      await StoreSettingsService.instance.ensure();
      stockId = await AppDatabase.instance.saveStockItem(
        kode: 'SHK-01',
        nama: 'Shockbreaker depan',
        hargaModalCents: 30000000,
        hargaJualCents: 40000000,
        jumlah: 4,
        stokMinimum: 0,
        actor: Operator.owner,
      );
      AppState.instance.setOperator(Operator.owner);
    });
    addTearDown(() async {
      AppState.instance.setOperator(null);
      await tester.runAsync(harness.tearDown);
    });
    tester.view.physicalSize = const Size(412, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: PosScreen())),
    );
    await settle(tester, 30);
    expect(find.text('Simpan nota'), findsOneWidget);
    return stockId;
  }

  /// Gulir sampai terlihat lalu ketuk, seperti jari pengguna.
  Future<void> tapVisible(WidgetTester tester, Finder finder) async {
    if (finder.evaluate().isEmpty) {
      await tester.scrollUntilVisible(
        finder,
        200,
        scrollable: find
            .descendant(
              of: find.byType(ListView).first,
              matching: find.byType(Scrollable),
            )
            .first,
      );
    }
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await settle(tester);
  }

  Future<void> addPart(WidgetTester tester, {required String qty}) async {
    await tester.tap(find.text('Jual sparepart'));
    await settle(tester);
    await tapVisible(tester, find.widgetWithText(TextButton, 'Tambah').last);
    expect(find.text('Tambah sparepart'), findsOneWidget);
    await tester.tap(find.text('Pilih barang'));
    await settle(tester);
    await tester.tap(find.textContaining('Shockbreaker depan · stok').last);
    await settle(tester);
    final jumlah = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.widgetWithText(TextField, 'Jumlah'),
    );
    await tester.enterText(jumlah, qty);
    await tester.tap(find.text('Masukkan'));
    await settle(tester);
    expect(find.text('Tambah sparepart'), findsNothing);
  }

  testWidgets('jual sparepart tunai lewat layar kasir tersimpan benar',
      (tester) async {
    final stockId = await pumpPos(tester);
    await addPart(tester, qty: '2');
    await tapVisible(tester, find.text('Uang pas'));
    await tester.tap(find.text('Simpan nota'));
    await settle(tester, 40);

    final records = await tester.runAsync(
      () => AppDatabase.instance.listRecords(),
    );
    expect(records, hasLength(1));
    expect(records!.single.totalCents, 80000000);
    expect(records.single.statusBayar, 'LUNAS');
    final stock = await tester.runAsync(
      () => AppDatabase.instance.listStock(),
    );
    expect(stock!.firstWhere((item) => item.id == stockId).jumlah, 2);
  });

  testWidgets('ketuk Simpan nota dua kali hanya membuat satu nota',
      (tester) async {
    final stockId = await pumpPos(tester);
    await addPart(tester, qty: '1');
    await tapVisible(tester, find.text('Uang pas'));
    await tester.tap(find.text('Simpan nota'));
    await tester.pump();
    if (find.text('Simpan nota').evaluate().isNotEmpty) {
      await tester.tap(find.text('Simpan nota'), warnIfMissed: false);
    }
    await settle(tester, 40);

    final records = await tester.runAsync(
      () => AppDatabase.instance.listRecords(),
    );
    expect(records, hasLength(1));
    final stock = await tester.runAsync(
      () => AppDatabase.instance.listStock(),
    );
    expect(stock!.firstWhere((item) => item.id == stockId).jumlah, 3);
  });

  testWidgets('pelanggan umum tidak bisa berutang', (tester) async {
    await pumpPos(tester);
    await addPart(tester, qty: '1');
    await tester.tap(find.text('Simpan nota'));
    await settle(tester, 20);
    final records = await tester.runAsync(
      () => AppDatabase.instance.listRecords(),
    );
    expect(records, isEmpty);
  });

  testWidgets('jumlah melebihi stok tidak masuk ke nota', (tester) async {
    final stockId = await pumpPos(tester);
    await tester.tap(find.text('Jual sparepart'));
    await settle(tester);
    await tapVisible(tester, find.widgetWithText(TextButton, 'Tambah').last);
    await tester.tap(find.text('Pilih barang'));
    await settle(tester);
    await tester.tap(find.textContaining('Shockbreaker depan · stok').last);
    await settle(tester);
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(TextField, 'Jumlah'),
      ),
      '9',
    );
    await tester.tap(find.text('Masukkan'));
    await settle(tester);
    if (find.text('Tambah sparepart').evaluate().isNotEmpty) {
      await tester.tap(find.text('Batal').last);
      await settle(tester);
    } else {
      await tapVisible(tester, find.text('Uang pas'));
      await tester.tap(find.text('Simpan nota'));
      await settle(tester, 40);
    }
    final records = await tester.runAsync(
      () => AppDatabase.instance.listRecords(),
    );
    expect(records, isEmpty);
    final stock = await tester.runAsync(
      () => AppDatabase.instance.listStock(),
    );
    expect(stock!.firstWhere((item) => item.id == stockId).jumlah, 4);
  });

  testWidgets('estimasi saja tanpa bayar tersimpan, bukan utang',
      (tester) async {
    final stockId = await pumpPos(tester);
    // Unit kendaraan dimatikan agar yang diuji hanya aturan utang: estimasi
    // tanpa bayar tidak boleh meminta jatuh tempo atau nama pelanggan.
    await tester.runAsync(
      () => FeatureFlagsService.instance.setEnabled(
        key: featureUnitKendaraan,
        enabled: false,
        actor: Operator.owner,
      ),
    );
    final chip = find.text('Estimasi saja');
    if (chip.evaluate().isEmpty) {
      markTestSkipped('Jenis "Estimasi saja" tidak aktif di pengaturan.');
      return;
    }
    await tester.tap(chip);
    await settle(tester);
    await tapVisible(tester, find.widgetWithText(TextButton, 'Tambah').last);
    await tester.tap(find.text('Pilih barang'));
    await settle(tester);
    await tester.tap(find.textContaining('Shockbreaker depan · stok').last);
    await settle(tester);
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(TextField, 'Jumlah'),
      ),
      '1',
    );
    await tester.tap(find.text('Masukkan'));
    await settle(tester);
    // Dulu: wajib jatuh tempo dan nama pelanggan seperti nota utang.
    expect(find.text('Jatuh tempo (wajib)'), findsNothing);
    await tester.tap(find.text('Simpan estimasi'));
    await settle(tester, 40);

    final estimates = await tester.runAsync(
      () => AppDatabase.instance.db.query('estimates'),
    );
    expect(estimates, hasLength(1));
    final records = await tester.runAsync(
      () => AppDatabase.instance.listRecords(),
    );
    expect(records, isEmpty);
    final stock = await tester.runAsync(
      () => AppDatabase.instance.listStock(),
    );
    expect(stock!.firstWhere((item) => item.id == stockId).jumlah, 4);
  });
}
