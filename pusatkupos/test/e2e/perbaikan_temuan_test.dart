// Tes untuk temuan di docs/PEMAHAMAN_KODE.md. Setiap tes menjalankan
// skenario yang dulu gagal, lalu memeriksa isi database atau hasilnya.
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pusatkupos/auth/operator.dart';
import 'package:pusatkupos/core/ids.dart';
import 'package:pusatkupos/data/app_database.dart';
import 'package:pusatkupos/data/feature_flags.dart';
import 'package:pusatkupos/data/models.dart';
import 'package:pusatkupos/data/period_closing_service.dart';
import 'package:pusatkupos/data/purchase_service.dart';
import 'package:pusatkupos/data/sale_return_service.dart';
import 'package:pusatkupos/data/secure_store.dart';
import 'package:pusatkupos/data/store_settings.dart';
import 'package:pusatkupos/data/supplier_service.dart';
import 'package:pusatkupos/data/pairing_service.dart';
import 'package:pusatkupos/data/stock_ledger.dart';
import 'package:pusatkupos/sync/crypto.dart';
import 'package:pusatkupos/sync/store_key_ring.dart';
import 'package:pusatkupos/sync/sync_secrets.dart';
import 'package:pusatkupos/sync/sync_service.dart';

import '../support/test_harness.dart';

const rb = 100; // 1 rupiah = 100 sen

void main() {
  final harness = ServiceTestHarness();
  final db = AppDatabase.instance;
  const owner = Operator.owner;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    await harness.setUp();
    await StoreSettingsService.instance.ensure();
  });
  tearDown(harness.tearDown);

  Future<int> shock({int jumlah = 10}) => db.saveStockItem(
        kode: 'SHK-01',
        nama: 'Shockbreaker depan',
        hargaModalCents: 300000 * rb,
        hargaJualCents: 400000 * rb,
        jumlah: jumlah,
        stokMinimum: 0,
        actor: owner,
      );

  Future<int> sell({
    required int stockId,
    required int bayar,
    String metode = 'CASH',
    int qty = 2,
  }) async {
    final customerId = await db.addCustomer(
      nama: 'Pak Budi ${newSyncId().substring(0, 6)}',
      nomorHp: '0812${DateTime.now().microsecondsSinceEpoch % 100000000}',
    );
    return db.createTransaction(
      customerId: customerId,
      keluhan: 'Bunyi di roda depan',
      jobs: [
        JobDraft(deskripsi: 'Pasang shock', jumlah: 1, hargaCents: 100000 * rb),
      ],
      parts: [
        PartDraft(
          stockItemId: stockId,
          nama: 'Shockbreaker depan',
          jumlah: qty,
          hargaCents: 400000 * rb,
          modalCents: 300000 * rb,
        ),
      ],
      diskonCents: 0,
      metodeBayar: metode,
      bayarCents: bayar,
      jatuhTempo: DateTime.now().add(const Duration(days: 7)),
      actor: owner,
    );
  }

  Future<Map<String, int>> refundsByMethod(int recordId) async {
    final rows = await db.db.rawQuery(
      "SELECT metode, SUM(-nominal) AS total FROM service_payments "
      "WHERE service_record_id = ? AND jenis = 'REFUND' AND request_id "
      "LIKE 'void-%' GROUP BY metode",
      [recordId],
    );
    return {
      for (final row in rows) '${row['metode']}': (row['total'] as num).toInt(),
    };
  }

  group('pembelian ke supplier', () {
    setUp(() async {
      for (final key in [featureSupplierHub, featurePurchaseDebt]) {
        await FeatureFlagsService.instance.setEnabled(
          key: key,
          enabled: true,
          actor: owner,
        );
      }
    });

    test('pembelian kemarin dan hari ini sama-sama tersimpan', () async {
      final stockId = await shock(jumlah: 0);
      final supplierId = await SupplierService.instance.saveSupplier(
        nama: 'Toko Onderdil Jaya',
        actor: owner,
      );
      Future<int> beli(DateTime tanggal) =>
          PurchaseService.instance.createPurchase(
            input: PurchaseInput(
              supplierId: supplierId,
              tanggal: tanggal,
              lines: [
                PurchaseLineInput(
                  stockItemId: stockId,
                  qtyMilli: 1000,
                  hargaSatuan: 300000 * rb,
                ),
              ],
              terminHari: 30,
              requestId: newSyncId(),
            ),
            actor: owner,
          );
      final now = DateTime.now();
      await beli(now.subtract(const Duration(days: 1)));
      // Dulu gagal di sini: nomor hari ini sama dengan nomor kemarin.
      await beli(now);
      await beli(now);
      final rows = await db.db.query(
        'supplier_purchases',
        columns: ['no_pembelian'],
      );
      final numbers = rows.map((row) => '${row['no_pembelian']}').toList();
      expect(numbers.toSet(), hasLength(3), reason: '$numbers');
      final today =
          '${now.year}${now.month.toString().padLeft(2, '0')}'
          '${now.day.toString().padLeft(2, '0')}';
      expect(numbers.where((no) => no.contains(today)), hasLength(2));
    });
  });

  group('batal nota mengembalikan uang per cara bayar', () {
    test('bayar campur tunai dan transfer kembali ke masing-masing', () async {
      final stockId = await shock();
      // Total 900 ribu: 300 ribu tunai di kasir, 600 ribu transfer kemudian.
      final id = await sell(stockId: stockId, bayar: 300000 * rb);
      await db.settleReceivable(
        recordId: id,
        nominalCents: 600000 * rb,
        metode: 'TRANSFER',
        actor: owner,
        requestId: newSyncId(),
      );
      await db.voidRecord(id, 'Salah input', actor: owner);
      expect(await refundsByMethod(id), {
        'CASH': 300000 * rb,
        'TRANSFER': 600000 * rb,
      });
      final kas = await db.db.rawQuery(
        "SELECT metode, SUM(nominal) AS total FROM cash_ledger "
        "WHERE kategori = 'REFUND' GROUP BY metode",
      );
      expect(
        {for (final row in kas) '${row['metode']}': row['total']},
        {'CASH': -300000 * rb, 'TRANSFER': -600000 * rb},
      );
    });

    test('nota yang sudah diretur tidak bisa dibatalkan', () async {
      final stockId = await shock();
      final id = await sell(stockId: stockId, bayar: 900000 * rb);
      final detail = await db.recordDetail(id);
      await SaleReturnService.instance.createReturn(
        recordId: id,
        items: [
          ReturnLineInput(
            lineType: 'part',
            lineSyncId: detail!.parts.single.syncId!,
            jumlah: 1,
          ),
        ],
        alasan: 'Salah ukuran',
        actor: owner,
        requestId: newSyncId(),
        metodeRefund: 'CASH',
      );
      await expectLater(
        db.voidRecord(id, 'Batal', actor: owner),
        throwsA(isA<StateError>()),
      );
      expect(await refundsByMethod(id), isEmpty);
    });

    test('batal nota dua kali tidak membuat refund ganda', () async {
      final stockId = await shock();
      final id = await sell(stockId: stockId, bayar: 900000 * rb);
      await db.voidRecord(id, 'Batal', actor: owner);
      // Ketuk batal kedua kali tidak boleh mengembalikan uang lagi.
      try {
        await db.voidRecord(id, 'Lagi', actor: owner);
      } on Object {
        // Boleh ditolak, boleh diabaikan; yang penting tidak ada refund baru.
      }
      expect(await refundsByMethod(id), {'CASH': 900000 * rb});
    });
  });

  group('tutup buku', () {
    test('bulan berjalan ditolak, bulan lalu boleh', () async {
      await SecureStore.instance.write('owner.signing.private', 'uji');
      final now = DateTime.now();
      String periode(DateTime date) =>
          '${date.year}-${date.month.toString().padLeft(2, '0')}';
      await expectLater(
        PeriodClosingService.instance.close(periode(now)),
        throwsA(isA<StateError>()),
      );
      final bulanLalu = DateTime(now.year, now.month, 0);
      final result =
          await PeriodClosingService.instance.close(periode(bulanLalu));
      expect(result.periode, periode(bulanLalu));
    });
  });

  group('kunci enkripsi per toko', () {
    StoreKeyRing ring(int seed) => StoreKeyRing(
          activeVersion: 1,
          keys: {1: List<int>.generate(32, (i) => (i + seed) % 256)},
        );

    test('cincin kunci toko A tidak menimpa toko B', () async {
      await SyncSecrets.instance.write(
        'sync.store_key_ring',
        ring(1).toJson(),
        storeId: 'toko-a',
      );
      await SyncSecrets.instance.write(
        'sync.store_key_ring',
        ring(2).toJson(),
        storeId: 'toko-b',
      );
      final a = await SyncSecrets.instance.read(
        'sync.store_key_ring',
        storeId: 'toko-a',
      );
      final b = await SyncSecrets.instance.read(
        'sync.store_key_ring',
        storeId: 'toko-b',
      );
      expect(StoreKeyRing.fromJson(a!).active, ring(1).active);
      expect(StoreKeyRing.fromJson(b!).active, ring(2).active);
    });

    test('cincin global lama milik toko lain tidak dipakai', () async {
      // Versi lama menyimpan satu cincin global yang terakhir ditulis toko B.
      await SecureStore.instance.write('sync.store_key_ring', ring(2).toJson());
      await SyncSecrets.instance.write(
        'sync.store_key',
        b64e(ring(1).active),
        storeId: 'toko-a',
      );
      final result = await SyncService.instance.storeKeyRing(storeId: 'toko-a');
      expect(result!.active, ring(1).active);
    });

    test('cincin global lama milik toko ini tetap dipakai', () async {
      final lama = ring(1).withKey(2, ring(5).active, activate: true);
      await SecureStore.instance.write('sync.store_key_ring', lama.toJson());
      await SyncSecrets.instance.write(
        'sync.store_key',
        b64e(lama.active),
        storeId: 'toko-a',
      );
      final result = await SyncService.instance.storeKeyRing(storeId: 'toko-a');
      // Versi kunci lama ikut terbawa agar data lama tetap bisa dibuka.
      expect(result!.keys.keys.toSet(), {1, 2});
    });
  });

  // --- Temuan verifikasi tahap kedua -------------------------------------

  Future<Map<String, Object?>> balance(int stockId) async {
    final sync = (await db.db.query(
      'stock_items',
      columns: ['sync_id'],
      where: 'id = ?',
      whereArgs: [stockId],
    ))
        .first['sync_id'];
    return (await db.db.query(
      'stock_balances',
      where: 'stock_sync_id = ?',
      whereArgs: [sync],
    ))
        .first;
  }

  test('modal rata-rata tidak melonjak setelah stok minus ditutup', () async {
    final stockId = await db.saveStockItem(
      kode: 'OLI-01',
      nama: 'Oli mesin',
      hargaModalCents: 1000 * rb,
      hargaJualCents: 1500 * rb,
      jumlah: 0,
      stokMinimum: 0,
      actor: owner,
    );
    await db.db.transaction((txn) async {
      await StockLedger.instance.apply(
        txn,
        stockItemId: stockId,
        jenis: 'KELUAR',
        deltaMilli: -5000,
        sumberEntity: 'uji',
        sumberSyncId: newSyncId(),
        allowNegative: true,
      );
      await StockLedger.instance.apply(
        txn,
        stockItemId: stockId,
        jenis: 'MASUK',
        deltaMilli: 10000,
        unitCostCents: 1000 * rb,
        sumberEntity: 'uji',
        sumberSyncId: newSyncId(),
      );
    });
    final row = await balance(stockId);
    // Dulu 2.000: nilai 10 barang dibagi sisa 5.
    expect(row['avg_cost_cents'], 1000 * rb);
    expect(row['qty_milli'], 5000);
  });

  test('batal pembelian mengembalikan nilai stok ke semula', () async {
    for (final key in [featureSupplierHub, featurePurchaseDebt]) {
      await FeatureFlagsService.instance.setEnabled(
        key: key,
        enabled: true,
        actor: owner,
      );
    }
    final stockId = await db.saveStockItem(
      kode: 'KMP-01',
      nama: 'Kampas rem',
      hargaModalCents: 1000 * rb,
      hargaJualCents: 1500 * rb,
      jumlah: 10,
      stokMinimum: 0,
      actor: owner,
    );
    final supplierId = await SupplierService.instance.saveSupplier(
      nama: 'Toko Onderdil Jaya',
      actor: owner,
    );
    final purchaseId = await PurchaseService.instance.createPurchase(
      input: PurchaseInput(
        supplierId: supplierId,
        lines: [
          PurchaseLineInput(
            stockItemId: stockId,
            qtyMilli: 10000,
            hargaSatuan: 3000 * rb,
          ),
        ],
        terminHari: 30,
        requestId: newSyncId(),
      ),
      actor: owner,
    );
    expect((await balance(stockId))['avg_cost_cents'], 2000 * rb);
    await PurchaseService.instance.voidPurchase(
      purchaseId: purchaseId,
      reason: 'Salah supplier',
      actor: owner,
    );
    final row = await balance(stockId);
    expect(row['qty_milli'], 10000);
    // Dulu 2.000: barang keluar dinilai rata-rata, bukan harga belinya.
    expect(row['avg_cost_cents'], 1000 * rb);
    expect(row['value_cents'], 10000 * rb);
  });

  test('pengaturan toko dibaca dari toko sinkron, bukan baris bawaan',
      () async {
    final bawaan = await StoreSettingsService.instance.ensure();
    await db.db.insert('store_settings', {
      ...(await db.db.query('store_settings')).first,
      'store_id': 'toko-pemilik',
      'sync_id': newSyncId(),
      'zona_waktu': 'Asia/Makassar',
      'updated_at': DateTime(2020).toIso8601String(),
    });
    await db.setSetting('sync.store_id', 'toko-pemilik');
    final dipakai = await StoreSettingsService.instance.read();
    expect(dipakai!.storeId, 'toko-pemilik');
    expect(dipakai.zonaWaktu, 'Asia/Makassar');
    expect(bawaan.storeId, isNot('toko-pemilik'));
  });

  test('akses akun karyawan diambil dari payload bertanda tangan', () {
    final dariRelay = {
      'sync_id': 'akun-1',
      'role_base': 'OWNER',
      'extra_permissions': ['semua'],
      'store_ids': ['toko-a', 'toko-b'],
      'aktif': true,
      'password_hash': 'h',
    };
    final ditandatangani = {
      'account_sync_id': 'akun-1',
      'role_base': 'KASIR',
      'extra_permissions': ['buat_nota'],
      'store_ids': ['toko-a'],
      'aktif': false,
    };
    final hasil = applySignedAccess(dariRelay, ditandatangani);
    expect(hasil['role_base'], 'KASIR');
    expect(hasil['extra_permissions'], ['buat_nota']);
    expect(hasil['store_ids'], ['toko-a']);
    expect(hasil['aktif'], false);
    expect(hasil['password_hash'], 'h');
  });
}
