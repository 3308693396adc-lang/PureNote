import 'package:flutter/material.dart';

import '../vault/vault_repository.dart';
import 'visual_identity_picker.dart';

// Match the existing shelf convention: the same path has the same cover on
// every device, independently of local database IDs and manual reordering.
int _coverSeed(NotebookInfo book) =>
    book.name.codeUnits.fold(0, (a, b) => (a * 31 + b) & 0x7fffffff);

Color desktopBookColor(NotebookInfo book) {
  final color = book.appearance.color;
  if (color != null) return Color(color);
  const bindings = [
    Color(0xff5979aa),
    Color(0xffad606d),
    Color(0xff43867e),
    Color(0xff8271af),
    Color(0xffb77947),
    Color(0xff637e52),
  ];
  return bindings[_coverSeed(book) % bindings.length];
}

/// A small cloth binding in list view and a full cover in shelf view.
/// Wrapped in a [RepaintBoundary] so row hovers and scrolling never re-rasterize
/// the layered cover artwork.
class DesktopBookCover extends StatelessWidget {
  const DesktopBookCover({
    super.key,
    required this.book,
    required this.repo,
    this.title,
  });

  final NotebookInfo book;
  final VaultRepository repo;
  final String? title;

  @override
  Widget build(BuildContext context) {
    final color = desktopBookColor(book);
    final small = title == null;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final custom =
        book.appearance.cover != null || book.appearance.icon != null;
    final ink = Color.lerp(
      color,
      dark ? Colors.white : const Color(0xff111421),
      dark ? .78 : .62,
    )!;
    final radius = BorderRadius.horizontal(
      left: Radius.circular(small ? 6 : 11),
      right: Radius.circular(small ? 9 : 18),
    );
    return RepaintBoundary(
      child: Container(
        width: small ? 36 : null,
        height: small ? 46 : null,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          borderRadius: radius,
          color: Color.lerp(
            color,
            dark ? const Color(0xff1a1b21) : Colors.white,
            dark ? .67 : .76,
          ),
          boxShadow: [
            BoxShadow(
              color: color.withValues(alpha: dark ? .24 : .16),
              blurRadius: small ? 6 : 16,
              spreadRadius: small ? -1 : -2,
              offset: Offset(0, small ? 2 : 6),
            ),
          ],
        ),
        child: CustomPaint(
          painter: _CoverArt(color, dark, small, _coverSeed(book) % 4),
          child: Padding(
            padding: small
                ? EdgeInsets.zero
                : const EdgeInsets.fromLTRB(21, 22, 16, 8),
            child: Column(
              crossAxisAlignment: small
                  ? CrossAxisAlignment.center
                  : CrossAxisAlignment.start,
              mainAxisAlignment: small
                  ? MainAxisAlignment.center
                  : MainAxisAlignment.start,
              children: [
                if (custom)
                  IdentityAvatar(
                    identity: book.appearance,
                    notebook: book.name,
                    repo: repo,
                    fallback: Icons.book_outlined,
                    size: small ? 28 : 36,
                  ),
                if (title case final text?) ...[
                  if (custom) const SizedBox(height: 8),
                  Flexible(
                    child: Text(
                      text,
                      maxLines: custom ? 1 : 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: ink,
                        fontSize: 18,
                        height: 1.36,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CoverArt extends CustomPainter {
  const _CoverArt(this.color, this.dark, this.small, this.variant);
  final Color color;
  final bool dark;
  final bool small;
  final int variant;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final paint = Paint()..color = const Color(0xcffff7de);
    final sun = Offset(variant.isEven ? .72 * w : .32 * w, .50 * h);
    canvas.drawCircle(sun, .085 * w, paint);
    for (var layer = 0; layer < 3; layer++) {
      final level = (.59 + layer * .124) * h;
      final rise = (layer.isEven == variant.isEven ? 1 : -1) * .09 * h;
      final ridge = Path()..moveTo(0, level + rise);
      if (variant == 1 || variant == 2) {
        ridge
          ..lineTo(.24 * w, level - .64 * rise)
          ..lineTo(.45 * w, level + .25 * rise)
          ..lineTo(.78 * w, level - rise)
          ..lineTo(w, level - .10 * rise);
      } else {
        ridge.cubicTo(
          .36 * w,
          level - rise * 2,
          .70 * w,
          level + rise,
          w,
          level - rise,
        );
      }
      ridge
        ..lineTo(w, h)
        ..lineTo(0, h)
        ..close();
      final tone = Color.lerp(
        color,
        dark ? Colors.black : Colors.white,
        dark ? .18 * layer : .44 - .22 * layer,
      )!;
      paint.shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [tone, Color.lerp(tone, Colors.black, .16)!],
      ).createShader(Rect.fromLTRB(0, level - .09 * h, w, h));
      canvas.drawPath(ridge, paint);
    }
    final binding = Rect.fromLTWH(0, 0, small ? 6 : 13, h);
    paint.shader = const LinearGradient(
      colors: [
        Color(0x44000000),
        Color(0x22ffffff),
        Color(0x33000000),
        Color(0x44ffffff),
        Color(0x00ffffff),
      ],
      stops: [0, .24, .65, .76, 1],
    ).createShader(binding);
    canvas.drawRect(binding, paint);
    paint.shader = null;
    paint.color = const Color(0xbafffff7);
    canvas.drawLine(
      Offset(3, h - 2),
      Offset(w, h - 2),
      paint..strokeWidth = small ? 1 : 1.5,
    );
  }

  @override
  bool shouldRepaint(_CoverArt oldDelegate) =>
      variant != oldDelegate.variant ||
      color != oldDelegate.color ||
      dark != oldDelegate.dark ||
      small != oldDelegate.small;
}
