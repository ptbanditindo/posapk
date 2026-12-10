import 'package:flutter/material.dart';

import '../../data/bengkel_profiles.dart';

/// Hasil formulir unit pelanggan. [tipeKomponen] dan [keteranganKomponen]
/// disimpan di kolom `tipe_radiator` dan `label_radiator`.
class UnitInput {
  const UnitInput({
    required this.unitType,
    this.nopol,
    this.jenisMobil,
    this.tahunMobil,
    this.tipeKomponen,
    this.keteranganKomponen,
  });

  final String unitType;
  final String? nopol;
  final String? jenisMobil;
  final int? tahunMobil;
  final String? tipeKomponen;
  final String? keteranganKomponen;
}

/// Nilai dropdown untuk jenis unit yang diketik sendiri.
const _unitLainnya = '__lainnya__';

/// Formulir unit (kendaraan atau komponen) yang dipakai kasir dan layar
/// pelanggan. Pilihan jenis unit mengikuti jenis bengkel toko. Jenis yang
/// belum ada (mis. "Shockbreaker") dapat diketik lewat pilihan "Lainnya" dan
/// muncul kembali di [customTypes] pada unit berikutnya.
class UnitFormDialog extends StatefulWidget {
  const UnitFormDialog({
    super.key,
    this.spesialisasi = const [],
    this.customTypes = const [],
  });

  final List<String> spesialisasi;

  /// Jenis unit yang pernah diketik sendiri di toko ini.
  final List<String> customTypes;

  @override
  State<UnitFormDialog> createState() => _UnitFormDialogState();
}

class _UnitFormDialogState extends State<UnitFormDialog> {
  final _nopol = TextEditingController();
  final _jenis = TextEditingController();
  final _tahun = TextEditingController();
  final _komponen = TextEditingController();
  final _keterangan = TextEditingController();
  final _lainnya = TextEditingController();
  String _type = unitMobil;
  String? _error;

  @override
  void dispose() {
    _nopol.dispose();
    _jenis.dispose();
    _tahun.dispose();
    _komponen.dispose();
    _keterangan.dispose();
    _lainnya.dispose();
    super.dispose();
  }

  String? _text(TextEditingController controller) {
    final value = controller.text.trim();
    return value.isEmpty ? null : value;
  }

  @override
  Widget build(BuildContext context) {
    final lainnya = _type == _unitLainnya;
    final choices = unitTypeChoices(
      widget.spesialisasi,
      current: lainnya ? null : _type,
    );
    final known = {for (final choice in choices) choice.code};
    final custom = [
      for (final type in widget.customTypes)
        if (type.trim().isNotEmpty && !known.contains(type)) type,
    ];
    final info = lainnya
        ? const UnitTypeInfo(code: '', label: '')
        : unitTypeInfoOf(_type);
    final komponen = !info.kendaraan;
    return AlertDialog(
      title: const Text('Unit baru'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DropdownButtonFormField<String>(
              initialValue: _type,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Jenis unit',
                helperText:
                    'Kendaraan utuh atau komponen yang dibawa ke '
                    'bengkel.',
              ),
              items: [
                for (final choice in choices)
                  DropdownMenuItem(
                    value: choice.code,
                    child: Text(choice.label),
                  ),
                for (final type in custom)
                  DropdownMenuItem(value: type, child: Text(type)),
                const DropdownMenuItem(
                  value: _unitLainnya,
                  child: Text('Lainnya (tulis sendiri)...'),
                ),
              ],
              onChanged: (value) => setState(() {
                _type = value ?? unitMobil;
                _error = null;
              }),
            ),
            if (lainnya) ...[
              const SizedBox(height: 10),
              TextField(
                controller: _lainnya,
                autofocus: true,
                textCapitalization: TextCapitalization.sentences,
                decoration: InputDecoration(
                  labelText: 'Nama jenis unit/komponen',
                  hintText: 'Contoh: Shockbreaker',
                  helperText: 'Akan tersedia di pilihan untuk unit berikutnya.',
                  errorText: _error,
                ),
              ),
            ],
            const SizedBox(height: 10),
            TextField(
              controller: _nopol,
              decoration: InputDecoration(
                labelText: komponen
                    ? 'Nomor polisi (opsional)'
                    : 'Nomor polisi',
                hintText: 'Contoh: B 1234 XYZ',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _jenis,
              decoration: InputDecoration(
                labelText: komponen ? 'Kendaraan asal' : 'Jenis kendaraan',
                hintText: 'Contoh: Toyota Avanza',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _tahun,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Tahun',
                hintText: 'Contoh: 2020',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _komponen,
              decoration: InputDecoration(
                labelText: komponen
                    ? info.komponenLabel
                    : 'Komponen yang diservis (opsional)',
                hintText: info.komponenHint,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _keterangan,
              decoration: InputDecoration(
                labelText: 'Keterangan (opsional)',
                hintText: info.keteranganHint,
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
          onPressed: () {
            final type = lainnya ? _lainnya.text.trim() : _type;
            if (type.isEmpty) {
              setState(() => _error = 'Tulis nama jenis unit/komponen.');
              return;
            }
            Navigator.pop(
              context,
              UnitInput(
                unitType: type,
                nopol: _text(_nopol),
                jenisMobil: _text(_jenis),
                tahunMobil: int.tryParse(_tahun.text.trim()),
                tipeKomponen: _text(_komponen),
                keteranganKomponen: _text(_keterangan),
              ),
            );
          },
          child: const Text('Simpan unit'),
        ),
      ],
    );
  }
}
