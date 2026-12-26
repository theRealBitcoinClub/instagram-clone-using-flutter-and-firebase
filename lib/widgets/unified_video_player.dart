import 'dart:math';

import 'package:chewie/chewie.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mahakka/external_browser_launcher.dart';
import 'package:mahakka/provider/active_video_player_notifier.dart';
import 'package:mahakka/youtube_video_checker.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:youtube_player_flutter/youtube_player_flutter.dart';

import '../odysee/video_providers.dart';

enum VideoPlayerType { youtube } //, odysee, generic }

class UnifiedVideoPlayer extends ConsumerStatefulWidget {
  final String? id; // optional: if omitted, a stable random id is generated
  final VideoPlayerType type;
  final String? videoId; // For YouTube
  final String? videoUrl; // For Odysee/Generic
  final double? aspectRatio;
  final bool autoPlay;
  final bool showControls;
  final ThemeData? theme;
  final ColorScheme? colorScheme;
  final TextTheme? textTheme;

  const UnifiedVideoPlayer({
    super.key,
    this.id,
    required this.type,
    this.videoId,
    this.videoUrl,
    this.aspectRatio,
    this.autoPlay = false,
    this.showControls = true,
    this.theme,
    this.colorScheme,
    this.textTheme,
  });

  @override
  ConsumerState<UnifiedVideoPlayer> createState() => _UnifiedVideoPlayerState();
}

class _UnifiedVideoPlayerState extends ConsumerState<UnifiedVideoPlayer> {
  // Default aspect ratio for most videos (16:9)
  static const double defaultAspectRatio = 16 / 9;
  YoutubePlayerController? _youtubeController;
  late ThemeData _theme;
  late ColorScheme _colorScheme;
  late TextTheme _textTheme;
  bool _youtubeError150 = false;
  String? _youtubeErrorVideoId;
  bool _isCheckingVideo = false;
  bool _videoRemoved = false;

  // availability is tracked in state instead of via FutureBuilder so
  // the widget tree (and the YoutubePlayer platform view) stays stable across
  // parent rebuilds. null = still checking, true/false = result.
  bool? _isAvailable;

  // resolved player id. Uses widget.id when provided, otherwise a
  // stable per-instance random string generated once in initState.
  late final String _playerId;

  // cached notifier so dispose() never touches ref (unsafe after unmount).
  late final ActiveVideoPlayerNotifier _activePlayerNotifier;

  @override
  void initState() {
    super.initState();
    _playerId = widget.id ?? _generateRandomId();
    _activePlayerNotifier = ref.read(activeVideoPlayerProvider.notifier);
    if (widget.type == VideoPlayerType.youtube && widget.videoId != null) {
      // Activate this player and check availability after the first frame so
      // ref writes never happen during build/initState.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _activePlayerNotifier.activate(_playerId);
        _checkVideoAvailability();
      });
    }
  }

  /// Generates a random, collision-resistant id string.
  String _generateRandomId() {
    final timestamp = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    final random = Random().nextInt(0x7fffffff).toRadixString(36);
    return 'uvp-$timestamp-$random';
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _theme = widget.theme ?? Theme.of(context);
    _colorScheme = widget.colorScheme ?? _theme.colorScheme;
    _textTheme = widget.textTheme ?? _theme.textTheme;
  }

  void _initializeYoutubeController() {
    if (widget.videoId != null && widget.videoId!.isNotEmpty) {
      // v11: controller is created via fromVideoId, configuration lives in
      // YoutubePlayerParams. Old YoutubePlayerFlags is gone.
      _youtubeController = YoutubePlayerController.fromVideoId(
        videoId: widget.videoId!,
        autoPlay: widget.autoPlay,
        params: const YoutubePlayerParams(
          mute: false,
          // v9 flags disableDragSeek, loop, forceHD, enableCaption have no
          // direct equivalent in v11 and are intentionally dropped.
        ),
        // v11: onLoadError replaces the old controller listener for errors
        // such as error 150.
        onLoadError: (error) {
          if (mounted) {
            setState(() {
              _youtubeError150 = true;
              _youtubeErrorVideoId = widget.videoId;
            });
          }
        },
      );
    }
  }

  Future<bool> _checkVideoAvailability() async {
    if (widget.type != VideoPlayerType.youtube || widget.videoId == null) {
      if (mounted) setState(() => _isAvailable = true);
      return true;
    }

    setState(() {
      _isCheckingVideo = true;
    });

    bool isAvailable = await ref.read(youtubeVideoAvailabilityChecker(widget.videoId!).future);
    if (!mounted) return isAvailable;

    setState(() {
      _isCheckingVideo = false;
      _isAvailable = isAvailable;
      _videoRemoved = !isAvailable;
    });

    if (isAvailable) {
      _initializeYoutubeController();
    }
    return isAvailable;
  }

  Future<void> _openInBrowser() async {
    final videoId = _youtubeErrorVideoId ?? widget.videoId;
    if (videoId == null) return;

    final url = 'https://www.youtube.com/watch?v=$videoId';
    final uri = Uri.parse(url);

    if (await canLaunchUrl(uri)) {
      ExternalBrowserLauncher().launchUrlWithConfirmation(context, url);
    }
  }

  @override
  void didUpdateWidget(UnifiedVideoPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.type == VideoPlayerType.youtube && widget.videoId != oldWidget.videoId && widget.videoId != null) {
      setState(() {
        _youtubeError150 = false;
        _youtubeErrorVideoId = null;
        _videoRemoved = false;
        _isAvailable = null;
      });

      // v11: close() instead of dispose()
      _youtubeController?.close();
      _youtubeController = null;

      // Activate the new video and re-check availability for new video ID
      _activePlayerNotifier.activate(_playerId);
      _checkVideoAvailability();
    }
  }

  // @override
  // void dispose() {
  //   // v11: close() instead of dispose()
  //   _youtubeController?.close();
  //   _youtubeController = null;
  //   // Release the active-player slot only if we currently own it.
  //   // Uses the cached notifier because ref is unsafe in dispose().
  //   if (_activePlayerNotifier.isActive(_playerId)) {
  //     _activePlayerNotifier.deactivate(_playerId);
  //   }
  //   super.dispose();
  // }
  @override
  void dispose() {
    // v11: close() instead of dispose()
    _youtubeController?.close();
    _youtubeController = null;

    // Release the active-player slot only if we currently own it.
    // We must NOT modify the provider synchronously here: dispose() runs during
    // widget-tree finalization, when Riverpod forbids state changes.
    // Schedule the deactivation for after the current frame instead.
    final notifier = _activePlayerNotifier;
    final playerId = _playerId;
    if (notifier.isActive(playerId)) {
      Future(() {
        if (notifier.isActive(playerId)) {
          notifier.deactivate(playerId);
        }
      });
    }

    super.dispose();
  }


  @override
  Widget build(BuildContext context) {
    // If another player became active, tear this one down so only one live
    // platform view exists at a time. Scheduling in a post-frame callback
    // keeps dispose/ref writes out of build.
    final activeId = ref.watch(activeVideoPlayerProvider);
    final isActive = activeId == null || activeId == _playerId;
    if (!isActive && _youtubeController != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _youtubeController?.close();
        _youtubeController = null;
        if (mounted) setState(() {});
      });
    }

    if (_isAvailable == null) {
      return _buildVideoCheckingUI();
    }

    if (widget.type == VideoPlayerType.youtube && _videoRemoved) {
      return _buildRemovedVideoUI();
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final expectedAspectRatio = widget.aspectRatio ?? defaultAspectRatio;
        final fixedHeight = constraints.maxWidth / expectedAspectRatio;

        // Restore the full-width SizedBox that the poster previously occupied.
        return SizedBox(height: fixedHeight, child: _buildVideoContent(fixedHeight));
      },
    );
  }

  Widget _buildVideoCheckingUI() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final expectedAspectRatio = widget.aspectRatio ?? defaultAspectRatio;
        final fixedHeight = constraints.maxWidth / expectedAspectRatio;

        return Container(
          height: fixedHeight,
          color: _colorScheme.surface,
          child: Center(
            child: SingleChildScrollView(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  CircularProgressIndicator(valueColor: AlwaysStoppedAnimation(_colorScheme.primary)),
                  const SizedBox(height: 16),
                  Text('Checking video availability...', style: _textTheme.bodyMedium?.copyWith(color: _colorScheme.onSurface)),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildRemovedVideoUI() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final expectedAspectRatio = widget.aspectRatio ?? defaultAspectRatio;
        final fixedHeight = constraints.maxWidth / expectedAspectRatio;

        return Container(
          height: fixedHeight,
          color: _colorScheme.surface,
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(16.0),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.remove_circle_outline, color: _colorScheme.error, size: 48),
                    const SizedBox(height: 16),
                    Text(
                      'Video Removed',
                      style: _textTheme.bodyLarge?.copyWith(color: _colorScheme.onSurface, fontWeight: FontWeight.bold),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'This video has been removed from YouTube and is no longer available.',
                      style: _textTheme.bodyMedium?.copyWith(color: _colorScheme.onSurface.withOpacity(0.8)),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Video ID: ${widget.videoId}',
                      style: _textTheme.bodySmall?.copyWith(color: _colorScheme.onSurface.withOpacity(0.6)),
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildVideoContent(double fixedHeight) {
    if (widget.type == VideoPlayerType.youtube && _youtubeError150) {
      return _buildYoutubeError150(fixedHeight);
    }

    switch (widget.type) {
      case VideoPlayerType.youtube:
        return _buildYoutubePlayer(fixedHeight);
      // case VideoPlayerType.odysee:
      // case VideoPlayerType.generic:
        // return _buildChewieBasedVideo(fixedHeight);
    }
  }

  Widget _buildYoutubeError150(double height) {
    return Container(
      height: height,
      color: _colorScheme.surface,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(12.0),
          child: SingleChildScrollView(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  'Video Playback Error',
                  style: _textTheme.bodyLarge?.copyWith(color: _colorScheme.onSurface, fontWeight: FontWeight.bold),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 9),
                Text(
                  'This video cannot be played in the embedded player due to copyright or embedding restrictions.',
                  style: _textTheme.bodyMedium?.copyWith(color: _colorScheme.onSurface.withOpacity(0.8)),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 6),
                Text(
                  'Video ID: $_youtubeErrorVideoId',
                  style: _textTheme.bodySmall?.copyWith(color: _colorScheme.onSurface.withOpacity(0.6)),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 9),
                ElevatedButton.icon(
                  onPressed: _openInBrowser,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _colorScheme.error,
                    foregroundColor: _colorScheme.onError,
                    elevation: 4,
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  ),
                  icon: Icon(Icons.open_in_browser, size: 20),
                  label: Text('Open in Browser', style: _textTheme.bodyMedium!.copyWith(color: _theme.colorScheme.onPrimary)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildYoutubePlayer(double fixedHeight) {
    if (widget.videoId == null || widget.videoId!.isEmpty) {
      return _buildPlaceholder(fixedHeight, Icons.videocam_off_outlined, "No video selected");
    }

    final activeId = ref.watch(activeVideoPlayerProvider);
    final isActive = activeId == null || activeId == _playerId;

    // Only keep a live platform view for the active player. Any other player
    // renders a static poster, which releases the decoder/texture so the
    // active player gets full frame budget.
    if (!isActive || _youtubeController == null) {
      return _buildYoutubePoster(fixedHeight);
    }

    // v11: YoutubePlayer only accepts a small set of parameters. The old
    // bottomActions / onEnded / progressColors parameters no longer exist.
    // The player is given the exact same full-width box the poster occupies
    // (width = constraints.maxWidth, height = fixedHeight) and the matching
    // aspect ratio so it does not letterbox inside that box.
    return RepaintBoundary(
      child: SizedBox.expand(
        child: YoutubePlayer(
          controller: _youtubeController!,
          aspectRatio: widget.aspectRatio ?? defaultAspectRatio,
        ),
      ),
    );
  }

  /// Static poster shown while this player is not the active one. Tapping it
  /// activates this player (shutting down any other live player).
  Widget _buildYoutubePoster(double height) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        _activePlayerNotifier.activate(_playerId);
        if (_youtubeController == null) {
          _initializeYoutubeController();
        }
        if (mounted) setState(() {});
      },
      child: Container(
        height: height,
        color: _colorScheme.surface,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Image.network(
              'https://img.youtube.com/vi/${widget.videoId}/hqdefault.jpg',
              fit: BoxFit.cover,
              gaplessPlayback: true,
              errorBuilder: (context, error, stackTrace) {
                return Container(color: _colorScheme.surface);
              },
            ),
            Center(
              child: Icon(Icons.play_circle_fill, size: 56, color: _colorScheme.onSurface.withOpacity(0.85)),
            ),
          ],
        ),
      ),
    );
  }

  // Widget _buildChewieBasedVideo(double fixedHeight) {
  //   if (widget.videoUrl == null || widget.videoUrl!.isEmpty) {
  //     return _buildPlaceholder(fixedHeight, Icons.videocam_off_outlined, "No video URL provided");
  //   }
  //
  //   final chewieControllerAsync = ref.watch(
  //     chewieControllerProvider((streamUrl: widget.videoUrl!, autoPlay: widget.autoPlay, context: context)),
  //   );
  //
  //   return chewieControllerAsync.when(
  //     loading: () => _buildLoading(fixedHeight),
  //     error: (error, stack) => _buildError(error.toString(), fixedHeight),
  //     data: (chewieController) {
  //       return _buildChewiePlayer(chewieController, fixedHeight);
  //     },
  //   );
  // }
  //
  // Widget _buildChewiePlayer(ChewieController chewieController, double fixedHeight) {
  //   final actualAspectRatio = chewieController.videoPlayerController.value.aspectRatio;
  //   final effectiveAspectRatio = actualAspectRatio > 0 ? actualAspectRatio : (widget.aspectRatio ?? defaultAspectRatio);
  //
  //   return AspectRatio(
  //     aspectRatio: effectiveAspectRatio,
  //     child: Chewie(controller: chewieController),
  //   );
  // }

  Widget _buildLoading(double height) {
    return Container(
      height: height,
      color: _colorScheme.surface,
      child: Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              CircularProgressIndicator(valueColor: AlwaysStoppedAnimation(_colorScheme.primary)),
              const SizedBox(height: 16),
              Text('Loading video...', style: _textTheme.bodyMedium?.copyWith(color: _colorScheme.onSurface)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildError(String error, double height) {
    return Container(
      height: height,
      color: _colorScheme.surface,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(16.0),
          child: SingleChildScrollView(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.error_outline, color: _colorScheme.error, size: 48),
                const SizedBox(height: 16),
                Text(
                  'Failed to load video',
                  style: _textTheme.bodyLarge?.copyWith(color: _colorScheme.onSurface, fontWeight: FontWeight.bold),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                Text(
                  error,
                  style: _textTheme.bodySmall?.copyWith(color: _colorScheme.onSurface.withOpacity(0.7)),
                  textAlign: TextAlign.center,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPlaceholder(double height, IconData icon, String message) {
    return Container(
      height: height,
      color: _colorScheme.surface.withOpacity(0.5),
      child: Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, color: _colorScheme.onSurface.withOpacity(0.5), size: 36),
              const SizedBox(height: 8),
              Text(
                message,
                style: _textTheme.bodyMedium?.copyWith(color: _colorScheme.onSurface.withOpacity(0.7)),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    );
  }
}