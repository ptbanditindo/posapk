// Panduan pertama: tur sorot bisa dilanjutkan sampai selesai atau
// dilewati, dan kartu misi tercentang sendiri saat pekerjaannya dilakukan.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pusatkupos/auth/operator.dart';
import 'package:pusatkupos/data/app_database.dart';
import 'package:pusatkupos/state/app_state.dart';
import 'package:pusatkupos/ui/widgets/first_missions.dart';
import 'package:pusatkupos/ui/widgets/guided_tour.dart';

import '../support/test_harness.dart';

void main() {
  Future<bool?> startTour(WidgetTester tester, List<TourStep> steps) async {
    bool? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                key: steps.first.target,
                onPressed: () async {
                  result = await showGuidedTour(context, steps: steps);
                },
                child: const Text('Buka tur'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Buka tur'));
    await tester.pumpAndSettle();
    return result;
  }

  testWidgets('tur bisa diikuti sampai selesai', (tester) async {
    bool? result;
    final target = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                key: target,
                onPressed: () async {
                  result = await showGuidedTour(
                    context,
                    steps: [
                      TourStep(target: target, title: 'Kasir', body: 'A'),
                      const TourStep(title: 'Misi', body: 'B'),
                    ],
                  );
                },
                child: const Text('Buka tur'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Buka tur'));
    await tester.pumpAndSettle();
    expect(find.text('Langkah 1 dari 2'), findsOneWidget);
    expect(find.text('Lewati panduan'), findsOneWidget);
    await tester.tap(find.text('Lanjut'));
    await tester.pumpAndSettle();
    expect(find.text('Langkah 2 dari 2'), findsOneWidget);
    // Langkah terakhir tidak perlu tombol lewati.
    expect(find.text('Lewati panduan'), findsNothing);
    await tester.tap(find.text('Mulai pakai'));
    await tester.pumpAndSettle();
    expect(find.text('Langkah 2 dari 2'), findsNothing);
    expect(result, isTrue);
  });

  testWidgets('tur bisa dilewati dari langkah pertama', (tester) async {
    final steps = [
      TourStep(target: GlobalKey(), title: 'Kasir', body: 'A'),
      const TourStep(title: 'Riwayat', body: 'B'),
      const TourStep(title: 'Misi', body: 'C'),
    ];
    await startTour(tester, steps);
    await tester.tap(find.text('Lewati panduan'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Langkah'), findsNothing);
  });

  group('misi pertama', () {
    final harness = ServiceTestHarness();

    testWidgets('misi tercentang sendiri setelah barang masuk stok',
        (tester) async {
      await tester.runAsync(() async {
        await harness.setUp();
        AppState.instance.setOperator(Operator.owner);
      });
      addTearDown(() async {
        AppState.instance.setOperator(null);
        await tester.runAsync(harness.tearDown);
      });
      var opened = -1;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: FirstMissionsCard(onNavigate: (index) => opened = index),
            ),
          ),
        ),
      );
      Future<void> settle() async {
        for (var i = 0; i < 10; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump();
        }
      }

      await settle();
      expect(find.text('Misi pertama'), findsOneWidget);
      expect(find.text('0/5'), findsOneWidget);

      await tester.tap(find.text('Kerjakan').at(1));
      expect(opened, 4, reason: 'Misi stok membuka layar Stok');

      await tester.runAsync(() async {
        await AppDatabase.instance.saveStockItem(
          kode: 'OLI-01',
          nama: 'Oli mesin',
          hargaModalCents: 4000000,
          hargaJualCents: 5000000,
          jumlah: 3,
          stokMinimum: 0,
          actor: Operator.owner,
        );
        AppState.instance.touch();
      });
      await settle();
      expect(find.text('1/5'), findsOneWidget);

      await tester.tap(find.byTooltip('Tutup misi'));
      await settle();
      expect(find.text('Misi pertama'), findsNothing);
      final hidden = await tester.runAsync(
        () => AppDatabase.instance.getSetting(missionsHiddenSetting),
      );
      expect(hidden, '1');
    });
  });
}
