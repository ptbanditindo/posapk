import 'package:flutter/material.dart';

/// Kunci pengaturan: tur pertama sudah selesai atau dilewati.
const tourDoneSetting = 'app.tour_done';

/// Dinaikkan dari Pengaturan ("Ulangi panduan") agar layar utama
/// menampilkan tur lagi tanpa memulai ulang aplikasi.
final tourRequest = ValueNotifier<int>(0);

/// Satu langkah tur: menyorot widget [target] (bila ada) lalu menjelaskan
/// gunanya. Tanpa target, kartu tampil di tengah layar.
class TourStep {
  const TourStep({
    required this.title,
    required this.body,
    this.target,
    this.icon = Icons.lightbulb_outline,
  });

  final String title;
  final String body;
  final GlobalKey? target;
  final IconData icon;
}

/// Tur sorot di atas layar yang sedang tampil. Mengembalikan `true` bila
/// diselesaikan sampai akhir, `false` bila dilewati.
Future<bool> showGuidedTour(
  BuildContext context, {
  required List<TourStep> steps,
}) async {
  if (steps.isEmpty) return true;
  final result = await showGeneralDialog<bool>(
    context: context,
    barrierDismissible: false,
    barrierColor: Colors.transparent,
    transitionDuration: const Duration(milliseconds: 180),
    pageBuilder: (context, _, _) => _GuidedTour(steps: steps),
    transitionBuilder: (context, animation, _, child) =>
        FadeTransition(opacity: animation, child: child),
  );
  return result ?? false;
}

class _GuidedTour extends StatefulWidget {
  const _GuidedTour({required this.steps});

  final List<TourStep> steps;

  @override
  State<_GuidedTour> createState() => _GuidedTourState();
}

class _GuidedTourState extends State<_GuidedTour> {
  int _index = 0;

  TourStep get _step => widget.steps[_index];
  bool get _last => _index == widget.steps.length - 1;

  Rect? _targetRect() {
    final box =
        _step.target?.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || !box.attached) return null;
    final origin = box.localToGlobal(Offset.zero);
    return (origin & box.size).inflate(8);
  }

  void _next() {
    if (_last) {
      Navigator.of(context).pop(true);
      return;
    }
    setState(() => _index++);
  }

  void _back() {
    if (_index > 0) setState(() => _index--);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final size = MediaQuery.sizeOf(context);
    final hole = _targetRect();
    // Kartu diletakkan di sisi layar yang tidak tertutup sorotan.
    final cardAtTop = hole != null && hole.center.dy > size.height / 2;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) Navigator.of(context).pop(false);
      },
      child: Material(
        type: MaterialType.transparency,
        child: Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _next,
                // Langkah tanpa target hanya meredupkan layar; animasi
                // geser sorotan hanya antar target yang ada.
                child: hole == null
                    ? CustomPaint(
                        painter: _SpotlightPainter(
                          hole: null,
                          color: Colors.black.withValues(alpha: 0.72),
                          ring: theme.colorScheme.primary,
                        ),
                      )
                    : TweenAnimationBuilder<Rect?>(
                        tween: RectTween(end: hole),
                        duration: const Duration(milliseconds: 260),
                        curve: Curves.easeOutCubic,
                        builder: (context, rect, _) => CustomPaint(
                          painter: _SpotlightPainter(
                            hole: rect,
                            color: Colors.black.withValues(alpha: 0.72),
                            ring: theme.colorScheme.primary,
                          ),
                        ),
                      ),
              ),
            ),
            Align(
              alignment:
                  cardAtTop ? Alignment.topCenter : Alignment.bottomCenter,
              child: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 460),
                    child: _StepCard(
                      step: _step,
                      index: _index,
                      total: widget.steps.length,
                      last: _last,
                      onNext: _next,
                      onBack: _index > 0 ? _back : null,
                      onSkip: () => Navigator.of(context).pop(false),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StepCard extends StatelessWidget {
  const _StepCard({
    required this.step,
    required this.index,
    required this.total,
    required this.last,
    required this.onNext,
    required this.onBack,
    required this.onSkip,
  });

  final TourStep step;
  final int index;
  final int total;
  final bool last;
  final VoidCallback onNext;
  final VoidCallback? onBack;
  final VoidCallback onSkip;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      elevation: 8,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 14, 12, 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  'Langkah ${index + 1} dari $total',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: scheme.primary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Spacer(),
                if (!last)
                  TextButton(
                    onPressed: onSkip,
                    child: const Text('Lewati panduan'),
                  ),
              ],
            ),
            const SizedBox(height: 4),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CircleAvatar(
                  radius: 20,
                  backgroundColor: scheme.primaryContainer,
                  child: Icon(step.icon, color: scheme.onPrimaryContainer),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        step.title,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(step.body, style: theme.textTheme.bodyMedium),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: (index + 1) / total,
                minHeight: 6,
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                if (onBack != null)
                  TextButton(onPressed: onBack, child: const Text('Kembali')),
                const Spacer(),
                FilledButton(
                  onPressed: onNext,
                  child: Text(last ? 'Mulai pakai' : 'Lanjut'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _SpotlightPainter extends CustomPainter {
  _SpotlightPainter({
    required this.hole,
    required this.color,
    required this.ring,
  });

  final Rect? hole;
  final Color color;
  final Color ring;

  @override
  void paint(Canvas canvas, Size size) {
    final screen = Path()..addRect(Offset.zero & size);
    final rect = hole;
    if (rect == null) {
      canvas.drawPath(screen, Paint()..color = color);
      return;
    }
    final rounded = RRect.fromRectAndRadius(rect, const Radius.circular(14));
    final cut = Path.combine(
      PathOperation.difference,
      screen,
      Path()..addRRect(rounded),
    );
    canvas.drawPath(cut, Paint()..color = color);
    canvas.drawRRect(
      rounded,
      Paint()
        ..color = ring
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3,
    );
  }

  @override
  bool shouldRepaint(_SpotlightPainter oldDelegate) =>
      oldDelegate.hole != hole || oldDelegate.color != color;
}
