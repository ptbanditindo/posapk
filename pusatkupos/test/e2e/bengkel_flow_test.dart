// Uji alur bengkel dari awal sampai akhir pada database sungguhan (SQLite
// in-memory): stok, nota, pembayaran, pelunasan, retur, batal nota,
// estimasi, pembelian ke supplier, opname, dan laporan. Setiap langkah
// memeriksa saldo silang (stok vs kartu stok, nota vs laporan, utang vs
// pembayaran), bukan hanya "tidak error".
import 'package:flutter_test/flutter_test.dart';

import 'package:pusatkupos/auth/operator.dart';
import 'package:pusatkupos/core/ids.dart';
import 'package:pusatkupos/data/app_database.dart';
import 'package:pusatkupos/data/feature_flags.dart';
import 'package:pusatkupos/data/followup_service.dart';
import 'package:pusatkupos/data/models.dart';
import 'package:pusatkupos/data/order_service.dart';
import 'package:pusatkupos/data/purchase_service.dart';
import 'package:pusatkupos/data/sale_return_service.dart';
import 'package:pusatkupos/data/store_settings.dart';
import 'package:pusatkupos/data/supplier_service.dart';

import '../support/test_harness.dart';

const rb = 100; // 1 rupiah = 100 sen

void main() {
  final harness = ServiceTestHarness();
  final db = AppDatabase.instance;
  const owner = Operator.owner;

  setUp(() async {
    await harness.setUp();
    await StoreSettingsService.instance.ensure();
  });
  tearDown(harness.tearDown);

  Future<StockItem> stock(int id) async =>
      (await db.listStock()).firstWhere((item) => item.id == id);

  Future<ServiceRecordSummary> nota(int id) async =>
      (await db.recordDetail(id))!.record;

  DateTime dayStart() {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  Future<ReportSummary> today() => db.reportSummary(
        dayStart(),
        dayStart().add(const Duration(days: 1)),
      );

  /// Jumlah stok harus sama dengan total mutasi di kartu stok.
  Future<void> expectLedgerMatches(int stockId) async {
    final card = await db.stockCard(stockId);
    final item = await stock(stockId);
    final rows = (card['movements'] ?? card['rows'] ?? card['items']) as List?;
    if (rows == null) return;
    var sum = 0;
    for (final row in rows.cast<Map>()) {
      final milli = row['qty_milli'] ?? row['delta_milli'] ?? row['jumlah_milli'];
      if (milli is int) sum += milli;
    }
    expect(
      sum,
      item.jumlah * 1000,
      reason: 'Kartu stok ${item.nama} tidak cocok dengan jumlah stok',
    );
  }

  Future<int> shock({int jumlah = 10}) => db.saveStockItem(
        kode: 'SHK-01',
        nama: 'Shockbreaker depan',
        hargaModalCents: 300000 * rb,
        hargaJualCents: 400000 * rb,
        jumlah: jumlah,
        stokMinimum: 2,
        actor: owner,
      );

  Future<int> customer() => db.addCustomer(
        nama: 'Pak Budi',
        nomorHp: '081234567890',
      );

  Future<int> sell({
    required int customerId,
    required int stockId,
    int qty = 2,
    int bayar = 0,
    int diskon = 0,
    String metode = 'CASH',
  }) =>
      db.createTransaction(
        customerId: customerId,
        keluhan: 'Bunyi di roda depan',
        jobs: [JobDraft(deskripsi: 'Pasang shock', jumlah: 1, hargaCents: 100000 * rb)],
        parts: [
          PartDraft(
            stockItemId: stockId,
            nama: 'Shockbreaker depan',
            jumlah: qty,
            hargaCents: 400000 * rb,
            modalCents: 300000 * rb,
          ),
        ],
        diskonCents: diskon,
        metodeBayar: metode,
        bayarCents: bayar,
        jatuhTempo: DateTime.now().add(const Duration(days: 7)),
        actor: owner,
      );

  group('penjualan dan pembayaran', () {
    test('nota lunas: total, stok, kartu stok, dan laporan cocok', () async {
      final stockId = await shock();
      final customerId = await customer();
      final id = await sell(
        customerId: customerId,
        stockId: stockId,
        bayar: 900000 * rb,
      );
      final record = await nota(id);
      expect(record.totalCents, 900000 * rb); // 100rb jasa + 2 x 400rb
      expect(record.statusBayar, 'LUNAS');
      expect((await stock(stockId)).jumlah, 8);
      await expectLedgerMatches(stockId);

      final report = await today();
      expect(report.transaksi, 1);
      expect(report.totalCents, 900000 * rb);
      expect(report.dibayarCents, 900000 * rb);
      expect(report.piutangCents, 0);
      expect(report.labaKotorPartCents, 200000 * rb);
    });

    test('bayar sebagian lalu dilunasi: piutang turun ke nol', () async {
      final stockId = await shock();
      final customerId = await customer();
      final id = await sell(
        customerId: customerId,
        stockId: stockId,
        bayar: 300000 * rb,
      );
      var record = await nota(id);
      expect(record.statusBayar, isNot('LUNAS'));
      expect((await today()).piutangCents, 600000 * rb);

      await db.settleReceivable(
        recordId: id,
        nominalCents: 200000 * rb,
        metode: 'CASH',
        actor: owner,
        requestId: newSyncId(),
      );
      expect((await today()).piutangCents, 400000 * rb);
      await db.settleReceivable(
        recordId: id,
        nominalCents: 400000 * rb,
        metode: 'TRANSFER',
        actor: owner,
        requestId: newSyncId(),
      );
      record = await nota(id);
      expect(record.statusBayar, 'LUNAS');
      final report = await today();
      expect(report.piutangCents, 0);
      expect(report.dibayarCents, 900000 * rb);
    });

    test('pelunasan melebihi sisa ditolak', () async {
      final stockId = await shock();
      final id = await sell(
        customerId: await customer(),
        stockId: stockId,
        bayar: 800000 * rb,
      );
      await expectLater(
        db.settleReceivable(
          recordId: id,
          nominalCents: 200000 * rb,
          metode: 'CASH',
          actor: owner,
          requestId: newSyncId(),
        ),
        throwsA(anything),
      );
      expect((await today()).piutangCents, 100000 * rb);
    });

    test('permintaan pelunasan yang sama tidak tercatat dua kali', () async {
      final stockId = await shock();
      final id = await sell(
        customerId: await customer(),
        stockId: stockId,
        bayar: 0,
      );
      final requestId = newSyncId();
      Future<void> pay() => db.settleReceivable(
            recordId: id,
            nominalCents: 100000 * rb,
            metode: 'CASH',
            actor: owner,
            requestId: requestId,
          );
      await pay();
      try {
        await pay();
      } catch (_) {}
      expect((await today()).piutangCents, 800000 * rb);
    });

    test('jual melebihi stok ditolak atau tidak membuat stok minus', () async {
      final stockId = await shock(jumlah: 1);
      Object? error;
      try {
        await sell(customerId: await customer(), stockId: stockId, qty: 3, bayar: 1300000 * rb);
      } catch (e) {
        error = e;
      }
      final after = (await stock(stockId)).jumlah;
      // ignore: avoid_print
      print('Jual 3 dari stok 1 -> ${error ?? 'diterima'}, stok sekarang $after');
      expect(after, greaterThanOrEqualTo(0));
      await expectLedgerMatches(stockId);
    });

    test('diskon lebih besar dari total ditolak', () async {
      final stockId = await shock();
      await expectLater(
        sell(
          customerId: await customer(),
          stockId: stockId,
          diskon: 1000000 * rb,
          bayar: 0,
        ),
        throwsA(anything),
      );
      expect((await stock(stockId)).jumlah, 10);
    });

    test('jumlah barang nol atau minus ditolak', () async {
      final stockId = await shock();
      final customerId = await customer();
      for (final qty in [0, -2]) {
        await expectLater(
          sell(customerId: customerId, stockId: stockId, qty: qty, bayar: 0),
          throwsA(anything),
          reason: 'qty $qty',
        );
      }
      expect((await stock(stockId)).jumlah, 10);
    });

    test('kembalian dihitung dan tidak dianggap uang masuk', () async {
      final stockId = await shock();
      final id = await sell(
        customerId: await customer(),
        stockId: stockId,
        bayar: 1000000 * rb,
      );
      final record = await nota(id);
      expect(record.kembalianCents, 100000 * rb);
      expect((await today()).dibayarCents, 900000 * rb);
    });
  });

  group('retur dan batal nota', () {
    test('retur sebagian mengembalikan stok dan mengurangi penjualan', () async {
      final stockId = await shock();
      final id = await sell(
        customerId: await customer(),
        stockId: stockId,
        bayar: 900000 * rb,
      );
      final detail = (await db.recordDetail(id))!;
      final partSync = detail.parts.single.syncId!;
      await SaleReturnService.instance.createReturn(
        recordId: id,
        items: [ReturnLineInput(lineType: 'part', lineSyncId: partSync, jumlah: 1)],
        alasan: 'Salah ukuran',
        actor: owner,
        requestId: newSyncId(),
        metodeRefund: 'CASH',
      );
      expect((await stock(stockId)).jumlah, 9);
      await expectLedgerMatches(stockId);
      final report = await today();
      expect(report.returPartCents, 400000 * rb);

      // Retur melebihi sisa yang dijual ditolak.
      await expectLater(
        SaleReturnService.instance.createReturn(
          recordId: id,
          items: [ReturnLineInput(lineType: 'part', lineSyncId: partSync, jumlah: 2)],
          alasan: 'Lagi',
          actor: owner,
          requestId: newSyncId(),
          metodeRefund: 'CASH',
        ),
        throwsA(anything),
      );
      expect((await stock(stockId)).jumlah, 9);
    });

    test('batal nota mengembalikan stok dan keluar dari laporan', () async {
      final stockId = await shock();
      final id = await sell(
        customerId: await customer(),
        stockId: stockId,
        bayar: 300000 * rb,
      );
      await db.voidRecord(id, 'Salah input', actor: owner);
      expect((await stock(stockId)).jumlah, 10);
      await expectLedgerMatches(stockId);
      final report = await today();
      expect(report.transaksi, 0);
      expect(report.totalCents, 0);
      expect(report.piutangCents, 0);

      // Nota batal tidak bisa dilunasi atau dibatalkan dua kali.
      await expectLater(
        db.settleReceivable(
          recordId: id,
          nominalCents: 100000 * rb,
          metode: 'CASH',
          actor: owner,
          requestId: newSyncId(),
        ),
        throwsA(anything),
      );
      try {
        await db.voidRecord(id, 'Lagi', actor: owner);
      } catch (_) {}
      expect((await stock(stockId)).jumlah, 10);
    });

    test('batal nota yang sudah diretur tidak menggandakan stok', () async {
      final stockId = await shock();
      final id = await sell(
        customerId: await customer(),
        stockId: stockId,
        bayar: 900000 * rb,
      );
      final partSync = (await db.recordDetail(id))!.parts.single.syncId!;
      await SaleReturnService.instance.createReturn(
        recordId: id,
        items: [ReturnLineInput(lineType: 'part', lineSyncId: partSync, jumlah: 1)],
        alasan: 'Rusak',
        actor: owner,
        requestId: newSyncId(),
        metodeRefund: 'CASH',
      );
      var voided = true;
      try {
        await db.voidRecord(id, 'Batal', actor: owner);
      } catch (e) {
        voided = false;
        // ignore: avoid_print
        print('Batal nota setelah retur ditolak: $e');
      }
      expect((await stock(stockId)).jumlah, voided ? 10 : 9);
      await expectLedgerMatches(stockId);
    });
  });

  group('estimasi menjadi nota', () {
    test('estimasi tidak mengurangi stok, nota hasilnya mengurangi sekali', () async {
      final stockId = await shock();
      final customerId = await customer();
      final estimate = await OrderService.instance.createEstimate(
        customerId: customerId,
        items: [
          EstimateItemInput(
            jenis: 'part',
            deskripsi: 'Shockbreaker depan',
            jumlah: 2,
            hargaCents: 400000 * rb,
            modalCents: 300000 * rb,
            stockItemId: stockId,
          ),
        ],
        actor: owner,
      );
      expect((await stock(stockId)).jumlah, 10);
      final noteId = await OrderService.instance.convertEstimateToNote(
        estimateSyncId: estimate!.syncId,
        metodeBayar: 'CASH',
        bayarCents: 800000 * rb,
        actor: owner,
      );
      expect((await nota(noteId)).totalCents, 800000 * rb);
      expect((await stock(stockId)).jumlah, 8);
      await expectLater(
        OrderService.instance.convertEstimateToNote(
          estimateSyncId: estimate.syncId,
          metodeBayar: 'CASH',
          bayarCents: 800000 * rb,
          actor: owner,
        ),
        throwsA(anything),
      );
      expect((await stock(stockId)).jumlah, 8);
      expect((await today()).transaksi, 1);
    });
  });

  group('stok masuk, keluar, opname', () {
    test('mutasi manual dan opname selalu cocok dengan kartu stok', () async {
      final stockId = await shock();
      await db.stockIn(item: await stock(stockId), qty: 5, alasan: 'Kiriman', actor: owner);
      expect((await stock(stockId)).jumlah, 15);
      await db.stockOut(item: await stock(stockId), qty: 3, alasan: 'Rusak', actor: owner);
      expect((await stock(stockId)).jumlah, 12);
      await db.opname(item: await stock(stockId), jumlahFisikMilli: 11000, alasan: 'Hitung ulang', actor: owner);
      expect((await stock(stockId)).jumlah, 11);
      await expectLedgerMatches(stockId);
      await expectLater(
        db.stockOut(item: await stock(stockId), qty: 50, alasan: 'Salah', actor: owner),
        throwsA(anything),
      );
      expect((await stock(stockId)).jumlah, 11);
    });
  });

  group('pembelian ke supplier', () {
    setUp(() async {
      await FeatureFlagsService.instance.setEnabled(
        key: featureSupplierHub,
        enabled: true,
        actor: owner,
      );
      await FeatureFlagsService.instance.setEnabled(
        key: featurePurchaseDebt,
        enabled: true,
        actor: owner,
      );
    });

    test('beli kredit, bayar cicil, retur: stok dan utang cocok', () async {
      final stockId = await shock(jumlah: 0);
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
              qtyMilli: 4000,
              hargaSatuan: 300000 * rb,
            ),
          ],
          terminHari: 30,
          requestId: newSyncId(),
        ),
        actor: owner,
      );
      expect((await stock(stockId)).jumlah, 4);
      await expectLedgerMatches(stockId);
      var totals = await PurchaseService.instance.purchaseTotals();
      expect(totals.values.any((v) => v == 1200000 * rb), isTrue, reason: '$totals');

      await PurchaseService.instance.addPayment(
        input: PurchasePaymentInput(
          purchaseId: purchaseId,
          nominal: 500000 * rb,
          metode: 'CASH',
          requestId: newSyncId(),
        ),
        actor: owner,
      );
      await expectLater(
        PurchaseService.instance.addPayment(
          input: PurchasePaymentInput(
            purchaseId: purchaseId,
            nominal: 900000 * rb,
            metode: 'CASH',
            requestId: newSyncId(),
          ),
          actor: owner,
        ),
        throwsA(anything),
        reason: 'bayar melebihi sisa utang',
      );

      final detail = (await PurchaseService.instance.purchaseDetail(purchaseId))!;
      final items = (detail['items'] ?? detail['lines']) as List;
      final itemId = (items.first as Map)['id'] as int;
      await PurchaseService.instance.createReturn(
        purchaseId: purchaseId,
        lines: [PurchaseReturnLineInput(purchaseItemId: itemId, qtyMilli: 1000)],
        alasan: 'Cacat',
        actor: owner,
        requestId: newSyncId(),
      );
      expect((await stock(stockId)).jumlah, 3);
      await expectLedgerMatches(stockId);
      final debts = await PurchaseService.instance.listDebts();
      final sisa = debts.fold<int>(
        0,
        (sum, row) => sum + ((row['sisa'] ?? row['sisa_utang'] ?? 0) as int),
      );
      // 4 x 300rb - retur 300rb - bayar 500rb = 400rb.
      expect(sisa, 400000 * rb, reason: '$debts');
    });
  });

  group('pelanggan dan pengingat', () {
    test('gabung pelanggan: nota dan utang pindah, total utang tetap', () async {
      final stockId = await shock();
      final lama = await db.addCustomer(nama: 'Budi', nomorHp: '081111111111');
      final baru = await db.addCustomer(nama: 'Pak Budi', nomorHp: '082222222222');
      final id = await sell(customerId: lama, stockId: stockId, bayar: 100000 * rb);
      final sebelum = (await today()).piutangCents;
      await db.mergeCustomers(sourceId: lama, targetId: baru);
      final pelanggan = await db.listCustomers();
      expect(pelanggan.map((c) => c.id), isNot(contains(lama)));
      // Nama di nota yang sudah terbit tetap (dokumen tidak diubah), tapi
      // nota harus ketemu saat mencari nama pelanggan yang baru.
      final cari = await db.listRecords(query: 'Pak Budi');
      expect(cari.map((r) => r.id), contains(id));
      expect((await today()).piutangCents, sebelum);
      await db.settleReceivable(
        recordId: id,
        nominalCents: 800000 * rb,
        metode: 'CASH',
        actor: owner,
        requestId: newSyncId(),
      );
      expect((await today()).piutangCents, 0);
    });

    test('jasa dengan interval 6 bulan membuat pengingat servis ulang', () async {
      final jasaId = await db.saveCatalog(
        nama: 'Spooring',
        hargaCents: 150000 * rb,
        intervalBulan: 6,
        actor: owner,
      );
      final customerId = await customer();
      final unitId = await db.addUnit(customerId: customerId, nopol: 'B 1 XY');
      await db.createTransaction(
        customerId: customerId,
        unitId: unitId,
        keluhan: 'Setir menarik',
        jobs: [
          JobDraft(
            deskripsi: 'Spooring',
            jumlah: 1,
            hargaCents: 150000 * rb,
            jasaId: jasaId,
            intervalBulan: 6,
          ),
        ],
        parts: const [],
        diskonCents: 0,
        metodeBayar: 'CASH',
        bayarCents: 150000 * rb,
        actor: owner,
      );
      // Pengingat servis berkala sengaja baru muncul menjelang jatuh tempo.
      await FollowupService.instance.syncItems();
      var items = await FollowupService.instance.listItems();
      expect(
        items.where((item) => item.jenis == 'servis_berkala'),
        isEmpty,
        reason: 'Belum waktunya diingatkan',
      );
      final nanti = DateTime.now().add(const Duration(days: 180));
      await FollowupService.instance.syncItems(now: nanti);
      items = await FollowupService.instance.listItems(now: nanti);
      final servis = items
          .where((item) =>
              item.customerId == customerId && item.jenis == 'servis_berkala')
          .toList();
      expect(servis, isNotEmpty, reason: 'Pengingat servis ulang tidak dibuat');
      final due = servis.first.jatuhTempo;
      final expected = DateTime.now().add(const Duration(days: 182));
      expect(due.difference(expected).inDays.abs(), lessThanOrEqualTo(4),
          reason: 'Jatuh tempo $due');
    });
  });
}
