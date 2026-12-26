import 'dart:io';

import 'package:PiliPlus/models/common/video/base_quality.dart';
import 'package:PiliPlus/models/user/info.dart';
import 'package:PiliPlus/models_new/live/live_room_play_info/codec.dart';
import 'package:PiliPlus/models_new/live/live_room_play_info/format.dart';
import 'package:PiliPlus/models_new/live/live_room_play_info/stream.dart'
    as live;
import 'package:PiliPlus/models_new/live/live_room_play_info/url_info.dart';
import 'package:PiliPlus/pages/live_room/controller.dart';
import 'package:PiliPlus/pages/live_room/live_stream_routes.dart';
import 'package:PiliPlus/plugin/pl_player/controller.dart';
import 'package:PiliPlus/plugin/pl_player/models/play_status.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/accounts/account.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/video_utils.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive_ce/hive.dart';

class _Player implements PlPlayerController {
  late String? Function(String) resolve;
  late bool autoplay;
  int? pauseGeneration;

  @override
  final playbackRequested = true.obs;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName == #setDataSource) {
      final args = invocation.namedArguments;
      resolve = args[#resolveLiveRecoveryUrl] as String? Function(String);
      autoplay = args[#autoplay] as bool;
      pauseGeneration = args[#expectedManualPauseGeneration] as int?;
      return Future<void>.value();
    }
    if (invocation.memberName == #videoPlayerController) return null;
    if (invocation.memberName == #playerStatus) return PlayerStatus.paused;
    return super.noSuchMethod(invocation);
  }
}

class _Room extends LiveRoomController {
  _Room() : super('room');

  final _player = _Player();

  @override
  _Player get plPlayerController => _player;
}

void main() {
  late Directory tempDir;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('pili-live-routes-');
    Hive.init(tempDir.path);
    GStorage.regAdapter();
    GStorage.setting = await Hive.openBox('setting');
    GStorage.video = await Hive.openBox('video');
    GStorage.localCache = await Hive.openBox('localCache');
    GStorage.userInfo = await Hive.openBox<UserInfoData>('userInfo');
    GStorage.historyWord = await Hive.openBox('historyWord');
    GStorage.watchProgress = await Hive.openBox<int>('watchProgress');
    Accounts.account = await Hive.openBox<LoginAccount>('account');
    Get.testMode = true;
    Get.routing.args = 42;
  });

  tearDownAll(() async {
    await Hive.close();
    await tempDir.delete(recursive: true);
  });

  setUp(() {
    VideoUtils.liveCdnUrl = null;
    PlPlayerController.setPlayCallBack(
      null,
      playOwner: (tag: 'room', type: null),
    );
  });
  tearDown(() => PlPlayerController.setPlayCallBack(null));

  final stream = CodecItem(
    codecName: 'avc',
    currentQn: LiveQuality.origin,
    acceptQn: [LiveQuality.origin, LiveQuality.bluRay],
    baseUrl: '/live.flv',
    urlInfo: [
      UrlInfo(host: 'https://a.test', extra: '?sig=a'),
      UrlInfo(host: 'https://a.test', extra: '?sig=duplicate'),
      UrlInfo(host: 'ftp://invalid.test', extra: '?sig=invalid'),
      UrlInfo(host: 'https://b.test', extra: '?sig=b'),
      UrlInfo(host: 'https://c.test', extra: '?sig=c'),
    ],
  );
  const a = 'https://a.test/live.flv?sig=a';
  const b = 'https://b.test/live.flv?sig=b';
  const c = 'https://c.test/live.flv?sig=c';

  test('keeps signatures paired and skips invalid and repeated hosts', () {
    final routes = LiveStreamRoutes(stream, 0, manual: false);
    expect(routes.url, a);
    expect(routes.recover(a), b);
    expect(routes.index, 3);
    expect(routes.recover(a), isNull);
    expect(routes.recover(b), c);
    expect(routes.recover(c), c);
    expect(routes.index, 4);
  });

  test('wraps once from the selected route and resets for a new source', () {
    final routes = LiveStreamRoutes(stream, 4, manual: false);
    expect(routes.recover(c), a);
    expect(routes.recover(a), b);
    expect(routes.recover(b), b);
    final fresh = LiveStreamRoutes(stream, 99, manual: false);
    expect(fresh.index, 0);
    expect(fresh.recover(a), b);
  });

  test('respects manual route and fixed CDN override', () {
    final manual = LiveStreamRoutes(stream, 3, manual: true);
    expect(manual.recover(b), b);
    VideoUtils.liveCdnUrl = 'https://fixed.test';
    final fixed = LiveStreamRoutes(stream, 0, manual: false);
    const url = 'https://fixed.test/live.flv?sig=a';
    expect(fixed.url, url);
    expect(fixed.recover(url), url);
    expect(fixed.index, 0);
  });

  test(
    'room binds source, owner and pause intent to the recovery callback',
    () async {
      final room = _Room()
        ..stream = [
          live.Stream(
            format: [
              Format(codec: [stream]),
            ],
          ),
        ];
      final player = room.plPlayerController;
      await room.initLiveUrl(expectedManualPauseGeneration: 7);
      expect(player.pauseGeneration, 7);
      final old = player.resolve;
      expect(old(a), b);
      expect(room.videoUrl, b);
      expect(room.liveUrlIndex, 3);

      player.playbackRequested.value = false;
      await room.initLiveUrl(liveUrlIndex: 3);
      expect(player.autoplay, isFalse);
      expect(old(b), isNull);
      expect(room.videoUrl, b);
      PlPlayerController.setPlayCallBack(
        null,
        playOwner: (tag: 'other', type: null),
      );
      expect(player.resolve(b), isNull);
      expect(room.initLiveUrl(), isNull);
      expect(room.videoUrl, b);
    },
  );

  test('a cancelled stream open cannot mark the room loaded', () async {
    final room = _Room();
    await room.debugLoadStreamAndRules(() => null, null);
    expect(room.isLoaded.value, isFalse);
  });
}
