import 'package:flutter/material.dart';

/// Overlay for widgets mounted in [MaterialApp.builder], beside the navigator.
///
/// Those widgets sit outside the navigator's [Overlay]. A [Tooltip] there
/// throws "No Overlay widget found", and the release error box expands over
/// the page. [Overlay.wrap] gives them an overlay. Empty areas do not take
/// hits, so the page underneath still receives taps.
class AppFloatingOverlay extends StatelessWidget {
  const AppFloatingOverlay({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Overlay.wrap(child: child);
}
