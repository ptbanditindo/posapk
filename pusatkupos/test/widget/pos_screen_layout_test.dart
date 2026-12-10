import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pusatkupos/auth/operator.dart';
import 'package:pusatkupos/data/app_database.dart';
import 'package:pusatkupos/data/store_settings.dart';
import 'package:pusatkupos/state/app_state.dart';
import 'package:pusatkupos/ui/screens/pos_screen.dart';

import '../support/test_harness.dart';

/// Kasir harus tetap rapi di layar HP kecil, juga dengan tulisan besar.
void _check(WidgetTester tester, String step) {
  final error = tester.takeException();
  if (error != null) fail('$step: $error');
}

void main() {
  final harness = ServiceTestHarness();

  Future<void> pumpPos(WidgetTester tester, {double textScale = 1}) async {
    await tester.runAsync(() async {
      await harness.setUp();
      await StoreSettingsService.instance.ensure();
      await AppDatabase.instance.saveCatalog(
        nama: 'Spooring',
        hargaCents: 15000000,
        actor: Operator.owner,
      );
      await AppDatabase.instance.saveStockItem(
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
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(
            size: const Size(360, 740),
            textScaler: TextScaler.linear(textScale),
          ),
          child: const Scaffold(body: PosScreen()),
        ),
      ),
    );
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      if (find.text('Simpan nota').evaluate().isNotEmpty) break;
    }
  }

  for (final scale in [1.0, 1.25]) {
    testWidgets('kasir, dialog jasa dan sparepart tanpa overflow '
        '(tulisan x$scale)', (tester) async {
      await pumpPos(tester, textScale: scale);
      expect(find.text('Simpan nota'), findsOneWidget);
      expect(find.text('Total'), findsWidgets);

      await tester.tap(find.text('Jual sparepart'));
      await tester.pump();
      expect(find.text('Pelanggan umum (tanpa nama)'), findsOneWidget);

      await tester.tap(find.text('Servis langsung'));
      await tester.pump();
      // Tombol "Tambah" pertama = jasa.
      final list = find
          .descendant(
            of: find.byType(ListView).first,
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(
        find.widgetWithText(TextButton, 'Tambah'),
        150,
        scrollable: list,
      );
      final tambahJasa = find.widgetWithText(TextButton, 'Tambah').first;
      await tester.ensureVisible(tambahJasa);
      await tester.pumpAndSettle();
      _check(tester, 'step1');
      await tester.tap(tambahJasa);
      await tester.pumpAndSettle();
      _check(tester, 'step2');
      expect(find.text('Tambah jasa'), findsWidgets);
      expect(find.text('Simpan ke daftar jasa'), findsOneWidget);
      await tester.tap(find.text('Batal'));
      await tester.pumpAndSettle();
      _check(tester, 'step3');

      await tester.scrollUntilVisible(
        find.text('Sparepart'),
        150,
        scrollable: list,
      );
      final tambahPart = find.widgetWithText(TextButton, 'Tambah').last;
      await tester.ensureVisible(tambahPart);
      await tester.pumpAndSettle();
      _check(tester, 'step4');
      await tester.tap(tambahPart);
      await tester.pumpAndSettle();
      _check(tester, 'step5');
      expect(find.text('Barang belum ada? Tambah barang baru'), findsOneWidget);
      await tester.tap(find.text('Barang belum ada? Tambah barang baru'));
      await tester.pumpAndSettle();
      _check(tester, 'step6');
      expect(find.text('Barang baru'), findsOneWidget);
      await tester.tap(find.text('Batal').last);
      await tester.pumpAndSettle();
      _check(tester, 'step7');
      await tester.tap(find.text('Batal'));
      await tester.pumpAndSettle();
      _check(tester, 'step8');

      expect(tester.takeException(), isNull);
    });
  }
}
