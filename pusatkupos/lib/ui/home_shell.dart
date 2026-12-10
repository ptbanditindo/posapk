import 'dart:async';

import 'package:flutter/material.dart';

import '../auth/operator.dart';
import '../auth/permissions.dart';
import '../data/app_database.dart';
import '../data/feature_flags.dart';
import '../data/purchase_service.dart';
import '../data/session_service.dart';
import '../data/store_registry.dart';
import '../data/store_service.dart';
import '../state/app_state.dart';
import 'entry_gate.dart';
import 'pin_gate.dart';
import 'widgets.dart';
import 'screens/customers_screen.dart';
import 'screens/dashboard_screen.dart';
import 'screens/employees_screen.dart';
import 'screens/followup_screen.dart';
import 'screens/history_screen.dart';
import 'screens/jasa_screen.dart';
import 'screens/orders_screen.dart';
import 'screens/pos_screen.dart';
import 'screens/premium_screen.dart';
import 'screens/reports_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/stock_screen.dart';
import 'screens/store_setup_screen.dart';
import 'screens/supplier_screen.dart';
import 'widgets/guided_tour.dart';
import 'widgets/health_surface.dart';
import 'widgets/store_switcher.dart';
import 'widgets/sync_status_banner.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell>
    with WidgetsBindingObserver {
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final Set<int> _built = {};
  int _position = 0;
  List<StoreRecord> _stores = const [];
  Timer? _idleTimer;
  DateTime? _pausedAt;
  int _autoLockMinutes = 0;
  bool _locking = false;
  bool _touring = false;

  /// Penanda posisi menu untuk tur sorot, per indeks layar.
  final Map<int, GlobalKey> _navKeys = {};
  final _moreMenuKey = GlobalKey();

  GlobalKey _navKey(int screen) =>
      _navKeys.putIfAbsent(screen, () => GlobalKey());

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _autoLockMinutes = AppState.instance.autoLockMinutes;
    AppState.instance.addListener(_syncAutoLock);
    tourRequest.addListener(_replayTour);
    _resetIdleTimer();
    _loadStores();
  }

  @override
  void dispose() {
    _idleTimer?.cancel();
    tourRequest.removeListener(_replayTour);
    AppState.instance.removeListener(_syncAutoLock);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _pausedAt ??= DateTime.now();
      _idleTimer?.cancel();
      return;
    }
    if (state != AppLifecycleState.resumed) return;
    final pausedAt = _pausedAt;
    _pausedAt = null;
    if (pausedAt != null &&
        _autoLockMinutes > 0 &&
        DateTime.now().difference(pausedAt) >=
            Duration(minutes: _autoLockMinutes)) {
      _lock();
    } else {
      _resetIdleTimer();
    }
  }

  void _syncAutoLock() {
    if (_autoLockMinutes == AppState.instance.autoLockMinutes) return;
    _autoLockMinutes = AppState.instance.autoLockMinutes;
    _resetIdleTimer();
  }

  void _resetIdleTimer() {
    _idleTimer?.cancel();
    if (_autoLockMinutes <= 0 || !AppState.instance.pinConfigured) return;
    _idleTimer = Timer(Duration(minutes: _autoLockMinutes), _lock);
  }

  Future<void> _lock() async {
    if (_locking || !mounted) return;
    _idleTimer?.cancel();
    final profile = await SessionService.instance.load();
    if (profile == null || !mounted) return;
    _locking = true;
    try {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => PinGate(profile: profile, unlockOnly: true),
        ),
      );
    } finally {
      _locking = false;
      if (mounted) _resetIdleTimer();
    }
  }

  Future<void> _loadStores() async {
    final operator = _operator;
    if (operator == null) return;
    try {
      final stores = await StoreService.instance.listStores();
      if (!mounted) return;
      setState(() {
        _stores = operator.isOwner
            ? stores
            : stores
                .where((store) => operator.storeIds.contains(store.storeId))
                .toList();
      });
    } catch (_) {
      // Registry toko belum siap; menu ganti toko tetap tersembunyi.
    }
    await _maybeStoreSetup();
    await _checkDebtReminders();
    await _maybeStartTour();
  }

  /// Tur pertama untuk pemilik baru. Muncul sekali; bisa dilewati, dan bisa
  /// diulang dari Pengaturan.
  Future<void> _maybeStartTour({bool force = false}) async {
    if (_touring || !mounted || !(_operator?.isOwner ?? false)) return;
    if (!force &&
        await AppDatabase.instance.getSetting(tourDoneSetting) == '1') {
      return;
    }
    if (!mounted) return;
    setState(() => _position = 0);
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    _touring = true;
    try {
      final visible = _visible;
      final wide = MediaQuery.sizeOf(context).width >= 900;
      GlobalKey? keyFor(int screen) =>
          visible.contains(screen) ? _navKey(screen) : null;
      final steps = <TourStep>[
        const TourStep(
          icon: Icons.waving_hand_outlined,
          title: 'Selamat datang!',
          body: 'Ikuti tur singkat ini (kurang dari 1 menit) untuk mengenal '
              'menu utama. Bisa dilewati kapan saja.',
        ),
        TourStep(
          icon: Icons.dashboard_outlined,
          target: keyFor(0),
          title: 'Ringkasan',
          body: 'Penjualan hari ini, stok menipis, dan piutang pelanggan. '
              'Daftar misi pertama juga ada di sini.',
        ),
        TourStep(
          icon: Icons.point_of_sale_outlined,
          target: keyFor(1),
          title: 'Kasir',
          body: 'Buat nota servis atau jual sparepart. Stok berkurang dan '
              'pembayaran tercatat otomatis.',
        ),
        TourStep(
          icon: Icons.history,
          target: keyFor(2),
          title: 'Riwayat',
          body: 'Cari nota lama, terima pelunasan, retur, atau batalkan nota.',
        ),
        TourStep(
          icon: Icons.menu,
          target: wide ? keyFor(4) : _moreMenuKey,
          title: wide ? 'Stok dan menu lain' : 'Menu lain',
          body: 'Stok, pelanggan, laporan, dan pengaturan ada di sini. '
              'Mulailah dengan memasukkan barang ke Stok.',
        ),
        const TourStep(
          icon: Icons.flag_outlined,
          title: 'Selesaikan misi pertama',
          body: 'Kerjakan misi di Ringkasan satu per satu. Setiap misi '
              'tercentang sendiri saat selesai.',
        ),
      ];
      await showGuidedTour(context, steps: steps);
      await AppDatabase.instance.setSetting(tourDoneSetting, '1');
    } finally {
      _touring = false;
    }
  }

  void _replayTour() => _maybeStartTour(force: true);

  /// Pemilik baru diminta mengisi nama bengkel dan jenis bengkel sekali.
  Future<void> _maybeStoreSetup() async {
    try {
      if (!await needsStoreSetup() || !mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          fullscreenDialog: true,
          builder: (_) => const StoreSetupScreen(),
        ),
      );
    } catch (_) {
      // Persiapan awal tidak boleh menghalangi pembukaan aplikasi.
    }
  }

  /// Pengingat jatuh tempo H-3 dan lewat jatuh tempo (BD-21). Ditampilkan
  /// sekali per hari per nota; log disimpan di `debt_reminder_logs`.
  Future<void> _checkDebtReminders() async {
    if (!FeatureFlagsService.instance.purchaseDebtEnabled) return;
    final operator = _operator;
    if (operator == null) return;
    if (!operator.isOwner && !operator.can(permissionViewPurchase)) return;
    try {
      final reminders = await PurchaseService.instance.dueReminders();
      if (!mounted || reminders.isEmpty) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Tagihan supplier mendekati jatuh tempo'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final row in reminders)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      row['level'] == 'LEWAT'
                          ? Icons.error_outline
                          : Icons.schedule_outlined,
                      color: row['level'] == 'LEWAT'
                          ? Theme.of(context).colorScheme.error
                          : null,
                    ),
                    title: Text('${row['no_pembelian']}'),
                    subtitle: Text(
                      '${row['supplier_nama_snapshot']} · batas bayar '
                      '${row['jatuh_tempo']}',
                    ),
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
    } catch (_) {
      // Pengingat tidak boleh menghalangi pembukaan aplikasi.
    }
  }

  String _activeStoreName() {
    for (final store in _stores) {
      if (store.storeId == AppDatabase.instance.activeStoreId) {
        return store.nama;
      }
    }
    return 'Toko belum dipilih';
  }

  Future<void> _openStoreSwitcher() async {
    final operator = _operator;
    if (operator == null) return;
    if (_stores.length <= 1) return;
    final activeId = AppDatabase.instance.activeStoreId ?? 'utama';
    final selected = await showDialog<StoreRecord>(
      context: context,
      builder: (context) => StoreSwitcherDialog(
        stores: _stores,
        activeId: activeId,
      ),
    );
    if (selected == null || !mounted) return;
    if (selected.storeId == activeId) return;
    final allowed = operator.isOwner ? null : operator.storeIds.toSet();
    AppState.instance.beginStoreSwitch();
    try {
      await StoreService.instance.switchStore(
        selected.storeId,
        allowedStoreIds: allowed,
      );
      await AppState.instance.reloadStore();
      await _loadStores();
      if (!mounted) return;
      showSnack(
        context,
        'Toko aktif sekarang ${selected.nama}. Semua layar memakai data '
        'toko ini.',
      );
    } catch (error) {
      if (!mounted) return;
      showSnack(
        context,
        'Toko tidak bisa diganti. $error',
        error: true,
      );
    } finally {
      AppState.instance.endStoreSwitch();
    }
  }

  static const _allLabels = [
    'Ringkasan',
    'Kasir',
    'Riwayat',
    'Pelanggan',
    'Stok',
    'Order',
    'Jasa',
    'Laporan',
    'Supplier dan reseller',
    'Pengingat pelanggan',
    'Karyawan',
    'Pengaturan',
    'Premium',
  ];
  static const _allIcons = [
    Icons.dashboard_outlined,
    Icons.point_of_sale_outlined,
    Icons.history,
    Icons.people_outline,
    Icons.inventory_2_outlined,
    Icons.assignment_outlined,
    Icons.build_outlined,
    Icons.bar_chart_outlined,
    Icons.local_shipping_outlined,
    Icons.notifications_active_outlined,
    Icons.badge_outlined,
    Icons.settings_outlined,
    Icons.workspace_premium_outlined,
  ];

  /// Kunci akses untuk tiap layar sesuai urutan `_allLabels`.
  static const _screenAccess = [
    'lihat_ringkasan',
    'lihat_kasir',
    'lihat_riwayat',
    'lihat_pelanggan',
    'lihat_stok',
    'lihat_order',
    'lihat_jasa',
    'lihat_laporan',
    'lihat_supplier',
    'lihat_followup',
    'lihat_karyawan',
    'lihat_pengaturan',
    'lihat_premium',
  ];

  /// Order, Supplier, Karyawan. Pengingat pelanggan tetap tampil karena
  /// mendatangkan servis ulang.
  static const _advancedScreens = {5, 8, 10};

  Operator? get _operator => AppState.instance.operator;

  /// Menu opsional disembunyikan mengikuti saklar fitur per toko. Fitur wajib
  /// tetap tampil walau data historis berasal dari masa fitur aktif.
  bool _featureAllows(int index) {
    final flags = FeatureFlagsService.instance;
    // Tampilan sederhana menyembunyikan menu lanjutan; datanya tetap ada dan
    // menu kembali muncul saat tampilan sederhana dimatikan.
    if (AppState.instance.simpleMode && _advancedScreens.contains(index)) {
      return false;
    }
    // Versi gratis tidak punya fitur karyawan.
    if (index == 10 && !AppState.instance.premium) return false;
    return switch (index) {
      5 => flags.isEnabled(featureOrderKerja),
      8 => flags.supplierHubEnabled,
      9 => flags.isEnabled(featureFollowup),
      _ => true,
    };
  }

  List<int> get _visible {
    final operator = _operator;
    if (operator == null) return const [];
    if (operator.isOwner) {
      return [
        for (var index = 0; index < _allLabels.length; index++)
          if (_featureAllows(index)) index,
      ];
    }
    return [
      for (var index = 0; index < _screenAccess.length; index++)
        if (operator.can(_screenAccess[index]) && _featureAllows(index))
          index,
    ];
  }

  Widget _screen(int index) => switch (index) {
        0 => DashboardScreen(onNavigate: _goScreen),
        1 => const PosScreen(),
        2 => const HistoryScreen(),
        3 => const CustomersScreen(),
        4 => const StockScreen(),
        5 => const OrdersScreen(),
        6 => const JasaScreen(),
        7 => const ReportsScreen(),
        8 => const SupplierScreen(),
        9 => FollowupScreen(onOpenPremium: () => _goScreen(12)),
        10 => const EmployeesScreen(),
        11 => const SettingsScreen(),
        12 => const PremiumScreen(),
        _ => const SizedBox.shrink(),
      };

  /// Layar dibangun saat pertama dibuka agar mode ringkasan/karyawan tidak
  /// memuat seluruh layar kasir.
  List<Widget> _screens(int active) {
    _built.add(active);
    return List.generate(
      _allLabels.length,
      (index) => _built.contains(index)
          ? _screen(index)
          : const SizedBox.shrink(),
    );
  }

  void _goScreen(int screenIndex) {
    final position = _visible.indexOf(screenIndex);
    if (position >= 0) setState(() => _position = position);
  }

  Widget _buildNoAccess() {
    return Scaffold(
      appBar: AppBar(title: const Text('Menu belum dibuka')),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.lock_outline,
                size: 48,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(height: 16),
              Text(
                'Akun Anda belum punya menu yang bisa dibuka.',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              const Text(
                'Minta pemilik membuka menu untuk akun Anda di Pengaturan, '
                'lalu masuk lagi.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: () => signOutToOnboarding(context),
                icon: const Icon(Icons.logout),
                label: const Text('Keluar dari akun'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLocked() {
    return Scaffold(
      appBar: AppBar(title: const Text('Aplikasi terkunci')),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.lock_outline,
                size: 48,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(height: 16),
              Text(
                'Sesi Anda sudah berakhir atau terkunci.',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              const Text(
                'Masuk lagi dengan PIN Anda. Menu toko hanya terbuka setelah '
                'PIN diperiksa.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: () {
                  AppState.instance.setOperator(null);
                  Navigator.of(context).pushAndRemoveUntil(
                    MaterialPageRoute(builder: (_) => const EntryGate()),
                    (_) => false,
                  );
                },
                icon: const Icon(Icons.login),
                label: const Text('Masuk dengan PIN'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final appState = AppState.instance;
    return AnimatedBuilder(
      animation: appState,
      builder: (context, _) {
        if (appState.operator == null) return _buildLocked();
        final visible = _visible;
        if (visible.isEmpty) {
          return _buildNoAccess();
        }
        if (_position >= visible.length) _position = 0;
        final screenIndex = visible[_position.clamp(0, visible.length - 1)];
        final wide = MediaQuery.sizeOf(context).width >= 900;
        final body = IndexedStack(
          key: ValueKey(appState.storeRevision),
          index: screenIndex,
          children: _screens(screenIndex),
        );
        return Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (_) => _resetIdleTimer(),
          child: Scaffold(
            key: _scaffoldKey,
          drawer: _buildDrawer(context, visible),
          appBar: AppBar(
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _allLabels[screenIndex],
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                Text(
                  '${appState.operator?.label ?? 'Belum masuk'} · '
                  '${appState.storeAddress.isEmpty ? appState.storeName : appState.storeAddress}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
            actions: [
              IconButton(
                tooltip: 'Ganti tampilan terang atau gelap',
                onPressed: () {
                  final dark = Theme.of(context).brightness == Brightness.dark;
                  appState.setThemeMode(
                    dark ? ThemeMode.light : ThemeMode.dark,
                  );
                },
                icon: Icon(
                  Theme.of(context).brightness == Brightness.dark
                      ? Icons.light_mode_outlined
                      : Icons.dark_mode_outlined,
                ),
              ),
              const SizedBox(width: 6),
            ],
          ),
          body: Column(
            children: [
              const SyncHealthBanner(),
              const SyncStatusStrip(),
              const OperationalHealthStrip(),
              Expanded(
                child: wide
              ? Row(
                  children: [
                    NavigationRail(
                      selectedIndex: _position,
                      extended: MediaQuery.sizeOf(context).width >= 1180,
                      labelType: MediaQuery.sizeOf(context).width >= 1180
                          ? NavigationRailLabelType.none
                          : NavigationRailLabelType.all,
                      onDestinationSelected: (value) =>
                          setState(() => _position = value),
                      leading: Padding(
                        padding: const EdgeInsets.only(top: 8, bottom: 12),
                        child: Icon(
                          Icons.storefront_outlined,
                          color: Theme.of(context).colorScheme.primary,
                        ),
                      ),
                      destinations: [
                        for (final index in visible)
                          NavigationRailDestination(
                            icon: KeyedSubtree(
                              key: _navKey(index),
                              child: Icon(_allIcons[index]),
                            ),
                            selectedIcon: Icon(
                              _allIcons[index],
                              color: Theme.of(context).colorScheme.primary,
                            ),
                            label: Text(_allLabels[index]),
                          ),
                      ],
                    ),
                    const VerticalDivider(width: 1),
                    Expanded(child: body),
                  ],
                )
              : body,
              ),
            ],
          ),
          bottomNavigationBar: wide
              ? null
              : NavigationBar(
                  selectedIndex: _position < _shortcutCount(visible)
                      ? _position
                      : _shortcutCount(visible),
                  onDestinationSelected: (value) {
                    if (value == _shortcutCount(visible)) {
                      _scaffoldKey.currentState?.openDrawer();
                    } else {
                      setState(() => _position = value);
                    }
                  },
                  destinations: [
                    for (var i = 0; i < 3 && i < visible.length; i++)
                      NavigationDestination(
                        icon: KeyedSubtree(
                          key: _navKey(visible[i]),
                          child: Icon(_allIcons[visible[i]]),
                        ),
                        selectedIcon: Icon(_allIcons[visible[i]]),
                        label: _allLabels[visible[i]],
                      ),
                    NavigationDestination(
                      icon: KeyedSubtree(
                        key: _moreMenuKey,
                        child: const Icon(Icons.menu),
                      ),
                      label: 'Menu lain',
                    ),
                  ],
                ),
          ),
        );
      },
    );
  }

  /// Jumlah menu yang tampil langsung di bilah bawah sebelum "Menu lain".
  /// Karyawan dengan kurang dari tiga menu tetap bisa membuka "Menu lain".
  int _shortcutCount(List<int> visible) =>
      visible.length < 3 ? visible.length : 3;

  Widget _buildDrawer(BuildContext context, List<int> visible) {
    final appState = AppState.instance;
    return Drawer(
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 18, 18, 10),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 22,
                    child: Icon(
                      Icons.storefront_outlined,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          appState.storeName,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                        Text(
                          '${appState.operator?.label ?? 'Belum masuk'} · '
                          '${appState.storeAddress.isEmpty ? 'PusatkuPOS' : appState.storeAddress}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const Divider(),
            Expanded(
              child: ListView.builder(
                itemCount: visible.length + (_stores.length > 1 ? 1 : 0),
                itemBuilder: (context, index) {
                  if (_stores.length > 1 && index == 0) {
                    return ListTile(
                      leading: const Icon(Icons.swap_horiz),
                      title: const Text('Ganti toko aktif'),
                      subtitle: Text(_activeStoreName()),
                      onTap: () {
                        Navigator.of(context).pop();
                        _openStoreSwitcher();
                      },
                    );
                  }
                  final itemIndex =
                      _stores.length > 1 ? index - 1 : index;
                  if (itemIndex >= visible.length) {
                    return const SizedBox.shrink();
                  }
                  final screenIndex = visible[itemIndex];
                  return ListTile(
                    selected: _position == itemIndex,
                    leading: Icon(_allIcons[screenIndex]),
                    title: Text(_allLabels[screenIndex]),
                    onTap: () {
                      setState(() => _position = itemIndex);
                      Navigator.of(context).pop();
                    },
                  );
                },
              ),
            ),
            const Divider(),
            const BackupStatusFooter(),
          ],
        ),
      ),
    );
  }
}
