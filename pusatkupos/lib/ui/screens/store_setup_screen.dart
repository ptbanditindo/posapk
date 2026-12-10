import 'package:flutter/material.dart';

import '../../data/app_database.dart';
import '../../data/bengkel_profiles.dart';
import '../../data/store_settings.dart';
import '../../state/app_state.dart';
import '../../sync/sync_service.dart';
import '../widgets.dart';
import 'bengkel_profile_screen.dart';

/// Kunci pengaturan: persiapan awal toko sudah selesai atau dilewati.
const storeSetupDoneKey = 'toko.persiapan_selesai';

/// Apakah halaman persiapan perlu ditampilkan (sekali per toko, hanya
/// pemilik).
Future<bool> needsStoreSetup() async {
  if (!AppState.instance.isOwner) return false;
  final done = await AppDatabase.instance.getSetting(storeSetupDoneKey);
  return done != '1';
}

/// Halaman sekali jalan setelah pemilik pertama masuk: nama bengkel, alamat,
/// jenis bengkel, lalu tawaran contoh jasa. Semua bisa diubah lagi di
/// Pengaturan.
class StoreSetupScreen extends StatefulWidget {
  const StoreSetupScreen({super.key});

  @override
  State<StoreSetupScreen> createState() => _StoreSetupScreenState();
}

class _StoreSetupScreenState extends State<StoreSetupScreen> {
  final _nama = TextEditingController();
  final _alamat = TextEditingController();
  final Set<String> _selected = {};
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final state = AppState.instance;
    if (state.storeName != 'PUSATKU POS') _nama.text = state.storeName;
    _alamat.text = state.storeAddress;
    StoreSettingsService.instance.ensure().then((settings) {
      if (mounted) setState(() => _selected.addAll(settings.spesialisasi));
    });
  }

  @override
  void dispose() {
    _nama.dispose();
    _alamat.dispose();
    super.dispose();
  }

  Future<void> _markDone() =>
      AppDatabase.instance.setSetting(storeSetupDoneKey, '1');

  Future<void> _skip() async {
    await _markDone();
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _save() async {
    if (_nama.text.trim().length < 2) {
      setState(() => _error = 'Tulis nama bengkel Anda.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await AppState.instance.saveStoreInfo(_nama.text, _alamat.text);
      final settings = await StoreSettingsService.instance.ensure();
      await StoreSettingsService.instance.save(
        settings: settings.copyWithSpesialisasi(_selected.toList()),
        actor: AppState.instance.operator,
        enqueue: (txn, syncId) =>
            SyncService.instance.enqueueStoreSettings(syncId, txn: txn),
      );
      await _markDone();
      AppState.instance.touch();
      if (!mounted) return;
      final codes = normalizeSpesialisasi(_selected);
      if (codes.isNotEmpty) {
        final mau = await confirmAction(
          context,
          title: 'Isi daftar jasa sekarang?',
          message:
              'Pilih contoh jasa sesuai jenis bengkel Anda dan isi '
              'tarifnya. Jasa ini nanti tinggal dipilih di kasir.',
          confirmLabel: 'Ya, pilih jasa',
        );
        if (mau && mounted) {
          final existing = await AppDatabase.instance.listCatalog();
          if (!mounted) return;
          final added = await showDialog<int>(
            context: context,
            builder: (_) => JasaPresetDialog(
              profiles: activeBengkelProfiles(codes),
              existing: existing,
            ),
          );
          if ((added ?? 0) > 0) AppState.instance.touch();
        }
      }
      if (mounted) Navigator.of(context).pop();
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Gagal menyimpan: $error';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Siapkan bengkel Anda'),
        automaticallyImplyLeading: false,
        actions: [
          TextButton(
            onPressed: _busy ? null : _skip,
            child: const Text('Nanti saja'),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            'Isi sebentar supaya nota dan pilihan di kasir sesuai bengkel '
            'Anda. Semuanya bisa diubah lagi di Pengaturan.',
            style: theme.textTheme.bodyLarge,
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _nama,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(
              labelText: 'Nama bengkel',
              hintText: 'Contoh: Bengkel Maju Jaya',
              helperText: 'Dicetak di bagian atas nota.',
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _alamat,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              labelText: 'Alamat (boleh kosong)',
              hintText: 'Contoh: Jl. Merdeka 10, Bandung',
            ),
          ),
          const SizedBox(height: 20),
          Text(
            'Bengkel Anda melayani apa saja?',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          Text(
            'Boleh pilih lebih dari satu.',
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: 4),
          for (final profile in bengkelProfiles)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _selected.contains(profile.code),
              title: Text(profile.label),
              onChanged: _busy
                  ? null
                  : (value) => setState(() {
                      if (value == true) {
                        _selected.add(profile.code);
                      } else {
                        _selected.remove(profile.code);
                      }
                    }),
            ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
          ],
          const SizedBox(height: 16),
          FilledButton.icon(
            style: FilledButton.styleFrom(minimumSize: const Size(0, 56)),
            onPressed: _busy ? null : _save,
            icon: const Icon(Icons.check),
            label: const Text('Simpan dan mulai'),
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}
