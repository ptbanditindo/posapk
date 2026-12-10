import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

import 'package:pusatkupos/auth/operator.dart';
import 'package:pusatkupos/data/app_database.dart';
import 'package:pusatkupos/data/models.dart';
import 'package:pusatkupos/data/store_settings.dart';
import 'package:pusatkupos/state/app_state.dart';
import 'package:pusatkupos/ui/screens/archive_search_screen.dart';
import 'package:pusatkupos/ui/screens/bengkel_profile_screen.dart';
import 'package:pusatkupos/ui/screens/employees_screen.dart';
import 'package:pusatkupos/ui/screens/escrow_screen.dart';
import 'package:pusatkupos/ui/screens/followup_settings_screen.dart';
import 'package:pusatkupos/ui/screens/premium_screen.dart';
import 'package:pusatkupos/ui/screens/printer_settings_screen.dart';
import 'package:pusatkupos/ui/screens/settings_screen.dart';
import 'package:pusatkupos/ui/screens/stores_screen.dart';
import 'package:pusatkupos/ui/screens/customers_screen.dart';
import 'package:pusatkupos/ui/screens/dashboard_screen.dart';
import 'package:pusatkupos/ui/screens/diagnostics_screen.dart';
import 'package:pusatkupos/ui/screens/estimates_screen.dart';
import 'package:pusatkupos/ui/screens/followup_screen.dart';
import 'package:pusatkupos/ui/screens/history_screen.dart';
import 'package:pusatkupos/ui/screens/jasa_screen.dart';
import 'package:pusatkupos/ui/screens/opening_balance_screen.dart';
import 'package:pusatkupos/ui/screens/orders_screen.dart';
import 'package:pusatkupos/ui/screens/pajak_screen.dart';
import 'package:pusatkupos/ui/screens/pos_screen.dart';
import 'package:pusatkupos/ui/screens/receipt_settings_screen.dart';
import 'package:pusatkupos/ui/screens/reports_screen.dart';
import 'package:pusatkupos/ui/screens/stock_screen.dart';
import 'package:pusatkupos/ui/screens/store_features_screen.dart';
import 'package:pusatkupos/ui/screens/store_settings_screen.dart';
import 'package:pusatkupos/ui/screens/store_setup_screen.dart';
import 'package:pusatkupos/ui/screens/supplier_screen.dart';
import 'package:pusatkupos/ui/screens/sync_conflicts_screen.dart';

import '../support/test_harness.dart';

/// Setiap layar dibuka di HP kecil (360 px) dengan data contoh, pada tulisan
/// normal dan besar. Layar tidak boleh error atau meluber.
void main() {
  final harness = ServiceTestHarness();
  setUpAll(() => initializeDateFormatting('id_ID'));

  Future<void> seed() async {
    // Plugin perangkat tidak tersedia di VM uji: penyimpanan aman memakai
    // tiruan di memori dan kanal printer menjawab daftar kosong.
    FlutterSecureStorage.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('pusatkupos/printer'),
      (call) async => call.method.startsWith('scan') ||
              call.method.startsWith('list') ||
              call.method.startsWith('discover')
          ? <Object?>[]
          : null,
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => Directory.systemTemp.path,
    );
    await harness.setUp();
    await StoreSettingsService.instance.ensure();
    AppState.instance.setOperator(Operator.owner);
    final db = AppDatabase.instance;
    await db.saveCatalog(
      nama: 'Spooring dan balancing roda depan',
      hargaCents: 15000000,
      intervalBulan: 6,
      actor: Operator.owner,
    );
    final stockId = await db.saveStockItem(
      kode: 'SHK-01',
      nama: 'Shockbreaker depan KYB Excel-G kiri kanan',
      hargaModalCents: 30000000,
      hargaJualCents: 40000000,
      jumlah: 4,
      stokMinimum: 5,
      actor: Operator.owner,
    );
    final customerId = await db.addCustomer(
      nama: 'Bapak Sutrisno Wiryodiharjo',
      nomorHp: '081234567890',
      alamat: 'Jl. Panjang Sekali Nomor 123, Kecamatan Contoh',
    );
    final unitId = await db.addUnit(
      customerId: customerId,
      nopol: 'B 1234 XYZ',
      jenisMobil: 'Toyota Kijang Innova Reborn',
    );
    await db.createTransaction(
      customerId: customerId,
      unitId: unitId,
      keluhan: 'Bunyi gluduk di roda depan saat lewat jalan rusak',
      jobs: [
        JobDraft(deskripsi: 'Ganti shockbreaker', jumlah: 1, hargaCents: 10000000),
      ],
      parts: [
        PartDraft(
          stockItemId: stockId,
          nama: 'Shockbreaker depan',
          jumlah: 2,
          hargaCents: 40000000,
          modalCents: 30000000,
        ),
      ],
      diskonCents: 0,
      metodeBayar: 'CASH',
      bayarCents: 50000000,
      jatuhTempo: DateTime.now().add(const Duration(days: 7)),
      actor: Operator.owner,
    );
  }

  final screens = <String, Widget Function()>{
    'Ringkasan': () => DashboardScreen(onNavigate: (_) {}),
    'Kasir': () => const PosScreen(),
    'Riwayat': () => const HistoryScreen(),
    'Pelanggan': () => const CustomersScreen(),
    'Stok': () => const StockScreen(),
    'Order': () => const OrdersScreen(),
    'Estimasi': () => const EstimatesScreen(),
    'Jasa': () => const JasaScreen(),
    'Laporan': () => const ReportsScreen(),
    'Supplier': () => const SupplierScreen(),
    'Pengingat': () => const FollowupScreen(),
    'Aturan transaksi': () => const StoreSettingsScreen(),
    'Jenis bengkel': () => const BengkelProfileScreen(),
    'Persiapan toko': () => const StoreSetupScreen(),
    'Fitur toko': () => const StoreFeaturesScreen(),
    'Pengaturan struk': () => const ReceiptSettingsScreen(),
    'Saldo awal': () => const OpeningBalanceScreen(),
    'PPN': () => const PajakScreen(),
    'Diagnostik': () => const DiagnosticsScreen(),
    'Konflik sinkron': () => const SyncConflictsScreen(),
    'Pengaturan': () => const SettingsScreen(),
    'Premium': () => const PremiumScreen(),
    'Toko': () => const StoresScreen(),
    'Printer': () => const PrinterSettingsScreen(),
    'Pengaturan pengingat': () => const FollowupSettingsScreen(),
    'Cari arsip': () => const ArchiveSearchScreen(),
    'Pemulihan kunci': () => const EscrowScreen(),
    'Karyawan': () => const EmployeesScreen(),
  };

  for (final scale in [1.0, 1.25]) {
    for (final entry in screens.entries) {
      testWidgets('${entry.key} (tulisan x$scale)', (tester) async {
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
                textScaler: TextScaler.linear(scale),
              ),
              child: Scaffold(body: entry.value()),
            ),
          ),
        );
        for (var i = 0; i < 60; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
        final error = tester.takeException();
        if (error != null) {
          for (final ro in tester.allRenderObjects.whereType<RenderFlex>()) {
            if (ro.direction != Axis.horizontal || !ro.hasSize) continue;
            var w = 0.0;
            var child = ro.firstChild;
            while (child != null) {
              if (child.hasSize) w += child.size.width;
              child = (child.parentData! as FlexParentData).nextSibling;
            }
            if (w > ro.size.width + 1) debugPrint('PROBE ${ro.debugCreator}');
          }
        }
        expect(error, isNull);
      });
    }
  }
}
