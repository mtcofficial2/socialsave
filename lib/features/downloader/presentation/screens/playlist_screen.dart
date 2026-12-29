import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:social_save/core/di/providers.dart';
import 'package:social_save/core/errors/error_messages.dart';
import 'package:social_save/core/errors/exceptions.dart';
import 'package:social_save/shared/widgets/on_device_download_actions.dart';
import 'package:social_save/core/utils/set_link.dart';
import 'package:social_save/core/utils/together.dart';
import 'package:social_save/features/downloader/follow_creator.dart';
import 'package:social_save/features/home/favorite_creators.dart';
import 'package:social_save/features/library/presentation/library_look.dart';
import 'package:social_save/features/downloader/presentation/providers/download_manager.dart';
import 'package:social_save/features/settings/presentation/providers/settings_controller.dart';
import 'package:social_save/shared/models/media_format.dart';
import 'package:social_save/shared/models/playlist_entry.dart';
import 'package:social_save/shared/widgets/empty_state.dart';
import 'package:social_save/shared/widgets/page_layout.dart';
import 'package:social_save/shared/widgets/app_snack.dart';
import 'package:social_save/core/theme/app_tokens.dart';

class PlaylistScreen extends ConsumerStatefulWidget {
  const PlaylistScreen({super.key, required this.url});

  final String url;

  @override
  ConsumerState<PlaylistScreen> createState() => _PlaylistScreenState();
}

class _PlaylistScreenState extends ConsumerState<PlaylistScreen> {
  bool _loading = true;
  String? _error;
  List<PlaylistEntry> _items = const [];
  final Set<int> _selected = {};
  bool _saving = false;
  int _step = 0;
  int _saveTotal = 0;
  bool _following = false;
  String? _channelBase;
  String _tab = 'videos';
  int _loadGen = 0;
  String? _creatorName;
  String? _creatorAvatar;
  bool _favBusy = false;

  @override
  void initState() {
    super.initState();
    _channelBase = youtubeChannelBase(widget.url);
    final opened = youtubeChannelTab(widget.url);
    if (opened == 'shorts') _tab = 'shorts';
    _load();
    unawaited(_loadFollow());
  }

  /// The channel tab being listed. A playlist or TikTok profile stays on [widget.url].
  String _listUrl() {
    final base = _channelBase;
    if (base == null) return widget.url;
    return '$base/$_tab';
  }

  void _pickTab(Set<String> next) {
    final tab = next.first;
    if (tab == _tab || _saving) return;
    setState(() {
      _tab = tab;
      _loading = true;
      _error = null;
      _items = const [];
      _selected.clear();
      _following = false;
    });
    _load();
    unawaited(_loadFollow());
  }

  Future<void> _loadFollow() async {
    final url = _listUrl();
    final on = await FollowCreator.isFollowing(url);
    if (mounted && url == _listUrl()) setState(() => _following = on);
  }

  Future<void> _load() async {
    final gen = ++_loadGen;
    final onlyTab = _channelBase == null ? null : _tab;
    try {
      final page = await ref
          .read(mediaRepositoryProvider)
          .playlistPage(_listUrl());
      final raw = page.items;
      if (!mounted || gen != _loadGen) return;
      _creatorName = creatorDisplayName(page.name);
      _creatorAvatar = isCreatorPortrait(page.avatarUrl)
          ? page.avatarUrl
          : null;
      final home = creatorHome(widget.url);
      if (home != null && (_creatorName != null || _creatorAvatar != null)) {
        unawaited(
          ref
              .read(favoriteCreatorsProvider.notifier)
              .remember(home, name: _creatorName, avatarUrl: _creatorAvatar),
        );
      }
      final items = await expandChannelSections(
        raw,
        (url) => ref.read(mediaRepositoryProvider).playlist(url),
        onlyTab: onlyTab,
      );
      if (!mounted || gen != _loadGen) return;
      final onlyTabs =
          raw.isNotEmpty &&
          raw.every(
            (entry) =>
                isChannelSection(entry.url) ||
                youtubeChannelRoot(entry.url) != null,
          );
      if (items.isEmpty && onlyTabs) {
        setState(() {
          _error =
              'This page listed channel tabs, not videos. Try again in a moment.';
          _loading = false;
        });
        return;
      }
      setState(() {
        _items = items;
        _selected.clear();
        // A creator profile starts with nothing ticked. A playlist still
        // arrives ready to save.
        if (creatorHome(widget.url) == null) {
          _selected.addAll(List.generate(items.length, (index) => index));
        }
        _loading = false;
      });
    } on AppException catch (error) {
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _error = error.message;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || gen != _loadGen) return;
      setState(() {
        _error = 'Could not read this public set.';
        _loading = false;
      });
    }
  }

  bool _isTab(String url) =>
      isChannelSection(url) || youtubeChannelRoot(url) != null;

  Future<void> _saveSelected() async {
    final indexes = _selected.toList()..sort();
    final targets = <PlaylistEntry>[];
    for (final index in indexes) {
      if (index < 0 || index >= _items.length) continue;
      final entry = _items[index];
      if (_isTab(entry.url)) continue;
      targets.add(entry);
    }
    if (targets.isEmpty) {
      AppSnack.info(context, 'These rows are channel tabs, not videos.');
      return;
    }
    setState(() {
      _saving = true;
      _step = 0;
      _saveTotal = targets.length;
    });
    var saved = 0;
    var skipped = 0;
    var running = 0;
    try {
      await runTogether(targets, (entry) async {
        if (!mounted) return;
        running++;
        setState(() => _step = saved + skipped + running);
        try {
          final media = await ref
              .read(mediaRepositoryProvider)
              .analyze(entry.url)
              .timeout(const Duration(seconds: 60));
          if (!mounted) return;
          if (!media.canDownload) {
            skipped++;
            return;
          }
          final settings = ref.read(settingsControllerProvider);
          final remembered = settings.qualityByPlatform[media.platform.id];
          MediaFormat? format;
          for (final item in media.formats) {
            if (remembered != null &&
                item.quality.toLowerCase() == remembered.toLowerCase()) {
              format = item;
              break;
            }
          }
          format ??=
              _firstQuality(media.formats, 'auto') ?? media.defaultFormat;
          if (format == null) {
            skipped++;
            return;
          }
          await ref
              .read(downloadManagerProvider.notifier)
              .enqueue(media: media, format: format, askExport: false);
          saved++;
        } on AppException {
          skipped++;
        } on TimeoutException {
          skipped++;
        } catch (_) {
          skipped++;
        } finally {
          running--;
          if (mounted) setState(() => _step = saved + skipped + running);
        }
      });
    } finally {
      if (mounted) setState(() => _saving = false);
    }
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text('Queued $saved. Skipped $skipped.')));
  }

  Future<void> _toggleFavorite() async {
    if (_favBusy) return;
    final home = creatorHome(widget.url);
    if (home == null) return;
    _favBusy = true;
    try {
      final notifier = ref.read(favoriteCreatorsProvider.notifier);
      if (notifier.contains(home)) {
        await notifier.remove(home);
        if (!mounted) return;
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('Removed from Home.')));
        return;
      }
      await notifier.add(home, name: _creatorName, avatarUrl: _creatorAvatar);
      if (!mounted) return;
      AppSnack.success(context, 'Saved on Home. Tap the creator there next time.');
    } finally {
      _favBusy = false;
    }
  }

  String _creatorLabel(String home) {
    final fromPage = creatorDisplayName(_creatorName);
    if (fromPage != null) return fromPage;
    for (final person in ref.watch(favoriteCreatorsProvider)) {
      if (person.url != home) continue;
      final stored = creatorDisplayName(person.name);
      if (stored != null) return stored;
    }
    return creatorHandleName(home);
  }

  String? _creatorPortrait(String home) {
    if (isCreatorPortrait(_creatorAvatar)) return _creatorAvatar;
    for (final person in ref.watch(favoriteCreatorsProvider)) {
      if (person.url == home && isCreatorPortrait(person.avatarUrl)) {
        return person.avatarUrl;
      }
    }
    return null;
  }

  Widget _creatorBar(String home, bool saved) {
    final name = _creatorLabel(home);
    final avatar = _creatorPortrait(home);
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: pagePadding(context, top: 12, bottom: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _CreatorMark(name: name, avatarUrl: avatar),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      saved
                          ? 'On Home. Tap the picture there to open this creator.'
                          : 'Keeps the name and picture on Home.',
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.3,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: _toggleFavorite,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
            ),
            icon: Icon(
              saved ? Icons.favorite_rounded : Icons.favorite_border_rounded,
            ),
            label: Text(saved ? 'Creator saved' : 'Save this creator'),
          ),
        ],
      ),
    );
  }

  Future<void> _toggleFollow() async {
    if (_following) {
      await FollowCreator.unfollow(_listUrl());
      if (!mounted) return;
      setState(() => _following = false);
      AppSnack.info(context, 'Overnight checks stopped for this set.');
      return;
    }
    await FollowCreator.follow(
      _listUrl(),
      _items.isEmpty ? 'Set' : _items.first.title,
      [for (final item in _items) item.url],
    );
    if (!mounted) return;
    setState(() => _following = true);
    AppSnack.info(context, 'New public posts from this set will be queued overnight. The posts already listed stay as they are.');
  }

  @override
  Widget build(BuildContext context) {
    final home = creatorHome(widget.url);
    final saved =
        home != null &&
        ref.watch(favoriteCreatorsProvider).any((item) => item.url == home);
    return Scaffold(
      appBar: AppBar(title: const Text('Save this set')),
      body: Column(
        children: [
          if (home != null) _creatorBar(home, saved),
          Expanded(child: _setBody()),
        ],
      ),
    );
  }

  Widget _setBody() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null) {
      return EmptyState(
        icon: Icons.playlist_remove_rounded,
        title: 'Could not open this set',
        message: ErrorMessages.isOnDeviceDownloadRefusal(_error!)
            ? ErrorMessages.displayOnDeviceRefusal(_error!)
            : _error!,
        action: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            OnDeviceDownloadActions(message: _error!),
            FilledButton.icon(
              onPressed: () {
                setState(() {
                  _loading = true;
                  _error = null;
                });
                _load();
              },
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Try again'),
            ),
          ],
        ),
      );
    }
    return Column(
      children: [
        Padding(
          padding: pagePadding(context, top: 8, bottom: 8),
          child: Text(
            creatorHome(widget.url) != null && _channelBase == null
                ? 'Tap a picture to choose it. Private and login-only items are skipped.'
                : _channelBase == null
                ? 'Choose public videos to save. Private and login-only items are skipped.'
                : _tab == 'shorts'
                ? 'The 40 newest Shorts. Tap a picture to choose it.'
                : 'The 40 newest videos. Tap a picture to choose it, or open Shorts for shorts only.',
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              height: 1.4,
            ),
          ),
        ),
        if (_channelBase != null)
          Padding(
            padding: pagePadding(context, top: 0, bottom: 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: SegmentedButton<String>(
                segments: const [
                  ButtonSegment(value: 'videos', label: Text('Videos')),
                  ButtonSegment(value: 'shorts', label: Text('Shorts')),
                ],
                selected: {_tab},
                onSelectionChanged: _saving ? null : _pickTab,
              ),
            ),
          ),
        Expanded(
          child: GridView.builder(
            padding: pagePadding(context, top: 0, bottom: 8),
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 240,
              mainAxisSpacing: 14,
              crossAxisSpacing: 14,
              childAspectRatio: 0.74,
            ),
            itemCount: _items.length,
            itemBuilder: (context, index) {
              return _VideoTile(
                item: _items[index],
                picked: _selected.contains(index),
                onPick: _saving
                    ? null
                    : (picked) {
                        setState(() {
                          if (picked) {
                            _selected.add(index);
                          } else {
                            _selected.remove(index);
                          }
                        });
                      },
              );
            },
          ),
        ),
        SafeArea(
          child: Padding(
            // The home gesture band sits above the system inset on this phone.
            padding: pagePadding(
              context,
              top: 8,
              bottom:
                  12 +
                  (MediaQuery.sizeOf(context).width < kDesktopShellMinWidth
                      ? 56
                      : 0),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                FilledButton(
                  onPressed: _saving || _selected.isEmpty
                      ? null
                      : _saveSelected,
                  child: Text(
                    _saving
                        ? 'Saving $_step of $_saveTotal'
                        : 'Save this set (${_selected.length})',
                  ),
                ),
                if (canFollowSet(widget.url)) ...[
                  const SizedBox(height: AppSpacing.sm),
                  OutlinedButton.icon(
                    onPressed: _toggleFollow,
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(48),
                    ),
                    icon: const Icon(Icons.nightlight_outlined),
                    label: Text(
                      _following
                          ? 'Stop overnight checks'
                          : _tab == 'shorts'
                          ? 'Check for new Shorts overnight'
                          : 'Check for new posts overnight',
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _following
                        ? (_tab == 'shorts'
                              ? 'New Shorts from this creator are queued overnight.'
                              : 'New public posts from this set are queued overnight.')
                        : (_tab == 'shorts'
                              ? 'Shorts already listed stay as they are. Nothing downloads until a new Short appears.'
                              : 'Posts already listed stay as they are. Nothing downloads until a new one appears.'),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.35,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _VideoTile extends StatelessWidget {
  const _VideoTile({
    required this.item,
    required this.picked,
    required this.onPick,
  });

  final PlaylistEntry item;
  final bool picked;
  final ValueChanged<bool>? onPick;

  @override
  Widget build(BuildContext context) {
    final look = LibraryPalette.of(context);
    final still = videoStillUrl(item);
    final seconds = item.durationSeconds;
    return Semantics(
      button: true,
      selected: picked,
      label: item.title,
      child: Material(
        color: look.card,
        shape: RoundedRectangleBorder(
          borderRadius: AppRadii.xlAll,
          side: BorderSide(
            color: picked ? look.accent : look.border.withValues(alpha: 0.45),
            width: picked ? 2 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPick == null
              ? null
              : () {
                  HapticFeedback.selectionClick();
                  onPick!(!picked);
                },
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(18),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        _still(look, still),
                        const DecoratedBox(
                          decoration: BoxDecoration(color: Color(0x1F000000)),
                        ),
                        if (seconds != null && seconds > 0)
                          Positioned(
                            right: 8,
                            bottom: 8,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: const Color(0xCC000000),
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5,
                                  vertical: 2,
                                ),
                                child: Text(
                                  libraryClock(seconds),
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 10,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        if (picked)
                          Positioned(
                            top: 8,
                            right: 8,
                            child: Container(
                              width: 22,
                              height: 22,
                              decoration: BoxDecoration(
                                color: look.accent,
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(
                                  color: Colors.white.withValues(alpha: 0.35),
                                ),
                              ),
                              child: Icon(
                                Icons.check_rounded,
                                color: look.onAccent,
                                size: 16,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                child: Text(
                  item.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: look.ink,
                    fontWeight: FontWeight.w700,
                    fontSize: 13.5,
                    height: 1.25,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _still(LibraryPalette look, String? url) {
    if (url == null || url.isEmpty) {
      return ColoredBox(
        color: look.raised,
        child: Icon(Icons.videocam_outlined, color: look.muted, size: 28),
      );
    }
    return CachedNetworkImage(
      imageUrl: url,
      fit: BoxFit.cover,
      fadeInDuration: Duration.zero,
      fadeOutDuration: Duration.zero,
      placeholder: (_, _) => ColoredBox(color: look.raised),
      errorWidget: (_, _, _) => ColoredBox(
        color: look.raised,
        child: Icon(Icons.broken_image_outlined, color: look.muted, size: 28),
      ),
    );
  }
}

class _CreatorMark extends StatelessWidget {
  const _CreatorMark({required this.name, required this.avatarUrl});

  final String name;
  final String? avatarUrl;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final letter = name.isEmpty ? '?' : name.characters.first.toUpperCase();
    Widget letterBox() {
      return ColoredBox(
        color: scheme.primaryContainer,
        child: Center(
          child: Text(
            letter,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w700,
              color: scheme.onPrimaryContainer,
            ),
          ),
        ),
      );
    }

    return ClipOval(
      child: SizedBox(
        width: 56,
        height: 56,
        child: avatarUrl == null
            ? letterBox()
            : CachedNetworkImage(
                imageUrl: avatarUrl!,
                width: 56,
                height: 56,
                fit: BoxFit.cover,
                errorWidget: (_, _, _) => letterBox(),
              ),
      ),
    );
  }
}

MediaFormat? _firstQuality(List<MediaFormat> formats, String quality) {
  for (final item in formats) {
    if (item.quality.toLowerCase() == quality) return item;
  }
  return null;
}
