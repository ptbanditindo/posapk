import 'package:flutter/material.dart';

import '../../core/dates.dart';
import '../../data/access_control.dart';
import '../../data/account_service.dart';
import '../../data/pajak.dart';
import '../../data/store_settings.dart';
import '../../state/app_state.dart';
import '../../sync/sync_service.dart';
import '../widgets.dart';

const _transactionLabels = {
  transactionJualSparepart: 'Jual sparepart',
  transactionServisLangsung: 'Servis langsung',
  transactionOrderKerja: 'Order kerja',
  transactionEstimasiSaja: 'Estimasi saja',
  transactionPelunasanOrder: 'Pelunasan order',
};

const _stageLabels = {
  stageNomorOrder: 'Nomor order',
  stageNomorAntrian: 'Nomor antrian',
  stageStatusPengerjaan: 'Status pengerjaan',
  stageEstimasi: 'Estimasi',
  stagePersetujuanPelanggan: 'Persetujuan pelanggan',
};

class StoreSettingsScreen extends StatefulWidget {
  const StoreSettingsScreen({super.key});

  @override
  State<StoreSettingsScreen> createState() => _StoreSettingsScreenState();
}

class _StoreSettingsScreenState extends State<StoreSettingsScreen> {
  StoreSettings? _settings;
  List<Map<String, Object?>> _accounts = const [];
  final _pajakPersen = TextEditingController();
  bool _pajakPersenInvalid = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _pajakPersen.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final settings = await StoreSettingsService.instance.ensure();
    final accounts = await AccountService.instance.listAccounts();
    if (!mounted) return;
    setState(() {
      _settings = settings;
      _accounts = accounts;
      _pajakPersen.text = _formatPersenInput(settings.pajakPersenBp);
      _pajakPersenInvalid = false;
    });
  }

  static String _formatPersenInput(int bp) {
    final whole = bp ~/ 100;
    final fraction = bp % 100;
    if (fraction == 0) return '$whole';
    return '$whole,${fraction.toString().padLeft(2, '0')}';
  }

  static int? _parsePersenBp(String raw) {
    final clean = raw.trim().replaceAll(',', '.');
    if (clean.isEmpty) return null;
    final value = double.tryParse(clean);
    if (value == null) return null;
    return (value * 100).round();
  }

  List<Map<String, Object?>> get _activeAccounts =>
      _accounts.where((row) => row['aktif'] == 1).toList();

  void _update(StoreSettings Function(StoreSettings current) change) {
    final current = _settings;
    if (current == null) return;
    setState(() => _settings = change(current));
  }

  StoreSettings _copy({
    Map<String, bool>? types,
    Map<String, bool>? stages,
    bool? simpanEstimasiLepas,
    bool? approvalDiscount,
    bool? vehicleRequired,
    String? approverMode,
    String? approverEmployeeSyncId,
    Map<String, Map<String, bool>>? rolePermissions,
    String? preset,
    bool? pajakAktif,
    String? pajakMode,
    int? pajakPersenBp,
    String? pajakPenanggung,
    String? zonaWaktu,
  }) {
    final current = _settings!;
    return StoreSettings(
      storeId: current.storeId,
      syncId: current.syncId,
      types: types ?? current.types,
      stages: stages ?? current.stages,
      simpanEstimasiLepas:
          simpanEstimasiLepas ?? current.simpanEstimasiLepas,
      approvalDiscount: approvalDiscount ?? current.approvalDiscount,
      vehicleRequired: vehicleRequired ?? current.vehicleRequired,
      approverMode: approverMode ?? current.approverMode,
      approverEmployeeSyncId: approverEmployeeSyncId ??
          (approverMode == null || approverMode == approverEmployee
              ? current.approverEmployeeSyncId
              : null),
      rolePermissions: rolePermissions ?? current.rolePermissions,
      preset: preset ?? current.preset,
      pajakAktif: pajakAktif ?? current.pajakAktif,
      pajakMode: pajakMode ?? current.pajakMode,
      pajakPersenBp: pajakPersenBp ?? current.pajakPersenBp,
      pajakPenanggung: pajakPenanggung ?? current.pajakPenanggung,
      zonaWaktu: zonaWaktu ?? current.zonaWaktu,
      spesialisasi: current.spesialisasi,
      syncHlcWall: current.syncHlcWall,
      syncHlcCounter: current.syncHlcCounter,
    );
  }

  Map<String, Map<String, bool>> _withRole(
    Map<String, Map<String, bool>> source,
    String role,
    String capability,
    bool value,
  ) {
    final next = {
      for (final entry in source.entries)
        entry.key: Map<String, bool>.from(entry.value),
    };
    next.putIfAbsent(role, () => <String, bool>{});
    next[role]![capability] = value;
    return next;
  }

  void _applyPreset(String preset) {
    final current = _settings;
    if (current == null) return;
    final types = {
      for (final type in transactionTypes)
        type: preset == presetOrderLengkap
            ? true
            : preset == presetLayananLangsung
                ? type != transactionOrderKerja
                : current.typeEnabled(type),
    };
    final stages = {
      for (final stage in orderStages)
        stage: preset == presetOrderLengkap
            ? true
            : preset == presetLayananLangsung
                ? stage != stageStatusPengerjaan
                : current.stageEnabled(stage),
    };
    setState(
      () => _settings = _copy(types: types, stages: stages, preset: preset),
    );
  }

  Future<void> _addRole() async {
    final settings = _settings;
    if (settings == null) return;
    final controller = TextEditingController();
    var source = 'KASIR';
    final created = await showDialog<Map<String, String>?>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          scrollable: true,
          title: const Text('Tambah peran'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: controller,
                autofocus: true,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(
                  labelText: 'Nama peran',
                  hintText: 'Contoh: Penanggung Jawab',
                  helperText: 'Nama ini tampil saat mengatur akun karyawan.',
                ),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                initialValue: source,
                decoration: const InputDecoration(
                  labelText: 'Salin akses dari',
                  helperText: 'Akses awal disalin dari peran ini, lalu bisa '
                      'diubah.',
                ),
                items: settings.roleNames
                    .map(
                      (role) => DropdownMenuItem(
                        value: role,
                        child: Text(roleDisplayName(role)),
                      ),
                    )
                    .toList(),
                onChanged: (value) =>
                    setDialogState(() => source = value ?? 'KASIR'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Batal'),
            ),
            FilledButton(
              onPressed: () {
                final name = controller.text.trim();
                if (!RegExp(r'^[A-Za-z0-9 _-]{2,32}$').hasMatch(name)) {
                  showSnack(
                    context,
                    'Nama peran 2 sampai 32 karakter. Pakai huruf, angka, '
                    'spasi, garis bawah, atau tanda hubung.',
                    error: true,
                  );
                  return;
                }
                final exists = _settings!.roleNames.any(
                  (role) => role.toLowerCase() == name.toLowerCase(),
                );
                if (exists) {
                  showSnack(
                    context,
                    'Nama peran itu sudah dipakai. Pilih nama lain.',
                    error: true,
                  );
                  return;
                }
                Navigator.pop(context, {'name': name, 'source': source});
              },
              child: const Text('Buat peran'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();
    if (created == null) return;
    final name = canonicalRole(created['name']!);
    final sourceRole = canonicalRole(created['source']!);
    final sourceMap = {
      for (final key in allAccessKeys())
        if (_settings!.roleAllows(sourceRole, key)) key: true,
    };
    _update(
      (current) => _copy(
        rolePermissions: {
          ...current.rolePermissions,
          name: sourceMap,
        },
      ),
    );
  }

  Future<void> _removeRole(String role) async {
    if (isBuiltinRole(role)) return;
    final users = _accounts
        .where(
          (row) => canonicalRole('${row['role_base'] ?? ''}') == role,
        )
        .map((row) => '${row['username'] ?? row['nama'] ?? '?'}')
        .toList();
    if (users.isNotEmpty) {
      showSnack(
        context,
        'Peran masih dipakai akun: ${users.join(', ')}. Ubah peran akun itu dulu.',
        error: true,
      );
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Hapus peran ${roleDisplayName(role)}?'),
        content: const Text(
          'Peran ini akan dihapus beserta pengaturan aksesnya. Akun yang '
          'memakai peran ini tidak terhapus.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Hapus peran'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    _update(
      (current) => _copy(
        rolePermissions: {
          for (final entry in current.rolePermissions.entries)
            if (entry.key != role) entry.key: entry.value,
        },
      ),
    );
  }

  void _resetRole(String role) {
    _update(
      (current) => _copy(
        rolePermissions: {
          for (final entry in current.rolePermissions.entries)
            if (entry.key != role) entry.key: entry.value,
        },
      ),
    );
  }

  Widget _accessChips(
    StoreSettings settings,
    String role,
    Map<String, String> labels,
  ) {
    return Wrap(
      spacing: 6,
      runSpacing: 4,
      children: [
        for (final entry in labels.entries)
          FilterChip(
            label: Text(entry.value),
            selected: settings.roleAllows(role, entry.key),
            onSelected: (value) => _update(
              (current) => _copy(
                rolePermissions: _withRole(
                  current.rolePermissions,
                  role,
                  entry.key,
                  value,
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _roleCard(StoreSettings settings, String role) {
    final builtin = isBuiltinRole(role);
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ExpansionTile(
        key: PageStorageKey('role-$role'),
        tilePadding: const EdgeInsets.symmetric(horizontal: 16),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        title: Text(roleDisplayName(role)),
        subtitle: Text(builtin ? 'Peran bawaan' : 'Peran buatan toko'),
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: builtin
                ? TextButton.icon(
                    onPressed: () => _resetRole(role),
                    icon: const Icon(Icons.restart_alt, size: 18),
                    label: const Text('Kembalikan akses bawaan'),
                  )
                : TextButton.icon(
                    onPressed: () => _removeRole(role),
                    icon: const Icon(Icons.delete_outline, size: 18),
                    label: const Text('Hapus peran'),
                  ),
          ),
          _group(
            'Menu yang bisa dibuka',
            _accessChips(settings, role, viewAccessLabels),
          ),
          const SizedBox(height: 12),
          _group(
            'Tindakan yang boleh dilakukan',
            _accessChips(settings, role, actionAccessLabels),
          ),
          const SizedBox(height: 12),
          _group(
            'Jenis transaksi',
            _accessChips(settings, role, transactionAccessLabels),
          ),
        ],
      ),
    );
  }

  Widget _group(String title, Widget child) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: Theme.of(context)
              .textTheme
              .titleSmall
              ?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 6),
        child,
      ],
    );
  }

  void _onPajakPersen(String raw) {
    final bp = _parsePersenBp(raw);
    final aktif = _settings?.pajakAktif ?? false;
    final invalid = bp == null ||
        bp < 0 ||
        bp > pajakPersenBpMax ||
        (aktif && bp < pajakPersenBpMinAktif);
    setState(() {
      _pajakPersenInvalid = invalid;
      if (!invalid) _settings = _copy(pajakPersenBp: bp);
    });
  }

  Future<void> _save() async {
    final settings = _settings;
    if (settings == null) return;
    if (_pajakPersenInvalid) {
      showSnack(
        context,
        'Tarif PPN belum valid. Perbaiki angka PPN sebelum menyimpan.',
        error: true,
      );
      return;
    }
    setState(() => _busy = true);
    try {
      await StoreSettingsService.instance.save(
        settings: settings,
        actor: AppState.instance.operator,
        enqueue: (txn, syncId) => SyncService.instance.enqueueStoreSettings(
          syncId,
          txn: txn,
        ),
      );
      AppState.instance.touch();
      if (!mounted) return;
      showSnack(context, 'Aturan transaksi disimpan.');
      await _load();
    } catch (error) {
      if (mounted) {
        showSnack(context, 'Aturan gagal disimpan: $error', error: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = _settings;
    if (settings == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final approverCandidates = _activeAccounts.where((row) {
      final role = row['role_base'] as String? ?? 'KASIR';
      return settings.roleAllows(role, 'setujui');
    }).toList();
    return Scaffold(
      appBar: AppBar(title: const Text('Aturan transaksi')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          SectionCard(
            title: 'Pola pengaturan cepat',
            subtitle: 'Pilih pola yang paling dekat dengan cara toko bekerja, '
                'lalu sesuaikan jenis transaksi di bawah.',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ChoiceChip(
                      label: const Text('Layanan langsung'),
                      selected: settings.preset == presetLayananLangsung,
                      onSelected: (_) => _applyPreset(presetLayananLangsung),
                    ),
                    ChoiceChip(
                      label: const Text('Order lengkap'),
                      selected: settings.preset == presetOrderLengkap,
                      onSelected: (_) => _applyPreset(presetOrderLengkap),
                    ),
                    ChoiceChip(
                      label: const Text('Manual'),
                      selected: settings.preset == presetManual,
                      onSelected: (_) => _applyPreset(presetManual),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  'Layanan langsung: servis tanpa order kerja. Order lengkap: '
                  'semua tahap order aktif. Manual: atur sendiri setiap '
                  'pilihan.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          SectionCard(
            title: 'Jenis transaksi',
            subtitle: 'Aktifkan jenis yang dipakai toko. Jenis yang dimatikan '
                'tidak muncul di kasir.',
            child: Column(
              children: [
                for (final type in transactionTypes)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: Text(_transactionLabels[type] ?? type),
                    value: settings.typeEnabled(type),
                    onChanged: (value) {
                      final types = Map<String, bool>.from(settings.types)
                        ..[type] = value;
                      _update((current) => _copy(
                            types: types,
                            preset: presetManual,
                          ));
                    },
                  ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          SectionCard(
            title: 'Tahap order kerja',
            subtitle: 'Hanya dipakai saat Order kerja aktif. Tahap yang '
                'dimatikan dilewati pada order baru.',
            child: Column(
              children: [
                for (final stage in orderStages)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: Text(_stageLabels[stage] ?? stage),
                    value: settings.stageEnabled(stage),
                    onChanged: settings.typeEnabled(transactionOrderKerja)
                        ? (value) {
                            final stages =
                                Map<String, bool>.from(settings.stages)
                                  ..[stage] = value;
                            _update((current) => _copy(
                                  stages: stages,
                                  preset: presetManual,
                                ));
                          }
                        : null,
                  ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          SectionCard(
            title: 'Kasir dan persetujuan',
            subtitle: 'Atur apa yang harus diisi dan disetujui saat kasir '
                'membuat nota.',
            child: Column(
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Simpan estimasi terpisah'),
                  subtitle: const Text(
                    'Hidup: kasir bisa menyimpan estimasi untuk dilihat lagi. '
                    'Mati: estimasi hanya dicetak.',
                  ),
                  value: settings.simpanEstimasiLepas,
                  onChanged: (value) => _update(
                    (current) =>
                        _copy(simpanEstimasiLepas: value, preset: presetManual),
                  ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Kendaraan wajib untuk servis'),
                  subtitle: const Text(
                    'Hidup: kasir harus memilih unit kendaraan saat servis. '
                    'Mati: nota servis boleh dibuat tanpa unit.',
                  ),
                  value: settings.vehicleRequired,
                  onChanged: (value) => _update(
                    (current) => _copy(
                      vehicleRequired: value,
                      preset: presetManual,
                    ),
                  ),
                ),
                // Persetujuan diskon dan penanggung jawab hanya relevan bila
                // ada karyawan (premium). Pemilik selalu berwenang.
                if (AppState.instance.premium) ...[
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Kasir wajib persetujuan untuk diskon'),
                  subtitle: const Text(
                    'Hidup: diskon dari kasir menunggu persetujuan pemilik '
                    'atau penanggung jawab. Mati: diskon kasir langsung '
                    'dipakai selama harga tidak di bawah modal.',
                  ),
                  value: settings.approvalDiscount,
                  onChanged: (value) => _update(
                    (current) => _copy(
                      approvalDiscount: value,
                      preset: presetManual,
                    ),
                  ),
                ),
                const Divider(),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Yang boleh menyetujui diskon',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Berlaku saat persetujuan diskon dihidupkan. Persetujuan '
                    'memakai PIN di perangkat ini.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
                RadioGroup<String>(
                  groupValue: settings.approverMode,
                  onChanged: (value) {
                    if (value == null) return;
                    if (value == approverEmployee &&
                        approverCandidates.isEmpty) {
                      return;
                    }
                    _update((current) => _copy(approverMode: value));
                  },
                  child: Column(
                    children: [
                      const RadioListTile<String>(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        value: approverOwner,
                        title: Text('Pemilik'),
                        subtitle: Text(
                          'Pemilik menyetujui dengan PIN pemilik di perangkat '
                          'ini.',
                        ),
                      ),
                      RadioListTile<String>(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        value: approverEmployee,
                        enabled: approverCandidates.isNotEmpty,
                        title: const Text('Penanggung jawab'),
                        subtitle: const Text(
                          'Akun karyawan aktif yang punya izin menyetujui. '
                          'Pilih orangnya di bawah.',
                        ),
                      ),
                    ],
                  ),
                ),
                if (settings.approverMode == approverEmployee)
                  DropdownButtonFormField<String>(
                    initialValue: approverCandidates.any(
                      (row) => row['sync_id'] == settings.approverEmployeeSyncId,
                    )
                        ? settings.approverEmployeeSyncId
                        : null,
                    decoration: const InputDecoration(
                      labelText: 'Pilih penanggung jawab',
                      helperText: 'Hanya akun aktif dengan izin menyetujui '
                          'yang muncul di sini.',
                    ),
                    items: approverCandidates
                        .map(
                          (row) => DropdownMenuItem(
                            value: '${row['sync_id']}',
                            child: Text(
                              '${row['nama'] ?? row['username']} · '
                              '${roleDisplayName('${row['role_base'] ?? ''}')}',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: (value) => _update(
                      (current) => _copy(approverEmployeeSyncId: value),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
          SectionCard(
            title: 'Zona waktu',
            subtitle: 'Dipakai untuk batas hari laporan, nomor harian, dan '
                'tanggal nota. Pilih sesuai lokasi toko.',
            child: DropdownButtonFormField<String>(
              initialValue: zonaWaktuOffsets.containsKey(settings.zonaWaktu)
                  ? settings.zonaWaktu
                  : zonaWaktuDefault,
              decoration: const InputDecoration(
                labelText: 'Zona waktu toko',
                helperText: 'Contoh: WIB untuk Jakarta dan Bandung, WITA '
                    'untuk Makassar, WIT untuk Jayapura.',
              ),
              items: zonaWaktuOffsets.keys
                  .map(
                    (zona) => DropdownMenuItem(
                      value: zona,
                      child: Text(zonaWaktuLabel(zona)),
                    ),
                  )
                  .toList(),
              onChanged: (value) {
                if (value == null) return;
                _update((current) => _copy(zonaWaktu: value));
              },
            ),
          ),
          const SizedBox(height: 12),
          SectionCard(
            title: 'PPN',
            subtitle: 'Tarif baru hanya berlaku untuk nota berikutnya. Nota '
                'lama tetap memakai tarif saat nota dibuat.',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Aktifkan PPN'),
                  subtitle: const Text(
                    'Hidup: PPN dihitung di setiap nota. Mati: nota dibuat '
                    'tanpa PPN.',
                  ),
                  value: settings.pajakAktif,
                  onChanged: (value) {
                    final nextBp =
                        value && settings.pajakPersenBp < pajakPersenBpMinAktif
                            ? pajakPersenBpDefault
                            : settings.pajakPersenBp;
                    if (value && nextBp != settings.pajakPersenBp) {
                      _pajakPersen.text = _formatPersenInput(nextBp);
                    }
                    _update(
                      (current) => _copy(
                        pajakAktif: value,
                        pajakPersenBp: nextBp,
                      ),
                    );
                  },
                ),
                if (settings.pajakAktif) ...[
                  DropdownButtonFormField<String>(
                    initialValue: settings.pajakMode,
                    decoration: const InputDecoration(
                      labelText: 'Cara hitung PPN',
                      helperText: 'Ikuti aturan pajak yang berlaku di toko.',
                    ),
                    items: pajakModes
                        .map(
                          (mode) => DropdownMenuItem(
                            value: mode,
                            child: Text(pajakModeLabel(mode)),
                          ),
                        )
                        .toList(),
                    onChanged: (value) {
                      if (value == null) return;
                      _update((current) => _copy(pajakMode: value));
                    },
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _pajakPersen,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: InputDecoration(
                      labelText: 'Tarif PPN (%)',
                      helperText: 'Contoh: 11 atau 11,25. Rentang 0,01-100.',
                      errorText: _pajakPersenInvalid
                          ? 'Isi angka 0,01 sampai 100, misalnya 11 atau 11,25.'
                          : null,
                    ),
                    onChanged: _onPajakPersen,
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: settings.pajakPenanggung,
                    decoration: const InputDecoration(
                      labelText: 'PPN ditanggung oleh',
                      helperText: 'Pilih siapa yang membayar PPN pada nota.',
                    ),
                    items: pajakPenanggungValues
                        .map(
                          (value) => DropdownMenuItem(
                            value: value,
                            child: Text(pajakPenanggungLabel(value)),
                          ),
                        )
                        .toList(),
                    onChanged: (value) {
                      if (value == null) return;
                      _update(
                        (current) => _copy(pajakPenanggung: value),
                      );
                    },
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Dibayar pembeli: PPN ditambahkan ke total nota. '
                    'Ditanggung bengkel: PPN dicatat sebagai biaya toko dan '
                    'pembeli hanya membayar harga barang atau jasa.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
          if (AppState.instance.premium) ...[
          SectionCard(
            title: 'Peran dan akses',
            subtitle: 'Ketuk nama peran untuk mengatur menu dan tindakan yang '
                'boleh dipakai. Peran baru dimulai tanpa akses, lalu pilih '
                'aksesnya satu per satu.',
            trailing: FilledButton.tonalIcon(
              onPressed: _addRole,
              icon: const Icon(Icons.add, size: 18),
              label: const Text('Tambah peran'),
            ),
            child: Column(
              children: [
                for (final role in settings.roleNames) _roleCard(settings, role),
              ],
            ),
          ),
          const SizedBox(height: 12),
          ],
          FilledButton.icon(
            onPressed: _busy ? null : _save,
            icon: const Icon(Icons.save_outlined),
            label:
                Text(_busy ? 'Menyimpan...' : 'Simpan aturan transaksi'),
          ),
        ],
      ),
    );
  }
}
