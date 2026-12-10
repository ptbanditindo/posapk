import 'package:flutter/material.dart';

import '../../auth/permissions.dart';
import '../../core/dates.dart';
import '../../core/money.dart';
import '../../data/access_control.dart';
import '../../data/employee_service.dart';
import '../../data/license_service.dart';
import '../../state/app_state.dart';
import '../../sync/sync_service.dart';
import '../widgets.dart';

class EmployeesScreen extends StatefulWidget {
  const EmployeesScreen({super.key});

  @override
  State<EmployeesScreen> createState() => _EmployeesScreenState();
}

class _EmployeesScreenState extends State<EmployeesScreen> {
  List<Map<String, Object?>> _employees = [];
  List<Map<String, Object?>> _debts = [];
  List<Map<String, Object?>> _salaryPayments = [];
  String? _selected;
  PayrollSummary? _summary;
  bool _loading = true;
  bool _premium = false;
  bool _busy = false;
  final _bonus = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _bonus.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final premium = await LicenseService.instance.isPremium();
    final employees = await EmployeeService.instance.listEmployees();
    final selected = _selected ??
        (employees.isEmpty ? null : '${employees.first['sync_id']}');
    if (!mounted) return;
    setState(() {
      _premium = premium;
      _employees = employees;
      _selected = selected;
      _loading = false;
      _summary = null;
    });
    if (selected != null && premium) await _loadSelected();
  }

  /// Ganti karyawan terpilih dan buang angka karyawan sebelumnya agar layar
  /// tidak menampilkan gaji orang lain.
  void _select(String syncId) {
    if (_selected == syncId && _summary != null) return;
    setState(() {
      _selected = syncId;
      _summary = null;
      _debts = [];
      _salaryPayments = [];
    });
    _loadSelected();
  }

  Future<void> _loadSelected() async {
    final selected = _selected;
    if (selected == null) return;
    final summary = await EmployeeService.instance.payrollSummary(selected);
    final debts = await EmployeeService.instance.listDebts(selected);
    final payments =
        await EmployeeService.instance.listSalaryPayments(selected);
    if (!mounted || _selected != selected) return;
    setState(() {
      _summary = summary;
      _debts = debts;
      _salaryPayments = payments;
    });
  }

  Map<String, Object?>? get _employee {
    for (final row in _employees) {
      if ('${row['sync_id']}' == _selected) return row;
    }
    return null;
  }

  bool get _canManage =>
      AppState.instance.isOwner || AppState.instance.can('kelola_akun');

  Future<void> _editCompensation() async {
    if (!_canManage) {
      showSnack(context, 'Peran ini tidak boleh mengatur kompensasi.', error: true);
      return;
    }
    final employee = _employee;
    if (employee == null) return;
    final result = await showDialog<_CompensationInput>(
      context: context,
      builder: (context) => _CompensationDialog(employee: employee),
    );
    if (result == null) return;
    try {
      await EmployeeService.instance.updateCompensation(
        '${employee['sync_id']}',
        jenisImbalan: result.jenisImbalan,
        gajiBulananCents: result.gajiBulananCents,
        komisiMode: result.komisiMode,
        komisiBarangNilai: result.komisiBarangNilai,
        komisiJasaNilai: result.komisiJasaNilai,
        payrollPeriod: result.payrollPeriod,
        payrollTanggal: result.payrollTanggal,
        payrollHari: result.payrollHari,
        bankNama: result.bankNama,
        bankNomor: result.bankNomor,
        bankPemilik: result.bankPemilik,
      );
      await _load();
      if (mounted) showSnack(context, 'Kompensasi disimpan.');
    } catch (error) {
      if (mounted) {
        showSnack(context, 'Gagal menyimpan: $error', error: true);
      }
    }
  }

  Future<void> _paySalary() async {
    if (!AppState.instance.isOwner &&
        !AppState.instance.can(permissionPaySalary)) {
      showSnack(context, 'Peran ini tidak boleh membayar gaji.', error: true);
      return;
    }
    final selected = _selected;
    final summary = _summary;
    // Konfirmasi harus menyebut karyawan yang benar-benar akan dibayar.
    if (selected == null ||
        summary == null ||
        summary.employeeSyncId != selected) {
      showSnack(
        context,
        'Data karyawan belum selesai dimuat. Coba lagi sebentar.',
        error: true,
      );
      return;
    }
    final bonusText = _bonus.text.trim();
    final bonus = bonusText.isEmpty ? 0 : tryParseRupiahToCents(bonusText);
    if (bonus == null || bonus < 0) {
      showSnack(
        context,
        'Bonus tidak valid. Isi angka rupiah atau kosongkan.',
        error: true,
      );
      return;
    }
    final ok = await confirmAction(
      context,
      title: 'Bayar gaji',
      message:
          'Bayar imbalan siklus ini untuk ${summary.nama}? '
          'Hutang karyawan akan dipotong otomatis.',
      confirmLabel: 'Bayar',
    );
    if (!ok) return;
    setState(() => _busy = true);
    try {
      await EmployeeService.instance.paySalary(
        selected,
        actor: AppState.instance.requireOperator,
        bonusCents: bonus,
        enqueue: (txn, syncId) =>
            SyncService.instance.enqueueSalary(syncId, txn: txn),
      );
      _bonus.clear();
      await _loadSelected();
      if (mounted) showSnack(context, 'Pembayaran gaji dicatat.');
    } catch (error) {
      if (mounted) showSnack(context, 'Gagal membayar: $error', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _addDebt() async {
    if (!_canManage) {
      showSnack(context, 'Peran ini tidak boleh menambah hutang.', error: true);
      return;
    }
    final selected = _selected;
    if (selected == null) return;
    final nominal = TextEditingController();
    final catatan = TextEditingController();
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Tambah hutang'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nominal,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
              labelText: 'Nominal hutang',
              hintText: 'Contoh: 200000',
            ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: catatan,
              decoration: const InputDecoration(
              labelText: 'Catatan',
              hintText: 'Contoh: pinjam untuk biaya sekolah',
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
            child: const Text('Simpan hutang'),
          ),
        ],
      ),
    );
    final cents = tryParseRupiahToCents(nominal.text);
    final note = catatan.text;
    nominal.dispose();
    catatan.dispose();
    if (result != true) return;
    if (cents == null || cents <= 0) {
      if (mounted) {
        showSnack(
          context,
          'Nominal hutang harus berupa angka lebih dari 0.',
          error: true,
        );
      }
      return;
    }
    try {
      await EmployeeService.instance.addDebt(
        selected,
        nominalCents: cents,
        catatan: note,
        enqueue: (txn, syncId) =>
            SyncService.instance.enqueueDebt(syncId, txn: txn),
      );
      await _loadSelected();
      if (mounted) showSnack(context, 'Hutang dicatat.');
    } catch (error) {
      if (mounted) showSnack(context, 'Gagal menyimpan: $error', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (!_premium) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: const [
          EmptyState(
            icon: Icons.workspace_premium_outlined,
            title: 'Fitur karyawan khusus premium',
            subtitle:
                'Aktifkan lisensi di menu Premium untuk mengelola komisi, '
                'gaji, dan hutang karyawan.',
          ),
        ],
      );
    }
    if (_employees.isEmpty) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: const [
          EmptyState(
            icon: Icons.badge_outlined,
            title: 'Belum ada karyawan',
            subtitle:
                'Buat akun karyawan di menu Premium, lalu atur kompensasinya '
                'di sini.',
          ),
        ],
      );
    }
    return DefaultTabController(
      length: 3,
      child: Column(
        children: [
          const TabBar(
            tabs: [
              Tab(text: 'Karyawan'),
              Tab(text: 'Komisi dan gaji'),
              Tab(text: 'Hutang'),
            ],
          ),
          Expanded(
            child: TabBarView(
              children: [
                _employeesTab(),
                _payrollTab(),
                _debtTab(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _employeesTab() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        for (final employee in _employees)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: SectionCard(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: CircleAvatar(
                  child: Text(
                    () {
                      final nama = '${employee['nama'] ?? ''}'.trim();
                      return nama.isEmpty
                          ? '?'
                          : nama.substring(0, 1).toUpperCase();
                    }(),
                  ),
                ),
                title: Text(
                  '${employee['nama'] ?? employee['username']}',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  '${roleDisplayName('${employee['role_base'] ?? ''}')} · '
                  '${employee['jenis_imbalan'] == 'GAJI' ? 'Gaji' : 'Komisi'} · '
                  '${employee['payroll_period']}'
                  '${employee['aktif'] == 1 ? '' : ' · nonaktif'}',
                ),
                trailing: _canManage
                    ? TextButton(
                        onPressed: () {
                          _select('${employee['sync_id']}');
                          _editCompensation();
                        },
                        child: const Text('Atur imbalan'),
                      )
                    : null,
              ),
            ),
          ),
      ],
    );
  }

  Widget _payrollTab() {
    final summary = _summary;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _employeePicker(),
        const SizedBox(height: 12),
        if (summary != null)
          SectionCard(
            title: 'Siklus ${summary.periode.toLowerCase()}',
            subtitle:
                '${dateId.format(summary.cycleStart)} – '
                '${dateId.format(summary.cycleEnd)}',
            child: Column(
              children: [
                _row('Komisi siklus', formatRupiah(summary.commissionCents)),
                _row('Gaji pokok', formatRupiah(summary.gajiCents)),
                _row('Hutang', formatRupiah(summary.debtCents)),
                _row('Potongan hutang', formatRupiah(summary.deductionCents)),
                const Divider(),
                _row('Dibayarkan', formatRupiah(summary.netCents), bold: true),
                if (summary.paid)
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text('Gaji siklus ini sudah dibayar.'),
                    ),
                  )
                else if (_canManage) ...[
                  const SizedBox(height: 10),
                  TextField(
                    controller: _bonus,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: 'Bonus (opsional)',
                      hintText: 'Contoh: 100000',
                      helperText: 'Kosongkan bila tidak ada bonus.',
                    ),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _busy ? null : _paySalary,
                      icon: const Icon(Icons.payments_outlined),
                      label: const Text('Bayar gaji'),
                    ),
                  ),
                ],
                if (_busy) ...[
                  const SizedBox(height: 12),
                  const LinearProgressIndicator(),
                ],
              ],
            ),
          ),
        if (_salaryPayments.isNotEmpty) ...[
          const SizedBox(height: 12),
          SectionCard(
            title: 'Riwayat gaji',
            child: Column(
              children: _salaryPayments
                  .map(
                    (payment) => _row(
                      '${dateId.format(localTime(payment['cycle_start']))}'
                      '${'${payment['konflik_sync_id'] ?? ''}'.trim().isEmpty ? '' : ' · perlu diperiksa'}',
                      formatRupiah(
                        (payment['nominal'] as int) -
                            (payment['potongan_hutang'] as int? ?? 0),
                      ),
                    ),
                  )
                  .toList(),
            ),
          ),
        ],
      ],
    );
  }

  Widget _debtTab() {
    final total = _debts.fold<int>(
      0,
      (sum, debt) =>
          sum + (debt['nominal'] as int) - (debt['terbayar'] as int? ?? 0),
    );
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _employeePicker(),
        const SizedBox(height: 12),
        SectionCard(
          title: 'Hutang karyawan',
          subtitle: 'Total sisa ${formatRupiah(total)}',
          trailing: _canManage
              ? IconButton(
                  tooltip: 'Tambah hutang',
                  onPressed: _addDebt,
                  icon: const Icon(Icons.add),
                )
              : null,
          child: _debts.isEmpty
              ? const Text('Belum ada hutang.')
              : Column(
                  children: _debts
                      .map((debt) {
                        final remaining = (debt['nominal'] as int) -
                            (debt['terbayar'] as int? ?? 0);
                        return _row(
                          '${debt['catatan'] ?? 'Hutang'} · '
                          '${dateId.format(localTime(debt['created_at']))}',
                          formatRupiah(remaining),
                        );
                      })
                      .toList(),
                ),
        ),
      ],
    );
  }

  Widget _employeePicker() {
    return DropdownButtonFormField<String>(
      initialValue: _selected,
      isExpanded: true,
      decoration: const InputDecoration(
        labelText: 'Karyawan',
        helperText: 'Pilih karyawan untuk melihat komisi dan gajinya.',
      ),
      items: _employees
          .map(
            (employee) => DropdownMenuItem(
              value: '${employee['sync_id']}',
              child: Text('${employee['nama'] ?? employee['username']}'),
            ),
          )
          .toList(),
      onChanged: (value) {
        if (value == null) return;
        _select(value);
      },
    );
  }

  Widget _row(String label, String value, {bool bold = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(child: Text(label)),
          Text(
            value,
            style: bold ? const TextStyle(fontWeight: FontWeight.w700) : null,
          ),
        ],
      ),
    );
  }
}

class _CompensationInput {
  const _CompensationInput({
    required this.jenisImbalan,
    required this.gajiBulananCents,
    required this.komisiMode,
    required this.komisiBarangNilai,
    required this.komisiJasaNilai,
    required this.payrollPeriod,
    required this.payrollTanggal,
    required this.payrollHari,
    this.bankNama,
    this.bankNomor,
    this.bankPemilik,
  });

  final String jenisImbalan;
  final int gajiBulananCents;
  final String komisiMode;
  final int komisiBarangNilai;
  final int komisiJasaNilai;
  final String payrollPeriod;
  final int payrollTanggal;
  final int payrollHari;
  final String? bankNama;
  final String? bankNomor;
  final String? bankPemilik;
}

class _CompensationDialog extends StatefulWidget {
  const _CompensationDialog({required this.employee});

  final Map<String, Object?> employee;

  @override
  State<_CompensationDialog> createState() => _CompensationDialogState();
}

class _CompensationDialogState extends State<_CompensationDialog> {
  late final TextEditingController _gaji;
  late final TextEditingController _barang;
  late final TextEditingController _jasa;
  late final TextEditingController _tanggal;
  late final TextEditingController _hari;
  late final TextEditingController _bankNama;
  late final TextEditingController _bankNomor;
  late final TextEditingController _bankPemilik;
  late String _jenis;
  late String _mode;
  late String _periode;
  String? _error;

  @override
  void initState() {
    super.initState();
    final employee = widget.employee;
    _jenis = '${employee['jenis_imbalan'] ?? 'KOMISI'}';
    _mode = '${employee['komisi_mode'] ?? 'PERSEN'}';
    _periode = '${employee['payroll_period'] ?? 'BULANAN'}';
    _gaji = TextEditingController(
      text: formatRupiahInput((employee['gaji_bulanan'] as num?)?.toInt() ?? 0),
    );
    // Mode NOMINAL disimpan dalam sen (seperti uang lain), mode PERSEN
    // berupa angka persen biasa.
    String komisiText(Object? raw) {
      final value = (raw as num?)?.toInt() ?? 0;
      return _mode == 'NOMINAL' ? formatRupiahInput(value) : '$value';
    }

    _barang = TextEditingController(
      text: komisiText(employee['komisi_barang_nilai']),
    );
    _jasa = TextEditingController(
      text: komisiText(employee['komisi_jasa_nilai']),
    );
    _tanggal = TextEditingController(
      text: '${(employee['payroll_tanggal'] as num?)?.toInt() ?? 1}',
    );
    _hari = TextEditingController(
      text: '${(employee['payroll_hari'] as num?)?.toInt() ?? 1}',
    );
    _bankNama = TextEditingController(
      text: '${employee['bank_nama'] ?? ''}',
    );
    _bankNomor = TextEditingController(
      text: '${employee['bank_nomor'] ?? ''}',
    );
    _bankPemilik = TextEditingController(
      text: '${employee['bank_pemilik'] ?? ''}',
    );
  }

  @override
  void dispose() {
    _gaji.dispose();
    _barang.dispose();
    _jasa.dispose();
    _tanggal.dispose();
    _hari.dispose();
    _bankNama.dispose();
    _bankNomor.dispose();
    _bankPemilik.dispose();
    super.dispose();
  }

  void _save() {
    final gaji = tryParseRupiahToCents(_gaji.text);
    final nominal = _mode == 'NOMINAL';
    final barang = nominal
        ? tryParseRupiahToCents(_barang.text)
        : int.tryParse(_barang.text.trim());
    final jasa = nominal
        ? tryParseRupiahToCents(_jasa.text)
        : int.tryParse(_jasa.text.trim());
    final tanggal = int.tryParse(_tanggal.text.trim());
    final hari = int.tryParse(_hari.text.trim());
    if (gaji == null || barang == null || jasa == null) {
      setState(
        () => _error =
            'Isi gaji, komisi barang, dan komisi jasa dengan angka.',
      );
      return;
    }
    if (tanggal == null || hari == null) {
      setState(
        () => _error = 'Isi tanggal atau hari gaji dengan angka yang benar.',
      );
      return;
    }
    Navigator.pop(
      context,
      _CompensationInput(
        jenisImbalan: _jenis,
        gajiBulananCents: gaji,
        komisiMode: _mode,
        komisiBarangNilai: barang,
        komisiJasaNilai: jasa,
        payrollPeriod: _periode,
        payrollTanggal: tanggal,
        payrollHari: hari,
        bankNama: _bankNama.text,
        bankNomor: _bankNomor.text,
        bankPemilik: _bankPemilik.text,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final persen = _mode == 'PERSEN';
    return AlertDialog(
      title: Text('Kompensasi ${widget.employee['nama'] ?? ''}'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DropdownButtonFormField<String>(
              initialValue: _jenis,
              decoration: const InputDecoration(
                labelText: 'Jenis imbalan',
                helperText: 'Komisi dihitung dari penjualan, gaji dibayar tetap.',
              ),
              items: const [
                DropdownMenuItem(value: 'KOMISI', child: Text('Komisi')),
                DropdownMenuItem(value: 'GAJI', child: Text('Gaji bulanan')),
              ],
              onChanged: (value) => setState(() => _jenis = value ?? 'KOMISI'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _gaji,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Gaji bulanan',
                hintText: 'Contoh: 3000000',
                helperText: 'Isi 0 bila hanya memakai komisi.',
              ),
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              initialValue: _mode,
              decoration: const InputDecoration(
                labelText: 'Mode komisi',
                helperText: 'Persen dari penjualan atau nominal tetap per nota.',
              ),
              items: const [
                DropdownMenuItem(value: 'PERSEN', child: Text('Persen')),
                DropdownMenuItem(value: 'NOMINAL', child: Text('Nominal tetap')),
              ],
              onChanged: (value) => setState(() => _mode = value ?? 'PERSEN'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _barang,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: persen
                    ? 'Komisi barang (%)'
                    : 'Komisi barang per nota',
                hintText: persen ? 'Contoh: 5' : 'Contoh: 5000',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _jasa,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: persen ? 'Komisi jasa (%)' : 'Komisi jasa per nota',
                hintText: persen ? 'Contoh: 10' : 'Contoh: 10000',
              ),
            ),
            const SizedBox(height: 10),
            DropdownButtonFormField<String>(
              initialValue: _periode,
              decoration: const InputDecoration(
                labelText: 'Periode gaji',
                helperText: 'Seberapa sering gaji dibayarkan.',
              ),
              items: const [
                DropdownMenuItem(value: 'MINGGUAN', child: Text('Mingguan')),
                DropdownMenuItem(value: 'BULANAN', child: Text('Bulanan')),
              ],
              onChanged: (value) =>
                  setState(() => _periode = value ?? 'BULANAN'),
            ),
            const SizedBox(height: 10),
            if (_periode == 'BULANAN')
              TextField(
                controller: _tanggal,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Tanggal gaji (1-31)',
                  hintText: 'Contoh: 25',
                ),
              )
            else
              TextField(
                controller: _hari,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Hari gaji',
                  hintText: '1 = Senin, 7 = Minggu',
                ),
              ),
            const SizedBox(height: 10),
            TextField(
              controller: _bankNama,
              decoration: const InputDecoration(
                labelText: 'Bank',
                hintText: 'Contoh: BCA',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _bankNomor,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Nomor rekening',
                hintText: 'Contoh: 1234567890',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _bankPemilik,
              decoration: const InputDecoration(
                labelText: 'Pemilik rekening',
                hintText: 'Contoh: Budi Santoso',
              ),
            ),
            if (_error != null)
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  _error!,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.error,
                  ),
                ),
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
          onPressed: _save,
          child: const Text('Simpan kompensasi'),
        ),
      ],
    );
  }
}
