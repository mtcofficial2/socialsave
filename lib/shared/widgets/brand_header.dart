import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter/material.dart';
import 'package:social_save/shared/widgets/app_logo.dart';
import 'package:social_save/shared/widgets/liquid_glass.dart';
import 'package:social_save/shared/widgets/premium_glass.dart';
import 'package:social_save/core/theme/app_tokens.dart';

class BrandHeader extends StatelessWidget {
  const BrandHeader({super.key, this.showBack = false, this.title, this.onBack});

  final bool showBack;
  final String? title;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 4, 0, 8),
      child: Row(
        children: [
          if (showBack)
            IconButton(
              tooltip: 'Back',
              onPressed: onBack ?? () => Navigator.maybePop(context),
              icon: const Icon(Icons.arrow_back_rounded),
            ),
          if (title != null)
            Expanded(
              child: Text(
                title!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(
                  context,
                ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.3),
              ),
            )
          else
            const AppLogo(size: 32, showWordmark: true),
        ],
      ),
    );
  }
}

/// Frosted, detached surface: blur, low-opacity fill, hairline border and a
/// soft shadow, so what is behind it shows through.
class FloatingGlass extends StatelessWidget {
  const FloatingGlass({super.key, required this.radius, required this.child, this.bare = false, this.ghost = false});

  final double radius;
  final bool bare;

  /// Nav-bar style: a light frost, a translucent fill, a hairline border and a
  /// soft shadow. The blur stays small so scrolling under the bar stays smooth.
  final bool ghost;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // 1.0.49: all three looks use the shared premium glass. The nav bar and
    // the download pill share one backdrop pass under the shell's BackdropGroup.
    final content = Material(type: MaterialType.transparency, child: child);
    if (ghost) {
      return PremiumGlass(radius: radius, level: GlassLevel.thin, grouped: true, child: content);
    }
    if (bare) {
      return PremiumGlass(radius: radius, level: GlassLevel.thin, grouped: true, lifted: false, child: content);
    }
    return PremiumGlass(radius: radius, child: content);
  }
}

class StitchNavBar extends StatelessWidget {
  const StitchNavBar({
    super.key,
    required this.index,
    required this.onSelect,
    this.downloadBadge = 0,
    this.moreBadge = 0,
  });

  final int index;
  final ValueChanged<int> onSelect;
  final int downloadBadge;

  /// Unread chats, shown on the More tab.
  final int moreBadge;

  /// 1.0.47: fill of the active-tab oval (Telegram style): a soft, slightly
  /// lighter translucent stadium, tinted with the accent.
  static Color ovalColor(ColorScheme scheme) {
    final dark = scheme.brightness == Brightness.dark;
    return Color.alphaBlend(
      scheme.primary.withValues(alpha: dark ? 0.08 : 0.13),
      dark ? Colors.white.withValues(alpha: 0.10) : scheme.onSurface.withValues(alpha: 0.03),
    );
  }

  static const _tabs = <(IconData, IconData, String)>[
    (Icons.home_outlined, Icons.home_rounded, 'Home'),
    (Icons.video_library_outlined, Icons.video_library_rounded, 'Library'),
    (Icons.download_outlined, Icons.download_rounded, 'Downloads'),
    (Icons.tune_outlined, Icons.tune_rounded, 'Settings'),
    (Icons.grid_view_outlined, Icons.grid_view_rounded, 'More'),
  ];

  @override
  Widget build(BuildContext context) {
    // 1.0.45: a detached pill, 16 px in from the sides and a little above the
    // system inset, instead of reaching down into the gesture area.
    final inset = MediaQuery.paddingOf(context).bottom;
    final scheme = Theme.of(context).colorScheme;
    final size = MediaQuery.sizeOf(context);
    final glass = !GlassTokens.reduced(context);
    if (glass || size.width < 410 || size.height <= 350 || MediaQuery.textScalerOf(context).scale(12) > 14) {
      final small = size.width < 264;
      Widget tab(int i) {
        final selected = i == index;
        final count = i == 2
            ? downloadBadge
            : i == 4
            ? moreBadge
            : 0;
        return Semantics(
          selected: selected,
          child: IconButton(
            tooltip: _tabs[i].$3,
            onPressed: () => onSelect(i),
            style: IconButton.styleFrom(
              minimumSize: const Size.square(48),
              backgroundColor: selected ? (glass ? const Color(0xff0752ea) : scheme.primaryContainer) : null,
              foregroundColor: selected ? scheme.onPrimaryContainer : scheme.onSurfaceVariant,
            ),
            icon: Badge(
              isLabelVisible: count > 0,
              child: glass
                  ? SvgPicture.asset(
                      'assets/brand/glass_${_tabs[i].$3.toLowerCase()}.svg',
                      excludeFromSemantics: true,
                      colorFilter: ColorFilter.mode(selected ? Colors.white : scheme.onSurface, BlendMode.srcIn),
                    )
                  : Icon(selected ? _tabs[i].$2 : _tabs[i].$1),
            ),
          ),
        );
      }

      final bar = Material(
        color: glass ? Colors.transparent : scheme.surface,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            if (!small)
              for (var i = 0; i < _tabs.length; i++) tab(i)
            else ...[
              if (size.width >= 158) tab(0),
              tab(2),
              PopupMenuButton<int>(
                tooltip: 'All sections',
                icon: Badge(isLabelVisible: moreBadge > 0, child: const Icon(Icons.menu_rounded)),
                onSelected: onSelect,
                itemBuilder: (_) => [
                  for (var i = 0; i < _tabs.length; i++) PopupMenuItem(value: i, child: Text(_tabs[i].$3)),
                ],
              ),
            ],
          ],
        ),
      );
      final compact = small || size.height <= 350;
      return SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(small ? 0 : 10, 0, small ? 0 : 10, compact ? 0 : 12),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 500),
            child: PremiumGlass(
              radius: 32,
              blur: glass,
              padding: EdgeInsets.symmetric(vertical: compact ? 0 : 6),
              child: bar,
            ),
          ),
        ),
      );
    }
    // The pill has a fixed height, so its labels stop growing at 1.3x while
    // the rest of the app follows the system text size.
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: Padding(
        // 1.0.49: floating pill, 64 px tall, at least 20 px above the bottom edge.
        padding: EdgeInsets.fromLTRB(AppSpacing.lg, 0, AppSpacing.lg, inset > 10 ? inset + 10 : 20),
        child: FloatingGlass(
          radius: 999,
          ghost: true,
          child: MediaQuery.removePadding(
            context: context,
            removeBottom: true,
            child: SizedBox(
              height: 64,
              child: LayoutBuilder(
                builder: (context, box) {
                  final w = box.maxWidth / _tabs.length;
                  return Stack(
                    children: [
                      // Liquid-glass lens behind the active tab's icon and label.
                      // Off: the same travel, with the flat oval fill.
                      LiquidSlider(
                        index: index.clamp(0, _tabs.length - 1).toInt(),
                        count: _tabs.length,
                        slotWidth: w,
                        dark: scheme.brightness == Brightness.dark,
                        glass: LiquidGlassScope.of(context),
                        flatColor: ovalColor(scheme),
                        navKey: true,
                      ),
                      Row(
                        children: [
                          for (var i = 0; i < _tabs.length; i++)
                            _item(
                              context,
                              i,
                              _tabs[i].$1,
                              _tabs[i].$2,
                              _tabs[i].$3,
                              badge: i == 2 ? downloadBadge : (i == 4 ? moreBadge : 0),
                              badgeNoun: i == 4 ? 'unread' : 'active',
                            ),
                        ],
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _item(
    BuildContext context,
    int i,
    IconData icon,
    IconData selectedIcon,
    String label, {
    int badge = 0,
    String badgeNoun = 'active',
  }) {
    final selected = index == i;
    final scheme = Theme.of(context).colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    // Dark: soft tinted white for the active tab, white 0.6 for the rest.
    final color = selected
        ? (dark ? Color.lerp(scheme.primary, Colors.white, 0.25)! : scheme.primary)
        : (dark ? Colors.white.withValues(alpha: 0.60) : scheme.onSurface.withValues(alpha: 0.86));
    return Expanded(
      child: Semantics(
        button: true,
        selected: selected,
        label: badge > 0 ? '$label, $badge $badgeNoun' : label,
        child: Padding(
          padding: const EdgeInsets.all(5),
          child: Material(
            type: MaterialType.transparency,
            shape: const StadiumBorder(),
            child: InkWell(
              onTap: () => onSelect(i),
              customBorder: const StadiumBorder(),
              // Stadium-shaped feedback only: no square highlight flash.
              highlightColor: Colors.transparent,
              hoverColor: scheme.onSurface.withValues(alpha: 0.04),
              splashColor: scheme.primary.withValues(alpha: 0.10),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  AnimatedScale(
                    scale: selected ? 1.06 : 1.0,
                    duration: AppDurations.normal + const Duration(milliseconds: 60),
                    curve: Curves.easeOutBack,
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: [
                        AnimatedSwitcher(
                          duration: AppDurations.normal,
                          child: Icon(selected ? selectedIcon : icon, key: ValueKey(selected), color: color, size: 24),
                        ),
                        if (badge > 0)
                          Positioned(
                            top: -6,
                            right: -10,
                            child: Container(
                              constraints: const BoxConstraints(minWidth: 18, minHeight: 18),
                              padding: const EdgeInsets.symmetric(horizontal: 4),
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: scheme.primary,
                                borderRadius: AppRadii.pillAll,
                                border: Border.all(color: scheme.surface, width: 2),
                              ),
                              child: Text(
                                badge > 9 ? '9+' : '$badge',
                                style: context.tokens.badge.copyWith(fontSize: 10, fontWeight: FontWeight.w800),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 3),
                  AnimatedDefaultTextStyle(
                    duration: AppDurations.normal,
                    style: context.tokens.caption.copyWith(
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                      color: color,
                      height: 1.1,
                    ),
                    child: FittedBox(fit: BoxFit.scaleDown, child: Text(label, maxLines: 1, softWrap: false)),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
