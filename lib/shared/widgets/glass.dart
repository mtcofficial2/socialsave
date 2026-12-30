import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter/material.dart';
import 'package:social_save/shared/widgets/liquid_glass.dart';
import 'package:social_save/shared/widgets/premium_glass.dart';

export 'package:social_save/shared/widgets/premium_glass.dart';

/// Wallpaper the glass surfaces frost over.
class GlassBackground extends StatelessWidget {
  const GlassBackground({super.key});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final size = MediaQuery.sizeOf(context);
    final wide = size.width >= 840;
    final reduced = GlassTokens.reduced(context);
    if (reduced) return ColoredBox(color: Theme.of(context).colorScheme.surface);
    GlassGrain.ensure();
    final horizon = (size.width * 204 / 352).clamp(0.0, size.height * (wide ? 0.55 : .42)).toDouble();
    return RepaintBoundary(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: dark ? const [Color(0xff0e2049), Color(0xff050b19)] : const [Color(0xffd9eaff), Color(0xfff7faff)],
          ),
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Positioned(
              top: -64,
              right: wide ? size.width * .04 : -160,
              child: Opacity(
                opacity: dark ? 0.68 : .22,
                // flutter_svg skips the exported Gaussian filter. Blur this static layer once.
                child: ImageFiltered(imageFilter:GlassTokens.blur(36),
                  child: SvgPicture.asset('assets/brand/glass_azure.svg', excludeFromSemantics: true)),
              ),
            ),
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              height: horizon,
              child: Opacity(
                opacity: dark ? 1 : .17,
                child: SvgPicture.asset('assets/brand/glass_horizon.svg', fit: BoxFit.fill, excludeFromSemantics: true),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Frosted panel. [blur] is for the tab bar and the main paste card.
/// Lists use the same rim and tint without a backdrop blur, so scrolling stays smooth.
class Glass extends StatelessWidget {
  const Glass({super.key, required this.child, this.borderRadius = 28, this.padding, this.blur = false});

  final Widget child;
  final double borderRadius;
  final EdgeInsetsGeometry? padding;
  final bool blur;

  @override
  Widget build(BuildContext context) {
    // 1.0.49: one premium glass for every panel. Lists keep blur off so
    // scrolling stays smooth; they get the same tint, rim and shadow.
    return PremiumGlass(radius: borderRadius, blur: blur, padding: padding, lifted: blur, child: child);
  }
}

/// Drop-in replacement for [Card] with the glass surface.
class GlassCard extends StatelessWidget {
  const GlassCard({
    super.key,
    this.child,
    this.clipBehavior = Clip.antiAlias,
    this.margin,
    this.blur = false,
    this.onTap,
  });

  final Widget? child;
  final Clip clipBehavior;
  final EdgeInsetsGeometry? margin;
  final bool blur;

  /// When set, the card squashes while held (GlassPress).
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    Widget glass = Glass(blur: blur, child: child ?? const SizedBox.shrink());
    if (onTap != null) glass = GlassPress(onTap: onTap!, child: glass);
    if (margin == null) return glass;
    return Padding(padding: margin!, child: glass);
  }
}
