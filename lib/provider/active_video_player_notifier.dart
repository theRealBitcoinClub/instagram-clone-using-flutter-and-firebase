import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Tracks the single currently-active video player so that only one
/// platform view (decoder/texture) is alive at a time.
class ActiveVideoPlayerNotifier extends Notifier<String?> {
  @override
  String? build() => null;

  /// Marks [id] as the active player.
  void activate(String id) {
    if (state == id) return;
    state = id;
  }

  void deactivate(String id) {
    if (state == id) state = null;
  }

  bool isActive(String id) => state == id;
}

final activeVideoPlayerProvider =
NotifierProvider<ActiveVideoPlayerNotifier, String?>(ActiveVideoPlayerNotifier.new);