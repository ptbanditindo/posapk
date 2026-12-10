import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pusatkupos/auth/operator.dart';
import 'package:pusatkupos/data/app_database.dart';
import 'package:pusatkupos/data/bengkel_profiles.dart';
import 'package:pusatkupos/data/store_settings.dart';

import 'package:pusatkupos/ui/widgets/unit_form_dialog.dart';

import '../support/test_harness.dart';

StoreSettings _withSpesialisasi(StoreSettings s, List<String> codes) =>
    StoreSettings(
      storeId: s.storeId,
      syncId: s.syncId,
      types: s.types,
      stages: s.stages,
      simpanEstimasiLepas: s.simpanEstimasiLepas,
      approvalDiscount: s.approvalDiscount,
      vehicleRequired: s.vehicleRequired,
      approverMode: s.approverMode,
      approverEmployeeSyncId: s.approverEmployeeSyncId,
      rolePermissions: s.rolePermissions,
      preset: s.preset,
      pajakAktif: s.pajakAktif,
      pajakMode: s.pajakMode,
      pajakPersenBp: s.pajakPersenBp,
      pajakPenanggung: s.pajakPenanggung,
      zonaWaktu: s.zonaWaktu,
      spesialisasi: codes,
      syncHlcWall: s.syncHlcWall,
      syncHlcCounter: s.syncHlcCounter,
    );

void main() {
  group('katalog jenis bengkel', () {
    test('10 jenis dengan kode unik dan jenis unit yang dikenal', () {
      expect(bengkelProfiles, hasLength(10));
      final codes = bengkelProfiles.map((p) => p.code).toSet();
      expect(codes, hasLength(10));
      final known = unitTypeInfos.map((u) => u.code).toSet();
      for (final profile in bengkelProfiles) {
        expect(profile.jasa, isNotEmpty, reason: profile.code);
        expect(
          profile.jasa.map((j) => j.nama.toLowerCase()).toSet(),
          hasLength(profile.jasa.length),
          reason: 'nama jasa ganda di ${profile.code}',
        );
        for (final unit in profile.unitTypes) {
          expect(known, contains(unit), reason: '${profile.code}: $unit');
        }
      }
    });

    test(
      'normalisasi membuang kode asing/ganda dan mengikuti urutan katalog',
      () {
        expect(
          normalizeSpesialisasi([
            bengkelKnalpot,
            'asing',
            bengkelRadiator,
            bengkelKnalpot,
          ]),
          [bengkelRadiator, bengkelKnalpot],
        );
        expect(decodeSpesialisasi('["mesin","x"]'), [bengkelMesin]);
        expect(decodeSpesialisasi('rusak'), isEmpty);
        expect(decodeSpesialisasi(null), isEmpty);
      },
    );

    test('pilihan jenis unit mengikuti jenis bengkel', () {
      final semua = unitTypeChoices(const []).map((u) => u.code).toList();
      expect(semua, containsAll([unitRadiator, unitKakiKaki, unitKnalpot]));
      expect(semua.first, unitMobil);
      expect(semua.last, unitSparepart);

      final kakiKaki = unitTypeChoices(const [bengkelTransmisiKakiKaki])
          .map((u) => u.code)
          .toList();
      expect(kakiKaki, containsAll([unitMobil, unitKakiKaki, unitTransmisi]));
      expect(kakiKaki, isNot(contains(unitRadiator)));
      expect(kakiKaki, isNot(contains(unitKnalpot)));

      // Nilai unit lama tetap muncul walau tidak termasuk jenis bengkel.
      final dipertahankan = unitTypeChoices(const [
        bengkelTransmisiKakiKaki,
      ], current: unitRadiator).map((u) => u.code);
      expect(dipertahankan, contains(unitRadiator));
    });

    test('label kategori dan contoh keluhan', () {
      expect(kategoriLabel(null), 'Umum');
      expect(kategoriLabel(bengkelBodyCat), 'Cat, ketok magic & body repair');
      expect(kategoriLabel('kustom'), 'kustom');
      expect(
        contohKeluhanFor(const [bengkelSpooringBalancing]),
        startsWith('Contoh: setir bergetar'),
      );
      expect(unitTypeInfoOf('TIDAK_ADA').label, 'TIDAK_ADA');
    });
  });

  group('penyimpanan', () {
    final harness = ServiceTestHarness();
    setUp(harness.setUp);
    tearDown(harness.tearDown);

    test('pengaturan toko menyimpan dan membaca jenis bengkel', () async {
      final awal = await StoreSettingsService.instance.ensure();
      expect(awal.spesialisasi, isEmpty);
      await StoreSettingsService.instance.save(
        settings: _withSpesialisasi(awal, [
          bengkelKnalpot,
          bengkelRadiator,
          'asing',
        ]),
        actor: Operator.owner,
      );
      final dibaca = await StoreSettingsService.instance.read();
      expect(dibaca!.spesialisasi, [bengkelRadiator, bengkelKnalpot]);
      expect(dibaca.toPayload()['spesialisasi'], [
        bengkelRadiator,
        bengkelKnalpot,
      ]);
    });

    test('amplop sinkron menerapkan jenis bengkel; amplop lama tidak '
        'menghapusnya', () async {
      final awal = await StoreSettingsService.instance.ensure();
      final payload = {
        ..._withSpesialisasi(awal, [bengkelMesin]).toPayload(),
      };
      await harness.db.transaction(
        (txn) => StoreSettingsService.instance.applyRemote(
          txn,
          payload,
          wall: awal.syncHlcWall + 1000,
          counter: 0,
        ),
      );
      expect((await StoreSettingsService.instance.read())!.spesialisasi, [
        bengkelMesin,
      ]);

      final lama = Map<String, Object?>.of(payload)..remove('spesialisasi');
      await harness.db.transaction(
        (txn) => StoreSettingsService.instance.applyRemote(
          txn,
          lama,
          wall: awal.syncHlcWall + 2000,
          counter: 0,
        ),
      );
      expect((await StoreSettingsService.instance.read())!.spesialisasi, [
        bengkelMesin,
      ]);
    });

    test('kategori tersimpan pada tarif jasa dan barang', () async {
      final jasaId = await AppDatabase.instance.saveCatalog(
        nama: 'Spooring',
        hargaCents: 15000000,
        intervalBulan: 6,
        kategori: bengkelSpooringBalancing,
        actor: Operator.owner,
      );
      final katalog = await AppDatabase.instance.listCatalog();
      final jasa = katalog.singleWhere((item) => item.id == jasaId);
      expect(jasa.kategori, bengkelSpooringBalancing);
      expect(jasa.intervalBulan, 6);

      final barangId = await AppDatabase.instance.saveStockItem(
        kode: 'SHK-01',
        nama: 'Shockbreaker depan',
        hargaModalCents: 30000000,
        hargaJualCents: 40000000,
        jumlah: 2,
        stokMinimum: 0,
        kategori: bengkelTransmisiKakiKaki,
        actor: Operator.owner,
      );
      final stok = await AppDatabase.instance.listStock();
      expect(
        stok.singleWhere((item) => item.id == barangId).kategori,
        bengkelTransmisiKakiKaki,
      );
    });
  });

  testWidgets('dialog unit menampilkan komponen sesuai jenis bengkel', (
    tester,
  ) async {
    UnitInput? hasil;
    await pumpTestWidget(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () async {
            hasil = await showDialog<UnitInput>(
              context: context,
              builder: (_) => const UnitFormDialog(
                spesialisasi: [bengkelTransmisiKakiKaki],
              ),
            );
          },
          child: const Text('buka'),
        ),
      ),
    );
    await tester.tap(find.text('buka'));
    await tester.pumpAndSettle();
    expect(find.text('Komponen yang diservis (opsional)'), findsOneWidget);

    await tester.tap(find.text('Mobil'));
    await tester.pumpAndSettle();
    expect(find.text('Komponen kaki-kaki').last, findsOneWidget);
    expect(find.text('Radiator saja'), findsNothing);
    await tester.tap(find.text('Komponen kaki-kaki').last);
    await tester.pumpAndSettle();
    expect(find.text('Nama/merek komponen'), findsOneWidget);

    await tester.enterText(
      find.widgetWithText(TextField, 'Nama/merek komponen'),
      'Shockbreaker KYB',
    );
    await tester.tap(find.text('Simpan unit'));
    await tester.pumpAndSettle();
    expect(hasil?.unitType, unitKakiKaki);
    expect(hasil?.tipeKomponen, 'Shockbreaker KYB');
    expect(hasil?.nopol, isNull);
  });
}
