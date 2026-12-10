import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../data/app_database.dart';
import 'app_config.dart';
import 'app_log.dart';
import 'ids.dart';

/// Kunci pengaturan: laporan error dikirim otomatis ('1', bawaan) atau tidak.
const crashUploadSettingKey = 'crash.kirim_otomatis';
const _pendingKey = 'crash.pending';

/// Mencatat error yang tidak tertangani dan mengirimnya ke relay.
///
/// Laporan bersifat anonim: tidak memuat ID pemilik, nama toko, pelanggan,
/// atau isi nota. Pesan error disaring dari nomor panjang (HP, rekening) dan
/// alamat email. Laporan disimpan lokal (maksimal [maxPending]) sampai
/// berhasil terkirim, sehingga tetap tercatat walau perangkat sedang offline.
class CrashReporter {
  CrashReporter._();

  static final CrashReporter instance = CrashReporter._();

  static const int maxPending = 20;

  final List<Map<String, Object?>> _memory = [];
  Timer? _uploadTimer;
  bool _uploading = false;

  /// Laporan yang belum terkirim (untuk ditampilkan di Pengaturan).
  int get pendingCount => _memory.length;

  @visibleForTesting
  List<Map<String, Object?>> get pending => List.unmodifiable(_memory);

  /// Memasang penangkap error Flutter dan platform. Dipanggil sekali di main.
  void install() {
    final previous = FlutterError.onError;
    FlutterError.onError = (details) {
      record(
        details.exception,
        details.stack,
        context: details.context?.toDescription(),
      );
      if (previous != null) {
        previous(details);
      } else {
        FlutterError.presentError(details);
      }
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      record(error, stack);
      return true;
    };
  }

  /// Mencatat satu error. Tidak pernah melempar exception.
  void record(
    Object error,
    StackTrace? stack, {
    bool fatal = false,
    String? context,
  }) {
    try {
      final report = buildReport(error, stack, fatal: fatal, context: context);
      _memory.add(report);
      while (_memory.length > maxPending) {
        _memory.removeAt(0);
      }
      unawaited(_persist());
      _scheduleUpload();
    } catch (_) {
      // Pelapor crash tidak boleh menimbulkan crash baru.
    }
  }

  @visibleForTesting
  static Map<String, Object?> buildReport(
    Object error,
    StackTrace? stack, {
    bool fatal = false,
    String? context,
  }) {
    final message = sanitize(
      context == null ? '$error' : '$context: $error',
    );
    final stackLines = '${stack ?? ''}'.split('\n').take(60).join('\n');
    return {
      'id': newSyncId(),
      'time': DateTime.now().toUtc().toIso8601String(),
      'app_version': appVersion,
      'platform': kIsWeb ? 'web' : defaultTargetPlatform.name,
      'fatal': fatal,
      'error_type': error.runtimeType.toString(),
      'message': message.length > 1000 ? message.substring(0, 1000) : message,
      'stack': stackLines,
      'logs': [
        for (final entry in AppLog.instance.entries.reversed.take(30))
          '${entry.category.name}.${entry.event}',
      ],
    };
  }

  /// Menyamarkan data pribadi yang mungkin terbawa pesan error.
  @visibleForTesting
  static String sanitize(String text) => text
      .replaceAll(
        RegExp(r'[\w.+-]+@[\w-]+(\.[\w-]+)+'),
        '[email]',
      )
      .replaceAll(RegExp(r'\+?\d[\d\s-]{5,}\d'), '[angka]');

  /// Memuat laporan tersimpan setelah database terbuka, lalu mengirimnya.
  Future<void> restoreAndUpload() async {
    try {
      final raw = await AppDatabase.instance.getSetting(_pendingKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          final known = {for (final item in _memory) item['id']};
          for (final item in decoded) {
            if (item is Map && !known.contains(item['id'])) {
              _memory.insert(0, Map<String, Object?>.from(item));
            }
          }
          while (_memory.length > maxPending) {
            _memory.removeAt(0);
          }
        }
      }
      await _persist();
    } catch (_) {
      // Database belum siap; laporan tetap ada di memori.
    }
    await upload();
  }

  Future<bool> _uploadEnabled() async {
    if (!serviceConfigured) return false;
    try {
      final value = await AppDatabase.instance.getSetting(crashUploadSettingKey);
      return value != '0';
    } catch (_) {
      return true;
    }
  }

  void _scheduleUpload() {
    _uploadTimer?.cancel();
    _uploadTimer = Timer(const Duration(seconds: 5), () => upload());
  }

  /// Mengirim laporan yang tertunda. Gagal kirim tidak menghapus laporan.
  Future<void> upload({
    http.Client? client,
    @visibleForTesting String? baseUrlOverride,
  }) async {
    if (_uploading || _memory.isEmpty) return;
    final baseUrl = baseUrlOverride ?? normalizedServiceUrl;
    if (baseUrlOverride == null && !await _uploadEnabled()) return;
    _uploading = true;
    final batch = List<Map<String, Object?>>.of(_memory);
    final httpClient = client ?? http.Client();
    try {
      final response = await httpClient
          .post(
            Uri.parse('$baseUrl/relay/crash'),
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({'reports': batch}),
          )
          .timeout(const Duration(seconds: 15));
      if (response.statusCode == 200) {
        final sent = {for (final item in batch) item['id']};
        _memory.removeWhere((item) => sent.contains(item['id']));
        await _persist();
      }
    } catch (_) {
      // Coba lagi pada kesempatan berikutnya.
    } finally {
      if (client == null) httpClient.close();
      _uploading = false;
    }
  }

  /// Teks laporan untuk disalin dan dikirim manual (mis. lewat WhatsApp)
  /// bila aplikasi tidak terhubung ke server.
  String exportText() => const JsonEncoder.withIndent('  ').convert(_memory);

  Future<void> clear() async {
    _memory.clear();
    await _persist();
  }

  Future<void> _persist() async {
    try {
      await AppDatabase.instance.setSetting(_pendingKey, jsonEncode(_memory));
    } catch (_) {
      // Database belum terbuka (mis. crash saat startup); disimpan nanti.
    }
  }
}
