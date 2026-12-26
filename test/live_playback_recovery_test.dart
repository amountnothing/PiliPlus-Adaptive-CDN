import 'dart:async';
import 'dart:io';

import 'package:PiliPlus/plugin/pl_player/controller.dart';
import 'package:PiliPlus/plugin/pl_player/live_playback_recovery.dart';
import 'package:PiliPlus/plugin/pl_player/models/data_source.dart';
import 'package:PiliPlus/utils/adaptive_playback.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:media_kit/media_kit.dart';

class _Stream extends Fake implements PlayerStream {
  final logs = StreamController<PlayerLog>.broadcast(sync: true);
  @override
  Stream<PlayerLog> get log => logs.stream;
  @override
  Stream<String> get error => const Stream.empty();
  @override
  Stream<bool> get playing => const Stream.empty();
  @override
  Stream<bool> get completed => const Stream.empty();
  @override
  Stream<bool> get buffering => const Stream.empty();
  @override
  Stream<Duration> get duration => const Stream.empty();
  @override
  Stream<Duration> get position => const Stream.empty();
  @override
  Stream<Duration> get buffer => const Stream.empty();
}

class _Player extends Fake implements Player {
  @override
  final _Stream stream = _Stream();
  @override
  final state = PlayerState(position: const Duration(minutes: 5));
  final opened = <Media>[];
  Completer<void>? opening;
  int playCalls = 0;
  @override
  Future<void> open(
    Playable playable, {
    bool play = true,
    bool synchronized = true,
  }) async {
    opened.add(playable as Media);
    await opening?.future;
  }

  @override
  Future<void> play({bool synchronized = true}) async {
    playCalls++;
  }

  @override
  Future<void> pause({bool synchronized = true}) async {}
}

class _Lock implements WakelockGateway {
  @override
  Future<void> enable() async {}
  @override
  Future<void> disable() async {}
}

void main() {
  late LivePlaybackRecovery watch;
  setUp(() => watch = LivePlaybackRecovery());
  const network = 'tcp: ffurl_read returned 0xffffff99';
  const corrupt = 'h264: Invalid NAL unit size (1500 > 100)';
  String? tick([int seconds = 0]) => watch.tick(Duration(seconds: seconds));

  test(
    'network error burst and EOF coalesce, even when playing goes false first',
    () {
      for (var i = 0; i < 10; i++) {
        watch.error(network);
      }
      watch.eof();
      expect(tick(), isNull);
      expect(tick(), isNull);
      expect(tick(), 'eof');
      watch.eof();
      for (var i = 0; i < 7; i++) {
        expect(tick(), isNull);
      }
      expect(tick(), 'eof');
    },
  );

  test(
    'progress cancels a late EOF and a subsequent real EOF still recovers',
    () {
      watch.eof();
      expect(tick(), isNull);
      expect(tick(), isNull);
      for (var i = 1; i <= 8; i++) {
        expect(tick(i), isNull);
      }
      watch.eof(const Duration(seconds: 9));
      expect(tick(9), isNull);
      expect(tick(9), isNull);
      expect(tick(9), 'eof');
    },
  );

  test('network-only errors wait for three stationary samples', () {
    watch.error('http: Stream ends prematurely at 42, should be 64');
    expect(tick(), isNull);
    expect(tick(), isNull);
    expect(tick(), 'network');
  });

  test('a recovered premature close does not shorten a later stall window', () {
    watch.error('http: Stream ends prematurely at 42, should be 64');
    expect(tick(), isNull);
    expect(tick(), isNull);
    expect(tick(1), isNull);
    for (var i = 0; i < 7; i++) {
      expect(tick(1), isNull);
    }
    expect(tick(1), 'stall');
  });

  test('an isolated error with advancing playback is ignored', () {
    watch
      ..error(network)
      ..error(corrupt);
    for (var i = 1; i <= 20; i++) {
      expect(tick(i), isNull);
    }
  });

  test(
    'errors from one frame count once, sustained corruption can recover with advancing audio',
    () {
      for (var i = 1; i <= 3; i++) {
        for (var j = 0; j < 5; j++) {
          watch.error(corrupt);
        }
        expect(tick(i), i == 3 ? 'corruption' : null);
      }
    },
  );

  test(
    'silent stalls retry finitely and stable playback replenishes budget',
    () {
      expect(List.generate(60, (_) => tick()).nonNulls, [
        'stall',
        'stall',
        'stall',
      ]);
      expect(watch.exhausted, isTrue);
      for (var i = 1; i <= 30; i++) {
        expect(tick(i), isNull);
      }
      expect(watch.exhausted, isFalse);
      for (var i = 0; i < 7; i++) {
        expect(tick(30), isNull);
      }
      expect(tick(30), 'stall');
    },
  );

  test('pause or source replacement drops pending evidence', () {
    watch
      ..error(network)
      ..eof();
    tick();
    tick();
    watch.reset();
    for (var i = 0; i < 7; i++) {
      expect(tick(), isNull);
    }
  });

  test(
    'three measured short stalls after startup in 30s share the same recovery budget',
    () {
      final start = DateTime.utc(2026);
      void stall(int t) {
        watch
          ..buffering(true, start.add(Duration(seconds: t)))
          ..buffering(false, start.add(Duration(seconds: t + 1)));
      }

      stall(0);
      watch.tick(const Duration(seconds: 1), now: start);
      stall(2);
      stall(5);
      expect(
        watch.tick(
          const Duration(seconds: 3),
          now: start.add(const Duration(seconds: 6)),
        ),
        isNull,
      );
      stall(8);
      expect(
        watch.tick(
          const Duration(seconds: 4),
          now: start.add(const Duration(seconds: 9)),
        ),
        'fragmented-stall',
      );
    },
  );

  late Directory directory;
  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('live-buffer-');
    Hive.init(directory.path);
    GStorage.setting = await Hive.openBox('setting');
    GStorage.video = await Hive.openBox('video');
  });
  tearDownAll(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  testWidgets(
    'controller reopens at live edge, stops on owner change or manual pause',
    (tester) async {
      final player = _Player();
      final controller = PlPlayerController.getInstance(isLive: true)
        ..debugAttachPlayer(player)
        ..wakelockGateway = _Lock();
      PlPlayerController.setPlayCallBack(
        controller.play,
        playOwner: (tag: 'live', type: null),
      );
      const a = 'https://a.example/live';
      const b = 'https://b.example/live';
      var calls = 0;
      await controller.setDataSource(
        NetworkSource(videoSource: a, audioSource: null),
        isLive: true,
        resolveLiveRecoveryUrl: (url) {
          calls++;
          return b;
        },
      );
      Future<void> emit(String prefix, String level, String text) async {
        player.state.position += const Duration(seconds: 1);
        player.stream.logs.add(
          PlayerLog(prefix: prefix, level: level, text: text),
        );
        await tester.pump(const Duration(seconds: 1));
      }

      controller.onPlayerError = (_) =>
          fail('live log leaked into VOD recovery');
      for (var i = 0; i < 3; i++) {
        await emit('ffmpeg/video', 'warn', corrupt);
        await emit('ffmpeg/audio', 'error', corrupt);
      }
      expect(calls, 0);
      await emit(
        'ffmpeg/video',
        'error',
        'h264: Invalid NAL unit size (18287 > 530).',
      );
      await emit(
        'ffmpeg/video',
        'error',
        'h264: missing picture in access unit with size 534',
      );
      expect(calls, 0);
      await emit(
        'ffmpeg/video',
        'error',
        'h264: error while decoding MB 67 10',
      );
      expect(calls, 1);
      expect(player.opened.map((m) => m.uri), [a, b]);
      expect(player.opened.last.start, isNull);
      await controller.refreshPlayer();
      expect(calls, 1);
      expect(player.opened.last.start, isNull);
      final playsBeforeRecovery = player.playCalls;
      player.opening = Completer<void>();
      await tester.pump(const Duration(seconds: 8));
      expect(calls, 2);
      expect(controller.processing, isTrue);
      await controller.pause();
      player.opening!.complete();
      await tester.pump();
      expect(player.playCalls, playsBeforeRecovery);
      await tester.pump(const Duration(seconds: 12));
      expect(calls, 2);
      expect(controller.playbackRequested.value, isFalse);
      await controller.refreshPlayer();
      expect(controller.playbackRequested.value, isFalse);
      await controller.play();
      PlPlayerController.setPlayCallBack(null);
      await player.stream.logs.close();
      await tester.pump(const Duration(seconds: 12));
      expect(calls, 2);
    },
  );

  test(
    'real live cache applies short prebuffer within custom time and byte limits',
    () async {
      final options = Pref.initLiveBuffer();
      expect(options['cache-pause-initial'], 'yes');
      expect(options['cache-pause-wait'], '1.000');
      await GStorage.setting.put(SettingBoxKey.liveBufferSec, 0.5);
      await GStorage.setting.put(SettingBoxKey.liveBufferSize, 2.0);
      final small = Pref.initLiveBuffer();
      expect(small['cache-pause-wait'], '0.500');
      expect(small['demuxer-max-bytes'], '2097152');
      expect(small['cache-secs'], '0.500');
    },
  );
}
