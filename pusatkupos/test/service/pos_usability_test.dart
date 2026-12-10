import 'package:flutter_test/flutter_test.dart';

import 'package:pusatkupos/core/dates.dart';
import 'package:pusatkupos/core/ids.dart';

import 'package:pusatkupos/auth/operator.dart';
import 'package:pusatkupos/data/app_database.dart';
import 'package:pusatkupos/data/models.dart';
import 'package:pusatkupos/data/order_service.dart';
import 'package:pusatkupos/data/store_settings.dart';

import '../support/test_harness.dart';

void main() {
  final harness = ServiceTestHarness();

  setUp(() async {
    await harness.setUp();
    await StoreSettingsService.instance.ensure();
  });
  tearDown(harness.tearDown);

  Future<int> customer() => AppDatabase.instance.addCustomer(
    nama: 'Pak Budi',
    nomorHp: '081234567890',
  );

  group('nego harga dari daftar tarif di kasir', () {
    test('jasa dari daftar tarif boleh ditawar turun dengan alasan', () async {
      final jasaId = await AppDatabase.instance.saveCatalog(
        nama: 'Spooring',
        hargaCents: 15000000,
        actor: Operator.owner,
      );
      final customerId = await customer();
      final id = await AppDatabase.instance.createTransaction(
        customerId: customerId,
        keluhan: 'Setir getar',
        jobs: [
          JobDraft(
            deskripsi: 'Spooring',
            jumlah: 1,
            hargaCents: 12500000,
            jasaId: jasaId,
            hargaTerdaftarCents: 15000000,
            alasanDiskon: 'Langganan',
          ),
        ],
        parts: const [],
        diskonCents: 0,
        metodeBayar: 'CASH',
        bayarCents: 12500000,
        actor: Operator.owner,
      );
      final job = (await harness.db.query(
        'service_jobs',
        where: 'service_record_id = ?',
        whereArgs: [id],
      )).single;
      expect(job['harga_jual_terdaftar'], 15000000);
      final detail = await AppDatabase.instance.recordDetail(id);
      expect(detail!.record.totalCents, 12500000);
    });

    test('harga di atas tarif tetap ditolak sebagai tarif basi', () async {
      final jasaId = await AppDatabase.instance.saveCatalog(
        nama: 'Balancing',
        hargaCents: 5000000,
        actor: Operator.owner,
      );
      final customerId = await customer();
      await expectLater(
        AppDatabase.instance.createTransaction(
          customerId: customerId,
          keluhan: 'Getar',
          jobs: [
            JobDraft(
              deskripsi: 'Balancing',
              jumlah: 1,
              hargaCents: 6000000,
              jasaId: jasaId,
              hargaTerdaftarCents: 6000000,
            ),
          ],
          parts: const [],
          diskonCents: 0,
          metodeBayar: 'CASH',
          bayarCents: 6000000,
          actor: Operator.owner,
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('estimasi juga menerima nego jasa dan part dari daftar', () async {
      final jasaId = await AppDatabase.instance.saveCatalog(
        nama: 'Ganti shock depan',
        hargaCents: 10000000,
        actor: Operator.owner,
      );
      final stockId = await AppDatabase.instance.saveStockItem(
        kode: 'SHK-01',
        nama: 'Shockbreaker depan',
        hargaModalCents: 30000000,
        hargaJualCents: 40000000,
        jumlah: 4,
        stokMinimum: 0,
        actor: Operator.owner,
      );
      final customerId = await customer();
      final record = await OrderService.instance.createEstimate(
        customerId: customerId,
        items: [
          EstimateItemInput(
            jenis: 'jasa',
            deskripsi: 'Ganti shock depan',
            jumlah: 1,
            hargaCents: 9000000,
            modalCents: 0,
            jasaId: jasaId,
            hargaTerdaftarCents: 10000000,
          ),
          EstimateItemInput(
            jenis: 'part',
            deskripsi: 'Shockbreaker depan',
            jumlah: 2,
            hargaCents: 38000000,
            modalCents: 30000000,
            stockItemId: stockId,
            hargaTerdaftarCents: 40000000,
          ),
        ],
        jenisTransaksi: transactionServisLangsung,
        diskonCents: 0,
        alasanDiskon: 'Pelanggan lama',
        actor: Operator.owner,
      );
      expect(record, isNotNull);
      expect(record!.totalCents, 9000000 + 2 * 38000000);
    });
  });

  group('input manual dari kasir', () {
    test('kode barang otomatis berurutan', () async {
      final db = AppDatabase.instance;
      expect(await db.nextStockCode(), 'BRG-0001');
      await db.saveStockItem(
        kode: await db.nextStockCode(),
        nama: 'Shockbreaker belakang',
        hargaModalCents: 0,
        hargaJualCents: 35000000,
        jumlah: 2,
        stokMinimum: 0,
        actor: Operator.owner,
      );
      expect(await db.nextStockCode(), 'BRG-0002');
    });

    test('jenis unit ketikan sendiri diingat, katalog tidak ikut', () async {
      final db = AppDatabase.instance;
      final customerId = await customer();
      await db.addUnit(customerId: customerId, unitType: 'Shockbreaker');
      await db.addUnit(customerId: customerId, unitType: 'Shockbreaker');
      await db.addUnit(customerId: customerId, unitType: 'Per daun');
      await db.addUnit(customerId: customerId, unitType: 'MOBIL');
      expect(await db.listCustomUnitTypes(), ['Shockbreaker', 'Per daun']);
      final units = await db.listUnits(customerId);
      expect(
        units.map((u) => u.displayLabel),
        containsAll(['Shockbreaker', 'Per daun', 'Mobil']),
      );
    });

    test('penjualan lunas boleh tanpa pelanggan, kredit tetap wajib', () async {
      final db = AppDatabase.instance;
      final stockId = await db.saveStockItem(
        kode: 'OLI-01',
        nama: 'Oli',
        hargaModalCents: 4000000,
        hargaJualCents: 5000000,
        jumlah: 3,
        stokMinimum: 0,
        actor: Operator.owner,
      );
      PartDraft oli() => PartDraft(
        stockItemId: stockId,
        nama: 'Oli',
        jumlah: 1,
        hargaCents: 5000000,
        modalCents: 4000000,
      );
      final id = await db.createTransaction(
        keluhan: 'Jual oli',
        jobs: const [],
        parts: [oli()],
        diskonCents: 0,
        metodeBayar: 'CASH',
        bayarCents: 5000000,
        sparepartOnly: true,
        actor: Operator.owner,
      );
      expect((await db.recordDetail(id))!.record.statusBayar, 'LUNAS');
      await expectLater(
        db.createTransaction(
          keluhan: 'Jual oli utang',
          jobs: const [],
          parts: [oli()],
          diskonCents: 0,
          metodeBayar: 'CASH',
          bayarCents: 0,
          sparepartOnly: true,
          jatuhTempo: DateTime.now().add(const Duration(days: 7)),
          actor: Operator.owner,
        ),
        throwsA(isA<StateError>()),
      );
    });
  });

  test('gabung pelanggan ikut memindahkan estimasi dan order kerja', () async {
    final db = AppDatabase.instance;
    final lama = await db.addCustomer(nama: 'Budi', nomorHp: '081111111111');
    final baru = await db.addCustomer(nama: 'Budi S', nomorHp: '082222222222');
    Future<String> syncOf(int id) async =>
        '${(await harness.db.query('customers', columns: ['sync_id'], where: 'id = ?', whereArgs: [id])).single['sync_id']}';
    final lamaSync = await syncOf(lama);
    final estimate = await OrderService.instance.createEstimate(
      customerId: lama,
      items: [
        EstimateItemInput(
          jenis: 'jasa',
          deskripsi: 'Spooring',
          jumlah: 1,
          hargaCents: 15000000,
          modalCents: 0,
        ),
      ],
      jenisTransaksi: transactionServisLangsung,
      diskonCents: 0,
      actor: Operator.owner,
    );
    final now = nowIso();
    await harness.db.insert('work_orders', {
      'sync_id': newSyncId(),
      'customer_sync_id': lamaSync,
      'keluhan': 'Bunyi kaki-kaki',
      'waktu_masuk': now,
      'created_at': now,
      'updated_at': now,
    });

    final movedEstimates = <String>[];
    final movedOrders = <String>[];
    await db.mergeCustomers(
      sourceId: lama,
      targetId: baru,
      enqueueEstimate: (txn, syncId) async => movedEstimates.add(syncId),
      enqueueWorkOrder: (txn, syncId) async => movedOrders.add(syncId),
    );

    final baruSync = await syncOf(baru);
    final estimateRow = (await harness.db.query(
      'estimates',
      where: 'nomor_estimasi = ?',
      whereArgs: [estimate!.nomorEstimasi],
    )).single;
    expect(estimateRow['customer_sync_id'], baruSync);
    final orders = await harness.db.query(
      'work_orders',
      where: 'customer_sync_id = ?',
      whereArgs: [lamaSync],
    );
    expect(orders, isEmpty);
    expect(movedEstimates, hasLength(1));
    expect(movedOrders, hasLength(1));
  });
}
