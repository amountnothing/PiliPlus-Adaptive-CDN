import 'package:PiliPlus/utils/adaptive_playback.dart';

/// One sample per second of requested playback, independent of how many
/// decoder messages a single broken frame generated.
class LivePlaybackRecovery {
  Duration _position = Duration.zero;
  int _stalled = 0;
  int _healthy = 0;
  int _damaged = 0;
  int _cooldown = 0;
  int _attempts = 0;
  bool _networkError = false;
  bool _eof = false;
  bool _corrupt = false;
  bool exhausted = false;
  bool get ended => _eof;
  bool _started = false;
  DateTime? _bufferStart;
  final _starts = <DateTime>[];
  final _durations = <Duration>[];
  static const _window = Duration(seconds: 30);

  void buffering(bool active, DateTime now) {
    if (!_started) return;
    if (active) {
      _bufferStart ??= now;
    } else if (_bufferStart case final start?) {
      _bufferStart = null;
      _starts.add(start);
      _durations.add(now.difference(start));
    }
  }

  bool _fragmented(DateTime now) {
    while (_starts.isNotEmpty && now.difference(_starts.first) > _window) {
      _starts.removeAt(0);
      _durations.removeAt(0);
    }
    return _starts.length >= 3 &&
        AdaptivePlayback.shouldSwitchForFragmentedStalls(
          stallStarts: _starts,
          stallDurations: _durations,
          now: now,
          window: _window,
          minStalls: 3,
          minTotalStall: const Duration(seconds: 3),
        );
  }

  void reset([Duration position = Duration.zero]) {
    _started = false;
    _starts.clear();
    _durations.clear();
    _bufferStart = null;
    _position = position;
    _stalled = _healthy = _damaged = 0;
    _networkError = _eof = _corrupt = false;
  }

  void error(String event) {
    final text = event.toLowerCase();
    if (text.contains('ffurl_read returned') ||
        text.contains('stream ends prematurely') ||
        text.contains('failed to open') ||
        text.contains('can not open external file') ||
        text.contains('connection timed out') ||
        text.contains('connection reset by peer')) {
      _networkError = true;
    } else if (AdaptivePlayback.isVideoBitstreamCorruption(text) ||
        text.contains('error while decoding') ||
        text.contains('corrupt decoded frame') ||
        text.contains('could not find ref with poc') ||
        text.contains('decode_slice_header error')) {
      _corrupt = true;
    }
  }

  void eof([Duration? finalPosition]) {
    // The final sample may be ahead of the previous periodic observation.
    if (finalPosition != null) _position = finalPosition;
    _eof = true;
  }

  String? tick(Duration position, {DateTime? now}) {
    if (_cooldown > 0) _cooldown--;
    final advanced = position > _position;
    _position = position;
    if (advanced) {
      // A late EOF from the preceding source must not replace a healthy stream.
      _eof = false;
      _networkError = false;
      _stalled = 0;
      _started = true;
      if (!_corrupt && ++_healthy >= 30) {
        _attempts = 0;
        exhausted = false;
      }
    } else {
      _healthy = 0;
      _stalled++;
    }
    if (_corrupt) _healthy = 0;
    _damaged = _corrupt ? _damaged + 1 : 0;
    _corrupt = false;
    if (_cooldown > 0) return null;
    final reason = _fragmented(now ?? DateTime.now())
        ? 'fragmented-stall'
        : _damaged >= 3
        ? 'corruption'
        : _eof && _stalled >= 3
        ? 'eof'
        : _networkError && _stalled >= 3
        ? 'network'
        : _stalled >= 8
        ? 'stall'
        : null;
    if (reason == null) return null;
    if (_attempts >= 3) {
      exhausted = true;
      return null;
    }
    _attempts++;
    _cooldown = 8;
    reset();
    return reason;
  }
}
