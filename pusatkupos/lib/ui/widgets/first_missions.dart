import 'package:flutter/material.dart';

import '../../data/app_database.dart';
import '../../state/app_state.dart';

/// Kunci pengaturan: kartu misi sudah ditutup pemilik.
const missionsHiddenSetting = 'app.missions_hidden';

class _Mission {
  const _Mission({
    required this.title,
    required this.hint,
    required this.icon,
    required this.screen,
    required this.done,
  });

  final String title;
  final String hint;
  final IconData icon;
  final int screen;
  final bool done;
}

/// Daftar misi pertama untuk pemilik baru. Setiap misi tercentang sendiri
/// saat pekerjaannya benar-benar dilakukan, jadi kartu ini sekaligus
/// panduan dan penanda kemajuan. Bisa ditutup kapan saja.
class FirstMissionsCard extends StatefulWidget {
  const FirstMissionsCard({super.key, required this.onNavigate});

  /// Membuka layar menurut indeks menu di [HomeShell].
  final ValueChanged<int> onNavigate;

  @override
  State<FirstMissionsCard> createState() => _FirstMissionsCardState();
}

class _FirstMissionsCardState extends State<FirstMissionsCard> {
  List<_Mission>? _missions;
  bool _hidden = true;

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

  Future<int> _count(String table) async {
    final rows = await AppDatabase.instance.db.rawQuery(
      'SELECT COUNT(*) AS total FROM $table',
    );
    return (rows.first['total'] as num?)?.toInt() ?? 0;
  }

  Future<void> _load() async {
    if (!AppState.instance.isOwner) {
      if (mounted) setState(() => _hidden = true);
      return;
    }
    try {
      final db = AppDatabase.instance;
      final hidden = await db.getSetting(missionsHiddenSetting) == '1';
      final backup = (await db.getSetting('backup.last_local_at') ?? '')
              .isNotEmpty ||
          (await db.getSetting('backup.last_manual_at') ?? '').isNotEmpty;
      final missions = [
        _Mission(
          title: 'Isi nama dan alamat toko',
          hint: 'Tampil di struk dan laporan.',
          icon: Icons.storefront_outlined,
          screen: 11,
          done: AppState.instance.storeName.trim() != 'PUSATKU POS',
        ),
        _Mission(
          title: 'Masukkan barang pertama ke stok',
          hint: 'Supaya kasir bisa menjual sparepart.',
          icon: Icons.inventory_2_outlined,
          screen: 4,
          done: await _count('stock_items') > 0,
        ),
        _Mission(
          title: 'Catat pelanggan pertama',
          hint: 'Nama dan nomor HP untuk nota dan pengingat.',
          icon: Icons.people_outline,
          screen: 3,
          done: await _count('customers') > 0,
        ),
        _Mission(
          title: 'Buat nota pertama di Kasir',
          hint: 'Stok berkurang dan pembayaran tercatat otomatis.',
          icon: Icons.point_of_sale_outlined,
          screen: 1,
          done: await _count('service_records') > 0,
        ),
        _Mission(
          title: 'Buat cadangan data',
          hint: 'Di Pengaturan, bagian Cadangan.',
          icon: Icons.backup_outlined,
          screen: 11,
          done: backup,
        ),
      ];
      if (!mounted) return;
      setState(() {
        _missions = missions;
        _hidden = hidden;
      });
    } catch (_) {
      // Kartu misi hanya bantuan; gagal memuat tidak boleh mengganggu
      // Ringkasan.
      if (mounted) setState(() => _hidden = true);
    }
  }

  Future<void> _hide() async {
    setState(() => _hidden = true);
    await AppDatabase.instance.setSetting(missionsHiddenSetting, '1');
  }

  @override
  Widget build(BuildContext context) {
    final missions = _missions;
    if (_hidden || missions == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final done = missions.where((mission) => mission.done).length;
    final allDone = done == missions.length;
    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      color: scheme.primaryContainer.withValues(alpha: 0.35),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  allDone ? Icons.emoji_events : Icons.flag_outlined,
                  color: allDone ? Colors.amber.shade700 : scheme.primary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    allDone ? 'Semua misi selesai!' : 'Misi pertama',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Text(
                  '$done/${missions.length}',
                  style: theme.textTheme.titleSmall?.copyWith(
                    color: scheme.primary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                IconButton(
                  tooltip: 'Tutup misi',
                  onPressed: _hide,
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: TweenAnimationBuilder<double>(
                  tween: Tween(end: done / missions.length),
                  duration: const Duration(milliseconds: 600),
                  curve: Curves.easeOutCubic,
                  builder: (context, value, _) => LinearProgressIndicator(
                    value: value,
                    minHeight: 8,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 6),
            if (allDone)
              Padding(
                padding: const EdgeInsets.fromLTRB(0, 6, 8, 0),
                child: Text(
                  'Toko Anda siap dipakai. Kartu ini boleh ditutup.',
                  style: theme.textTheme.bodyMedium,
                ),
              )
            else
              for (final mission in missions)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  leading: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 250),
                    child: mission.done
                        ? Icon(
                            Icons.check_circle,
                            key: const ValueKey('done'),
                            color: scheme.primary,
                          )
                        : Icon(
                            mission.icon,
                            key: const ValueKey('todo'),
                            color: scheme.onSurfaceVariant,
                          ),
                  ),
                  title: Text(
                    mission.title,
                    style: mission.done
                        ? TextStyle(
                            decoration: TextDecoration.lineThrough,
                            color: scheme.onSurfaceVariant,
                          )
                        : const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  subtitle: mission.done ? null : Text(mission.hint),
                  trailing: mission.done
                      ? null
                      : TextButton(
                          onPressed: () => widget.onNavigate(mission.screen),
                          child: const Text('Kerjakan'),
                        ),
                ),
          ],
        ),
      ),
    );
  }
}
