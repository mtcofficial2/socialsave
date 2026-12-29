import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:social_save/core/di/providers.dart';
import 'package:social_save/core/errors/error_messages.dart';
import 'package:social_save/shared/widgets/on_device_download_actions.dart';
import 'package:social_save/core/errors/exceptions.dart';
import 'package:social_save/core/notifications/notification_service.dart';
import 'package:social_save/core/platform/plat.dart';
import 'package:social_save/core/utils/set_link.dart';
import 'package:social_save/core/utils/video_links.dart';
import 'package:social_save/features/home/presentation/providers/save_queue.dart';
import 'package:social_save/features/downloads/domain/entities/download_record.dart';
import 'package:social_save/features/library/library_catalog.dart';
import 'package:social_save/features/downloader/presentation/providers/download_manager.dart';
import 'package:social_save/features/player/open_player.dart';
import 'package:social_save/features/settings/presentation/providers/settings_controller.dart';
import 'package:social_save/features/home/presentation/widgets/quality_pick.dart';
import 'package:social_save/shared/models/media_format.dart';
import 'package:social_save/shared/models/media_info.dart';
import 'package:social_save/shared/routing/app_router.dart';
import 'package:window_manager/window_manager.dart';
import 'package:social_save/core/diagnostics/quiet_log.dart';

export 'package:social_save/core/utils/video_links.dart' show videoLinkIn, videoLinksIn, linksToSaveTogether;

const _lastKey = 'linkoffer.last';

/// Links the background overlay already handed to the download pipeline, so the
/// resume check does not offer them a second time.
final Set<String> bgHandledLinks = <String>{};
DateTime bgActiveAt = DateTime.fromMillisecondsSinceEpoch(0);

String _clock(int s) {
  final h = s ~/ 3600, m = (s % 3600) ~/ 60, x = s % 60;
  final ss = x.toString().padLeft(2, '0');
  if (h > 0) return '$h:${m.toString().padLeft(2, '0')}:$ss';
  return '$m:$ss';
}

/// Shows the quiet "Download this video?" sheet (phone) or dialog (desktop).
/// It analyses [url] first. [auto] keeps failures silent.
/// A public set opens the set screen instead of a one-video sheet.
Future<void> offerLink(String url, {bool auto = false}) async {
  if (isPublicSet(url)) {
    appRouter.push('/playlist', extra: url);
    return;
  }
  final ctx = appRouter.routerDelegate.navigatorKey.currentContext;
  if (ctx == null || !ctx.mounted) return;
  final wide = MediaQuery.sizeOf(ctx).width >= 700;
  final sheet = _OfferSheet(url: url, auto: auto);
  if (wide) {
    await showDialog<void>(
      context: ctx,
      builder: (_) => Dialog(
        backgroundColor: Theme.of(ctx).colorScheme.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
        child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 440), child: sheet),
      ),
    );
  } else {
    await showModalBottomSheet<void>(
      context: ctx,
      isScrollControlled: true,
      showDragHandle: false,
      backgroundColor: Theme.of(ctx).colorScheme.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(32))),
      builder: (_) => sheet,
    );
  }
}

class _OfferSheet extends ConsumerStatefulWidget {
  const _OfferSheet({required this.url, required this.auto});

  final String url;
  final bool auto;

  @override
  ConsumerState<_OfferSheet> createState() => _OfferSheetState();
}

class _OfferSheetState extends ConsumerState<_OfferSheet> {
  MediaInfo? _media;
  MediaFormat? _fmt;
  String? _error;
  bool _starting = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final m = await ref.read(mediaRepositoryProvider).analyze(widget.url);
      if (!mounted) return;
      setState(() {
        _media = m;
        _fmt = m.defaultFormat;
      });
    } on AppException catch (e) {
      _fail(e.message);
    } catch (_) {
      _fail('Could not read this link.');
    }
  }

  void _fail(String message) {
    if (!mounted) return;
    if (widget.auto) {
      Navigator.of(context).pop();
      return;
    }
    setState(() => _error = message);
  }

  Future<void> _later() async {
    final media = _media;
    if (media == null || _starting) return;
    HapticFeedback.lightImpact();
    await ref.read(libraryCatalogProvider.notifier).addLater(WatchLaterItem(
          url: media.sourceUrl,
          title: media.title,
          platform: media.platform.id,
          author: media.author,
        ));
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    Navigator.of(context).pop();
    messenger?.showSnackBar(const SnackBar(content: Text('Saved for later. Nothing was downloaded.')));
  }

  Future<void> _download() async {
    final media = _media;
    final format = _fmt ?? media?.defaultFormat;
    if (media == null || format == null || _starting) return;
    HapticFeedback.lightImpact();
    setState(() => _starting = true);
    try {
      final task = await ref.read(downloadManagerProvider.notifier).enqueue(media: media, format: format);
      if (!mounted) return;
      final messenger = ScaffoldMessenger.maybeOf(context);
      Navigator.of(context).pop();
      messenger?.showSnackBar(SnackBar(
        content: const Text('Downloading'),
        action: SnackBarAction(label: 'View', onPressed: () => appRouter.push('/progress/${task.id}')),
      ));
    } on AppException catch (e) {
      if (!mounted) return;
      if (await showAlreadySaved(context, e)) {
        if (mounted) Navigator.of(context).pop();
        return;
      }
      if (mounted) {
        setState(() {
          _starting = false;
          _error = e.message;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _starting = false;
          _error = 'Could not start the download.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final muted = scheme.onSurface.withValues(alpha: 0.55);
    final media = _media;
    final canDownload = media != null && media.canDownload && media.defaultFormat != null;
    Widget body;
    if (media == null && _error == null) {
      body = SizedBox(
        height: 120,
        child: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2)),
            const SizedBox(height: 14),
            Text('Checking link', style: TextStyle(color: muted, fontSize: 13)),
          ]),
        ),
      );
    } else if (media == null) {
      body = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            ErrorMessages.isOnDeviceDownloadRefusal(_error!)
                ? ErrorMessages.displayOnDeviceRefusal(_error!)
                : _error!,
            textAlign: TextAlign.center,
            style: TextStyle(color: muted),
          ),
          OnDeviceDownloadActions(message: _error!),
          const SizedBox(height: 8),
          TextButton(
            onPressed: () {
              final target = widget.url;
              Navigator.of(context).pop();
              appRouter.push('/browse', extra: target);
            },
            child: const Text('Open in Browse'),
          ),
        ],
      );
    } else {
      final dur = media.durationSeconds;
      final meta = [
        media.platform.displayName,
        if (dur != null && dur > 0) _clock(dur),
        if ((_fmt ?? media.defaultFormat) != null) (_fmt ?? media.defaultFormat)!.displayQuality,
      ].join('  ·  ');
      body = Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (media.thumbnailUrl != null && media.thumbnailUrl!.isNotEmpty)
          ClipRRect(
            borderRadius: BorderRadius.circular(20),
            child: AspectRatio(
              aspectRatio: 16 / 9,
              child: Image.network(
                media.thumbnailUrl!,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) => ColoredBox(color: scheme.surfaceContainerHigh),
              ),
            ),
          ),
        const SizedBox(height: 16),
        Text(
          media.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600, height: 1.3),
        ),
        const SizedBox(height: 4),
        Text(meta, style: TextStyle(fontSize: 13, color: muted)),
        if (canDownload && qualityChoices(media).length > 1) ...[
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final f in qualityChoices(media))
                ChoiceChip(
                  key: ValueKey('quality-${f.displayQuality}'),
                  label: Text(f.displayQuality),
                  selected: (_fmt ?? media.defaultFormat) == f,
                  onSelected: _starting ? null : (_) => setState(() => _fmt = f),
                ),
            ],
          ),
        ],
        if (!canDownload && media.downloadRestrictedReason != null) ...[
          const SizedBox(height: 8),
          Text(media.downloadRestrictedReason!, style: TextStyle(fontSize: 12.5, color: muted)),
        ],
        if (_error != null) ...[
          const SizedBox(height: 8),
          Text(
            ErrorMessages.isOnDeviceDownloadRefusal(_error!)
                ? ErrorMessages.displayOnDeviceRefusal(_error!)
                : _error!,
            style: TextStyle(fontSize: 12.5, color: scheme.error),
          ),
          OnDeviceDownloadActions(message: _error!),
        ],
      ]);
    }
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 24, 24, 20),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(
            'Download this video?',
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.w400, color: scheme.onSurface),
          ),
          const SizedBox(height: 16),
          body,
          const SizedBox(height: 22),
          Row(children: [
            Expanded(
              child: TextButton(
                onPressed: _starting ? null : () => Navigator.of(context).pop(),
                style: TextButton.styleFrom(minimumSize: const Size.fromHeight(52), shape: const StadiumBorder()),
                child: const Text('Not now'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton(
                onPressed: canDownload && !_starting ? _download : null,
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52), shape: const StadiumBorder()),
                child: _starting
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Text('Download'),
              ),
            ),
          ]),
          if (canDownload)
            TextButton(
              onPressed: _starting ? null : _later,
              child: const Text('Watch later'),
            ),
        ]),
      ),
    );
  }
}

/// True when [error] means the post is already in the library.
/// Offers to open that file.
Future<bool> showAlreadySaved(BuildContext context, Object error) async {
  if (error is! AppException || error.message != ErrorMessages.alreadySaved) return false;
  final record = error.cause;
  if (record is! DownloadRecord || !context.mounted) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      const SnackBar(content: Text(ErrorMessages.alreadySaved)),
    );
    return true;
  }
  final open = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Already saved'),
      content: Text('${record.title} is already in your library. The existing file was kept.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Close')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Open')),
      ],
    ),
  );
  if (open == true && context.mounted) await openInAppPlayer(context, record);
  return true;
}

/// Watches the clipboard for a copied video link: when the app opens or
/// resumes, and on Windows every couple of seconds while running (also from
/// the tray, where it raises a toast with Download / Dismiss instead).
class LinkOfferWatcher extends ConsumerStatefulWidget {
  const LinkOfferWatcher({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<LinkOfferWatcher> createState() => _LinkOfferWatcherState();
}

class _LinkOfferWatcherState extends ConsumerState<LinkOfferWatcher> with WidgetsBindingObserver {
  Timer? _timer;
  String? _seen;
  bool _busy = false;
  bool _open = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    NotificationService.onResponse = _onToast;
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_check()));
    if (Plat.isWindows) {
      _timer = Timer.periodic(const Duration(seconds: 2), (_) => unawaited(_check()));
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    if (NotificationService.onResponse == _onToast) NotificationService.onResponse = null;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_check());
  }

  Future<bool> _windowActive() async {
    if (!Plat.isWindows) return true;
    try {
      return await windowManager.isVisible() &&
          !await windowManager.isMinimized() &&
          await windowManager.isFocused();
    } catch (_) {
      return true;
    }
  }

  Future<void> _check() async {
    if (_busy || _open || Plat.isWeb) return;
    if (!ref.read(settingsControllerProvider).offerCopiedLinks) return;
    _busy = true;
    try {
      final loc = appRouter.routerDelegate.currentConfiguration.uri.path;
      if (loc.startsWith('/player')) return;
      String? text;
      try {
        text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
      } catch (_) {
        return;
      }
      final many = linksToSaveTogether(text);
      if (many.isNotEmpty) {
        if (!await _windowActive()) return;
        final mark = many.first;
        if (mark == _seen) return;
        final prefs = await SharedPreferences.getInstance();
        if (prefs.getString(_lastKey) == mark) {
          _seen = mark;
          return;
        }
        _seen = mark;
        await prefs.setString(_lastKey, mark);
        _open = true;
        try {
          final yes = await _askMany(many.length);
          if (yes) ref.read(saveQueueProvider.notifier).addAll(many);
        } finally {
          _open = false;
        }
        return;
      }
      final url = videoLinkIn(text);
      if (url == null || url == _seen) return;
      if (Plat.isAndroid) {
        await Future<void>.delayed(const Duration(milliseconds: 900));
        if (bgHandledLinks.contains(url) || DateTime.now().difference(bgActiveAt).inSeconds < 20) {
          _seen = url;
          return;
        }
      }
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getString(_lastKey) == url) {
        _seen = url;
        return;
      }
      _seen = url;
      await prefs.setString(_lastKey, url);
      if (await _windowActive()) {
        _open = true;
        try {
          await offerLink(url, auto: true);
        } finally {
          _open = false;
        }
      } else {
        var host = url;
        try {
          host = Uri.parse(url).host.replaceFirst('www.', '');
        } catch (e) { logQuiet('link_offer', e); }
        await ref.read(notificationServiceProvider).showLinkOffer(url: url, subtitle: host);
      }
    } finally {
      _busy = false;
    }
  }

  Future<bool> _askMany(int count) async {
    final ctx = appRouter.routerDelegate.navigatorKey.currentContext;
    if (ctx == null || !ctx.mounted) return false;
    final yes = await showDialog<bool>(
      context: ctx,
      builder: (dialog) => AlertDialog(
        title: Text('Download $count links?'),
        content: const Text('They download at the same time.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Not now')),
          FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Download')),
        ],
      ),
    );
    return yes == true;
  }

  /// A Windows toast was tapped: "download|url", "dismiss|url" or the body.
  void _onToast(String? actionId, String? payload) {
    final url = linkOfferFromToast(actionId, payload);
    if (url == null) return;
    final isDownload = (actionId ?? payload ?? '').trim().startsWith('download|');
    unawaited(() async {
      if (isDownload) {
        try {
          final media = await ref.read(mediaRepositoryProvider).analyze(url);
          final format = media.defaultFormat;
          if (format != null && media.canDownload) {
            await ref.read(downloadManagerProvider.notifier).enqueue(media: media, format: format);
            return;
          }
        } catch (e) { logQuiet('link_offer', e); }
      }
      try {
        await windowManager.show();
        await windowManager.focus();
      } catch (e) { logQuiet('link_offer', e); }
      await offerLink(url);
    }());
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
