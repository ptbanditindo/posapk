import 'package:flutter/material.dart';

import '../../core/money.dart';
import '../../data/app_database.dart';
import '../../data/bengkel_profiles.dart';
import '../../data/models.dart';
import '../../data/store_settings.dart';
import '../../state/app_state.dart';
import '../../sync/sync_service.dart';
import '../widgets.dart';

/// Pemilik memilih satu atau beberapa jenis bengkel. Pilihan menentukan
/// pilihan jenis unit, contoh keluhan, kategori jasa/barang, dan contoh jasa
/// yang dapat dimasukkan ke daftar tarif.
class BengkelProfileScreen extends StatefulWidget {
  const BengkelProfileScreen({super.key});

  @override
  State<BengkelProfileScreen> createState() => _BengkelProfileScreenState();
}

class _BengkelProfileScreenState extends State<BengkelProfileScreen> {
  StoreSettings? _settings;
  Set<String> _selected = {};
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final settings = await StoreSettingsService.instance.ensure();
    if (!mounted) return;
    setState(() {
      _settings = settings;
      _selected = settings.spesialisasi.toSet();
    });
  }

  bool get _dirty {
    final saved = _settings?.spesialisasi.toSet() ?? const <String>{};
    return saved.length != _selected.length || !saved.containsAll(_selected);
  }

  Future<void> _save() async {
    final current = _settings;
    if (current == null) return;
    setState(() => _busy = true);
    try {
      await StoreSettingsService.instance.save(
        settings: current.copyWithSpesialisasi(_selected.toList()),
        actor: AppState.instance.operator,
        enqueue: (txn, syncId) =>
            SyncService.instance.enqueueStoreSettings(syncId, txn: txn),
      );
      AppState.instance.touch();
      if (!mounted) return;
      showSnack(context, 'Jenis bengkel disimpan.');
      await _load();
    } catch (error) {
      if (mounted) {
        showSnack(context, 'Gagal menyimpan: $error', error: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addPresets() async {
    if (_dirty) {
      showSnack(
        context,
        'Simpan pilihan jenis bengkel terlebih dahulu.',
        error: true,
      );
      return;
    }
    final codes = normalizeSpesialisasi(_selected);
    if (codes.isEmpty) {
      showSnack(context, 'Pilih minimal satu jenis bengkel.', error: true);
      return;
    }
    final existing = await AppDatabase.instance.listCatalog();
    if (!mounted) return;
    final added = await showDialog<int>(
      context: context,
      builder: (_) => JasaPresetDialog(
        profiles: activeBengkelProfiles(codes),
        existing: existing,
      ),
    );
    if (added != null && added > 0 && mounted) {
      AppState.instance.touch();
      showSnack(context, '$added jasa ditambahkan ke daftar tarif.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = _settings;
    return Scaffold(
      appBar: AppBar(title: const Text('Jenis bengkel')),
      body: settings == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                SectionCard(
                  title: 'Layanan toko',
                  subtitle:
                      'Pilih semua jenis pekerjaan yang dilayani toko '
                      'ini. Pilihan menentukan jenis unit, contoh keluhan, '
                      'kategori jasa dan barang, serta contoh jasa.',
                  child: Column(
                    children: [
                      for (final profile in bengkelProfiles)
                        CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          value: _selected.contains(profile.code),
                          title: Text(profile.label),
                          subtitle: Text(profile.ringkas),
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
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.icon(
                    onPressed: _busy || !_dirty ? null : _save,
                    icon: const Icon(Icons.save_outlined),
                    label: const Text('Simpan jenis bengkel'),
                  ),
                ),
                const SizedBox(height: 12),
                SectionCard(
                  title: 'Contoh jasa',
                  subtitle:
                      'Masukkan contoh jasa sesuai jenis bengkel ke '
                      'daftar tarif. Isi tarif masing-masing; jasa yang '
                      'sudah ada tidak ditambahkan lagi.',
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      onPressed: _busy || settings.spesialisasi.isEmpty
                          ? null
                          : _addPresets,
                      icon: const Icon(Icons.playlist_add_outlined),
                      label: const Text('Pilih contoh jasa'),
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}

class _PresetRow {
  _PresetRow(this.profile, this.preset) : harga = TextEditingController();

  final BengkelProfile profile;
  final JasaPreset preset;
  final TextEditingController harga;
  bool selected = false;
}

/// Memilih contoh jasa dari jenis bengkel lalu menyimpannya ke daftar tarif.
/// Mengembalikan jumlah jasa yang ditambahkan.
class JasaPresetDialog extends StatefulWidget {
  const JasaPresetDialog({
    super.key,
    required this.profiles,
    required this.existing,
  });

  final List<BengkelProfile> profiles;
  final List<ServiceCatalog> existing;

  @override
  State<JasaPresetDialog> createState() => _JasaPresetDialogState();
}

class _JasaPresetDialogState extends State<JasaPresetDialog> {
  late final List<_PresetRow> _rows;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final names = {
      for (final item in widget.existing) item.nama.trim().toLowerCase(),
    };
    final seen = <String>{};
    _rows = [
      for (final profile in widget.profiles)
        for (final preset in profile.jasa)
          if (!names.contains(preset.nama.toLowerCase()) &&
              seen.add(preset.nama.toLowerCase()))
            _PresetRow(profile, preset),
    ];
  }

  @override
  void dispose() {
    for (final row in _rows) {
      row.harga.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    final chosen = _rows.where((row) => row.selected).toList();
    if (chosen.isEmpty) {
      setState(() => _error = 'Centang minimal satu jasa.');
      return;
    }
    final prices = <_PresetRow, int>{};
    for (final row in chosen) {
      final harga = tryParseRupiahToCents(row.harga.text);
      if (harga == null || harga <= 0) {
        setState(() => _error = 'Isi tarif "${row.preset.nama}" lebih dari 0.');
        return;
      }
      prices[row] = harga;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    var added = 0;
    try {
      for (final row in chosen) {
        await AppDatabase.instance.saveCatalog(
          nama: row.preset.nama,
          hargaCents: prices[row]!,
          intervalBulan: row.preset.intervalBulan,
          kategori: row.profile.code,
          actor: AppState.instance.operator,
          enqueue: (txn, id) =>
              SyncService.instance.enqueueCatalog(id, txn: txn),
        );
        added++;
      }
      if (mounted) Navigator.pop(context, added);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = added == 0
            ? 'Gagal menambah jasa: $error'
            : '$added jasa tersimpan, sisanya gagal: $error';
      });
    }
  }

  Widget _presetTile(_PresetRow row, ThemeData theme) => Row(
    children: [
      Checkbox(
        value: row.selected,
        onChanged: _busy
            ? null
            : (value) => setState(() => row.selected = value == true),
      ),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(row.preset.nama),
            if (row.preset.intervalBulan > 0)
              Text(
                'Pengingat tiap '
                '${row.preset.intervalBulan} bulan',
                style: theme.textTheme.bodySmall,
              ),
          ],
        ),
      ),
      const SizedBox(width: 8),
      SizedBox(
        width: 120,
        child: TextField(
          controller: row.harga,
          enabled: !_busy,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(
            labelText: 'Tarif (Rp)',
            isDense: true,
          ),
          onChanged: (value) {
            if (value.trim().isNotEmpty && !row.selected) {
              setState(() => row.selected = true);
            }
          },
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: const Text('Pilih contoh jasa'),
      content: SizedBox(
        width: 480,
        child: _rows.isEmpty
            ? const Text(
                'Semua contoh jasa untuk jenis bengkel ini sudah ada di '
                'daftar tarif.',
              )
            : ListView(
                shrinkWrap: true,
                children: [
                  for (var i = 0; i < _rows.length; i++) ...[
                    if (i == 0 ||
                        _rows[i - 1].profile.code != _rows[i].profile.code)
                      Padding(
                        padding: const EdgeInsets.only(top: 12, bottom: 4),
                        child: Text(
                          _rows[i].profile.label,
                          style: theme.textTheme.titleSmall,
                        ),
                      ),
                    _presetTile(_rows[i], theme),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      _error!,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ],
                ],
              ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('Batal'),
        ),
        if (_rows.isNotEmpty)
          FilledButton(
            onPressed: _busy ? null : _submit,
            child: const Text('Tambahkan'),
          ),
      ],
    );
  }
}
