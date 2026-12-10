import 'dart:async';

import 'package:flutter/material.dart';

import 'app.dart';
import 'core/crash_reporter.dart';
import 'core/startup.dart';
import 'ui/startup_recovery.dart';

Future<void> main() async {
  var started = false;
  runZonedGuarded(
    () async {
      WidgetsFlutterBinding.ensureInitialized();
      CrashReporter.instance.install();
      final error = await StartupService.instance.boot();
      if (error == null) {
        started = true;
        runApp(const PusatkuApp());
        unawaited(CrashReporter.instance.restoreAndUpload());
      } else {
        CrashReporter.instance.record(
          error,
          StackTrace.current,
          fatal: true,
          context: 'startup',
        );
        runApp(StartupRecoveryApp(error: error));
      }
    },
    (error, stack) {
      CrashReporter.instance.record(error, stack, fatal: !started);
      // Galat saat startup menampilkan layar pemulihan. Setelah aplikasi
      // berjalan, galat asinkron hanya dicatat; mengganti seluruh aplikasi
      // dengan layar pemulihan akan terasa seperti crash bagi pengguna.
      if (!started) runApp(StartupRecoveryApp(error: error));
    },
  );
}
