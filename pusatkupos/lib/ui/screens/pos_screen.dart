import 'package:flutter/material.dart';

import '../../auth/operator.dart';
import '../../core/dates.dart';
import '../../core/ids.dart';
import '../../core/money.dart';
import '../../core/quantity.dart';
import '../../data/account_service.dart';
import '../../data/app_database.dart';
import '../../data/bengkel_profiles.dart';
import '../../data/employee_service.dart';
import '../../data/feature_flags.dart';
import '../../data/followup_service.dart';
import '../../data/models.dart';
import '../../data/order_service.dart';
import '../../data/pajak.dart';
import '../../data/store_settings.dart';
import '../../printer/printer_config.dart';
import '../../printer/printer_service.dart';
import '../../state/app_state.dart';
import '../../sync/sync_service.dart';
import '../receipt_dialog.dart';
import '../widgets.dart';
import '../widgets/kategori_widgets.dart';
import '../widgets/unit_form_dialog.dart';

class PosScreen extends StatefulWidget {
  const PosScreen({super.key});

  @override
  State<PosScreen> createState() => _PosScreenState();
}

class _PosScreenState extends State<PosScreen> {
  final _keluhan = TextEditingController();
  final _diskon = TextEditingController();
  final _alasanDiskon = TextEditingController();
  final _bayar = TextEditingController();
  final _garansiBulan = TextEditingController(text: '1');
  bool _garansiEdited = false;
  final _garansiCatatan = TextEditingController();
  final _garansiBarangNilai = TextEditingController(text: '7');
  final List<JobDraft> _jobs = [];
  final List<PartDraft> _parts = [];

  List<Customer> _customers = [];
  List<VehicleUnit> _units = [];
  List<StockItem> _stock = [];
  List<ServiceCatalog> _catalog = [];
  List<Map<String, Object?>> _mechanics = [];
  int? _customerId;
  int? _unitId;
  final Set<int> _mechanicIds = {};
  String _metode = 'CASH';
  String _requestId = newSyncId();
  String _jenis = transactionServisLangsung;
  StoreSettings? _settings;
  bool _loading = true;
  bool _saving = false;
  bool _bergaransi = true;
  bool get _sparepartOnly => _jenis == transactionJualSparepart;
  bool _garansiBarang = false;
  String _garansiBarangSatuan = 'HARI';
  bool _unitDitinggal = false;
  int _garansiDefaultBulan = 1;
  DateTime? _jatuhTempo;

  /// "Uang pas": nominal bayar mengikuti total walau isi nota berubah.
  bool _bayarPas = false;

  Operator? get _actor => AppState.instance.operator;

  @override
  void initState() {
    super.initState();
    _load();
    AppState.instance.addListener(_load);
  }

  @override
  void dispose() {
    AppState.instance.removeListener(_load);
    _keluhan.dispose();
    _diskon.dispose();
    _alasanDiskon.dispose();
    _bayar.dispose();
    _garansiBulan.dispose();
    _garansiCatatan.dispose();
    _garansiBarangNilai.dispose();
    super.dispose();
  }

  int get _biayaJasa =>
      _jobs.fold<int>(0, (sum, job) => sum + job.subtotalCents);
  int get _totalPart =>
      _parts.fold<int>(0, (sum, part) => sum + part.subtotalCents);
  int get _bruto => _biayaJasa + _totalPart;

  int get _dppBase => (_bruto - _diskonCents).clamp(0, _bruto).toInt();

  PajakSnapshot get _pajak => PajakSnapshot.hitung(
        brutoCents: _dppBase,
        config: _settings?.pajakConfig ?? const PajakConfig(),
      );

  int get _estimatedCommission {
    final selected =
        _mechanics.where((row) => _mechanicIds.contains(row['id'])).toList();
    final pajak = _pajak;
    final factorBp = _dppBase == 0 ? 10000 : pajak.dppCents * 10000 ~/ _dppBase;
    int scale(int value) => value * factorBp ~/ 10000;
    final margin = _parts.fold<int>(
      0,
      (sum, part) =>
          sum +
          ((scale(part.hargaCents) - part.modalCents) * part.qtyMilli) ~/ 1000,
    );
    return EmployeeService.estimateRecordCommissions(
      selected,
      jasaCents: scale(_biayaJasa),
      marginCents: margin,
      hasJobs: _jobs.isNotEmpty,
      hasParts: _parts.isNotEmpty,
    );
  }
  int get _diskonCents => tryParseRupiahToCents(_diskon.text) ?? 0;
  bool get _diskonInvalid =>
      _diskon.text.trim().isNotEmpty &&
      tryParseRupiahToCents(_diskon.text) == null;

  /// Selisih harga jual dan modal seluruh baris. Diskon kasir tidak boleh
  /// melewati nilai ini dan harga akhir tidak boleh di bawah modal.
  int get _maxDiscountCents {
    final margin = _jobs.fold<int>(
          0,
          (sum, job) =>
              sum + (job.hargaCents - job.modalCents) * job.jumlah,
        ) +
        _parts.fold<int>(
          0,
          (sum, part) =>
              sum +
              ((part.hargaCents - part.modalCents) * part.qtyMilli) ~/ 1000,
        );
    return margin < 0 ? 0 : margin;
  }

  /// Alasan nota wajib bila ada diskon atau baris nego tanpa alasan sendiri.
  bool get _alasanWajib =>
      _diskonCents > 0 ||
      _jobs.any(
        (job) =>
            job.hargaTerdaftarCents > 0 &&
            job.hargaCents < job.hargaTerdaftarCents &&
            (job.alasanDiskon ?? '').trim().isEmpty,
      ) ||
      _parts.any(
        (part) =>
            part.hargaTerdaftarCents > 0 &&
            part.hargaCents < part.hargaTerdaftarCents &&
            (part.alasanDiskon ?? '').trim().isEmpty,
      );

  bool get _diskonMelebihiMargin =>
      !AppState.instance.isOwner &&
      !_diskonInvalid &&
      _diskonCents > _maxDiscountCents;
  bool get _diskonMelebihiTotal =>
      !_diskonInvalid && _diskonCents > _bruto;
  bool get _canDiscount {
    final actor = _actor;
    final settings = _settings;
    if (actor == null || settings == null) return false;
    return AppState.instance.can('diskon') &&
        settings.roleAllows(actor.role, 'diskon');
  }

  bool get _canCredit {
    final actor = _actor;
    final settings = _settings;
    if (actor == null || settings == null) return false;
    return AppState.instance.can('beri_kredit') &&
        settings.roleAllows(actor.role, 'beri_kredit');
  }

  bool get _canStockOut {
    final actor = _actor;
    final settings = _settings;
    if (actor == null || settings == null) return false;
    return AppState.instance.can('stok_keluar') &&
        settings.roleAllows(actor.role, 'stok_keluar');
  }

  bool get _canSave {
    if (AppState.instance.isOwner) return true;
    return AppState.instance.can(
      _jenis == transactionEstimasiSaja ? 'buat_estimasi' : 'buat_nota',
    );
  }

  bool get _canEditCustomers {
    if (AppState.instance.isOwner) return true;
    return AppState.instance.can('ubah_pelanggan');
  }

  int get _total => _pajak.totalCents;
  int get _bayarCents =>
      _bayarPas ? _total : (tryParseRupiahToCents(_bayar.text) ?? 0);

  bool get _unitRequired =>
      FeatureFlagsService.instance.isEnabled(featureUnitKendaraan) &&
      (_settings?.vehicleRequired ?? true) &&
      _jenis != transactionJualSparepart;

  /// Pelanggan wajib bila unit wajib dipilih atau nota belum lunas. Penjualan
  /// lunas boleh memakai "Pelanggan umum".
  bool get _customerRequired =>
      _unitRequired || (!_isEstimate && (_total - _bayarCents) > 0);

  /// Estimasi bukan transaksi uang: tidak ada pembayaran, utang, atau jatuh
  /// tempo.
  bool get _isEstimate => _jenis == transactionEstimasiSaja;
  bool get _bayarInvalid =>
      _bayar.text.trim().isNotEmpty &&
      tryParseRupiahToCents(_bayar.text) == null;

  List<String> get _availableTypes {
    final settings = _settings;
    if (settings == null) return const [transactionServisLangsung];
    if (!AppState.instance.isOwner &&
        !AppState.instance.can('buat_nota')) {
      return const [];
    }
    final canEstimasi =
        FeatureFlagsService.instance.isEnabled(featureEstimasi) &&
        (AppState.instance.isOwner ||
            AppState.instance.can('buat_estimasi'));
    final role = _actor?.role ?? 'owner';
    return [
      transactionJualSparepart,
      transactionServisLangsung,
      transactionEstimasiSaja,
    ].where((type) {
      return settings.typeEnabled(type) &&
          (type != transactionEstimasiSaja || canEstimasi) &&
          (role == 'owner' || settings.roleAllows(role, 'jenis_$type'));
    }).toList();
  }

  Future<void> _load() async {
    final db = AppDatabase.instance;
    final settings = await StoreSettingsService.instance.ensure();
    final customers = await db.listCustomers();
    final stock = await db.listStock();
    final catalog = await db.listCatalog();
    final accounts = await AccountService.instance.listAccounts();
    final defaultGaransi = await db.getSetting('garansi.default_bulan');
    var units = <VehicleUnit>[];
    var customerId = _customerId;
    if (customerId != null &&
        !customers.any((customer) => customer.id == customerId)) {
      customerId = null;
    }
    if (customerId != null) {
      units = await db.listUnits(customerId);
    }
    if (!mounted) return;
    setState(() {
      _settings = settings;
      final allowed = _availableTypes;
      if (allowed.isNotEmpty && !allowed.contains(_jenis)) {
        _jenis = allowed.first;
      }
      _customers = customers;
      _stock = stock;
      _catalog = catalog;
      // Pilihan mekanik hanya untuk premium (versi gratis tanpa karyawan).
      _mechanics = !AppState.instance.premium
          ? const []
          : accounts
          .where(
            (account) =>
                account['aktif'] == 1 &&
                settings.roleAllows(
                  account['role_base'] as String? ?? 'KASIR',
                  'ubah_status',
                ),
          )
          .toList();
      _garansiDefaultBulan = int.tryParse(defaultGaransi ?? '') ?? 1;
      if (!_garansiEdited && _garansiDefaultBulan != 1) {
        _garansiBulan.text = '$_garansiDefaultBulan';
      }
      _customerId = customerId;
      _units = units;
      final unitId = _unitId;
      if (unitId == null || !units.any((unit) => unit.id == unitId)) {
        _unitId = null;
      }
      if (_mechanicIds.isNotEmpty &&
          !_mechanicIds.every(
            (id) => _mechanics.any((row) => row['id'] == id),
          )) {
        _mechanicIds.clear();
      }
      _loading = false;
    });
  }

  Future<void> _addCustomer() async {
    if (!_canEditCustomers) {
      showSnack(
        context,
        'Peran ini tidak diizinkan menambah atau mengubah pelanggan.',
        error: true,
      );
      return;
    }
    final input = await showDialog<_QuickCustomer>(
      context: context,
      builder: (_) => const _QuickCustomerDialog(),
    );
    if (input == null) return;
    try {
      final id = await AppDatabase.instance.addCustomer(
        nama: input.nama,
        nomorHp: input.nomorHp,
        alamat: input.alamat,
        enqueue: (txn, customerId) =>
            SyncService.instance.enqueueCustomer(customerId, txn: txn),
      );
      _customerId = id;
      _unitId = null;
      AppState.instance.touch();
      await _load();
    } on DuplicateCustomerException catch (duplicate) {
      if (!mounted) return;
      final useExisting = await confirmAction(
        context,
        title: 'Pelanggan sudah ada',
        message: '$duplicate. Pakai pelanggan "${duplicate.existingName}"?',
        confirmLabel: 'Pakai yang ada',
      );
      if (!useExisting) return;
      _customerId = duplicate.existingId;
      _unitId = null;
      await _load();
    } catch (error) {
      if (mounted) showSnack(context, 'Gagal menyimpan: $error', error: true);
    }
  }

  Future<void> _addUnit() async {
    if (!_canEditCustomers) {
      showSnack(
        context,
        'Peran ini tidak diizinkan menambah atau mengubah pelanggan.',
        error: true,
      );
      return;
    }
    final customerId = _customerId;
    if (customerId == null) {
      showSnack(context, 'Pilih pelanggan terlebih dahulu.', error: true);
      return;
    }
    final customTypes = await AppDatabase.instance.listCustomUnitTypes();
    if (!mounted) return;
    final input = await showDialog<UnitInput>(
      context: context,
      builder: (_) => UnitFormDialog(
        spesialisasi: _settings?.spesialisasi ?? const [],
        customTypes: customTypes,
      ),
    );
    if (input == null) return;
    final id = await AppDatabase.instance.addUnit(
      customerId: customerId,
      unitType: input.unitType,
      nopol: input.nopol,
      jenisMobil: input.jenisMobil,
      tahunMobil: input.tahunMobil,
      tipeRadiator: input.tipeKomponen,
      labelRadiator: input.keteranganKomponen,
      enqueue: (txn, unitId) =>
          SyncService.instance.enqueueUnit(unitId, txn: txn),
    );
    _unitId = id;
    AppState.instance.touch();
    await _load();
  }

  Future<void> _addJob() async {
    if (_sparepartOnly) {
      showSnack(
        context,
        'Mode sparepart saja tidak boleh memuat jasa.',
        error: true,
      );
      return;
    }
    final result = await showDialog<_JobResult>(
      context: context,
      builder: (_) => _JobDialog(
        catalog: _catalog,
        canSaveToCatalog: AppState.instance.isOwner,
      ),
    );
    if (result == null) return;
    var job = result.job;
    if (result.saveToCatalog) {
      try {
        final jasaId = await AppDatabase.instance.saveCatalog(
          nama: job.deskripsi,
          hargaCents: job.hargaCents,
          actor: AppState.instance.operator,
          enqueue: (txn, id) =>
              SyncService.instance.enqueueCatalog(id, txn: txn),
        );
        job = JobDraft(
          deskripsi: job.deskripsi,
          jumlah: job.jumlah,
          hargaCents: job.hargaCents,
          jasaId: jasaId,
          hargaTerdaftarCents: job.hargaCents,
        );
        final catalog = await AppDatabase.instance.listCatalog();
        if (mounted) setState(() => _catalog = catalog);
        AppState.instance.touch();
      } catch (error) {
        if (mounted) {
          showSnack(
            context,
            'Jasa dimasukkan ke nota, tetapi gagal disimpan ke daftar: '
            '$error',
            error: true,
          );
        }
      }
    }
    if (!mounted) return;
    setState(() => _jobs.add(job));
  }

  Future<void> _addPart() async {
    if (_jenis != transactionEstimasiSaja && !_canStockOut) {
      showSnack(
        context,
        'Peran ini tidak berhak mengeluarkan stok.',
        error: true,
      );
      return;
    }
    final canCreate = AppState.instance.isOwner;
    if (_stock.isEmpty && !canCreate) {
      showSnack(
        context,
        'Belum ada sparepart. Minta pemilik menambahkan barang di menu Stok.',
        error: true,
      );
      return;
    }
    final part = await showDialog<PartDraft>(
      context: context,
      builder: (_) => _PartDialog(
        stock: _stock,
        onCreateItem: canCreate ? _createStockItem : null,
      ),
    );
    if (part == null) return;
    if (!mounted) return;
    // Barang sama dengan harga sama digabung; harga berbeda (nego) dibuat
    // baris terpisah agar harga yang disepakati tidak hilang.
    final index = _parts.indexWhere(
      (item) =>
          item.stockItemId == part.stockItemId &&
          item.hargaCents == part.hargaCents,
    );
    if (index < 0) {
      final sudahDiambil = _parts
          .where((item) => item.stockItemId == part.stockItemId)
          .fold<int>(0, (sum, item) => sum + item.qtyMilli);
      final stockItem =
          _stock.where((item) => item.id == part.stockItemId).firstOrNull;
      if (stockItem != null &&
          sudahDiambil + part.qtyMilli > stockItem.jumlahMilli) {
        showSnack(
          context,
          'Stok ${stockItem.nama} tidak cukup. Tersisa ${stockItem.jumlahLabel}.',
          error: true,
        );
        return;
      }
      setState(() => _parts.add(part));
      return;
    }
    final existing = _parts[index];
    final totalMilli = existing.qtyMilli + part.qtyMilli;
    final semuaBaris = _parts
            .where((item) => item.stockItemId == part.stockItemId)
            .fold<int>(0, (sum, item) => sum + item.qtyMilli) +
        part.qtyMilli;
    StockItem? stockItem;
    for (final item in _stock) {
      if (item.id == part.stockItemId) {
        stockItem = item;
        break;
      }
    }
    if (stockItem != null && semuaBaris > stockItem.jumlahMilli) {
      showSnack(
        context,
        'Stok ${stockItem.nama} tidak cukup. Tersisa ${stockItem.jumlahLabel}.',
        error: true,
      );
      return;
    }
    setState(() {
      _parts[index] = PartDraft(
        stockItemId: existing.stockItemId,
        nama: existing.nama,
        jumlah: totalMilli ~/ 1000,
        qtyMilli: totalMilli,
        hargaCents: existing.hargaCents,
        modalCents: existing.modalCents,
        intervalBulan: existing.intervalBulan,
        syncId: existing.syncId,
        hargaTerdaftarCents: existing.hargaTerdaftarCents,
        alasanDiskon: existing.alasanDiskon ?? part.alasanDiskon,
      );
    });
  }

  /// Pemilik dapat menambah barang yang belum terdaftar tanpa keluar dari
  /// kasir. Barang dicatat dengan stok awal sesuai jumlah yang ada sekarang.
  Future<StockItem?> _createStockItem() async {
    final input = await showDialog<_QuickStockInput>(
      context: context,
      builder: (_) => _QuickStockDialog(
        spesialisasi: _settings?.spesialisasi ?? const [],
      ),
    );
    if (input == null) return null;
    try {
      final db = AppDatabase.instance;
      final id = await db.saveStockItem(
        kode: await db.nextStockCode(),
        nama: input.nama,
        hargaModalCents: input.hargaModalCents,
        hargaJualCents: input.hargaJualCents,
        jumlah: input.jumlahMilli ~/ 1000,
        jumlahMilli: input.jumlahMilli,
        stokMinimum: 0,
        satuan: input.satuan,
        kategori: input.kategori,
        alasan: 'Barang baru dari kasir',
        actor: AppState.instance.operator,
        enqueue: (txn, id) => SyncService.instance.enqueueStock(id, txn: txn),
        enqueueMovement: (txn, movementId) =>
            SyncService.instance.enqueueStockMovement(movementId, txn: txn),
      );
      final stock = await db.listStock();
      if (mounted) setState(() => _stock = stock);
      AppState.instance.touch();
      return stock.where((item) => item.id == id).firstOrNull;
    } catch (error) {
      if (mounted) {
        showSnack(context, 'Barang gagal disimpan: $error', error: true);
      }
      return null;
    }
  }

  Future<void> _save() async {
    if (!_canSave) {
      showSnack(
        context,
        _jenis == transactionEstimasiSaja
            ? 'Peran ini tidak diizinkan membuat estimasi.'
            : 'Peran ini tidak diizinkan membuat nota.',
        error: true,
      );
      return;
    }
    if (_customerId == null && _customerRequired) {
      showSnack(
        context,
        _unitRequired
            ? 'Pilih pelanggan dan unitnya terlebih dahulu.'
            : 'Nota belum lunas wajib memakai nama pelanggan.',
        error: true,
      );
      return;
    }
    if (_unitRequired && _unitId == null) {
      showSnack(context, 'Pilih unit kendaraan terlebih dahulu.', error: true);
      return;
    }
    if (_jobs.isEmpty && _parts.isEmpty) {
      showSnack(context, 'Tambahkan minimal satu jasa atau part.', error: true);
      return;
    }
    if (_jenis != transactionEstimasiSaja &&
        _parts.isNotEmpty &&
        !_canStockOut) {
      showSnack(
        context,
        'Peran ini tidak berhak mengeluarkan stok. Hapus part atau minta '
        'izin stok keluar.',
        error: true,
      );
      return;
    }
    if (_diskonInvalid) {
      showSnack(
        context,
        'Diskon harus berupa angka tanpa titik atau huruf.',
        error: true,
      );
      return;
    }
    if (_diskonMelebihiTotal) {
      showSnack(
        context,
        'Diskon tidak boleh melebihi total tagihan '
        '${formatRupiah(_bruto)}.',
        error: true,
      );
      return;
    }
    if (_diskonMelebihiMargin) {
      showSnack(
        context,
        'Diskon maksimal ${formatRupiah(_maxDiscountCents)} '
        '(selisih harga jual dan modal).',
        error: true,
      );
      return;
    }
    if (_alasanWajib && _alasanDiskon.text.trim().isEmpty) {
      showSnack(
        context,
        'Alasan negosiasi/diskon wajib diisi.',
        error: true,
      );
      return;
    }
    if (!_isEstimate && _bayarInvalid) {
      showSnack(
        context,
        'Nominal bayar harus berupa angka tanpa titik atau huruf.',
        error: true,
      );
      return;
    }
    if (!_isEstimate && _metode == 'TRANSFER' && _bayarCents > _total) {
      showSnack(
        context,
        'Pembayaran transfer tidak boleh melebihi tagihan.',
        error: true,
      );
      return;
    }
    final sisa = _isEstimate
        ? 0
        : (_total - _bayarCents).clamp(0, _total).toInt();
    if (sisa > 0) {
      if (!AppState.instance.isOwner && !_canCredit) {
        showSnack(
          context,
          'Peran ini tidak berhak memberi kredit.',
          error: true,
        );
        return;
      }
      if (_jatuhTempo == null) {
        showSnack(
          context,
          'Jatuh tempo wajib diisi untuk nota dengan sisa bayar.',
          error: true,
        );
        return;
      }
      if (_jenis != transactionEstimasiSaja) {
        final lanjut = await confirmAction(
          context,
          title: 'Nota belum lunas',
          message: 'Pelanggan baru membayar ${formatRupiah(_bayarCents)}. '
              'Sisa ${formatRupiah(sisa)} dicatat sebagai utang pelanggan '
              'dengan batas bayar ${dateId.format(_jatuhTempo!)}.',
          confirmLabel: 'Ya, catat utang',
        );
        if (!lanjut || !mounted) return;
      }
    }
    if (_sparepartOnly && _jobs.isNotEmpty) {
      showSnack(
        context,
        'Mode sparepart saja tidak boleh memuat jasa.',
        error: true,
      );
      return;
    }
    if (_sparepartOnly && _parts.isEmpty) {
      showSnack(
        context,
        'Mode sparepart saja membutuhkan minimal satu part.',
        error: true,
      );
      return;
    }
    final garansiBulan = int.tryParse(_garansiBulan.text.trim()) ?? 0;
    if (!_sparepartOnly && _bergaransi && garansiBulan < 1) {
      showSnack(context, 'Durasi garansi minimal 1 bulan.', error: true);
      return;
    }
    final garansiBarangNilai =
        int.tryParse(_garansiBarangNilai.text.trim()) ?? 0;
    if (_sparepartOnly && _garansiBarang && garansiBarangNilai < 1) {
      showSnack(
        context,
        'Durasi garansi barang minimal 1 hari atau 1 bulan.',
        error: true,
      );
      return;
    }
    if (_jenis == transactionEstimasiSaja) {
      await _saveEstimate();
      return;
    }
    final actor = _actor;
    final mechanics = _mechanics
        .where((row) => _mechanicIds.contains(row['id']))
        .toList();
    setState(() => _saving = true);
    int? id;
    try {
      id = await _createWithApproval(
        actor: actor,
        mechanics: mechanics,
        garansiBulan: garansiBulan,
        garansiBarangNilai: garansiBarangNilai,
      );
    } catch (error) {
      if (mounted) {
        showSnack(context, 'Gagal menyimpan: $error', error: true);
      }
      if (mounted) setState(() => _saving = false);
      return;
    }
    if (id == null) {
      if (mounted) setState(() => _saving = false);
      return;
    }
    // Nota sudah tersimpan. Kegagalan setelah titik ini tidak boleh
    // dilaporkan sebagai gagal simpan.
    try {
      AppState.instance.touch();
      FollowupService.instance.scheduleSync();
      await _load();
      if (!mounted) return;
      setState(() {
        _jobs.clear();
        _parts.clear();
        _keluhan.clear();
        _diskon.clear();
        _alasanDiskon.clear();
        _bayar.clear();
        _bayarPas = false;
        // Nota berikutnya biasanya untuk pelanggan lain: jangan sampai
        // utangnya tercatat ke pelanggan nota sebelumnya.
        _customerId = null;
        _units = [];
        _unitId = null;
        _mechanicIds.clear();
        _requestId = newSyncId();
        _bergaransi = true;
        _garansiBulan.text = '$_garansiDefaultBulan';
        _garansiCatatan.clear();
        _garansiBarang = false;
        _unitDitinggal = false;
        _jatuhTempo = null;
      });
    } catch (error) {
      if (mounted) {
        showSnack(
          context,
          'Nota tersimpan, tetapi daftar gagal dimuat ulang: $error',
          error: true,
        );
      }
    }
    try {
      final detail = await AppDatabase.instance.recordDetail(id);
      if (detail != null) await _showReceipt(detail);
    } catch (error) {
      if (mounted) {
        showSnack(
          context,
          'Nota tersimpan, tetapi struk gagal dibuka: $error',
          error: true,
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  List<EstimateItemInput> _estimateItems() => [
        for (final job in _jobs)
          EstimateItemInput(
            jenis: 'jasa',
            deskripsi: job.deskripsi,
            jumlah: job.jumlah,
            hargaCents: job.hargaCents,
            modalCents: job.modalCents,
            jasaId: job.jasaId,
            intervalBulan: job.intervalBulan,
            hargaTerdaftarCents: job.hargaTerdaftarCents,
          ),
        for (final part in _parts)
          EstimateItemInput(
            jenis: 'part',
            deskripsi: part.nama,
            jumlah: part.jumlah,
            qtyMilli: part.qtyMilli,
            hargaCents: part.hargaCents,
            modalCents: part.modalCents,
            stockItemId: part.stockItemId,
            intervalBulan: part.intervalBulan,
            hargaTerdaftarCents: part.hargaTerdaftarCents,
          ),
      ];

  Future<EstimateRecord?> _createEstimateWithApproval() async {
    final actor = AppState.instance.requireOperator;
    final settings = _settings;
    String? ownerPin;
    String? approverSecret;
    var asked = false;
    while (true) {
      try {
        return await OrderService.instance.createEstimate(
          customerId: _customerId,
          unitId: _unitId,
          items: _estimateItems(),
          jenisTransaksi: _jenis == transactionEstimasiSaja
              ? transactionServisLangsung
              : _jenis,
          diskonCents: _diskonCents,
          alasanDiskon: _alasanDiskon.text.trim().isEmpty
              ? (_alasanWajib ? 'Diskon estimasi' : null)
              : _alasanDiskon.text.trim(),
          ownerPin: ownerPin,
          approverSecret: approverSecret,
          actor: actor,
          enqueue: (txn, syncId) => SyncService.instance.enqueueEstimate(
            syncId,
            txn: txn,
          ),
        );
      } catch (error) {
        if (asked || !isApprovalRequired(error)) rethrow;
        final secret = await _askApproval(settings);
        // Batal persetujuan berbeda dengan "penyimpanan estimasi dimatikan":
        // keranjang harus tetap utuh dan tidak ada yang dicetak.
        if (secret == null) throw const _ApprovalCancelled();
        asked = true;
        if (settings?.approverMode == approverEmployee) {
          approverSecret = secret;
        } else {
          ownerPin = secret;
        }
      }
    }
  }

  Future<void> _saveEstimate() async {
    setState(() => _saving = true);
    try {
      final record = await _createEstimateWithApproval();
      if (!mounted) return;
      if (record == null) {
        await _printEstimateText(null);
        if (!mounted) return;
        showSnack(
          context,
          'Estimasi hanya dicetak karena penyimpanan estimasi dimatikan.',
        );
      } else {
        await showDialog<void>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Estimasi tersimpan'),
            content: Text(
              '${record.nomorEstimasi}\n'
              'Total ${formatRupiah(record.totalCents)}',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Tutup'),
              ),
              FilledButton.icon(
                onPressed: () async {
                  Navigator.pop(dialogContext);
                  await _printEstimateText(record);
                },
                icon: const Icon(Icons.print_outlined),
                label: const Text('Cetak'),
              ),
            ],
          ),
        );
      }
      if (!mounted) return;
      setState(() {
        _jobs.clear();
        _parts.clear();
        _keluhan.clear();
        _diskon.clear();
        _alasanDiskon.clear();
        _bayar.clear();
        _bayarPas = false;
        // Nota berikutnya biasanya untuk pelanggan lain: jangan sampai
        // utangnya tercatat ke pelanggan nota sebelumnya.
        _customerId = null;
        _units = [];
        _unitId = null;
        _mechanicIds.clear();
        _requestId = newSyncId();
        _garansiBarang = false;
        _unitDitinggal = false;
      });
    } on _ApprovalCancelled {
      // Pengguna membatalkan; biarkan isian apa adanya.
    } catch (error) {
      if (mounted) showSnack(context, 'Gagal menyimpan: $error', error: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _printEstimateText(EstimateRecord? record) async {
    final printer = await PrinterStore.instance.primary();
    if (printer == null) {
      if (mounted) {
        showSnack(
          context,
          'Belum ada printer. Tambahkan printer di Pengaturan.',
          error: true,
        );
      }
      return;
    }
    final store = await AppDatabase.instance.getSetting('bengkel.nama') ??
        'PUSATKU POS';
    final lines = <String>[
      store,
      'ESTIMASI - bukan bukti pembayaran',
      List.filled(printer.width, '-').join(),
      if (record != null) 'No: ${record.nomorEstimasi}',
      dateTimeId.format(DateTime.now()),
      List.filled(printer.width, '-').join(),
      for (final job in _jobs)
        '${job.deskripsi} ${job.jumlah}x = ${formatRupiah(job.subtotalCents)}',
      for (final part in _parts)
        '${part.nama} ${part.qtyLabel}x = ${formatRupiah(part.subtotalCents)}',
      List.filled(printer.width, '-').join(),
      if (_pajak.active) ...[
        'DPP: ${formatRupiah(_pajak.dppCents)}',
        'PPN ${formatPersenBp(_pajak.persenBp)}: '
            '${formatRupiah(_pajak.pajakCents)}'
            '${_pajak.penanggung == pajakPenanggungBengkel ? ' (bengkel)' : ''}',
      ],
      'Total: ${formatRupiah(record?.totalCents ?? _total)}',
      '',
      'Harga dapat berubah sebelum pekerjaan disetujui.',
    ];
    final result = await PrinterService.instance.printText(
      lines.join('\n'),
      printer: printer,
    );
    if (mounted) showSnack(context, result.message, error: !result.ok);
  }

  Future<void> _pickJatuhTempo() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _jatuhTempo ?? now.add(const Duration(days: 14)),
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: DateTime(now.year + 5),
    );
    if (picked != null) setState(() => _jatuhTempo = picked);
  }

  Future<int?> _createWithApproval({
    required Operator? actor,
    required List<Map<String, Object?>> mechanics,
    required int garansiBulan,
    required int garansiBarangNilai,
  }) async {
    final settings = _settings;
    String? ownerPin;
    String? approverSecret;
    // Satu grant berlaku untuk seluruh baris dan limit kredit transaksi ini.
    var approvalPrompts = 0;
    final alasan = _alasanDiskon.text.trim();
    while (true) {
      try {
        return await AppDatabase.instance.createTransaction(
          unitId: _unitId,
          customerId: _customerId,
          jenisTransaksi: _jenis,
          keluhan: _keluhan.text.trim().isEmpty
              ? 'Servis di kasir'
              : _keluhan.text.trim(),
          jobs: List.of(_jobs),
          parts: List.of(_parts),
          diskonCents: _diskonCents,
          metodeBayar: _metode,
          bayarCents: _bayarCents,
          jatuhTempo: (_total - _bayarCents) > 0 ? _jatuhTempo : null,
          requestId: _requestId,
          actor: actor,
          mechanic: mechanics.isEmpty
              ? null
              : mechanics.map((row) => '${row['nama']}').join(', '),
          mechanicEmployeeSyncId: mechanics.isEmpty
              ? null
              : mechanics.first['sync_id'] as String?,
          mechanicEmployeeSyncIds: mechanics
              .map((row) => '${row['sync_id']}')
              .toList(),
          sparepartOnly: _sparepartOnly,
          bergaransi: _bergaransi,
          garansiBulan: garansiBulan,
          catatanGaransi: _garansiCatatan.text.trim(),
          garansiBarangAktif: _sparepartOnly && _garansiBarang,
          garansiBarangNilai: garansiBarangNilai,
          garansiBarangSatuan: _garansiBarangSatuan,
          unitDitinggal: _unitDitinggal,
          alasanDiskon: alasan.isEmpty ? null : alasan,
          ownerPin: ownerPin,
          approverSecret: approverSecret,
          enqueue: (txn, recordId) =>
              SyncService.instance.enqueueNote(recordId, txn: txn),
          enqueueCommission: (txn, commissionId) =>
              SyncService.instance.enqueueCommission(commissionId, txn: txn),
        );
      } catch (error) {
        if (approvalPrompts >= 1 || !isApprovalRequired(error)) {
          rethrow;
        }
        final secret = await _askApproval(settings);
        if (secret == null) return null;
        approvalPrompts++;
        if (settings?.approverMode == approverEmployee) {
          approverSecret = secret;
        } else {
          ownerPin = secret;
        }
      }
    }
  }

  Future<String?> _askApproval(StoreSettings? settings) {
    final delegated = settings?.approverMode == approverEmployee;
    return showDialog<String>(
      context: context,
      builder: (_) => _ApprovalDialog(delegated: delegated),
    );
  }

  Future<void> _showReceipt(RecordDetail detail) async {
    final record = detail.record;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Nota tersimpan'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _receiptRow('No. nota', record.noNota),
            _receiptRow('Pelanggan', record.customerNama),
            _receiptRow('Unit', record.unitLabel),
            const Divider(),
            _receiptRow('Total', formatRupiah(record.totalCents)),
            _receiptRow('Dibayar', formatRupiah(detail.totalDibayarCents)),
            _receiptRow('Sisa', formatRupiah(detail.sisaCents)),
            if (record.metodeBayar == 'CASH' &&
                record.bayarCents > record.totalCents)
              _receiptRow(
                'Kembalian',
                formatRupiah(record.bayarCents - record.totalCents),
              ),
            _receiptRow('Status', record.statusBayar),
            if (record.bergaransi && record.garansiSampai != null)
              _receiptRow(
                'Garansi',
                's.d. ${dateId.format(record.garansiSampai!)}',
              ),
            if (record.unitDitinggal) _receiptRow('Unit', 'Masih di bengkel'),
          ],
        ),
        actions: [
          TextButton.icon(
            onPressed: () => showReceiptPreview(
              context,
              detail.record.id,
              title: 'Struk ${record.noNota}',
            ),
            icon: const Icon(Icons.receipt_long_outlined),
            label: const Text('Lihat struk'),
          ),
          TextButton.icon(
            onPressed: () => printReceiptFor(context, detail.record.id),
            icon: const Icon(Icons.print_outlined),
            label: const Text('Cetak'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Tutup'),
          ),
        ],
      ),
    );
  }

  Widget _receiptRow(String label, String value) {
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

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_bayarPas) {
      final pas = formatRupiahInput(_total);
      if (_bayar.text != pas) _bayar.text = pas;
    }
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Kasir',
                      style: Theme.of(context)
                          .textTheme
                          .headlineSmall
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (_availableTypes.length > 1) ...[
                SectionCard(
                  title: 'Jenis transaksi',
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final type in _availableTypes)
                        ChoiceChip(
                          label: Text(
                            type == transactionJualSparepart
                                ? 'Jual sparepart'
                                : type == transactionEstimasiSaja
                                    ? 'Estimasi saja'
                                    : 'Servis langsung',
                          ),
                          selected: _jenis == type,
                          onSelected: (_) => setState(() {
                            _jenis = type;
                            if (_sparepartOnly) _bergaransi = false;
                          }),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
              ],
              SectionCard(
                title: 'Pelanggan dan unit',
                subtitle: _customerRequired
                    ? 'Pilih pelanggan, lalu kendaraan atau barang yang diservis.'
                    : 'Boleh tanpa nama bila langsung lunas (pelanggan umum).',
                child: Column(
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: DropdownButtonFormField<int>(
                            initialValue: _customerId,
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: 'Pelanggan',
                              helperText: 'Tekan tombol di kanan untuk pelanggan '
                                  'baru.',
                            ),
                            items: [
                              if (!_customerRequired)
                                const DropdownMenuItem<int>(
                                  value: null,
                                  child: Text('Pelanggan umum (tanpa nama)'),
                                ),
                              ..._customers.map(
                                (customer) => DropdownMenuItem(
                                  value: customer.id,
                                  child: Text(
                                    '${customer.nama} · ${customer.nomorHp}',
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ),
                            ],
                            onChanged: (value) async {
                              setState(() {
                                _customerId = value;
                                _unitId = null;
                                _units = [];
                              });
                              if (value != null) {
                                final units =
                                    await AppDatabase.instance.listUnits(value);
                                if (mounted) setState(() => _units = units);
                              }
                            },
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (_canEditCustomers)
                          IconButton.filledTonal(
                            onPressed: _addCustomer,
                            icon: const Icon(Icons.person_add_alt_1),
                            tooltip: 'Pelanggan baru',
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: DropdownButtonFormField<int>(
                            initialValue: _unitId,
                            isExpanded: true,
                            decoration: InputDecoration(
                              labelText: (_settings?.vehicleRequired ?? true) &&
                                      !_sparepartOnly
                                  ? 'Unit kendaraan'
                                  : 'Unit kendaraan (opsional)',
                              helperText: _units.isEmpty
                                  ? 'Pelanggan ini belum punya unit. Tekan tombol '
                                        'sebelah kanan untuk menambah.'
                                  : 'Pilih kendaraan yang sedang diservis.',
                            ),
                            items: _units
                                .map(
                                  (unit) => DropdownMenuItem(
                                    value: unit.id,
                                    child: Text(
                                      unit.displayLabel,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                )
                                .toList(),
                            onChanged: (value) => setState(() => _unitId = value),
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (_canEditCustomers)
                          IconButton.filledTonal(
                            onPressed: _addUnit,
                            icon: const Icon(Icons.add_road_outlined),
                            tooltip: 'Unit baru',
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: _keluhan,
                      maxLines: 2,
                      decoration: InputDecoration(
                        labelText: 'Keluhan atau keterangan',
                        hintText: contohKeluhanFor(
                          _settings?.spesialisasi ?? const [],
                        ),
                        helperText:
                            'Tulis keluhan pelanggan atau pekerjaan yang diminta.',
                      ),
                    ),
                    if (_mechanics.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'Mekanik yang mengerjakan (boleh lebih dari satu)',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        children: _mechanics
                            .map(
                              (row) => FilterChip(
                                label: Text('${row['nama'] ?? row['username']}'),
                                selected: _mechanicIds.contains(row['id']),
                                onSelected: (selected) => setState(() {
                                  if (selected) {
                                    _mechanicIds.add(row['id'] as int);
                                  } else {
                                    _mechanicIds.remove(row['id'] as int);
                                  }
                                }),
                              ),
                            )
                            .toList(),
                      ),
                      if (_mechanicIds.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            'Perkiraan komisi: ${formatRupiah(_estimatedCommission)}',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                      ],
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 12),
              SectionCard(
                title: 'Jasa',
                trailing: TextButton.icon(
                  onPressed: _addJob,
                  icon: const Icon(Icons.add),
                  label: const Text('Tambah'),
                ),
                child: _jobs.isEmpty
                    ? const Text(
                        'Belum ada jasa. Tekan Tambah untuk mencatat pekerjaan.',
                      )
                    : Column(
                        children: [
                          for (var i = 0; i < _jobs.length; i++)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(_jobs[i].deskripsi),
                              subtitle: Text(
                                _jobs[i].hargaTerdaftarCents > 0 &&
                                        _jobs[i].hargaTerdaftarCents !=
                                            _jobs[i].hargaCents
                                    ? '${_jobs[i].jumlah} × '
                                        '${formatRupiah(_jobs[i].hargaCents)} · '
                                        'acuan '
                                        '${formatRupiah(_jobs[i].hargaTerdaftarCents)}'
                                    : '${_jobs[i].jumlah} × '
                                        '${formatRupiah(_jobs[i].hargaCents)}',
                              ),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(formatRupiah(_jobs[i].subtotalCents)),
                                  IconButton(
                                    onPressed: () =>
                                        setState(() => _jobs.removeAt(i)),
                                    icon: const Icon(Icons.close),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
              ),
              const SizedBox(height: 12),
              SectionCard(
                title: 'Sparepart',
                trailing: TextButton.icon(
                  onPressed: _addPart,
                  icon: const Icon(Icons.add),
                  label: const Text('Tambah'),
                ),
                child: _parts.isEmpty
                    ? const Text(
                        'Belum ada sparepart. Tekan Tambah untuk mengambil dari stok.',
                      )
                    : Column(
                        children: [
                          for (var i = 0; i < _parts.length; i++)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              title: Text(_parts[i].nama),
                              subtitle: Text(
                                _parts[i].hargaTerdaftarCents > 0 &&
                                        _parts[i].hargaTerdaftarCents !=
                                            _parts[i].hargaCents
                                    ? '${_parts[i].qtyLabel} × '
                                        '${formatRupiah(_parts[i].hargaCents)} · '
                                        'acuan '
                                        '${formatRupiah(_parts[i].hargaTerdaftarCents)}'
                                    : '${_parts[i].qtyLabel} × '
                                        '${formatRupiah(_parts[i].hargaCents)}',
                              ),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(formatRupiah(_parts[i].subtotalCents)),
                                  IconButton(
                                    onPressed: () =>
                                        setState(() => _parts.removeAt(i)),
                                    icon: const Icon(Icons.close),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
              ),
              const SizedBox(height: 12),
              SectionCard(
                title: 'Garansi dan unit',
                child: Column(
                  children: [
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Unit ditinggal di bengkel'),
                      subtitle: const Text(
                        'Aktifkan bila kendaraan belum diambil; masuk daftar '
                        'kendaraan selesai di menu Tindak lanjut.',
                      ),
                      value: _unitDitinggal,
                      onChanged: (value) => setState(() => _unitDitinggal = value),
                    ),
                    if (!_sparepartOnly) ...[
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Garansi servis'),
                        value: _bergaransi,
                        onChanged: (value) => setState(() => _bergaransi = value),
                      ),
                      if (_bergaransi)
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _garansiBulan,
                                keyboardType: TextInputType.number,
                                onChanged: (_) => _garansiEdited = true,
                                decoration: const InputDecoration(
                                  labelText: 'Garansi (bulan)',
                                  hintText: 'Contoh: 1',
                                  helperText: '1 bulan = 30 hari',
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: TextField(
                                controller: _garansiCatatan,
                                decoration: const InputDecoration(
                                  labelText: 'Syarat garansi (opsional)',
                                  hintText: 'Contoh: tidak berlaku untuk kecelakaan',
                                ),
                              ),
                            ),
                          ],
                        ),
                    ] else ...[
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Garansi barang'),
                        value: _garansiBarang,
                        onChanged: (value) => setState(() => _garansiBarang = value),
                      ),
                      if (_garansiBarang)
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _garansiBarangNilai,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(
                                  labelText: 'Durasi garansi',
                                  hintText: 'Contoh: 7',
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: DropdownButtonFormField<String>(
                                initialValue: _garansiBarangSatuan,
                                isExpanded: true,
                                decoration: const InputDecoration(labelText: 'Satuan'),
                                items: const [
                                  DropdownMenuItem(
                                    value: 'HARI',
                                    child: Text('Hari'),
                                  ),
                                  DropdownMenuItem(
                                    value: 'BULAN',
                                    child: Text('Bulan'),
                                  ),
                                ],
                                onChanged: (value) => setState(
                                  () => _garansiBarangSatuan = value ?? 'HARI',
                                ),
                              ),
                            ),
                          ],
                        ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 12),
              SectionCard(
                title: 'Pembayaran',
                child: Column(
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _diskon,
                            enabled: _canDiscount,
                            keyboardType: TextInputType.number,
                            decoration: InputDecoration(
                              labelText: 'Diskon (Rp)',
                              hintText: 'Contoh: 5000',
                              errorText: _diskonInvalid
                                  ? 'Format tidak valid'
                                  : _diskonMelebihiTotal
                                  ? 'Maks. ${formatRupiah(_bruto)}'
                                  : _diskonMelebihiMargin
                                  ? 'Maks. ${formatRupiah(_maxDiscountCents)}'
                                  : null,
                              helperText: AppState.instance.isOwner
                                  ? null
                                  : 'Maks. ${formatRupiah(_maxDiscountCents)} '
                                        '(selisih modal)',
                            ),
                            onChanged: (_) => setState(() {}),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            initialValue: _metode,
                            isExpanded: true,
                            decoration: const InputDecoration(
                              labelText: 'Cara bayar',
                            ),
                            items: const [
                              DropdownMenuItem(value: 'CASH', child: Text('Tunai')),
                              DropdownMenuItem(
                                value: 'TRANSFER',
                                child: Text('Transfer'),
                              ),
                            ],
                            onChanged: (value) =>
                                setState(() => _metode = value ?? 'CASH'),
                          ),
                        ),
                      ],
                    ),
                    if (_alasanWajib) ...[
                      const SizedBox(height: 10),
                      TextField(
                        controller: _alasanDiskon,
                        decoration: const InputDecoration(
                          labelText: 'Alasan negosiasi/diskon (wajib)',
                          hintText: 'Contoh: pelanggan langganan',
                        ),
                        onChanged: (_) => setState(() {}),
                      ),
                    ],
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _bayar,
                            keyboardType: TextInputType.number,
                            decoration: InputDecoration(
                              labelText: 'Uang diterima (Rp)',
                              hintText: 'Contoh: 150000',
                              errorText: _bayarInvalid ? 'Format tidak valid' : null,
                              helperText: _bayarPas
                                  ? 'Uang pas: mengikuti total.'
                                  : 'Kosongkan bila pelanggan belum membayar.',
                            ),
                            onChanged: (_) => setState(() => _bayarPas = false),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton.tonal(
                          onPressed: () => setState(() {
                            _bayarPas = true;
                            _bayar.text = formatRupiahInput(_total);
                          }),
                          child: const Text('Uang pas'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    _summaryRow('Jasa', _biayaJasa),
                    _summaryRow('Sparepart', _totalPart),
                    _summaryRow('Diskon', -_diskonCents),
                    if (_pajak.active) ...[
                      _summaryRow('DPP', _pajak.dppCents),
                      _summaryRow(
                        _pajak.penanggung == pajakPenanggungBengkel
                            ? 'PPN ditanggung bengkel'
                            : 'PPN ${formatPersenBp(_pajak.persenBp)}',
                        _pajak.pajakCents,
                      ),
                    ],
                    const Divider(),
                    _summaryRow('Total', _total, bold: true),
                    _summaryRow(
                      'Kembalian',
                      _metode == 'CASH' && _total > 0 && _bayarCents > _total
                          ? _bayarCents - _total
                          : 0,
                    ),
                    _summaryRow(
                      'Sisa belum dibayar',
                      (_total - _bayarCents).clamp(0, _total).toInt(),
                    ),
                    if (!_isEstimate && (_total - _bayarCents) > 0) ...[
                      const SizedBox(height: 8),
                      InkWell(
                        onTap: _pickJatuhTempo,
                        child: InputDecorator(
                          decoration: const InputDecoration(
                            labelText: 'Jatuh tempo (wajib)',
                            helperText:
                                'Tanggal terakhir pelanggan harus melunasi sisa.',
                            suffixIcon: Icon(Icons.event_outlined),
                          ),
                          child: Text(
                            _jatuhTempo == null
                                ? 'Belum ditentukan'
                                : dateId.format(_jatuhTempo!),
                          ),
                        ),
                      ),
                      if (!AppState.instance.isOwner && !_canCredit)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            'Peran ini tidak berhak memberi kredit.',
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                            ),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 24),
            ],
          ),
        ),
        _bottomBar(context),
      ],
    );
  }

  /// Total dan tombol simpan selalu terlihat di bawah layar.
  Widget _bottomBar(BuildContext context) {
    final theme = Theme.of(context);
    final sisa = (_total - _bayarCents).clamp(0, _total).toInt();
    final kembalian =
        _metode == 'CASH' && _total > 0 && _bayarCents > _total
            ? _bayarCents - _total
            : 0;
    return Material(
      elevation: 6,
      color: theme.colorScheme.surfaceContainer,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Total', style: theme.textTheme.bodyMedium),
                    Text(
                      formatRupiah(_total),
                      style: theme.textTheme.headlineSmall
                          ?.copyWith(fontWeight: FontWeight.w800),
                    ),
                    if (_jenis != transactionEstimasiSaja &&
                        (kembalian > 0 || (_total > 0 && sisa > 0)))
                      Text(
                        kembalian > 0
                            ? 'Kembalian ${formatRupiah(kembalian)}'
                            : 'Belum dibayar ${formatRupiah(sisa)}',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: kembalian > 0
                              ? theme.colorScheme.primary
                              : theme.colorScheme.error,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  minimumSize: const Size(150, 56),
                  textStyle: theme.textTheme.titleMedium
                      ?.copyWith(fontWeight: FontWeight.w700),
                ),
                onPressed: _saving || !_canSave ? null : _save,
                icon: _saving
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.check),
                label: Text(
                  _saving
                      ? 'Menyimpan...'
                      : _jenis == transactionEstimasiSaja
                      ? 'Simpan estimasi'
                      : 'Simpan nota',
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _summaryRow(String label, int cents, {bool bold = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(child: Text(label)),
          Text(
            formatRupiah(cents),
            style: bold ? const TextStyle(fontWeight: FontWeight.w700) : null,
          ),
        ],
      ),
    );
  }
}

class _QuickCustomer {
  const _QuickCustomer(this.nama, this.nomorHp, this.alamat);

  final String nama;
  final String nomorHp;
  final String alamat;
}

class _QuickCustomerDialog extends StatefulWidget {
  const _QuickCustomerDialog();

  @override
  State<_QuickCustomerDialog> createState() => _QuickCustomerDialogState();
}

class _QuickCustomerDialogState extends State<_QuickCustomerDialog> {
  final _nama = TextEditingController();
  final _hp = TextEditingController();
  final _alamat = TextEditingController();

  @override
  void dispose() {
    _nama.dispose();
    _hp.dispose();
    _alamat.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: const Text('Pelanggan baru'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _nama,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: 'Nama pelanggan',
              hintText: 'Contoh: Budi Santoso',
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _hp,
            keyboardType: TextInputType.phone,
            decoration: const InputDecoration(
              labelText: 'Nomor HP',
              hintText: 'Contoh: 081234567890',
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _alamat,
            decoration: const InputDecoration(
              labelText: 'Alamat (opsional)',
              hintText: 'Contoh: Jl. Merdeka No. 10',
            ),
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
            if (_nama.text.trim().isEmpty || _hp.text.trim().isEmpty) return;
            Navigator.pop(
              context,
              _QuickCustomer(
                _nama.text.trim(),
                _hp.text.trim(),
                _alamat.text.trim(),
              ),
            );
          },
          child: const Text('Simpan pelanggan'),
        ),
      ],
    );
  }
}

class _JobResult {
  const _JobResult(this.job, {this.saveToCatalog = false});

  final JobDraft job;

  /// Jasa yang diketik sendiri disimpan juga ke daftar tarif.
  final bool saveToCatalog;
}

class _JobDialog extends StatefulWidget {
  const _JobDialog({required this.catalog, this.canSaveToCatalog = false});

  final List<ServiceCatalog> catalog;
  final bool canSaveToCatalog;

  @override
  State<_JobDialog> createState() => _JobDialogState();
}

class _JobDialogState extends State<_JobDialog> {
  final _desc = TextEditingController();
  final _qty = TextEditingController(text: '1');
  final _harga = TextEditingController();
  final _alasan = TextEditingController();
  int? _catalogId;
  String _kategori = kategoriSemua;
  bool _saveToCatalog = false;
  String? _error;

  ServiceCatalog? get _selected =>
      widget.catalog.where((item) => item.id == _catalogId).firstOrNull;
  int? get _hargaCents => tryParseRupiahToCents(_harga.text);

  /// Harga di bawah tarif daftar, atau gratis: alasan wajib.
  bool get _butuhAlasan {
    final harga = _hargaCents;
    if (harga == null) return false;
    if (harga == 0) return true;
    final item = _selected;
    return item != null && harga < item.hargaCents;
  }

  List<ServiceCatalog> get _filteredCatalog => widget.catalog
      .where(
        (item) =>
            item.id == _catalogId || kategoriMatches(item.kategori, _kategori),
      )
      .toList();

  @override
  void dispose() {
    _desc.dispose();
    _qty.dispose();
    _harga.dispose();
    _alasan.dispose();
    super.dispose();
  }

  void _submit() {
    final desc = _desc.text.trim();
    final qty = int.tryParse(_qty.text.trim()) ?? 0;
    final harga = _hargaCents;
    final item = _selected;
    String? error;
    if (desc.isEmpty) {
      error = 'Tulis nama pekerjaan, contoh: Ganti shockbreaker.';
    } else if (qty < 1) {
      error = 'Jumlah minimal 1.';
    } else if (harga == null || harga < 0) {
      error = 'Isi harga dengan angka, contoh 50000.';
    } else if (item != null && harga > item.hargaCents) {
      error = 'Harga tidak boleh melebihi tarif ${formatRupiah(item.hargaCents)}.';
    } else if (_butuhAlasan && _alasan.text.trim().isEmpty) {
      error = harga == 0
          ? 'Jasa gratis. Tulis alasannya.'
          : 'Harga di bawah tarif. Tulis alasannya.';
    } else if (_saveToCatalog && harga == 0) {
      error = 'Jasa gratis tidak bisa disimpan ke daftar jasa.';
    }
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    Navigator.pop(
      context,
      _JobResult(
        JobDraft(
          deskripsi: desc,
          jumlah: qty,
          hargaCents: harga!,
          jasaId: _catalogId,
          modalCents: item?.hargaModalCents ?? 0,
          intervalBulan: item?.intervalBulan ?? 0,
          hargaTerdaftarCents: item?.hargaCents ?? harga,
          alasanDiskon: _butuhAlasan ? _alasan.text.trim() : null,
        ),
        saveToCatalog: item == null && _saveToCatalog,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final selected = _selected;
    return AlertDialog(
      scrollable: true,
      title: const Text('Tambah jasa'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.catalog.isNotEmpty) ...[
            KategoriFilterChips(
              values: widget.catalog.map((item) => item.kategori),
              selected: _kategori,
              onSelected: (value) => setState(() => _kategori = value),
              padding: const EdgeInsets.only(bottom: 8),
            ),
            DropdownButtonFormField<int>(
              key: ValueKey('jasa-$_kategori'),
              initialValue: _catalogId,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Pilih dari daftar jasa',
                helperText: 'Atau langsung tulis nama pekerjaan di bawah.',
              ),
              items: _filteredCatalog
                  .map(
                    (item) => DropdownMenuItem(
                      value: item.id,
                      child: Text(
                        '${item.nama} · ${formatRupiah(item.hargaCents)}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  )
                  .toList(),
              onChanged: (value) {
                final item = widget.catalog
                    .where((row) => row.id == value)
                    .firstOrNull;
                setState(() {
                  _catalogId = value;
                  _error = null;
                  if (item != null) {
                    _desc.text = item.nama;
                    _harga.text = formatRupiahPlain(item.hargaCents);
                  }
                });
              },
            ),
            const SizedBox(height: 10),
          ],
          TextField(
            controller: _desc,
            readOnly: selected != null,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(
              labelText: 'Nama pekerjaan',
              hintText: 'Contoh: Ganti shockbreaker depan',
              suffixIcon: selected == null
                  ? null
                  : IconButton(
                      tooltip: 'Tulis sendiri',
                      icon: const Icon(Icons.close),
                      onPressed: () => setState(() {
                        _catalogId = null;
                        _desc.clear();
                        _harga.clear();
                      }),
                    ),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              SizedBox(
                width: 90,
                child: TextField(
                  controller: _qty,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Jumlah'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _harga,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: 'Harga (Rp)',
                    hintText: 'Contoh: 50000',
                    helperText: selected == null
                        ? null
                        : 'Tarif normal ${formatRupiah(selected.hargaCents)}',
                  ),
                  onChanged: (_) => setState(() => _error = null),
                ),
              ),
            ],
          ),
          if (_butuhAlasan) ...[
            const SizedBox(height: 10),
            TextField(
              controller: _alasan,
              decoration: InputDecoration(
                labelText: _hargaCents == 0
                    ? 'Alasan gratis'
                    : 'Alasan harga lebih murah',
                hintText: 'Contoh: pelanggan langganan',
              ),
            ),
          ],
          if (selected == null && widget.canSaveToCatalog)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _saveToCatalog,
              onChanged: (value) =>
                  setState(() => _saveToCatalog = value == true),
              title: const Text('Simpan ke daftar jasa'),
              subtitle: const Text('Supaya lain kali tinggal dipilih.'),
            ),
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Batal'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Masukkan')),
      ],
    );
  }
}

class _PartDialog extends StatefulWidget {
  const _PartDialog({required this.stock, this.onCreateItem});

  final List<StockItem> stock;

  /// Membuat barang baru langsung dari kasir (hanya pemilik). Null berarti
  /// tombol "Barang baru" tidak ditampilkan.
  final Future<StockItem?> Function()? onCreateItem;

  @override
  State<_PartDialog> createState() => _PartDialogState();
}

class _PartDialogState extends State<_PartDialog> {
  final _qty = TextEditingController(text: '1');
  final _harga = TextEditingController();
  final _alasan = TextEditingController();
  late final List<StockItem> _items = List.of(widget.stock);
  int? _stockId;
  String _kategori = kategoriSemua;
  String? _error;

  StockItem? get _selected =>
      _items.where((item) => item.id == _stockId).firstOrNull;
  int? get _hargaCents => tryParseRupiahToCents(_harga.text);
  bool get _nego {
    final item = _selected;
    final harga = _hargaCents;
    return item != null && harga != null && harga < item.hargaJualCents;
  }

  @override
  void dispose() {
    _qty.dispose();
    _harga.dispose();
    _alasan.dispose();
    super.dispose();
  }

  void _select(StockItem? item) {
    setState(() {
      _stockId = item?.id;
      _error = null;
      if (item != null) _harga.text = formatRupiahPlain(item.hargaJualCents);
    });
  }

  Future<void> _createItem() async {
    final create = widget.onCreateItem;
    if (create == null) return;
    final item = await create();
    if (item == null || !mounted) return;
    setState(() {
      _items.add(item);
      _kategori = kategoriSemua;
    });
    _select(item);
  }

  void _submit() {
    final item = _selected;
    final qtyMilli = item == null
        ? null
        : parseQuantityToMilli(_qty.text.trim(), desimal: item.desimal);
    final harga = _hargaCents;
    String? error;
    if (item == null) {
      error = 'Pilih barang terlebih dahulu.';
    } else if (qtyMilli == null || qtyMilli <= 0) {
      error = 'Isi jumlah lebih dari 0.';
    } else if (harga == null || harga < 0) {
      error = 'Isi harga dengan angka, contoh 60000.';
    } else if (harga > item.hargaJualCents) {
      error = 'Harga tidak boleh melebihi harga normal '
          '${formatRupiah(item.hargaJualCents)}.';
    } else if (_nego && _alasan.text.trim().isEmpty) {
      error = 'Harga di bawah normal. Tulis alasannya.';
    } else if (qtyMilli > item.jumlahMilli) {
      error = 'Stok tidak cukup. Tersisa ${item.jumlahLabel}.';
    }
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    Navigator.pop(
      context,
      PartDraft(
        stockItemId: item!.id,
        nama: item.nama,
        jumlah: qtyMilli! ~/ 1000,
        qtyMilli: qtyMilli,
        hargaCents: harga!,
        modalCents: item.hargaModalCents,
        intervalBulan: item.intervalBulan,
        hargaTerdaftarCents: item.hargaJualCents,
        alasanDiskon: _nego ? _alasan.text.trim() : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final selected = _selected;
    final theme = Theme.of(context);
    return AlertDialog(
      scrollable: true,
      title: const Text('Tambah sparepart'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          KategoriFilterChips(
            values: _items.map((item) => item.kategori),
            selected: _kategori,
            onSelected: (value) => setState(() => _kategori = value),
            padding: const EdgeInsets.only(bottom: 8),
          ),
          if (_items.isEmpty)
            const Text('Belum ada barang di stok.')
          else
            DropdownButtonFormField<int>(
              key: ValueKey('part-$_kategori-${_items.length}-$_stockId'),
              initialValue: _stockId,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Pilih barang',
                helperText: 'Stok berkurang setelah nota disimpan.',
              ),
              items: _items
                  .where(
                    (item) =>
                        item.id == _stockId ||
                        kategoriMatches(item.kategori, _kategori),
                  )
                  .map(
                    (item) => DropdownMenuItem(
                      value: item.id,
                      child: Text(
                        '${item.nama} · stok ${item.jumlahLabel}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  )
                  .toList(),
              onChanged: (value) => _select(
                _items.where((row) => row.id == value).firstOrNull,
              ),
            ),
          if (widget.onCreateItem != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _createItem,
                icon: const Icon(Icons.add_box_outlined),
                label: const Text('Barang belum ada? Tambah barang baru'),
              ),
            ),
          if (selected != null) ...[
            const SizedBox(height: 6),
            Text(
              'Harga normal ${formatRupiah(selected.hargaJualCents)} · '
              'stok ${selected.jumlahLabel}',
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _qty,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(
                      labelText: 'Jumlah',
                      suffixText: selected.satuan,
                    ),
                    onChanged: (_) => setState(() => _error = null),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: TextField(
                    controller: _harga,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Harga satuan (Rp)',
                    ),
                    onChanged: (_) => setState(() => _error = null),
                  ),
                ),
              ],
            ),
            if (_nego) ...[
              const SizedBox(height: 10),
              TextField(
                controller: _alasan,
                decoration: const InputDecoration(
                  labelText: 'Alasan harga lebih murah',
                  hintText: 'Contoh: pembelian banyak',
                ),
              ),
            ],
          ],
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Batal'),
        ),
        FilledButton(
          onPressed: selected == null ? null : _submit,
          child: const Text('Masukkan'),
        ),
      ],
    );
  }
}

/// Barang baru yang dibuat langsung dari kasir.
class _QuickStockDialog extends StatefulWidget {
  const _QuickStockDialog({required this.spesialisasi});

  final List<String> spesialisasi;

  @override
  State<_QuickStockDialog> createState() => _QuickStockDialogState();
}

class _QuickStockDialogState extends State<_QuickStockDialog> {
  final _nama = TextEditingController();
  final _jual = TextEditingController();
  final _modal = TextEditingController();
  final _jumlah = TextEditingController(text: '1');
  final _satuan = TextEditingController(text: 'pcs');
  String? _kategori;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.spesialisasi.length == 1) _kategori = widget.spesialisasi.first;
  }

  @override
  void dispose() {
    _nama.dispose();
    _jual.dispose();
    _modal.dispose();
    _jumlah.dispose();
    _satuan.dispose();
    super.dispose();
  }

  void _submit() {
    final nama = _nama.text.trim();
    final jual = tryParseRupiahToCents(_jual.text);
    final modalText = _modal.text.trim();
    final modal = modalText.isEmpty ? 0 : tryParseRupiahToCents(modalText);
    final jumlah = parseQuantityToMilli(_jumlah.text.trim(), desimal: 0);
    String? error;
    if (nama.length < 2) {
      error = 'Tulis nama barang, contoh: Shockbreaker depan.';
    } else if (jual == null || jual <= 0) {
      error = 'Isi harga jual dengan angka, contoh 400000.';
    } else if (modal == null || modal < 0) {
      error = 'Harga modal harus angka (boleh dikosongkan).';
    } else if (modal > jual) {
      error = 'Harga modal tidak boleh melebihi harga jual.';
    } else if (jumlah == null || jumlah <= 0) {
      error = 'Isi jumlah barang yang ada sekarang (minimal 1).';
    }
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    Navigator.pop(
      context,
      _QuickStockInput(
        nama: nama,
        hargaJualCents: jual!,
        hargaModalCents: modal!,
        jumlahMilli: jumlah!,
        satuan: _satuan.text.trim().isEmpty ? 'pcs' : _satuan.text.trim(),
        kategori: _kategori,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: const Text('Barang baru'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _nama,
            autofocus: true,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              labelText: 'Nama barang',
              hintText: 'Contoh: Shockbreaker depan KYB',
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _jual,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: 'Harga jual (Rp)',
              hintText: 'Contoh: 400000',
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _modal,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: 'Harga modal (boleh kosong)',
              hintText: 'Contoh: 300000',
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _jumlah,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Jumlah ada sekarang',
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _satuan,
                  decoration: const InputDecoration(labelText: 'Satuan'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          KategoriDropdown(
            value: _kategori,
            spesialisasi: widget.spesialisasi,
            onChanged: (value) => setState(() => _kategori = value),
          ),
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Batal'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Simpan barang')),
      ],
    );
  }
}

class _QuickStockInput {
  const _QuickStockInput({
    required this.nama,
    required this.hargaJualCents,
    required this.hargaModalCents,
    required this.jumlahMilli,
    required this.satuan,
    this.kategori,
  });

  final String nama;
  final int hargaJualCents;
  final int hargaModalCents;
  final int jumlahMilli;
  final String satuan;
  final String? kategori;
}

class _ApprovalDialog extends StatefulWidget {
  const _ApprovalDialog({required this.delegated});

  final bool delegated;

  @override
  State<_ApprovalDialog> createState() => _ApprovalDialogState();
}

class _ApprovalDialogState extends State<_ApprovalDialog> {
  final _secret = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _secret.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final label =
        widget.delegated ? 'PIN penanggung jawab' : 'PIN pemilik';
    return AlertDialog(
      scrollable: true,
      title: const Text('Persetujuan diperlukan'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            widget.delegated
                ? 'Transaksi ini memerlukan persetujuan penanggung jawab.'
                : 'Transaksi ini memerlukan persetujuan pemilik.',
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _secret,
            autofocus: true,
            obscureText: true,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: label,
              helperText: widget.delegated
                  ? 'Minta penanggung jawab memasukkan PIN.'
                  : 'Masukkan PIN pemilik untuk menyetujui.',
              errorText: _error,
            ),
            onSubmitted: (_) => _submit(),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Batal'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Setujui')),
      ],
    );
  }

  void _submit() {
    final value = _secret.text.trim();
    if (value.isEmpty) {
      setState(() => _error = 'Isi PIN terlebih dahulu.');
      return;
    }
    Navigator.pop(context, value);
  }
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}

class _ApprovalCancelled implements Exception {
  const _ApprovalCancelled();
}
