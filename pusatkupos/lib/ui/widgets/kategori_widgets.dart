import 'package:flutter/material.dart';

import '../../data/bengkel_profiles.dart';

/// Nilai filter "Semua kategori". Kategori kosong (umum) memakai string ''.
const kategoriSemua = '*';

String _key(String? kategori) => (kategori ?? '').trim();

/// Apakah [kategori] lolos [filter] ([kategoriSemua] meloloskan semua).
bool kategoriMatches(String? kategori, String filter) =>
    filter == kategoriSemua || _key(kategori) == filter;

/// Daftar kategori yang muncul di [values], urut sesuai katalog jenis
/// bengkel, kategori umum di akhir.
List<String> kategoriPresent(Iterable<String?> values) {
  final present = {for (final value in values) _key(value)};
  return [
    for (final profile in bengkelProfiles)
      if (present.contains(profile.code)) profile.code,
    for (final value in present)
      if (value.isNotEmpty && bengkelProfileOf(value) == null) value,
    if (present.contains('')) '',
  ];
}

/// Baris chip penyaring kategori. Tidak tampil bila hanya ada satu
/// kategori, karena menyaring tidak berguna.
class KategoriFilterChips extends StatelessWidget {
  const KategoriFilterChips({
    super.key,
    required this.values,
    required this.selected,
    required this.onSelected,
    this.padding = const EdgeInsets.fromLTRB(16, 0, 16, 8),
  });

  final Iterable<String?> values;
  final String selected;
  final ValueChanged<String> onSelected;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final options = kategoriPresent(values);
    if (options.length < 2) return const SizedBox.shrink();
    return Padding(
      padding: padding,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            ChoiceChip(
              label: const Text('Semua'),
              selected: selected == kategoriSemua,
              onSelected: (_) => onSelected(kategoriSemua),
            ),
            for (final option in options) ...[
              const SizedBox(width: 8),
              ChoiceChip(
                label: Text(kategoriLabel(option)),
                selected: selected == option,
                onSelected: (_) => onSelected(option),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Pilihan kategori untuk formulir jasa/barang. Nilai null berarti umum.
class KategoriDropdown extends StatelessWidget {
  const KategoriDropdown({
    super.key,
    required this.value,
    required this.spesialisasi,
    required this.onChanged,
    this.helperText = 'Mengelompokkan daftar sesuai jenis bengkel.',
  });

  final String? value;
  final List<String> spesialisasi;
  final ValueChanged<String?> onChanged;
  final String helperText;

  @override
  Widget build(BuildContext context) {
    final current = _key(value);
    final codes = <String>[
      for (final profile in activeBengkelProfiles(spesialisasi)) profile.code,
    ];
    if (current.isNotEmpty && !codes.contains(current)) codes.add(current);
    return DropdownButtonFormField<String>(
      initialValue: current,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: 'Kategori',
        helperText: helperText,
      ),
      items: [
        const DropdownMenuItem(value: '', child: Text('Umum')),
        for (final code in codes)
          DropdownMenuItem(
            value: code,
            child: Text(kategoriLabel(code), overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: (selected) {
        final clean = _key(selected);
        onChanged(clean.isEmpty ? null : clean);
      },
    );
  }
}
