import 'package:flutter/material.dart';
import 'package:social_save/core/engine/phone_engine.dart';
import 'package:social_save/core/errors/error_messages.dart';
import 'package:social_save/core/theme/app_tokens.dart';
import 'package:social_save/core/utils/open_link.dart';
import 'package:social_save/shared/widgets/on_device_download_actions.dart';

class ErrorBanner extends StatelessWidget {
  const ErrorBanner({
    super.key,
    required this.message,
    this.onRetry,
    this.onTryServer,
    this.onOpenSite,
  });

  final String message;
  final VoidCallback? onRetry;

  /// Opens the page when Social Save cannot save the video.
  final VoidCallback? onOpenSite;

  /// Shown for on-phone engine errors: "Try with server".
  final VoidCallback? onTryServer;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      liveRegion: true,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: scheme.errorContainer,
          borderRadius: AppRadii.mdAll,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.error_outline_rounded, color: scheme.error, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _ErrorText(
                    message: ErrorMessages.isOnDeviceDownloadRefusal(message)
                        ? ErrorMessages.displayOnDeviceRefusal(PhoneEngine.display(message))
                        : PhoneEngine.display(message),
                    linkify: !ErrorMessages.isOnDeviceDownloadRefusal(message),
                  ),
                  OnDeviceDownloadActions(message: message),
                ],
              ),
            ),
            if (onRetry != null ||
                onTryServer != null ||
                onOpenSite != null ||
                PhoneEngine.isBotCheck(message))
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  if (onRetry != null)
                    TextButton(onPressed: onRetry, child: const Text('Retry')),
                  if (PhoneEngine.isBotCheck(message))
                    TextButton(
                      key: const ValueKey('youtube-sign-in'),
                      onPressed: PhoneEngine.signInYouTube,
                      child: const Text('Sign in to YouTube'),
                    ),
                  if (onTryServer != null && !PhoneEngine.isBotCheck(message))
                    TextButton(
                      key: const ValueKey('try-with-server'),
                      onPressed: onTryServer,
                      child: const Text('Try with server'),
                    ),
                  if (onOpenSite != null)
                    TextButton(
                      key: const ValueKey('open-website'),
                      onPressed: onOpenSite,
                      child: const Text('Open website'),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _ErrorText extends StatelessWidget {
  const _ErrorText({required this.message, this.linkify = true});

  final String message;
  final bool linkify;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final style = Theme.of(context).textTheme.bodyMedium?.copyWith(
          color: scheme.onErrorContainer,
          height: 1.4,
        );
    if (!linkify) {
      return Text(message, style: style);
    }
    final match = RegExp(r'https://[^\s]+').firstMatch(message);
    if (match == null) {
      return Text(message, style: style);
    }
    final url = match.group(0)!;
    final before = message.substring(0, match.start);
    final after = message.substring(match.end);
    return Text.rich(
      TextSpan(
        style: style,
        children: [
          TextSpan(text: before),
          WidgetSpan(
            alignment: PlaceholderAlignment.baseline,
            baseline: TextBaseline.alphabetic,
            child: GestureDetector(
              onTap: () => openWebLink(url),
              child: Text(
                url,
                style: style?.copyWith(
                  decoration: TextDecoration.underline,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
          TextSpan(text: after),
        ],
      ),
    );
  }
}
