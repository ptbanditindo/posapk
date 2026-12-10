import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../data/access_control.dart';
import '../../data/account_service.dart';
import '../../data/app_database.dart';
import '../../data/device_service.dart';
import '../../data/google_auth_service.dart';
import '../../data/license_service.dart';
import '../../data/owner_access_api.dart';
import '../../data/pin_service.dart';
import '../../data/reconciliation_service.dart';
import '../../data/store_settings.dart';
import '../../state/app_state.dart';
import '../../sync/sync_service.dart';
import '../entry_gate.dart';
import '../upload_backup_dialog.dart';
import '../widgets.dart';
import 'sync_conflicts_screen.dart';

class PremiumScreen extends StatefulWidget {
  const PremiumScreen({super.key});

  @override
  State<PremiumScreen> createState() => _PremiumScreenState();
}

class _PremiumScreenState extends State<PremiumScreen> {
  Map<String, Object?>? _status;
  Map<String, Object?>? _ownerRow;
  String? _licenseEmail;
  List<Map<String, Object?>> _accounts = [];
  List<Map<String, Object?>> _devices = [];
  List<Map<String, Object?>>? _relayAccounts;
  List<Map<String, Object?>>? _relayDevices;
  List<Map<String, Object?>> _reconcileRequests = [];
  Map<String, Object?>? _syncStatus;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
    AppState.instance.addListener(_load);
  }

  @override
  void dispose() {
    AppState.instance.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final status = await LicenseService.instance.status();
    final owner = await LicenseService.instance.owner();
    final accounts = await AccountService.instance.listAccounts();
    final devices = await DeviceService.instance.listDevices();
    final sync = await SyncService.instance.status();
    final email = await AppDatabase.instance.getSetting('license.email');
    final reconcile = await ReconciliationService.instance.openRequests();
    List<Map<String, Object?>>? relayAccounts = _relayAccounts;
    List<Map<String, Object?>>? relayDevices = _relayDevices;
    if (relayAccounts == null || relayDevices == null) {
      final api = await _ownerApi();
      if (api != null) {
        try {
          final storeId = await SyncService.instance.storeId();
          relayAccounts = await api.accounts();
          relayDevices = await api.devices(
            limit: 500,
            storeId: storeId,
          );
        } catch (_) {
          // Server belum siap; daftar akses tetap kosong.
        }
      }
    }
    if (!mounted) return;
    setState(() {
      _status = status;
      _ownerRow = owner;
      _licenseEmail = email;
      _accounts = accounts;
      _devices = devices;
      _syncStatus = sync;
      _reconcileRequests = reconcile;
      _relayAccounts = relayAccounts;
      _relayDevices = relayDevices;
    });
  }

  Future<OwnerApi?> _ownerApi() async {
    final url = await SyncService.instance.relayUrl();
    final token = await SyncService.instance.relayDeviceToken();
    final ownerId = await LicenseService.instance.ownerId();
    if (url == null ||
        url.isEmpty ||
        token == null ||
        token.isEmpty ||
        ownerId == null ||
        ownerId.isEmpty) {
      return null;
    }
    return OwnerApi(baseUrl: url, deviceToken: token, ownerId: ownerId);
  }

  Future<void> _refreshRelayAccess() async {
    final api = await _ownerApi();
    if (api == null) {
      if (mounted) {
        showSnack(
          context,
          'Perangkat ini belum terhubung ke server akun. Sambungkan '
          'perangkat lebih dulu.',
          error: true,
        );
      }
      return;
    }
    if (!mounted) return;
    setState(() => _busy = true);
    try {
      final accounts = await api.accounts();
      final devices = await api.devices(
        limit: 500,
        storeId: await SyncService.instance.storeId(),
      );
      if (!mounted) return;
      setState(() {
        _relayAccounts = accounts;
        _relayDevices = devices;
      });
    } catch (error) {
      if (mounted) {
        showSnack(context, 'Daftar akses gagal dimuat: $error',
            error: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pushAccountsToServer({bool silent = false}) async {
    final api = await _ownerApi();
    if (api == null) {
      if (!silent && mounted) {
        showSnack(
          context,
          'Perangkat ini belum terhubung ke server akun. Sambungkan '
          'perangkat lebih dulu.',
          error: true,
        );
      }
      return;
    }
    final store = await SyncService.instance.storeId();
    final settings = await StoreSettingsService.instance.ensure();
    if (!silent) setState(() => _busy = true);
    try {
      var count = 0;
      // Akun nonaktif juga wajib dikirim agar relay mencabut sesinya.
      for (final account in _accounts) {
        final syncId = '${account['sync_id'] ?? ''}';
        final username = '${account['username'] ?? ''}';
        if (syncId.isEmpty || username.isEmpty) continue;
        final stores = _jsonList(account['store_ids']);
        final role = '${account['role_base'] ?? 'KASIR'}';
        final extras = _jsonList(account['extra_permissions_json']);
        await api.saveAccount(
          syncId: syncId,
          username: username,
          nama: '${account['nama'] ?? ''}',
          role: role,
          permissions: settings.accessFor(role, extras: extras).toList(),
          permissionGrants: extras,
          stores: stores.isEmpty ? [store] : stores,
          passwordHash: '${account['password_hash'] ?? ''}',
          passwordSalt: '${account['password_salt'] ?? ''}',
          passwordIterations:
              (account['password_iterations'] as num?)?.toInt() ?? 600000,
          aktif: account['aktif'] == 1,
          permissionVersion:
              (account['permission_version'] as num?)?.toInt() ?? 1,
          permissionsExplicit: true,
        );
        count++;
      }
      await _refreshRelayAccess();
      if (!silent && mounted) {
        showSnack(context, '$count akun sudah dikirim ke server akun.');
      }
    } catch (error) {
      if (!mounted) return;
      // Walau diam, kegagalan tetap diberitahukan: tanpa ini karyawan
      // masih bisa masuk dengan password atau izin lama di HP lain.
      showSnack(
        context,
        silent
            ? 'Perubahan tersimpan di HP ini, tetapi belum terkirim ke server '
                'akun. Tekan "Kirim akun ke server" saat ada internet.'
            : 'Akun gagal dikirim ke server. $error',
        error: true,
      );
    } finally {
      if (!silent && mounted) setState(() => _busy = false);
    }
  }

  List<String> _jsonList(Object? raw) {
    if (raw is List) return raw.map((value) => '$value').toList();
    try {
      final decoded = jsonDecode('${raw ?? '[]'}');
      if (decoded is List) return decoded.map((value) => '$value').toList();
    } catch (_) {}
    return const [];
  }

  Future<void> _createPairingCode(Map<String, Object?> account) async {
    final api = await _ownerApi();
    final syncId = '${account['sync_id'] ?? ''}';
    if (api == null || syncId.isEmpty) {
      if (mounted) {
        showSnack(
          context,
          'Perangkat ini belum terhubung ke server akun. Sambungkan '
          'perangkat lebih dulu.',
          error: true,
        );
      }
      return;
    }
    final stores = _jsonList(account['store_ids']);
    final storeId =
        stores.isEmpty ? await SyncService.instance.storeId() : stores.first;
    setState(() => _busy = true);
    try {
      final result = await api.createInvite(
        accountSyncId: syncId,
        storeId: storeId,
      );
      if (!mounted) return;
      final expires = DateTime.tryParse('${result['expires_at'] ?? ''}');
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: const Text('Kode hubungkan perangkat'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SelectableText(
                '${result['code'] ?? ''}',
                style: const TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 4,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                expires == null
                    ? 'Kode hanya dapat dipakai sekali.'
                    : 'Berlaku sampai '
                        '${DateFormat('dd/MM/yyyy HH:mm').format(expires.toLocal())}.',
              ),
              const SizedBox(height: 8),
              const Text(
                'Buka aplikasi di HP karyawan, pilih "Hubungkan perangkat '
                'karyawan", lalu masukkan kode ini. Kode hangus setelah '
                'dipakai.',
                textAlign: TextAlign.center,
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () async {
                await Clipboard.setData(
                  ClipboardData(text: '${result['code'] ?? ''}'),
                );
                if (context.mounted) Navigator.pop(context);
              },
              child: const Text('Salin'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Tutup'),
            ),
          ],
        ),
      );
      await _refreshRelayAccess();
    } catch (error) {
      if (mounted) {
        showSnack(context, 'Kode gagal dibuat: $error', error: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _revokeRelayDevice(Map<String, Object?> device) async {
    final api = await _ownerApi();
    final id = '${device['id'] ?? ''}';
    final current = await SyncService.instance.relayDeviceId();
    if (api == null || id.isEmpty) return;
    if (!mounted) return;
    if (id == current) {
      showSnack(
        context,
        'Perangkat yang sedang dipakai tidak bisa dicabut dari sini.',
        error: true,
      );
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Cabut perangkat'),
        content: Text(
          'Cabut ${device['nama'] ?? 'perangkat ini'}? Perangkat itu harus '
          'dihubungkan ulang sebelum bisa mengirim data.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Cabut'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _busy = true);
    try {
      await api.revokeDevice(id);
      await _refreshRelayAccess();
      if (mounted) showSnack(context, 'Perangkat dicabut.');
    } catch (error) {
      if (mounted) {
        showSnack(context, 'Perangkat gagal dicabut: $error', error: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _showReconcileRequests() async {
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Data yang perlu dicocokkan'),
        content: SizedBox(
          width: 420,
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final row in _reconcileRequests)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text('${row['tanggal']} · ${row['data_type']}'),
                  subtitle: Text('${row['alasan']} · ${row['status']}'),
                ),
            ],
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Tutup'),
          ),
        ],
      ),
    );
  }

  Future<void> _activateLicense() async {
    final token = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Pasang lisensi server'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Tempel token lisensi dari server. Aplikasi memeriksa '
              'keaslian dan masa berlaku lisensi di perangkat ini.',
            ),
            const SizedBox(height: 12),
            TextField(
              controller: token,
              minLines: 3,
              maxLines: 5,
              decoration: const InputDecoration(
                labelText: 'Token lisensi',
                helperText: 'Tempel seluruh token. Bentuknya panjang dan '
                    'tanpa spasi.',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Pasang lisensi'),
          ),
        ],
      ),
    );
    final value = token.text.trim();
    token.dispose();
    if (confirmed != true || value.isEmpty) return;
    try {
      await LicenseService.instance.installToken(value);
      final recovery = await LicenseService.instance.recoveryCodeOnce();
      await _load();
      if (!mounted) return;
      if (recovery != null) {
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Kode pemulihan pemilik'),
            content: Text(
              '$recovery\n\nKode ini hanya tampil sekali. Simpan di tempat '
              'aman. Setelah Anda menekan "Sudah disimpan", kode dihapus dari '
              'perangkat.',
            ),
            actions: [
              FilledButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Sudah disimpan'),
              ),
            ],
          ),
        );
        await LicenseService.instance.clearRecoveryCode();
      }
    } catch (error) {
      if (mounted) {
        showSnack(context, 'Lisensi gagal dipasang: $error', error: true);
      }
    }
  }

  Future<void> _googleLogin() async {
    setState(() => _busy = true);
    try {
      final result = await GoogleAuthService.instance.activate();
      await _load();
      if (!mounted) return;
      showSnack(
        context,
        'Lisensi aktif untuk ${result['email']} sampai '
        '${result['period_end'] ?? '-'}.',
      );
    } on GoogleAuthException catch (error) {
      if (mounted) showSnack(context, error.message, error: true);
    } catch (error) {
      if (mounted) {
        showSnack(context, 'Lisensi Google gagal diaktifkan: $error',
            error: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addAccount() async {
    final settings = await StoreSettingsService.instance.ensure();
    if (!mounted) return;
    final input = await showDialog<_AccountInput>(
      context: context,
      builder: (_) => _AccountDialog(
        roles: settings.roleNames,
        roleName: roleDisplayName,
      ),
    );
    if (input == null || !mounted) return;
    if (input.password.length < 8) {
      showSnack(context, 'Password awal minimal 8 huruf atau angka.',
          error: true);
      return;
    }
    try {
      await AccountService.instance.createAccount(
        username: input.username,
        nama: input.nama,
        role: input.role,
        password: input.password,
        extraPermissions: input.permissions,
        actor: AppState.instance.requireOperator,
        enqueue: (txn, syncId) =>
            SyncService.instance.enqueueEmployee(syncId, txn: txn),
      );
      await _load();
      await _pushAccountsToServer(silent: true);
      if (mounted) {
        showSnack(
          context,
          'Akun ${input.username} dibuat. Password awal: '
          '${input.password}. Catat sekarang.',
        );
      }
    } catch (error) {
      if (mounted) {
        showSnack(context, 'Akun gagal dibuat: $error', error: true);
      }
    }
  }

  Future<void> _editAccount(Map<String, Object?> account) async {
    final settings = await StoreSettingsService.instance.ensure();
    if (!mounted) return;
    final input = await showDialog<_AccountInput>(
      context: context,
      builder: (_) => _AccountDialog(
        roles: settings.roleNames,
        roleName: roleDisplayName,
        account: account,
      ),
    );
    if (input == null || !mounted) return;
    if (input.password.isNotEmpty && input.password.length < 8) {
      showSnack(context, 'Password minimal 8 huruf atau angka.', error: true);
      return;
    }
    try {
      await AccountService.instance.updateAccount(
        account['id'] as int,
        nama: input.nama,
        role: input.role,
        aktif: input.aktif,
        extraPermissions: input.permissions,
        storeIds: _jsonList(account['store_ids']).isEmpty
            ? const ['utama']
            : _jsonList(account['store_ids']),
        actor: AppState.instance.requireOperator,
        enqueue: (txn, syncId) =>
            SyncService.instance.enqueueEmployee(syncId, txn: txn),
      );
      if (input.password.isNotEmpty) {
        await AccountService.instance.resetPassword(
          account['id'] as int,
          password: input.password,
          actor: AppState.instance.requireOperator,
        );
      }
      await _load();
      await _pushAccountsToServer(silent: true);
      if (mounted) {
        showSnack(
          context,
          input.password.isNotEmpty
              ? 'Akun ${input.username} diperbarui, password baru tersimpan.'
              : 'Akun ${input.username} diperbarui.',
        );
      }
    } catch (error) {
      if (mounted) {
        showSnack(context, 'Akun gagal diperbarui: $error', error: true);
      }
    }
  }

  Future<void> _registerOwnerDevice() async {
    setState(() => _busy = true);
    try {
      final result = await DeviceService.instance.registerDevice(
        nama: 'Perangkat ini',
        kind: 'owner',
        makeCurrent: true,
      );
      await _load();
      if (mounted) {
        showSnack(context, 'Perangkat pemilik terdaftar: ${result['id']}');
      }
    } catch (error) {
      if (mounted) {
        showSnack(context, 'Perangkat gagal didaftarkan: $error',
            error: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _registerEmployeeDevice() async {
    final active = _accounts.where((row) => row['aktif'] == 1).toList();
    if (active.isEmpty) {
      showSnack(context, 'Buat akun karyawan dulu sebelum mendaftarkan '
          'perangkat.', error: true);
      return;
    }
    int? accountId = active.first['id'] as int;
    final nama = TextEditingController(text: 'Perangkat karyawan');
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          scrollable: true,
          title: const Text('Perangkat karyawan'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nama,
                decoration: const InputDecoration(
                  labelText: 'Nama perangkat',
                  helperText: 'Contoh: HP kasir toko.',
                ),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<int>(
                initialValue: accountId,
                decoration: const InputDecoration(
                  labelText: 'Akun karyawan',
                ),
                items: active
                    .map(
                      (row) => DropdownMenuItem(
                        value: row['id'] as int,
                        child: Text('${row['nama']} (${row['username']})'),
                      ),
                    )
                    .toList(),
                onChanged: (value) =>
                    setDialogState(() => accountId = value),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Batal'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Daftarkan'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) return;
    try {
      final result = await DeviceService.instance.registerDevice(
        nama: nama.text,
        kind: 'employee',
        employeeAccountId: accountId,
      );
      await _load();
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Token perangkat'),
          content: SelectableText(
            '${result['nama']}\nID perangkat: ${result['id']}\n\n'
            'Token hanya tampil sekali. Salin sekarang:\n${result['token']}',
          ),
          actions: [
            TextButton.icon(
              onPressed: () async {
                await Clipboard.setData(
                  ClipboardData(text: '${result['token']}'),
                );
                if (context.mounted) showSnack(context, 'Token disalin.');
              },
              icon: const Icon(Icons.copy_outlined),
              label: const Text('Salin token'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Tutup'),
            ),
          ],
        ),
      );
    } catch (error) {
      if (mounted) {
        showSnack(context, 'Perangkat gagal didaftarkan: $error',
            error: true);
      }
    }
  }

  Future<void> _connectDevice() async {
    setState(() => _busy = true);
    try {
      final result = await SyncService.instance.registerRelayDevice(
        nama: 'Perangkat PusatkuPOS',
      );
      await _load();
      if (!mounted) return;
      if (result['key_pending'] == true) {
        showSnack(
          context,
          'Perangkat tersambung. Tunggu pemilik membagikan akses toko.',
        );
      } else {
        showSnack(context, 'Perangkat tersambung.');
      }
    } catch (error) {
      if (mounted) {
        showSnack(context, 'Perangkat gagal disambungkan: $error',
            error: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _syncNow() async {
    setState(() => _busy = true);
    try {
      final result = await SyncService.instance.syncNow();
      await _load();
      if (!mounted) return;
      if (result['snapshot_required'] == true) {
        showSnack(
          context,
          'Perangkat ini tertinggal. Minta pemilik mengunggah cadangan '
          'data.',
        );
      } else if (result['snapshot_applied'] == true) {
        showSnack(context, 'Cadangan data sudah dipasang. Sinkronkan lagi '
            'untuk mengambil perubahan terbaru.');
      } else {
        showSnack(
          context,
          'Sinkron selesai: ${result['sent']} data terkirim, '
          '${result['applied']} data diterima.',
        );
      }
    } catch (error) {
      if (mounted) {
        showSnack(context, 'Sinkronisasi gagal: $error', error: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _rotateKey() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Ganti kunci toko?'),
        content: const Text(
          'Semua perangkat aktif akan menerima kunci baru. Perangkat yang '
          'sudah dicabut tidak bisa membuka data baru, tetapi data lama tetap '
          'bisa dibaca dengan kunci sebelumnya.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Ganti kunci'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => _busy = true);
    try {
      final result = await SyncService.instance.rotateStoreKey();
      if (!mounted) return;
      showSnack(
        context,
        'Kunci toko versi ${result['version']} aktif untuk '
        '${result['devices']} perangkat.',
      );
      await _load();
    } catch (error) {
      if (mounted) {
        showSnack(context, 'Kunci toko gagal diganti: $error', error: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _shareStoreKey() async {
    setState(() => _busy = true);
    try {
      final count = await SyncService.instance.syncStoreKeysToDevices();
      if (!mounted) return;
      showSnack(
        context,
        count == 0
            ? 'Semua perangkat aktif sudah memakai kunci toko terbaru.'
            : 'Kunci toko dibagikan ke $count perangkat aktif.',
      );
    } catch (error) {
      if (mounted) {
        showSnack(context, 'Kunci toko gagal dibagikan: $error',
            error: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _uploadSnapshot() async {
    final uploaded = await showUploadBackupDialog(context);
    if (!mounted || !uploaded) return;
    await _load();
    if (mounted) {
      showSnack(context, 'Cadangan toko berhasil diunggah.');
    }
  }

  Future<void> _takeSnapshot() async {
    setState(() => _busy = true);
    try {
      final result = await SyncService.instance.bootstrapNow();
      await _load();
      if (!mounted) return;
      if (result['applied'] == true) {
        showSnack(context, 'Cadangan data dipasang sampai urutan '
            '${result['cursor']}.');
      } else {
        showSnack(context, 'Belum ada cadangan data yang bisa dipasang.');
      }
    } catch (error) {
      if (mounted) {
        showSnack(context, 'Cadangan data gagal diambil: $error',
            error: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _verifyRecoveryCode() async {
    final controller = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Pulihkan akses dengan kode'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Masukkan kode pemulihan pemilik. Jika cocok, minta token '
              'lisensi baru ke server memakai ID pemilik.',
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'Kode pemulihan',
                helperText: 'Kode dari penyedia lisensi atau pemilik '
                    'toko.',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Verifikasi'),
          ),
        ],
      ),
    );
    final code = controller.text.trim();
    controller.dispose();
    if (ok != true || code.isEmpty) return;
    final valid = await LicenseService.instance.verifyRecoveryCode(code);
    if (!mounted) return;
    if (!valid) {
      showSnack(context, 'Kode pemulihan tidak cocok. Periksa huruf dan '
          'angkanya.', error: true);
      return;
    }
    final ownerId = await LicenseService.instance.ownerId();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Kode pemulihan valid'),
        content: Text(
          'ID pemilik: ${ownerId ?? '-'}\n\n'
          'Hubungi penyedia lisensi untuk menerbitkan token baru, lalu pasang '
          'token itu di layar ini.',
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Tutup'),
          ),
        ],
      ),
    );
  }

  /// Fitur karyawan hanya untuk premium; versi gratis tidak menampilkannya.
  bool get _canManageAccounts =>
      AppState.instance.premium &&
      (AppState.instance.isOwner || AppState.instance.can('kelola_akun'));
  bool get _canManageDevices =>
      AppState.instance.isOwner || AppState.instance.can('kelola_perangkat');
  bool get _canManageLicense =>
      AppState.instance.isOwner || AppState.instance.can('lisensi');

  @override
  Widget build(BuildContext context) {
    final premium = _status?['premium'] == true;
    final expired = _status?['expired'] == true;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Premium',
                style: Theme.of(context)
                    .textTheme
                    .headlineSmall
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
            ),
            if (_busy) const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (!premium)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Card(
              color: Theme.of(context).colorScheme.errorContainer,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Text(
                  expired
                      ? 'Lisensi sudah kedaluwarsa. Data dan kasir offline '
                          'tetap bisa dipakai. Sinkronisasi dan multi-toko '
                          'mati sampai lisensi diperbarui.'
                      : 'Belum ada lisensi server yang aktif. Kasir offline '
                          'tetap gratis. Sinkronisasi dan multi-toko '
                          'memerlukan lisensi.',
                ),
              ),
            ),
          ),
        if (_canManageLicense)
          SectionCard(
            title: 'Lisensi dan ID pemilik',
          trailing: premium
              ? const Chip(label: Text('Premium'))
              : FilledButton.tonal(
                  onPressed: _activateLicense,
                  child: const Text('Pasang lisensi'),
                ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _line('ID pemilik', '${_status?['owner_id'] ?? '-'}'),
              _line('Paket', '${_status?['plan'] ?? 'free'}'),
              _line('Berlaku sampai', '${_status?['period_end'] ?? '-'}'),
              _line('Jumlah toko', '${_status?['store_limit'] ?? 1} toko'),
              if ((_licenseEmail ?? '').isNotEmpty)
                _line('Akun Google', _licenseEmail!),
              if (!premium) ...[
                const SizedBox(height: 12),
                if (GoogleAuthService.instance.configured &&
                    GoogleAuthService.instance.supported)
                  FilledButton.icon(
                    onPressed: _busy ? null : _googleLogin,
                    icon: const Icon(Icons.login),
                    label: Text(
                      expired
                          ? 'Pulihkan lisensi dengan Google'
                          : 'Masuk dengan Google',
                    ),
                  )
                else
                  Text(
                    !GoogleAuthService.instance.configured
                        ? 'Masuk dengan Google belum tersedia di versi ini. '
                            'Gunakan token lisensi manual.'
                        : 'Masuk dengan Google hanya tersedia di Android, '
                            'iOS, macOS, dan web.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
              ],
              if (_status?['recovery_available'] == true) ...[
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: _verifyRecoveryCode,
                    icon: const Icon(Icons.key_outlined),
                    label: const Text('Pulihkan akses dengan kode'),
                  ),
                ),
              ],
              if ((_ownerRow?['public_key'] as String? ?? '').isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  'Kunci publik pemilik',
                  style: Theme.of(context).textTheme.labelMedium,
                ),
                SelectableText(
                  _ownerRow!['public_key'] as String,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
              if (!premium)
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text(
                    'Lisensi hanya diterbitkan server. Token berisi ID '
                    'pemilik, masa berlaku, dan jumlah toko.',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (_canManageAccounts)
          SectionCard(
            title: 'Akun karyawan',
          trailing: TextButton.icon(
            onPressed: _addAccount,
            icon: const Icon(Icons.person_add_alt_1),
            label: const Text('Tambah akun'),
          ),
          child: _accounts.isEmpty
              ? const Text('Belum ada akun karyawan.')
              : Column(
                  children: _accounts
                      .map(
                        (account) => ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text('${account['nama']}'),
                          subtitle: Text(
                            '${account['username']} · '
                            '${roleLabels[account['role_base']] ?? account['role_base']} · '
                            '${account['aktif'] == 1 ? 'aktif' : 'nonaktif'}',
                          ),
                          trailing: PopupMenuButton<String>(
                            onSelected: (value) => _accountAction(account, value),
                            itemBuilder: (context) => const [
                              PopupMenuItem(
                                value: 'ubah',
                                child: Text('Ubah peran dan akses'),
                              ),
                              PopupMenuItem(
                                value: 'reset-password',
                                child: Text('Reset password'),
                              ),
                              PopupMenuItem(
                                value: 'reset-pin',
                                child: Text('Reset PIN'),
                              ),
                              PopupMenuItem(
                                value: 'audit',
                                child: Text('Riwayat audit'),
                              ),
                            ],
                          ),
                        ),
                      )
                      .toList(),
                ),
        ),
        const SizedBox(height: 12),
        if (_canManageDevices)
          SectionCard(
            title: 'Perangkat',
          trailing: PopupMenuButton<String>(
            enabled: premium,
            onSelected: (value) {
              if (value == 'owner') _registerOwnerDevice();
              if (value == 'employee') _registerEmployeeDevice();
            },
            itemBuilder: (context) => const [
              PopupMenuItem(
                value: 'owner',
                child: Text('Daftarkan perangkat pemilik'),
              ),
              PopupMenuItem(
                value: 'employee',
                child: Text('Daftarkan perangkat karyawan'),
              ),
            ],
          ),
          child: _devices.isEmpty
              ? const Text('Belum ada perangkat terdaftar.')
              : Column(
                  children: _devices
                      .map(
                        (device) => ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            device['kind'] == 'owner'
                                ? Icons.phone_android_outlined
                                : Icons.badge_outlined,
                          ),
                          title: Text('${device['nama']}'),
                          subtitle: Text(
                            '${device['kind'] == 'owner' ? 'Pemilik' : 'Karyawan'}'
                            ' · ${device['id']}\n'
                            '${device['revoked_at'] == null ? 'aktif' : 'dicabut'}',
                          ),
                          isThreeLine: true,
                          trailing: device['revoked_at'] == null
                              ? TextButton(
                                  onPressed: () async {
                                    final ok = await confirmAction(
                                      context,
                                      title: 'Cabut perangkat',
                                      message:
                                          'Cabut ${device['nama'] ?? 'perangkat ini'}? '
                                          'Perangkat itu harus didaftarkan '
                                          'ulang sebelum bisa dipakai lagi.',
                                      confirmLabel: 'Cabut',
                                    );
                                    if (!ok) return;
                                    try {
                                      await DeviceService.instance.revokeDevice(
                                        device['id'] as String,
                                      );
                                      await _load();
                                    } catch (error) {
                                      if (context.mounted) {
                                        showSnack(
                                          context,
                                          'Perangkat gagal dicabut: $error',
                                          error: true,
                                        );
                                      }
                                    }
                                  },
                                  child: const Text('Cabut'),
                                )
                              : null,
                        ),
                      )
                      .toList(),
                ),
        ),
        const SizedBox(height: 12),
        if (_canManageAccounts || _canManageDevices)
          SectionCard(
            title: 'Akses karyawan',
          subtitle:
              'Kode untuk menghubungkan perangkat berlaku 10 menit dan '
              'hangus setelah dipakai satu perangkat.',
          trailing: IconButton(
            tooltip: 'Muat akses',
            onPressed: _busy ? null : _refreshRelayAccess,
            icon: const Icon(Icons.refresh),
          ),
          child: _relayAccounts == null
              ? const Text(
                  'Perangkat ini belum terhubung ke server akun. '
                  'Sambungkan perangkat lebih dulu.',
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: FilledButton.tonalIcon(
                        onPressed: _busy ? null : _pushAccountsToServer,
                        icon: const Icon(Icons.cloud_upload_outlined),
                        label: const Text('Kirim akun ke server'),
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (_relayAccounts!.isEmpty)
                      const Text('Belum ada akun karyawan di server.')
                    else
                      ..._relayAccounts!.map(
                        (account) => ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.badge_outlined),
                          title: Text('${account['nama'] ?? '-'}'),
                          subtitle: Text(
                            '${account['username'] ?? '-'} · '
                            '${roleLabels[account['role_base']] ?? account['role_base'] ?? '-'}',
                          ),
                          trailing: TextButton.icon(
                            onPressed: _busy
                                ? null
                                : () => _createPairingCode(account),
                            icon: const Icon(Icons.qr_code_2, size: 18),
                            label: const Text('Buat kode'),
                          ),
                        ),
                      ),
                    const Divider(height: 24),
                    Text(
                      'Perangkat terdaftar',
                      style: Theme.of(context)
                          .textTheme
                          .titleSmall
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 4),
                    if ((_relayDevices ?? const []).isEmpty)
                      const Text('Belum ada perangkat terdaftar.')
                    else
                      ...(_relayDevices ?? const []).map(
                        (device) {
                          final revoked =
                              '${device['revoked_at'] ?? ''}'.isNotEmpty;
                          final lastSeen = _lastSeenLabel(device);
                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(
                              device['kind'] == 'owner'
                                  ? Icons.phone_android_outlined
                                  : Icons.badge_outlined,
                            ),
                            title: Text('${device['nama'] ?? 'Perangkat'}'),
                            subtitle: Text(
                              revoked
                                  ? 'dicabut'
                                  : '${device['kind'] == 'owner' ? 'Pemilik' : 'Karyawan'}'
                                      ' · $lastSeen'
                                      '${_keyLabel(device)}',
                            ),
                            trailing: revoked
                                ? null
                                : TextButton(
                                    onPressed: _busy
                                        ? null
                                        : () => _revokeRelayDevice(device),
                                    child: const Text('Cabut'),
                                  ),
                          );
                        },
                      ),
                  ],
                ),
        ),
        const SizedBox(height: 12),
        if (_canManageDevices)
          SectionCard(
            title: 'Sinkronisasi',
          subtitle:
              'Data toko dikirim terenkripsi antar perangkat milik akun Anda.',
          child: Column(
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.tonal(
                    onPressed: premium ? _connectDevice : null,
                    child: const Text('Sambungkan perangkat ini'),
                  ),
                  FilledButton(
                    onPressed: premium ? _syncNow : null,
                    child: const Text('Sinkron sekarang'),
                  ),
                  OutlinedButton(
                    onPressed: premium ? _shareStoreKey : null,
                    child: const Text('Bagikan kunci ke perangkat'),
                  ),
                  OutlinedButton(
                    onPressed: premium ? _rotateKey : null,
                    child: const Text('Ganti kunci toko'),
                  ),
                  OutlinedButton(
                    onPressed: premium ? _uploadSnapshot : null,
                    child: const Text('Unggah cadangan data'),
                  ),
                  OutlinedButton(
                    onPressed: premium ? _takeSnapshot : null,
                    child: const Text('Ambil cadangan data'),
                  ),
                  OutlinedButton(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => const SyncConflictsScreen(),
                      ),
                    ),
                    child: Text(
                      'Perlu diputuskan '
                      '(${_syncStatus?['conflicts'] ?? 0})',
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              _line('Sinkron terakhir', _lastSyncLabel),
              _line('Menunggu dikirim', '${_syncStatus?['pending'] ?? 0}'),
              _line(
                'Data bermasalah / gagal',
                '${((_syncStatus?['failed'] as int?) ?? 0) + ((_syncStatus?['blocking'] as int?) ?? 0)}',
              ),
              _line(
                'Nomor urut data terakhir',
                '${_syncStatus?['cursor'] ?? 0}',
              ),
              _line(
                'Data perlu dicocokkan',
                '${_reconcileRequests.length}',
              ),
              if (_reconcileRequests.isNotEmpty)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: _showReconcileRequests,
                    child: const Text('Lihat data'),
                  ),
                ),
              if (_syncStatus?['storage_warning'] == true) ...[
                const SizedBox(height: 8),
                Text(
                  'Penyimpanan server hampir penuh. Data lama dihapus '
                  'otomatis setelah semua perangkat menerimanya. Cabut '
                  'perangkat yang sudah tidak dipakai.',
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.error,
                    fontSize: 12,
                  ),
                ),
              ],
              if (_syncStatus?['stale'] == true) ...[
                const SizedBox(height: 8),
                Text(
                  'Ada perubahan yang belum terkirim lebih dari 24 jam. '
                  'Periksa koneksi atau buka daftar data yang perlu '
                  'diputuskan.',
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.error,
                    fontSize: 12,
                  ),
                ),
              ],
              if (('${_syncStatus?['last_error'] ?? ''}').isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  'Kesalahan terakhir: ${_syncStatus?['last_error']}',
                  style: const TextStyle(fontSize: 12),
                ),
              ],
            ],
          ),
        ),
        if (AppState.instance.isOwner) ...[
          const SizedBox(height: 12),
          SectionCard(
            title: 'Hapus akun',
            subtitle: 'Menghapus akun pemilik dan semua data toko yang '
                'tersimpan di server secara permanen.',
            child: Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: _busy ? null : _deleteAccount,
                icon: const Icon(Icons.person_remove_outlined),
                label: const Text('Hapus akun saya'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Theme.of(context).colorScheme.error,
                ),
              ),
            ),
          ),
        ],
        const SizedBox(height: 24),
      ],
    );
  }

  /// Hapus akun (syarat Play Store): menghapus akun dan data server, lalu
  /// menawarkan penghapusan data di perangkat lewat reset perangkat.
  Future<void> _deleteAccount() async {
    final api = await _ownerApi();
    if (!mounted) return;
    if (api == null) {
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Tidak ada akun di server'),
          content: const Text(
            'Perangkat ini tidak terhubung ke akun server, jadi tidak ada data '
            'toko Anda yang tersimpan di server dari perangkat ini.\n\n'
            'Untuk menghapus data di perangkat ini, pakai Pengaturan > '
            'Reset perangkat.',
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Mengerti'),
            ),
          ],
        ),
      );
      return;
    }
    final confirm = await showDialog<String>(
      context: context,
      builder: (_) => const _DeleteAccountDialog(),
    );
    if (confirm == null || !mounted) return;
    if (!await PinService.instance.verify(confirm)) {
      if (mounted) {
        showSnack(context, 'PIN pemilik salah. Akun tidak dihapus.',
            error: true);
      }
      return;
    }
    setState(() => _busy = true);
    try {
      await api.deleteAccount();
    } catch (error) {
      if (mounted) {
        setState(() => _busy = false);
        showSnack(context, 'Akun gagal dihapus: $error', error: true);
      }
      return;
    }
    if (!mounted) return;
    setState(() => _busy = false);
    final resetNow = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('Akun sudah dihapus'),
        content: const Text(
          'Akun dan semua data toko di server sudah dihapus. Data di perangkat '
          'ini masih ada.\n\nHapus juga data di perangkat ini sekarang? '
          'Buat cadangan lebih dulu bila masih memerlukannya.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Simpan data di perangkat'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Hapus data perangkat'),
          ),
        ],
      ),
    );
    if (resetNow == true && mounted) await resetDeviceSession(context);
  }

  String get _lastSyncLabel {
    final raw = '${_syncStatus?['last_success_at'] ?? ''}';
    if (raw.isEmpty) return 'Belum pernah';
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) return raw;
    return DateFormat('dd/MM/yyyy HH:mm').format(parsed.toLocal());
  }

  String _lastSeenLabel(Map<String, Object?> device) {
    final raw = '${device['last_seen_at'] ?? ''}';
    if (raw.isEmpty) return 'belum pernah terhubung';
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) return raw;
    final local = parsed.toLocal();
    final days = DateTime.now().difference(local).inDays;
    final label = DateFormat('dd/MM/yyyy HH:mm').format(local);
    return days >= 7 ? '$label (lama tidak terhubung)' : label;
  }

  String _keyLabel(Map<String, Object?> device) {
    final version = (device['key_version'] as num?)?.toInt() ?? 0;
    if (version <= 0) return ' · belum punya kunci';
    return ' · kunci versi $version';
  }

  Widget _line(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(child: Text(label)),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _accountAction(Map<String, Object?> account, String action) async {
    final id = account['id'] as int;
    if (action == 'ubah') {
      await _editAccount(account);
      return;
    }
    if (action == 'reset-password') {
      final password = TextEditingController();
      var error = '';
      final nextPassword = await showDialog<String>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (dialogContext, setDialogState) => AlertDialog(
            title: const Text('Reset password'),
            content: TextField(
              controller: password,
              obscureText: true,
              decoration: InputDecoration(
                labelText: 'Password baru (minimal 8)',
                helperText: 'Minta karyawan menggantinya setelah masuk.',
                errorText: error.isEmpty ? null : error,
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Batal'),
              ),
              FilledButton(
                onPressed: () {
                  final value = password.text.trim();
                  if (value.length < 8) {
                    setDialogState(
                      () => error = 'Password minimal 8 huruf atau angka.',
                    );
                    return;
                  }
                  Navigator.pop(dialogContext, value);
                },
                child: const Text('Simpan password'),
              ),
            ],
          ),
        ),
      );
      password.dispose();
      if (nextPassword == null) return;
      try {
        await AccountService.instance.resetPassword(
          id,
          password: nextPassword,
          actor: AppState.instance.requireOperator,
        );
        await _load();
        // Password lama harus berhenti berlaku juga untuk login di HP lain.
        await _pushAccountsToServer(silent: true);
        if (mounted) showSnack(context, 'Password sudah direset.');
      } catch (resetError) {
        if (mounted) {
          showSnack(
            context,
            'Password gagal direset: $resetError',
            error: true,
          );
        }
      }
    } else if (action == 'reset-pin') {
      try {
        await AccountService.instance.resetPin(
          id,
          actor: AppState.instance.requireOperator,
        );
        await _load();
        if (mounted) {
          showSnack(
            context,
            'PIN direset; karyawan membuat PIN baru saat login.',
          );
        }
      } catch (resetError) {
        if (mounted) {
          showSnack(context, 'PIN gagal direset: $resetError', error: true);
        }
      }
    } else if (action == 'audit') {
      final rows = await AccountService.instance.auditRows(id);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Riwayat audit ${account['username']}'),
          content: SizedBox(
            width: 420,
            child: rows.isEmpty
                ? const Text('Belum ada catatan audit.')
                : ListView(
                    shrinkWrap: true,
                    children: rows
                        .map(
                          (row) => ListTile(
                            dense: true,
                            title: Text('${row['action']}'),
                            subtitle: Text('${row['created_at']} · ${row['actor']}'),
                          ),
                        )
                        .toList(),
                  ),
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Tutup'),
            ),
          ],
        ),
      );
    }
  }
}

class _AccountInput {
  const _AccountInput({
    required this.username,
    required this.nama,
    required this.role,
    required this.password,
    required this.permissions,
    this.aktif = true,
  });

  final String username;
  final String nama;
  final String role;
  final String password;
  final List<String> permissions;
  final bool aktif;
}

class _AccountDialog extends StatefulWidget {
  const _AccountDialog({
    required this.roles,
    required this.roleName,
    this.account,
  });

  final List<String> roles;
  final String Function(String role) roleName;
  final Map<String, Object?>? account;

  @override
  State<_AccountDialog> createState() => _AccountDialogState();
}

class _AccountDialogState extends State<_AccountDialog> {
  final _username = TextEditingController();
  final _nama = TextEditingController();
  final _password = TextEditingController();
  late final List<String> _roles;
  late String _role;
  late bool _aktif;
  final Set<String> _permissions = {};

  bool get _editing => widget.account != null;

  @override
  void initState() {
    super.initState();
    final account = widget.account;
    _username.text = '${account?['username'] ?? ''}';
    _nama.text = '${account?['nama'] ?? ''}';
    _roles = [...widget.roles];
    _role = canonicalRole('${account?['role_base'] ?? _roles.first}');
    if (!_roles.contains(_role)) _roles.insert(0, _role);
    _aktif = account?['aktif'] != 0;
    _permissions.addAll(
      _decodeList('${account?['extra_permissions_json'] ?? '[]'}'),
    );
  }

  @override
  void dispose() {
    _username.dispose();
    _nama.dispose();
    _password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(_editing ? 'Ubah akun karyawan' : 'Akun karyawan baru'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _username,
              autofocus: !_editing,
              enabled: !_editing,
              decoration: const InputDecoration(
                labelText: 'Nama pengguna',
                helperText: 'Dipakai untuk masuk, tanpa spasi. '
                    'Contoh: budi.',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _nama,
              decoration: const InputDecoration(
                labelText: 'Nama lengkap',
                helperText: 'Contoh: Budi Santoso.',
              ),
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              initialValue: _role,
              decoration: const InputDecoration(
                labelText: 'Peran',
                helperText: 'Menentukan menu dan tindakan yang bisa dibuka.',
              ),
              items: _roles
                  .map(
                    (role) => DropdownMenuItem(
                      value: role,
                      child: Text(widget.roleName(role)),
                    ),
                  )
                  .toList(),
              onChanged: (value) =>
                  setState(() => _role = value ?? _roles.first),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _password,
              obscureText: true,
              decoration: InputDecoration(
                labelText: _editing
                    ? 'Password baru (kosongkan jika tetap)'
                    : 'Password awal (minimal 8)',
                helperText: _editing
                    ? 'Kosongkan jika password tidak diganti.'
                    : 'Minimal 8 huruf atau angka. Berikan ke karyawan.',
              ),
            ),
            if (_editing)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Akun aktif'),
                subtitle: const Text(
                  'Karyawan bisa masuk dan memakai aplikasi.',
                ),
                value: _aktif,
                onChanged: (value) => setState(() => _aktif = value),
              ),
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                'Izin tambahan di atas akses peran',
                style: Theme.of(context).textTheme.labelLarge,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Centang hanya izin yang benar-benar dibutuhkan.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: permissionLabels.entries
                  .map(
                    (entry) => FilterChip(
                      label: Text(entry.value),
                      selected: _permissions.contains(entry.key),
                      onSelected: (value) => setState(() {
                        if (value) {
                          _permissions.add(entry.key);
                        } else {
                          _permissions.remove(entry.key);
                        }
                      }),
                    ),
                  )
                  .toList(),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Batal'),
        ),
        FilledButton(
          onPressed: () {
            Navigator.pop(
              context,
              _AccountInput(
                username: _username.text.trim(),
                nama: _nama.text.trim(),
                role: _role,
                password: _password.text.trim(),
                permissions: _permissions.toList(),
                aktif: _aktif,
              ),
            );
          },
          child: const Text('Simpan akun'),
        ),
      ],
    );
  }
}

List<String> _decodeList(String raw) {
  try {
    final decoded = jsonDecode(raw);
    if (decoded is List) return decoded.map((item) => '$item').toList();
  } catch (_) {}
  return const [];
}

/// Konfirmasi hapus akun: pengguna mengetik HAPUS dan PIN pemilik. Dialog
/// mengembalikan PIN bila konfirmasi lengkap.
class _DeleteAccountDialog extends StatefulWidget {
  const _DeleteAccountDialog();

  @override
  State<_DeleteAccountDialog> createState() => _DeleteAccountDialogState();
}

class _DeleteAccountDialogState extends State<_DeleteAccountDialog> {
  final _word = TextEditingController();
  final _pin = TextEditingController();

  @override
  void dispose() {
    _word.dispose();
    _pin.dispose();
    super.dispose();
  }

  bool get _ready =>
      _word.text.trim().toUpperCase() == 'HAPUS' && _pin.text.trim().isNotEmpty;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: const Text('Hapus akun secara permanen?'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Yang dihapus dari server dan tidak bisa dikembalikan:\n'
            '• akun pemilik dan kaitan email Google\n'
            '• lisensi premium dan semua perangkat terhubung\n'
            '• akun karyawan\n'
            '• data sinkronisasi, snapshot, dan arsip nota\n\n'
            'Langganan Google Play tidak berhenti otomatis. Batalkan sendiri '
            'di aplikasi Play Store > Pembayaran & langganan.',
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _word,
            textCapitalization: TextCapitalization.characters,
            decoration: const InputDecoration(
              labelText: 'Ketik HAPUS untuk melanjutkan',
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _pin,
            obscureText: true,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'PIN pemilik'),
            onChanged: (_) => setState(() {}),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Batal'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(context).colorScheme.error,
            foregroundColor: Theme.of(context).colorScheme.onError,
          ),
          onPressed:
              _ready ? () => Navigator.pop(context, _pin.text.trim()) : null,
          child: const Text('Hapus akun'),
        ),
      ],
    );
  }
}
