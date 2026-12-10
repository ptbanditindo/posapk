import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'package:pusatkupos/auth/operator.dart';
import 'package:pusatkupos/data/app_database.dart';
import 'package:pusatkupos/data/models.dart';
import 'package:pusatkupos/data/store_settings.dart';
import 'package:pusatkupos/state/app_state.dart';
import 'package:pusatkupos/ui/screens/history_screen.dart';
import 'package:pusatkupos/ui/screens/reports_screen.dart';
import 'package:pusatkupos/ui/screens/store_setup_screen.dart';

import '../support/test_harness.dart';

/// Riwayat, Laporan, dan persiapan toko harus rapi di HP kecil, juga dengan
/// tulisan besar.
void main() {
  final harness = ServiceTestHarness();
  setUpAll(() => initializeDateFormatting('id_ID'));

  Future<void> seed() async {
    await harness.setUp();
    await StoreSettingsService.instance.ensure();
    AppState.instance.setOperator(Operator.owner);
    final db = AppDatabase.instance;
    final stockId = await db.saveStockItem(
      kode: 'SHK-01',
      nama: 'Shockbreaker depan',
      hargaModalCents: 30000000,
      hargaJualCents: 40000000,
      jumlah: 4,
      stokMinimum: 0,
      actor: Operator.owner,
    );
    await db.createTransaction(
      keluhan: 'Jual shock',
      jobs: const [],
      parts: [
        PartDraft(
          stockItemId: stockId,
          nama: 'Shockbreaker depan',
          jumlah: 1,
          hargaCents: 40000000,
          modalCents: 30000000,
        ),
      ],
      diskonCents: 0,
      metodeBayar: 'CASH',
      bayarCents: 40000000,
      sparepartOnly: true,
      actor: Operator.owner,
    );
    final customerId = await db.addCustomer(
      nama: 'Bapak Sutrisno Wiryodiharjo',
      nomorHp: '081234567890',
    );
    await db.createTransaction(
      customerId: customerId,
      keluhan: 'Spooring',
      jobs: [JobDraft(deskripsi: 'Spooring', jumlah: 1, hargaCents: 15000000)],
      parts: const [],
      diskonCents: 0,
      metodeBayar: 'CASH',
      bayarCents: 5000000,
      jatuhTempo: DateTime.now().add(const Duration(days: 7)),
      actor: Operator.owner,
    );
  }

  Future<void> pumpScreen(
    WidgetTester tester,
    Widget screen, {
    required double textScale,
    String? waitFor,
  }) async {
    await tester.runAsync(seed);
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
          child: Scaffold(body: screen),
        ),
      ),
    );
    for (var i = 0; i < 150; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      if (waitFor == null || find.text(waitFor).evaluate().isNotEmpty) {
        break;
      }
    }
  }

  for (final scale in [1.0, 1.25]) {
    testWidgets('riwayat: hari ini dan pelanggan umum (x$scale)', (
      tester,
    ) async {
      await pumpScreen(
        tester,
        const HistoryScreen(),
        textScale: scale,
        waitFor: 'Bapak Sutrisno Wiryodiharjo',
      );
      await tester.scrollUntilVisible(
        find.text('Pelanggan umum'),
        200,
        scrollable: find
            .descendant(
              of: find.byType(ListView).last,
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(find.text('Pelanggan umum'), findsOneWidget);
      await tester.tap(find.text('Hari ini'));
      for (var i = 0; i < 150; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        if (find.text('Pelanggan umum').evaluate().isNotEmpty) break;
      }
      expect(find.text('Pelanggan umum'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('laporan: ringkasan sederhana (x$scale)', (tester) async {
      await pumpScreen(
        tester,
        const ReportsScreen(),
        textScale: scale,
        waitFor: 'Belum dibayar pelanggan',
      );
      expect(find.text('Penjualan'), findsOneWidget);
      expect(find.text('Uang masuk'), findsOneWidget);
      expect(find.text('Belum dibayar pelanggan'), findsOneWidget);
      expect(find.text('Lihat rincian lengkap'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('persiapan toko (x$scale)', (tester) async {
      await pumpScreen(
        tester,
        const StoreSetupScreen(),
        textScale: scale,
        waitFor: 'Simpan dan mulai',
      );
      expect(find.text('Bengkel Anda melayani apa saja?'), findsOneWidget);
      expect(find.text('Radiator & pendingin'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
