import 'dart:async' show StreamSubscription, Timer, unawaited;
import 'dart:convert' show ascii, utf8;
import 'dart:io' show Platform;
import 'dart:math' show max, min;
import 'dart:ui' as ui;

import 'package:PiliPlus/common/assets.dart';
import 'package:PiliPlus/http/browser_ua.dart';
import 'package:PiliPlus/http/constants.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/http/video.dart';
import 'package:PiliPlus/models/common/account_type.dart';
import 'package:PiliPlus/models/common/audio_normalization.dart';
import 'package:PiliPlus/models/common/super_resolution_type.dart';
import 'package:PiliPlus/models/common/video/video_type.dart';
import 'package:PiliPlus/models/user/danmaku_rule.dart';
import 'package:PiliPlus/models/video/play/url.dart';
import 'package:PiliPlus/models_new/video/video_shot/data.dart';
import 'package:PiliPlus/pages/danmaku/danmaku_model.dart';
import 'package:PiliPlus/pages/sponsor_block/block_mixin.dart';
import 'package:PiliPlus/plugin/pl_player/live_playback_recovery.dart';
import 'package:PiliPlus/plugin/pl_player/models/data_source.dart';
import 'package:PiliPlus/plugin/pl_player/models/data_status.dart';
import 'package:PiliPlus/plugin/pl_player/models/double_tap_type.dart';
import 'package:PiliPlus/plugin/pl_player/models/duration.dart';
import 'package:PiliPlus/plugin/pl_player/models/fullscreen_mode.dart';
import 'package:PiliPlus/plugin/pl_player/models/heart_beat_type.dart';
import 'package:PiliPlus/plugin/pl_player/models/hwdec_type.dart';
import 'package:PiliPlus/plugin/pl_player/models/play_repeat.dart';
import 'package:PiliPlus/plugin/pl_player/models/play_status.dart';
import 'package:PiliPlus/plugin/pl_player/models/video_fit_type.dart';
import 'package:PiliPlus/plugin/pl_player/utils/danmaku_options.dart';
import 'package:PiliPlus/plugin/pl_player/utils/fullscreen.dart';
import 'package:PiliPlus/plugin/pl_player/widgets/screenshot_layout.dart';
import 'package:PiliPlus/services/service_locator.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/android/android_helper.dart';
import 'package:PiliPlus/utils/android/bindings.g.dart';
import 'package:PiliPlus/utils/adaptive_playback.dart'
    show AdaptivePlayback, WakelockGateway, WakelockHoldManager;
import 'package:PiliPlus/utils/asset_utils.dart';
import 'package:PiliPlus/utils/desktop/window_controller.dart';
import 'package:PiliPlus/utils/device_utils.dart';
import 'package:PiliPlus/utils/duration_utils.dart';
import 'package:PiliPlus/utils/extension/box_ext.dart';
import 'package:PiliPlus/utils/extension/native_geometry_ext.dart';
import 'package:PiliPlus/utils/extension/num_ext.dart';
import 'package:PiliPlus/utils/feed_back.dart';
import 'package:PiliPlus/utils/global_data.dart';
import 'package:PiliPlus/utils/image_utils.dart';
import 'package:PiliPlus/utils/ios/pip_helper.dart';
import 'package:PiliPlus/utils/page_utils.dart';
import 'package:PiliPlus/utils/path_utils.dart';
import 'package:PiliPlus/utils/platform_utils.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:PiliPlus/utils/utils.dart';
import 'package:archive/archive.dart' show getCrc32;
import 'package:canvas_danmaku/canvas_danmaku.dart';
import 'package:easy_debounce/easy_throttle.dart';
import 'package:flutter/foundation.dart' show kDebugMode, visibleForTesting;
import 'package:flutter/services.dart'
    show DeviceOrientation, HapticFeedback, KeyDownEvent;
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:flutter_volume_controller/flutter_volume_controller.dart';
import 'package:get/get.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:native_device_orientation/native_device_orientation.dart';
import 'package:nativeapi/nativeapi.dart' as nativeapi show Size, Rectangle;
import 'package:path/path.dart' as path;
import 'package:screen_brightness_platform_interface/screen_brightness_platform_interface.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:window_manager/window_manager.dart';

/// Default [WakelockGateway] backed by the wakelock_plus plugin.
class WakelockPlusGateway implements WakelockGateway {
  const WakelockPlusGateway();

  @override
  Future<void> enable() => WakelockPlus.enable();

  @override
  Future<void> disable() => WakelockPlus.disable();
}

typedef PlayCallback = Future<void>? Function();
typedef PlayerErrorCallback = bool Function(String event);
typedef PlayOwner = ({String tag, Type? type});

class PlPlayerController with BlockConfigMixin, AudioNormalizationMixin {
  Player? _videoPlayerController;
  VideoController? _videoController;

  static PlPlayerController? _instance;

  PlayerStatus playerStatus = .paused;

  final Rx<DataStatus> dataStatus = Rx(.none);
  final RxBool playbackRequested = true.obs;
  int manualPauseGeneration = 0;

  Duration? seekToPos;
  bool hasToasted = false;
  final RxBool isSeeking = false.obs;

  final RxInt position = RxInt(0);
  final RxInt seekPosition = RxInt(0);
  int get progress =>
      isSeeking.value && hoverDx == null ? seekPosition.value : position.value;

  int get positionInMilliseconds => currentPosition.inMilliseconds;
  Duration get currentPosition => AdaptivePlayback.protectPendingResumePosition(
    reported:
        videoPlayerController?.state.position ??
        Duration(seconds: position.value),
    pending: _pendingResumeCid == cid ? _pendingResumePosition : null,
  );
  Duration? _rebuildPosition;
  int? _rebuildCid;
  int? _activeCid;
  Duration? _pendingResumePosition;
  int? _pendingResumeCid;
  int _mediaOpenGeneration = 0;
  int _openedMediaGeneration = 0;
  bool _completionEventArmed = false;
  bool get _isReplacingMedia => _mediaOpenGeneration != _openedMediaGeneration;
  bool _preserveRebuildPosition = false;

  final RxInt buffered = RxInt(0);
  Duration get currentBuffered =>
      _videoPlayerController?.state.buffer ?? Duration(seconds: buffered.value);

  final RxInt duration = RxInt(0);

  int durationInMilliseconds = 0;

  void updateDuration(Duration value) {
    duration.value = value.inSeconds;
    durationInMilliseconds = value.inMilliseconds;
  }

  int _playerCount = 0;

  late double lastPlaybackSpeed = 1.0;
  final RxDouble _playbackSpeed = Pref.playSpeedDefault.obs;
  late final RxDouble _longPressSpeed = Pref.longPressSpeedDefault.obs;

  final RxDouble volume = RxDouble(
    PlatformUtils.isDesktop ? Pref.desktopVolume : 1.0,
  );
  final setSystemBrightness = Pref.setSystemBrightness;

  final RxDouble brightness = (-1.0).obs;

  final RxBool showControls = false.obs;

  final RxBool showBrightnessStatus = false.obs;

  final RxBool longPressStatus = false.obs;

  final RxBool controlsLock = false.obs;

  final RxBool isFullScreen = false.obs;
  bool isLive = false;
  String? Function(String currentUrl)? _resolveLiveRecoveryUrl;
  LivePlaybackRecovery? _liveRecovery;
  PlayOwner? _liveOwner;

  bool _isVertical = false;

  final Rx<VideoFitType> videoFit = Rx(.contain);
  PlayerErrorCallback? onPlayerError;

  late final RxBool continuePlayInBackground =
      Pref.continuePlayInBackground.obs;

  bool _autoPlay = false;
  bool _isInBackground = false;
  bool _wasPlayingOnEnterBackground = false;
  bool _temporarilyPaused = false;
  bool _hasStartedPlayback = false;
  bool _backgroundReconnectRefreshing = false;
  Duration _lastBackgroundReconnectPosition = Duration.zero;
  Timer? _backgroundReconnectTimer;
  Timer? _playbackRecoveryTimer;
  bool _playbackRecoveryActionRunning = false;

  // 记录历史记录
  int? _aid;
  String? _bvid;
  int? cid;
  int? _epid;
  int? _seasonId;
  int? _pgcType;
  VideoType _videoType = VideoType.ugc;
  int _heartDuration = 0;
  int? width;
  int? height;

  late final tryLook = !Accounts.get(AccountType.video).isLogin && Pref.p1080;

  late DataSource dataSource;

  Timer? _timer;
  StreamSubscription? _subForSeek;
  // Diagnostics: log the first reported position after each VOD open.
  int? _resumeProbeCid;
  Duration? _resumeProbeTarget;

  Box setting = GStorage.setting;

  // final Durations durations;

  String get bvid => _bvid!;

  /// 视频播放速度
  double get playbackSpeed => _playbackSpeed.value;

  // 长按倍速
  double get longPressSpeed => _longPressSpeed.value;

  /// [videoPlayerController] instance of Player
  Player? get videoPlayerController => _videoPlayerController;

  @visibleForTesting
  void debugAttachPlayer(Player player) {
    _videoPlayerController = player;
    _startListeners(player);
  }

  /// [videoController] instance of Player
  VideoController? get videoController => _videoController;

  bool isMuted = false;

  /// 听视频
  late final RxBool onlyPlayAudio = false.obs;

  /// 镜像
  late final RxBool flipX = false.obs;

  late final RxBool flipY = false.obs;

  final RxBool isBuffering = true.obs;
  final RxBool presentationStalled = false.obs;

  /// 全屏方向
  // ignore: unnecessary_getters_setters
  bool get isVertical => _isVertical;

  set isVertical(bool value) {
    _isVertical = value;
  }

  /// 弹幕开关
  late final RxBool enableShowDanmaku = Pref.enableShowDanmaku.obs;
  late final RxBool enableShowLiveDanmaku = Pref.enableShowLiveDanmaku.obs;
  RxBool get enableShowDanmakuAdaptive =>
      isLive ? enableShowLiveDanmaku : enableShowDanmaku;

  late final bool autoPiP = Pref.autoPiP;
  bool get isPipMode =>
      (Platform.isAndroid && AndroidHelper.isPipMode) ||
      (PlatformUtils.isDesktop && isDesktopPip);
  late bool isDesktopPip = false;
  late nativeapi.Rectangle _lastWindowBounds;
  static nativeapi.Rectangle? _lastPipBounds;

  nativeapi.Rectangle _adjustPipBounds(
    nativeapi.Rectangle lastRect,
    nativeapi.Size size,
    double aspectRatio,
  ) {
    final lastSize = lastRect.size;
    final lastOrientation = lastSize.orientation;
    final orientation = size.orientation;

    if (lastOrientation != orientation) {
      final double width, height;
      switch (orientation) {
        case .portrait:
          if (lastSize.width > size.height) {
            height = min(lastSize.width, _lastWindowBounds.size.height);
            width = height * aspectRatio;
          } else {
            height = size.height;
            width = size.width;
          }
        case .landscape:
          if (lastSize.height > size.width) {
            width = lastSize.height;
            height = width / aspectRatio;
          } else {
            height = size.height;
            width = size.width;
          }
      }

      return _lastPipBounds = nativeapi.Rectangle(
        x: lastRect.x,
        y: lastRect.y,
        width: width,
        height: height,
      );
    }
    return _lastPipBounds = nativeapi.Rectangle(
      x: lastRect.x,
      y: lastRect.y,
      width: lastSize.width,
      height: lastSize.width / aspectRatio,
    );
  }

  bool updatePipBounds(Window window) {
    if (isDesktopPip) {
      _lastPipBounds = window.bounds;
      return true;
    }
    return false;
  }

  late final showWindowTitleBar = Pref.showWindowTitleBar;
  late final RxBool isAlwaysOnTop = false.obs;
  void setAlwaysOnTop(bool value, {Window? window}) {
    window ??= WindowController.instance.window;
    if (window == null) return;

    isAlwaysOnTop.value = value;
    window.isAlwaysOnTop = value;
  }

  void exitDesktopPip() {
    final window = WindowController.instance.window;
    if (window == null) return;

    isDesktopPip = false;
    isFullScreen.value = false;
    if (showWindowTitleBar) window.titleBarStyle = .normal;
    window
      ..minimumSize = DeviceUtils.desktopMinSize
      ..bounds = _lastWindowBounds
      ..aspectRatio = 0;
    setAlwaysOnTop(false, window: window);
  }

  void enterDesktopPip() {
    final window = WindowController.instance.window;
    if (window == null) return;

    if (isFullScreen.value) return;

    isDesktopPip = true;
    isFullScreen.value = true;

    _lastWindowBounds = window.bounds;

    if (showWindowTitleBar) window.titleBarStyle = .hidden;

    const shortSide = 280.0;
    const minShortSide = 160.0;
    final nativeapi.Size size;
    final nativeapi.Size minimumSize;
    final state = videoPlayerController!.state;
    int width = state.width;
    int height = state.height;
    if (width == 0) width = this.width ?? 16;
    if (height == 0) height = this.height ?? 9;
    final aspectRatio = width / height;
    if (height > width) {
      size = nativeapi.Size(width: shortSide, height: shortSide / aspectRatio);
      minimumSize = nativeapi.Size(
        width: minShortSide,
        height: minShortSide / aspectRatio,
      );
    } else {
      size = nativeapi.Size(width: shortSide * aspectRatio, height: shortSide);
      minimumSize = nativeapi.Size(
        width: minShortSide * aspectRatio,
        height: minShortSide,
      );
    }

    window.minimumSize = minimumSize;
    setAlwaysOnTop(true, window: window);
    if (_lastPipBounds != null) {
      window.bounds = _adjustPipBounds(_lastPipBounds!, size, aspectRatio);
    } else {
      window.contentSize = size;
    }
    window.aspectRatio = aspectRatio;
  }

  void toggleDesktopPip() {
    if (isDesktopPip) {
      exitDesktopPip();
    } else {
      enterDesktopPip();
    }
  }

  late bool _isAutoEnterPip = false;
  bool get isAutoEnterPip => _isAutoEnterPip;

  static bool get _isCurrVideoPage {
    final routing = Get.routing;
    if (routing.route is! GetPageRoute) {
      return false;
    }
    return _isVideoPage(routing.current);
  }

  static bool _isVideoPage(String routeName) {
    return routeName == '/videoV' || routeName == '/liveRoom';
  }

  void enterPip({bool autoEnter = false}) {
    if (videoPlayerController case NativePlayer(:final state)) {
      if (Platform.isIOS) {
        if (videoController?.id.value case final textureId?) {
          IOSPipHelper.enter(
            textureId,
            width: state.width == 0 ? width : state.width,
            height: state.height == 0 ? height : state.height,
            autoEnter: autoEnter,
            state: _iosPipState(state),
          );
        }
        return;
      }
      PageUtils.enterPip(
        autoEnter: autoEnter,
        width: state.width == 0 ? width : state.width,
        height: state.height == 0 ? height : state.height,
        isLive: isLive,
        isPlaying: playerStatus.isPlaying,
      );
    }
  }

  void _disableAutoEnterPip() {
    if (_isAutoEnterPip) {
      if (Platform.isIOS) {
        IOSPipHelper.disableAutoEnter();
      } else {
        PiliAndroidHelper.disableAutoEnterPip();
      }
    }
  }

  Map<String, Object> _iosPipState(PlayerState state, [Duration? position]) {
    return {
      'isPlaying': playerStatus.isPlaying,
      'isBuffering': isBuffering.value,
      'isLive': isLive,
      'position': (position ?? state.position).inMilliseconds,
      'duration': durationInMilliseconds,
      'speed': state.rate,
    };
  }

  void _updateIOSPip([Duration? position]) {
    if (Platform.isIOS && IOSPipHelper.needsUpdate) {
      if (_videoPlayerController case final player?) {
        IOSPipHelper.update(_iosPipState(player.state, position));
      }
    }
  }

  // 弹幕相关配置
  late final enableTapDm = PlatformUtils.isMobile && Pref.enableTapDm;
  late final enableTwoFingerDoubleTapDm =
      PlatformUtils.isMobile && Pref.enableTwoFingerDoubleTapDm;
  late RuleFilter filters = Pref.danmakuFilterRule;
  // 关联弹幕控制器
  DanmakuController<DanmakuExtra>? danmakuController;
  bool showDanmaku = true;
  Set<int> dmState = <int>{};
  late final mergeDanmaku = Pref.mergeDanmaku;
  late final String midHash = getCrc32(
    ascii.encode(Accounts.main.mid.toString()),
    0,
  ).toRadixString(16);
  late final RxDouble danmakuOpacity = Pref.danmakuOpacity.obs;

  late List<double> speedList = Pref.speedList;
  late bool enableAutoLongPressSpeed = Pref.enableAutoLongPressSpeed;
  late final showControlDuration = Pref.enableLongShowControl
      ? const Duration(seconds: 30)
      : const Duration(seconds: 3);
  // 字幕
  late double subtitleFontScale = Pref.subtitleFontScale;
  late double subtitleFontScaleFS = Pref.subtitleFontScaleFS;
  late int subtitlePaddingH = Pref.subtitlePaddingH;
  int? tmpSubtitlePaddingB;
  late int subtitlePaddingB = Pref.subtitlePaddingB;
  late double subtitleBgOpacity = Pref.subtitleBgOpacity;
  final bool showVipDanmaku = Pref.showVipDanmaku; // loop unswitching
  late double subtitleStrokeWidth = Pref.subtitleStrokeWidth;
  late int subtitleFontWeight = Pref.subtitleFontWeight;

  // settings
  late final showFSActionItem = Pref.showFSActionItem;
  late final enableShrinkVideoSize = Pref.enableShrinkVideoSize;
  late final darkVideoPage = Pref.darkVideoPage;
  late final enableSlideVolumeBrightness = Pref.enableSlideVolumeBrightness;
  late final enableSlideFS = Pref.enableSlideFS;
  late final enableScrollVolume = Pref.enableScrollVolume;
  late final enableDragSubtitle = Pref.enableDragSubtitle;
  late final fastForBackwardInSeconds = Pref.fastForBackwardDuration;
  late final fastForBackwardDuration = Duration(
    seconds: fastForBackwardInSeconds,
  );

  late final horizontalSeasonPanel = Pref.horizontalSeasonPanel;
  late final preInitPlayer = Pref.preInitPlayer;
  late final showRelatedVideo = Pref.showRelatedVideo;
  late final showVideoReply = Pref.showVideoReply;
  late final showBangumiReply = Pref.showBangumiReply;
  late final reverseFromFirst = Pref.reverseFromFirst;
  late final horizontalPreview = Pref.horizontalPreview;
  late final showDmChart = Pref.showDmChart;
  late final showViewPoints = Pref.showViewPoints;
  late final showFsScreenshotBtn = Pref.showFsScreenshotBtn;
  late final showFsLockBtn = Pref.showFsLockBtn;
  late final keyboardControl = Pref.keyboardControl;
  late final uiScale = Pref.uiScale;

  late final bool autoEnterFullScreen = Pref.autoEnterFullScreen;
  late final bool autoExitFullscreen = Pref.autoExitFullscreen;
  late final bool autoPlayEnable = Pref.autoPlayEnable;
  late final bool enableVerticalExpand = Pref.enableVerticalExpand;
  late final bool pipNoDanmaku = Pref.pipNoDanmaku;

  late final bool tempPlayerConf = Pref.tempPlayerConf;

  late int? cacheVideoQa = PlatformUtils.isMobile || Platform.isLinux
      ? null
      : Pref.defaultVideoQa;
  late int cacheAudioQa = Pref.defaultAudioQa;

  /// Evaluated on every heartbeat instead of once per controller: the shared
  /// controller can outlive a login, account switch or history-pause change,
  /// and a stale `false` silently dropped all progress reports.
  bool get enableHeart => Accounts.canRecordHistory;
  late final String? hwdec = Pref.adaptivePlayback
      ? HwDecType.autoSafe.hwdec
      : Pref.enableHA
      ? Pref.hardwareDecoding
      : null;

  late final progressType = Pref.btmProgressBehavior;
  late final enableQuickDouble = Pref.enableQuickDouble;
  late final fullScreenGestureReverse = Pref.fullScreenGestureReverse;

  late final isRelative = Pref.useRelativeSlide;
  late final offset = isRelative
      ? Pref.sliderDuration / 100
      : Pref.sliderDuration * 1000;

  num get sliderScale => isRelative ? durationInMilliseconds * offset : offset;

  // 播放顺序相关
  late PlayRepeat playRepeat = Pref.playRepeat;

  TextStyle get subTitleStyle => TextStyle(
    height: 1.5,
    fontSize:
        16 * (isFullScreen.value ? subtitleFontScaleFS : subtitleFontScale),
    letterSpacing: 0.1,
    wordSpacing: 0.1,
    color: Colors.white,
    fontWeight: FontWeight.values[subtitleFontWeight],
    backgroundColor: subtitleBgOpacity == 0
        ? null
        : Colors.black.withValues(alpha: subtitleBgOpacity),
  );

  late final Rx<SubtitleViewConfiguration> subtitleConfig = getSubConfig.obs;

  SubtitleViewConfiguration get getSubConfig {
    final subTitleStyle = this.subTitleStyle;
    return SubtitleViewConfiguration(
      style: subTitleStyle,
      strokeStyle: subtitleBgOpacity == 0
          ? subTitleStyle.copyWith(
              color: null,
              background: null,
              backgroundColor: null,
              foreground: Paint()
                ..color = Colors.black
                ..style = PaintingStyle.stroke
                ..strokeWidth = subtitleStrokeWidth,
            )
          : null,
      padding: EdgeInsets.only(
        left: subtitlePaddingH.toDouble(),
        right: subtitlePaddingH.toDouble(),
        bottom: subtitlePaddingB.toDouble(),
      ),
      textScaleFactor: 1,
    );
  }

  void updateSubtitleStyle() {
    subtitleConfig.value = getSubConfig;
  }

  void onUpdatePadding(EdgeInsets padding) {
    tmpSubtitlePaddingB = null;
    subtitlePaddingB = padding.bottom.round().clamp(0, 200);
    updateSubtitleStyle();
    putSubtitleSettings();
  }

  static PlPlayerController? get instance => _instance;

  static bool instanceExists() {
    return _instance != null;
  }

  static void setPlayCallBack(
    PlayCallback? playCallBack, {
    PlayOwner? playOwner,
  }) {
    _playCallBack = playCallBack;
    _playOwner = playOwner;
  }

  static PlayOwner? _playOwner;
  static PlayOwner? get playOwner => _playOwner;
  static PlayCallback? _playCallBack;

  static Future<void>? playIfExists() {
    return _playCallBack?.call();
  }

  // try to get PlayerStatus
  static PlayerStatus? getPlayerStatusIfExists() {
    return _instance?.playerStatus;
  }

  static Future<void>? pauseIfExists({
    bool notify = true,
    bool isInterrupt = false,
  }) {
    // A notification/media-button pause can arrive while buffering has already
    // made the native player report paused. Still record the user's intent so
    // reconnect and interruption recovery cannot start playback again.
    return _instance?.pause(notify: notify, isInterrupt: isInterrupt);
  }

  static Future<void>? seekToIfExists(Duration position) {
    return _instance?.seekTo(position);
  }

  static double? getVolumeIfExists() {
    return _instance?.volume.value;
  }

  static Future<void>? setVolumeIfExists(
    double volumeNew, {
    bool showIndicator = true,
  }) {
    return _instance?.setVolume(volumeNew, showIndicator: showIndicator);
  }

  Box video = GStorage.video;

  bool visible = true;

  DeviceOrientation? _orientation;
  late final checkIsAutoRotate = Platform.isAndroid && mode != .gravity;
  StreamSubscription<OrientationParams>? _orientationListener;

  void _stopOrientationListener() {
    _orientationListener?.cancel();
    _orientationListener = null;
  }

  void _onOrientationChanged(OrientationParams param) {
    _orientation = param.orientation;
    if (Platform.isIOS && !visible) return;
    if (controlsLock.value) return;
    final orientation = param.orientation;
    final isFullScreen = this.isFullScreen.value;
    if (checkIsAutoRotate &&
        param.isAutoRotate != true &&
        (!isFullScreen ||
            _isVertical ||
            orientation == .portraitUp ||
            orientation == .portraitDown)) {
      return;
    }
    switch (orientation) {
      case .portraitUp:
        if (!horizontalScreen && !_isVertical && isFullScreen) {
          if (!isManualFS) {
            triggerFullScreen(status: false, orientation: orientation);
          }
        } else {
          portraitUpMode();
        }
      case .portraitDown:
        if (!horizontalScreen) return;
        portraitDownMode();
      case .landscapeLeft:
        if (!horizontalScreen && !isFullScreen) {
          triggerFullScreen(orientation: orientation, isManualFS: false);
        } else {
          landscapeLeftMode();
        }
      case .landscapeRight:
        if (!horizontalScreen && !isFullScreen) {
          triggerFullScreen(orientation: orientation, isManualFS: false);
        } else {
          landscapeRightMode();
        }
    }
  }

  // 添加一个私有构造函数
  PlPlayerController._() {
    if (PlatformUtils.isMobile && !DeviceUtils.isChromeOS) {
      _orientationListener = NativeDeviceOrientationPlatform.instance
          .onOrientationChanged(
            checkIsAutoRotate: checkIsAutoRotate,
            angleDegrees: Platform.isAndroid ? Pref.angleDegrees : null,
          )
          .listen(_onOrientationChanged);
    }

    if (Platform.isAndroid && autoPiP) {
      if (DeviceUtils.sdkInt < 31) {
        final func = Runnable.implement($Runnable(run: _onUserLeaveHint));
        AndroidHelper$ToDart.onUserLeaveHint = func;
        func.release();
      } else {
        _isAutoEnterPip = true;
      }
    } else if (Platform.isIOS && autoPiP && IOSPipHelper.isAvailable) {
      _isAutoEnterPip = true;
    }
  }

  void _onUserLeaveHint() {
    if (playerStatus.isPlaying && _isCurrVideoPage) {
      enterPip();
    }
  }

  // 获取实例 传参
  static PlPlayerController getInstance({bool isLive = false}) {
    // 如果实例尚未创建，则创建一个新实例
    return (_instance ??= PlPlayerController._())
      ..isLive = isLive
      .._playerCount += 1;
  }

  bool _processing = false;
  bool get processing => _processing;

  // offline
  bool get isFileSource => dataSource is FileSource;

  // 初始化资源
  Future<void> setDataSource(
    DataSource dataSource, {
    bool isLive = false,
    String? Function(String currentUrl)? resolveLiveRecoveryUrl,
    LivePlaybackRecovery? liveRecovery,
    bool autoplay = true,
    // 初始化播放位置
    Duration? seekTo,
    // 初始化播放速度
    double speed = 1.0,
    int? width,
    int? height,
    Duration? duration,
    // 方向
    bool? isVertical,
    // 记录历史记录
    int? aid,
    String? bvid,
    int? cid,
    int? epid,
    int? seasonId,
    int? pgcType,
    VideoType? videoType,
    VoidCallback? onInit,
    Volume? volume,
    bool autoFullScreenFlag = false,
    int? expectedManualPauseGeneration,
    int? rotate,
  }) async {
    _cancelPlaybackRecoveryWatch();
    _resolveLiveRecoveryUrl = isLive ? resolveLiveRecoveryUrl : null;
    _liveRecovery = isLive ? liveRecovery ?? LivePlaybackRecovery() : null;
    _liveOwner = isLive ? playOwner : null;
    final mediaOpenGeneration = ++_mediaOpenGeneration;
    _lastNotifiedPlaying = null;
    _completionEventArmed = false;
    _hasStartedPlayback = false;
    final autoplayGeneration =
        expectedManualPauseGeneration ?? manualPauseGeneration;
    if (expectedManualPauseGeneration == null ||
        expectedManualPauseGeneration == manualPauseGeneration) {
      playbackRequested.value = autoplay;
    }
    _checkpointForRebuild();
    final resumeAt = isLive
        ? null
        : AdaptivePlayback.rebuildResumePosition(
            checkpointCid: _rebuildCid,
            targetCid: cid,
            checkpoint: _rebuildPosition,
            requested: seekTo,
          );
    _setPendingResume(cid, resumeAt);
    _preserveRebuildPosition =
        resumeAt != null && resumeAt > Duration.zero && _rebuildCid == cid;
    if (!isLive) {
      _resumeProbeCid = cid;
      _resumeProbeTarget = resumeAt;
      Utils.reportLog(
        () =>
            'Resume: setDataSource cid=$cid requestedMs=${seekTo?.inMilliseconds} '
            'checkpointCid=$_rebuildCid checkpointMs=${_rebuildPosition?.inMilliseconds} '
            '-> resumeAtMs=${resumeAt?.inMilliseconds}',
      );
    }
    try {
      _processing = true;
      this.isLive = isLive;
      _videoType = videoType ?? VideoType.ugc;
      this.width = width;
      this.height = height;
      this.dataSource = dataSource;
      _autoPlay = autoplay;
      // 初始化数据加载状态
      dataStatus.value = DataStatus.loading;
      // 初始化全屏方向
      _isVertical = isVertical ?? false;
      _aid = aid;
      _bvid = bvid;
      this.cid = cid;
      _epid = epid;
      _seasonId = seasonId;
      _pgcType = pgcType;

      if (showSeekPreview) {
        _clearPreview();
      }
      cancelLongPressTimer();
      // Native open replaces the previous stream itself. During automatic
      // recovery, reserve the interruption flag for actual focus/lifecycle loss.
      if (liveRecovery == null &&
          _videoPlayerController != null &&
          _videoPlayerController!.state.playing) {
        await pause(notify: false, isInterrupt: true);
      }

      if (_playerCount == 0 || mediaOpenGeneration != _mediaOpenGeneration) {
        return;
      }
      // 配置Player 音轨、字幕等等
      final opened = await _createVideoController(
        dataSource,
        resumeAt,
        volume,
        mediaOpenGeneration,
        startDuringOpen: AdaptivePlayback.shouldStartMediaDuringOpen(
          autoplay: autoplay,
          playbackRequested: playbackRequested.value,
          pauseGenerationAtStart: autoplayGeneration,
          currentPauseGeneration: manualPauseGeneration,
        ),
        rotate: rotate,
      );
      if (!opened || mediaOpenGeneration != _mediaOpenGeneration) return;
      _activeCid = cid;
      _clearRebuildCheckpoint();

      if (_playerCount == 0) {
        _removeListeners();
        _videoPlayerController?.dispose();
        _videoPlayerController = null;
        _videoController = null;
        return;
      }

      updateDuration(duration ?? _videoPlayerController!.state.duration);
      position.value = buffered.value = resumeAt?.inSeconds ?? 0;

      dataStatus.value = .loaded;
      // The old media can emit completed/paused while Player.open replaces it.
      // Only accept stream events after the latest open has taken ownership.
      _openedMediaGeneration = mediaOpenGeneration;
      _syncWakelock();

      if (autoFullScreenFlag && autoEnterFullScreen) {
        triggerFullScreen(status: true);
      }

      _reconcileNativePlaying('open');
      await _initializePlayer(
        autoplayGeneration,
        mediaOpenGeneration,
        recoveringLive: liveRecovery != null,
      );
      _reconcileNativePlaying('init');
      onInit?.call();
    } catch (err, stackTrace) {
      if (mediaOpenGeneration == _mediaOpenGeneration) {
        dataStatus.value = DataStatus.error;
        _openedMediaGeneration = mediaOpenGeneration;
        _syncWakelock();
      }
      if (kDebugMode) {
        debugPrint(stackTrace.toString());
        debugPrint('plPlayer err:  $err');
      }
    } finally {
      if (mediaOpenGeneration == _mediaOpenGeneration) {
        _processing = false;
        if (isLive && playbackRequested.value && _playerCount > 0) {
          _startPlaybackRecoveryWatch();
        }
      }
    }
  }

  String? shadersDirPath;
  Future<String> get copyShadersToExternalDirectory async {
    if (shadersDirPath != null) {
      return shadersDirPath!;
    }

    return shadersDirPath = await AssetUtils.getOrCopy(
      'assets/shaders',
      Assets.mpvAnime4KShaders.followedBy(Assets.mpvAnime4KShadersLite),
      path.join(appSupportDirPath, 'anime_shaders'),
    );
  }

  late final isAnim = _pgcType == 1 || _pgcType == 4;
  late final Rx<SuperResolutionType> superResolutionType =
      (isAnim ? Pref.superResolutionType : SuperResolutionType.disable).obs;
  Future<void> setShader([SuperResolutionType? type, NativePlayer? pp]) async {
    if (type == null) {
      type = superResolutionType.value;
    } else {
      superResolutionType.value = type;
      if (isAnim && !tempPlayerConf) {
        setting.put(SettingBoxKey.superResolutionType, type.index);
      }
    }
    pp ??= _videoPlayerController!;
    switch (type) {
      case SuperResolutionType.disable:
        return pp.command(const ['change-list', 'glsl-shaders', 'clr', '']);
      case SuperResolutionType.efficiency:
        return pp.command([
          'change-list',
          'glsl-shaders',
          'set',
          PathUtils.buildShadersAbsolutePath(
            await copyShadersToExternalDirectory,
            Assets.mpvAnime4KShadersLite,
          ),
        ]);
      case SuperResolutionType.quality:
        return pp.command([
          'change-list',
          'glsl-shaders',
          'set',
          PathUtils.buildShadersAbsolutePath(
            await copyShadersToExternalDirectory,
            Assets.mpvAnime4KShaders,
          ),
        ]);
    }
  }

  Future<Player> _initPlayer() async {
    assert(_videoPlayerController == null);
    final opt = {
      'video-sync': Pref.videoSync,
      if (PlatformUtils.isMobile) 'network-timeout': '15',
      if (Platform.isAndroid) 'ao': Pref.audioOutput,
    };
    final autosync = Pref.autosync;
    if (autosync != '0') {
      opt['autosync'] = autosync;
    }

    final player = await Player.create(
      configuration: PlayerConfiguration(
        logLevel: kDebugMode ? .warn : .error,
        options: opt,
      ),
    );

    // >100% 的音量走 af 增益+限幅，避免直接放大 mpv volume 导致削波
    await setVolumeCapped(
      player,
      PlatformUtils.isMobile ? Pref.playerVolume / 100 : volume.value,
    );

    assert(_videoController == null);

    _videoController = await VideoController.create(
      player,
      configuration: VideoControllerConfiguration(
        enableHardwareAcceleration: hwdec != null,
        androidAttachSurfaceAfterVideoParameters: false,
        hwdec: hwdec,
      ),
    );

    if (Platform.isAndroid) {
      // Avoid sizing the surface using mpv's idle window between media loads.
      player.setProperty('force-window', 'no');
    }

    player.setMediaHeader(userAgent: BrowserUa.pc, referer: HttpString.baseUrl);

    _startListeners(player);

    return player;
  }

  late final buffer = Pref.initBuffer(_playbackSpeed.value);

  // 配置播放器
  Future<bool> _createVideoController(
    DataSource dataSource,
    Duration? seekTo,
    Volume? volume,
    int mediaOpenGeneration, {
    required bool startDuringOpen,
    int? rotate,
  }) async {
    isBuffering.value = false;
    _heartDuration = 0;
    // 初始化时清空弹幕，防止上次重叠
    danmakuController?.clear();

    var player = _videoPlayerController;

    if (player == null) {
      player = await _initPlayer();
      if (_playerCount == 0) {
        _removeListeners();
        player.dispose();
        player = null;
        _videoController = null;
        return false;
      }
      _videoPlayerController = player;
      if (isAnim && superResolutionType.value != .disable) {
        await setShader();
      }
    }

    if (mediaOpenGeneration != _mediaOpenGeneration) return false;

    final Map<String, String> extras = {};

    if (dataSource is FileSource) {
      extras['cache'] = 'no';
    } else {
      if (isLive) {
        extras.addAll(Pref.initLiveBuffer());
      } else {
        final bandwidth = dataSource is NetworkSource
            ? dataSource.bandwidth
            : null;
        extras.addAll(Pref.initBuffer(_playbackSpeed.value, bandwidth));
      }
    }
    if (rotate != null) extras['video-rotate'] = rotate.toString();

    String video = dataSource.videoSource;
    if (dataSource.audioSource case final audio? when (audio.isNotEmpty)) {
      if (onlyPlayAudio.value) {
        video = audio;
      } else {
        // dely_open need provide length
        video =
            ('edl://'
            '!no_chapters;'
            // '!delay_open,media_type=video;'
            '%${isFileSource ? utf8.encode(video).length : video.length}%$video;'
            '!new_stream;!no_chapters;'
            // '!delay_open,media_type=audio;'
            '%${isFileSource ? utf8.encode(audio).length : audio.length}%$audio');
      }
      audioFilterExtras(volume, map: extras);
    }

    assert(!isLive || seekTo == null);
    await player.open(
      Media(
        video,
        start: seekTo,
        extras: extras.isEmpty ? null : extras,
      ),
      // Opening an autoplay source paused lets mpv aggressively fill its full
      // demuxer cache before setDataSource can call play(). Start immediately
      // instead; cache-pause-initial=no then needs only demux/probe data before
      // the first frame, matching the official client's low-data startup.
      play: startDuringOpen,
    );
    return mediaOpenGeneration == _mediaOpenGeneration;
  }

  void _checkpointForRebuild() {
    final currentPosition =
        _videoPlayerController?.state.position ??
        Duration(seconds: position.value);
    if (_activeCid == null ||
        currentPosition <= Duration.zero ||
        playerStatus.isCompleted) {
      return;
    }
    if (_rebuildCid == _activeCid && _rebuildPosition == currentPosition) {
      return;
    }
    _rebuildCid = _activeCid;
    _rebuildPosition = currentPosition;
    Utils.reportLog(
      () =>
          'AdaptiveRebuild checkpoint cid=$_activeCid positionMs=${currentPosition.inMilliseconds}',
    );
    makeHeartBeat(currentPosition.inSeconds, type: .status, isManual: true);
  }

  void _clearRebuildCheckpoint() {
    _rebuildCid = null;
    _rebuildPosition = null;
    _preserveRebuildPosition = false;
  }

  void _setPendingResume(int? targetCid, Duration? position) {
    if (targetCid != null && position != null && position > Duration.zero) {
      _pendingResumeCid = targetCid;
      _pendingResumePosition = position;
    } else {
      _clearPendingResume();
    }
  }

  void _clearPendingResume() {
    _pendingResumeCid = null;
    _pendingResumePosition = null;
  }

  Future<void> _reopenLive(String url, {LivePlaybackRecovery? recovery}) =>
      setDataSource(
        NetworkSource(videoSource: url, audioSource: null),
        isLive: true,
        isVertical: isVertical,
        autoplay: playbackRequested.value,
        expectedManualPauseGeneration: manualPauseGeneration,
        resolveLiveRecoveryUrl: _resolveLiveRecoveryUrl,
        liveRecovery: recovery,
      );

  Future<void>? refreshPlayer() {
    if (isLive) {
      if (_liveRecovery == null || processing || _liveOwner != playOwner) {
        return null;
      }
      return _reopenLive(dataSource.videoSource);
    }
    if (dataSource is FileSource) {
      return null;
    }
    if (_videoPlayerController case final ctr? when (ctr.current.isNotEmpty)) {
      _checkpointForRebuild();
      _preserveRebuildPosition = _rebuildPosition != null;
      final resumeAt = AdaptivePlayback.rebuildResumePosition(
        checkpointCid: _rebuildCid,
        targetCid: cid,
        checkpoint: _rebuildPosition,
        requested: ctr.state.position,
      );
      final autoplay = playbackRequested.value;
      final pauseGeneration = manualPauseGeneration;
      final startDuringOpen =
          AdaptivePlayback.shouldAutoplayAfterAsyncOperation(
            autoplay: autoplay,
            playbackRequested: playbackRequested.value,
            pauseGenerationAtStart: pauseGeneration,
            currentPauseGeneration: manualPauseGeneration,
          );
      return ctr
          .open(
            ctr.current.last.copyWith(start: resumeAt),
            play: startDuringOpen,
          )
          .then((_) async {
            if (AdaptivePlayback.shouldAutoplayAfterAsyncOperation(
              autoplay: autoplay,
              playbackRequested: playbackRequested.value,
              pauseGenerationAtStart: pauseGeneration,
              currentPauseGeneration: manualPauseGeneration,
            )) {
              await play(recoverIfStalled: false);
            } else {
              await pause(notify: false, isInterrupt: true);
            }
          })
          .whenComplete(_clearRebuildCheckpoint);
    }
    return null;
  }

  // 开始播放
  Future<void> stopCurrentSource() async {
    _cancelPlaybackRecoveryWatch();
    _checkpointForRebuild();
    _preserveRebuildPosition = _rebuildPosition != null;
    try {
      await _videoPlayerController?.stop();
    } catch (_) {}
  }

  Future<void> _initializePlayer(
    int autoplayGeneration,
    int generation, {
    required bool recoveringLive,
  }) async {
    if (_instance == null) return;
    // 设置倍速
    if (_videoPlayerController != null) {
      final speed = isLive ? 1.0 : playbackSpeed;
      if (_videoPlayerController!.state.rate != speed) {
        await setPlaybackSpeed(speed);
      }
    }
    if (generation != _mediaOpenGeneration) return;
    if (recoveringLive &&
        (_liveOwner != playOwner ||
            _temporarilyPaused ||
            (_isInBackground && !continuePlayInBackground.value))) {
      await pause(notify: false, isInterrupt: true);
      return;
    }
    _initVideoFit();

    // 自动播放
    if (AdaptivePlayback.shouldAutoplayAfterAsyncOperation(
      autoplay: _autoPlay,
      playbackRequested: playbackRequested.value,
      pauseGenerationAtStart: autoplayGeneration,
      currentPauseGeneration: manualPauseGeneration,
    )) {
      playIfExists();
      // await play(duration: duration);
    } else {
      await pause(notify: false, isInterrupt: true);
    }
  }

  /// Seam for tests: replace with a recording fake before driving player
  /// events so wakelock enable/disable sequences can be asserted.
  WakelockGateway wakelockGateway = const WakelockPlusGateway();
  WakelockHoldManager? _wakelockHoldManagerCache;
  WakelockHoldManager get _wakelockHoldManager =>
      _wakelockHoldManagerCache ??= WakelockHoldManager(wakelockGateway);

  /// Re-evaluates the wakelock from the user's playback intent. Safe to call
  /// from any player event; identical consecutive states are not re-toggled.
  void _syncWakelock() {
    unawaited(
      _wakelockHoldManager.sync(
        playbackRequested: playbackRequested.value,
        isInBackground: _isInBackground,
        continuePlayInBackground: continuePlayInBackground.value,
        onlyPlayAudio: onlyPlayAudio.value,
      ),
    );
  }

  List<StreamSubscription>? _subscriptions;
  final Set<ValueChanged<Duration>> _positionListeners = {};
  final Set<ValueChanged<PlayerStatus>> _statusListeners = {};

  bool _reportedTransientPause = false;

  void _updatePlaybackState({
    PlayerStatus? status,
    Duration? position,
    String? debugLabel,
  }) {
    final effectiveStatus = status ?? playerStatus;
    // A native pause while the user still wants playback (media reopen, CDN
    // switch, stall) must not reach the media notification as "paused":
    // androidStopForegroundOnPause would drop the foreground service, and
    // Android does not let a backgrounded app start it again, so background
    // playback stalled or was killed. Report it as buffering instead.
    // Explicit pauses clear playbackRequested first; lifecycle/audio-focus
    // interrupts set _temporarilyPaused; both still report paused.
    final transientPause =
        effectiveStatus == .paused &&
        playbackRequested.value &&
        !_temporarilyPaused;
    if (transientPause != _reportedTransientPause) {
      _reportedTransientPause = transientPause;
      if (_isInBackground) {
        final what = transientPause
            ? 'paused while playback requested; notification kept as buffering'
            : 'transient pause ended';
        Utils.reportLog(
          () =>
              'Background: native $what '
              'positionMs=${currentPosition.inMilliseconds}',
        );
      }
    }
    videoPlayerServiceHandler?.onUpdateState(
      effectiveStatus,
      isBuffering.value || transientPause,
      isLive,
      position:
          position ??
          _videoPlayerController?.state.position ??
          Duration(seconds: this.position.value),
      speed: playbackSpeed,
      debugLabel: debugLabel,
    );
    _updateIOSPip(position);
  }

  /// Applies a native playing/paused change to [playerStatus] and notifies
  /// status listeners.
  bool? _lastNotifiedPlaying;

  void _onNativePlayingChanged(bool playing) {
    if (playing &&
        !AdaptivePlayback.shouldAcceptNativePlayingEvent(
          playbackRequested: playbackRequested.value,
        )) {
      // A late native/lifecycle event must never override an explicit
      // pause. Keep the player and the public state aligned.
      unawaited(_videoPlayerController?.pause());
      _syncWakelock();
      _disableAutoEnterPip();
      playerStatus = .paused;
      _updatePlaybackState(
        position: currentPosition,
        debugLabel: 'latePlayingRejected',
      );
      return;
    }
    if (_isReplacingMedia) return;
    _syncWakelock();
    if (playing) {
      playerStatus = .playing;
      _hasStartedPlayback = true;
      _completionEventArmed = true;
      _updatePlaybackState();
      if (_isAutoEnterPip) {
        if (_isCurrVideoPage) {
          enterPip(autoEnter: true);
        } else {
          _disableAutoEnterPip();
        }
      }
    } else {
      playerStatus = .paused;
      _updatePlaybackState(debugLabel: 'onVideoPaused');
      _disableAutoEnterPip();
      _updateIOSPip();
    }

    _lastNotifiedPlaying = playing;
    for (final element in _statusListeners) {
      element(playing ? .playing : .paused);
    }

    final seconds = videoPlayerController!.state.position.inSeconds;
    if (seconds != 0) {
      makeHeartBeat(seconds, type: .status);
    }
  }

  /// Native playing events are ignored while [Player.open] replaces the media
  /// (see [_isReplacingMedia]). Media that starts during open (live streams,
  /// startDuringOpen) emits its only `playing=true` in that window, so status
  /// listeners never heard of it: the live room never started its danmaku
  /// socket. Re-sync once this open owns the player.
  void _reconcileNativePlaying(String reason) {
    final ctr = _videoPlayerController;
    if (ctr == null || _isReplacingMedia) return;
    final playing = ctr.state.playing;
    // play() updates playerStatus without notifying listeners, so compare
    // with what listeners last heard rather than with playerStatus.
    // Only the dropped start matters; a dropped pause is left to the next
    // real event to keep this change minimal.
    if (!playing || _lastNotifiedPlaying == true) return;
    Utils.reportLog(
      () => 'Player: resync playing=$playing after $reason (event was dropped)',
    );
    _onNativePlayingChanged(playing);
  }

  void _finishPlayback() {
    _completionEventArmed = false;
    playbackRequested.value = false;
    playerStatus = .completed;
    _clearPendingResume();
    _wasPlayingOnEnterBackground = false;
    _cancelPlaybackRecoveryWatch();
    _stopBackgroundReconnectTimer();
    _syncWakelock();
    _updatePlaybackState();

    for (final element in _statusListeners) {
      element(.completed);
    }

    makeHeartBeat(-1, type: .completed);
  }

  /// 播放事件监听
  void _startListeners(NativePlayer player) {
    assert(_subscriptions == null);
    final stream = player.stream;
    _subscriptions = [
      /// playing
      stream.playing.listen(_onNativePlayingChanged),

      ///completed
      stream.completed.listen((bool completed) {
        if (_isReplacingMedia) return;
        if (completed) {
          // Replacing Media can deliver the previous item's completion after
          // open() has returned. A media item cannot complete before it has
          // actually started, so keep that stale event from clearing the new
          // item's autoplay request.
          if (!_completionEventArmed) return;
          // mpv emits playing=false before EOF, including interrupted streams.
          if (isLive && playbackRequested.value && _liveRecovery != null) {
            _liveRecovery!.eof(currentPosition);
            return;
          }
          _finishPlayback();
        }
      }),

      /// position
      stream.position.listen((Duration event) {
        if (_isReplacingMedia) return;
        final preserved = _rebuildPosition;
        final rebuildProtectedPosition =
            _preserveRebuildPosition &&
                event == Duration.zero &&
                preserved != null &&
                preserved > Duration.zero
            ? preserved
            : event;
        final pendingResume = _pendingResumeCid == cid
            ? _pendingResumePosition
            : null;
        final effectivePosition = AdaptivePlayback.protectPendingResumePosition(
          reported: rebuildProtectedPosition,
          pending: pendingResume,
        );
        if (AdaptivePlayback.hasConfirmedPendingResume(
          reported: event,
          pending: pendingResume,
        )) {
          _clearPendingResume();
        }
        final posInSeconds = effectivePosition.inSeconds;
        if (_resumeProbeCid != null &&
            _resumeProbeCid == cid &&
            event > Duration.zero) {
          // One summary per open: where playback actually started.
          final target = _resumeProbeTarget;
          _resumeProbeCid = null;
          Utils.reportLog(
            () =>
                'Resume: first position cid=$cid reportedMs=${event.inMilliseconds} '
                'effectiveMs=${effectivePosition.inMilliseconds} '
                'targetMs=${target?.inMilliseconds}',
          );
        }

        if (posInSeconds != position.value) {
          if (!isSeeking.value) {
            position.value = posInSeconds;
          }

          _updatePlaybackState(position: effectivePosition);

          makeHeartBeat(posInSeconds);
        }

        for (final element in _positionListeners) {
          element(effectivePosition);
        }
      }),
      stream.duration.listen((Duration duration) {
        if (_isReplacingMedia) return;
        updateDuration(duration);
        _updateIOSPip();
      }),
      stream.buffer.listen((Duration buffer) {
        if (_isReplacingMedia) return;
        buffered.value = buffer.inSeconds;
      }),
      stream.buffering.listen((bool buffering) {
        if (_isReplacingMedia) return;
        if (isLive && playbackRequested.value && !_temporarilyPaused) {
          _liveRecovery?.buffering(buffering, DateTime.now());
        }
        isBuffering.value = buffering;
        if (!playerStatus.isCompleted) {
          // Buffering with playback intent still counts as "playing" in the
          // media notification; do not report a spurious paused state.
          _updatePlaybackState(
            status: buffering && playbackRequested.value
                ? PlayerStatus.playing
                : null,
          );
        }
        _syncWakelock();
      }),
      stream.log.listen((PlayerLog log) {
        if (_isReplacingMedia) return;
        if (isLive) {
          // media_kit forwards only exact 'ffmpeg' to stream.error. mpv
          // reports damaged video frames under the separate ffmpeg/video prefix.
          if (log.prefix == 'ffmpeg/video' &&
              (log.level == 'error' || log.level == 'fatal')) {
            _liveRecovery?.error(log.text);
          }
          return;
        }
        if (!kDebugMode) return;
        if (log.level == 'error' || log.level == 'fatal') {
          final event = '${log.prefix}: ${log.text}'.trim();
          if (onPlayerError?.call(event) ?? false) return;
          Utils.reportError(
            '${log.level}: $event\n${player.state.playlist}',
            null,
          );
        } else {
          debugPrint(log.toString());
        }
      }),
      stream.error.listen((String event) {
        if (_isReplacingMedia) return;
        if (AdaptivePlayback.isDetachedAudioPadNoise(event)) return;
        if (dataSource is FileSource &&
            event.startsWith("Failed to open file")) {
          return;
        }
        if (isLive) {
          _liveRecovery?.error(event);
          return;
        }
        // With adaptive playback mpv only talks to the local Relay, which
        // retries and switches CDNs itself; reopening on its transient errors
        // interrupted that recovery. The sustained-stall check still applies.
        if (!_adaptiveOwnsRecovery && _isBackgroundNetworkError(event)) {
          _backgroundReconnectNow('error: $event');
        }
        if (event.startsWith("Failed to open https://") ||
            event.startsWith("Can not open external file https://") ||
            //tcp: ffurl_read returned 0xdfb9b0bb
            //tcp: ffurl_read returned 0xffffff99
            event.startsWith('tcp: ffurl_read returned ')) {
          final generation = _mediaOpenGeneration;
          EasyThrottle.throttle(
            'controllerStream.error.listen',
            const Duration(milliseconds: 10000),
            () => Timer(const Duration(milliseconds: 3000), () {
              // if (kDebugMode) {
              //   debugPrint("isBuffering.value: ${isBuffering.value}");
              // }
              // if (kDebugMode) {
              //   debugPrint("_buffered.value: ${_buffered.value}");
              // }
              if (isLive || generation != _mediaOpenGeneration) return;
              if (isBuffering.value && buffered.value == 0) {
                SmartDialog.showToast(
                  '视频链接打开失败，重试中',
                  displayTime: const Duration(milliseconds: 500),
                );
                refreshPlayer();
              }
            }),
          );
        } else if (event.startsWith('Could not open codec')) {
          SmartDialog.showToast('无法加载解码器, $event，可能会切换至软解');
        } else if (!onlyPlayAudio.value) {
          if (event.startsWith("error running") ||
              event.startsWith("Failed to open .") ||
              event.startsWith("Cannot open") ||
              event.startsWith("Can not open")) {
            return;
          }
          if (onPlayerError?.call(event) ?? false) return;
          if (!kDebugMode) {
            Utils.reportError('$event\n${player.state.playlist}');
          }
          // SmartDialog.showToast('视频加载错误, $event');
        }
      }),
    ];
  }

  /// 移除事件监听
  void _removeListeners() {
    _subscriptions?.forEach((e) => e.cancel());
    _subscriptions?.clear();
    _subscriptions = null;
  }

  void onAppLifecycleState(AppLifecycleState state) {
    final inBackground =
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden;
    if (_isInBackground == inBackground) return;
    _isInBackground = inBackground;
    Utils.reportLog(
      () =>
          'Background: ${inBackground ? 'enter' : 'exit'} state=${state.name} '
          'requested=${playbackRequested.value} '
          'continue=${continuePlayInBackground.value} '
          'adaptive=$_adaptiveOwnsRecovery '
          'positionMs=${currentPosition.inMilliseconds}',
    );
    if (inBackground) {
      _wasPlayingOnEnterBackground = playbackRequested.value;
      _lastBackgroundReconnectPosition = currentPosition;
      if (!playbackRequested.value) {
        _stopBackgroundReconnectTimer();
        unawaited(_videoPlayerController?.pause());
        playerStatus = .paused;
        return;
      }
      _startBackgroundReconnectTimer();
    } else {
      _stopBackgroundReconnectTimer();
      _wasPlayingOnEnterBackground = false;
    }
    _syncWakelock();
  }

  void _cancelPlaybackRecoveryWatch() {
    _playbackRecoveryTimer?.cancel();
    _playbackRecoveryTimer = null;
    _playbackRecoveryActionRunning = false;
  }

  void _watchLivePlayback(LivePlaybackRecovery recovery) {
    final generation = _mediaOpenGeneration;
    final pauseGeneration = manualPauseGeneration;
    final source = dataSource;
    recovery.reset(currentPosition);
    _playbackRecoveryTimer = Timer.periodic(const Duration(seconds: 1), (
      timer,
    ) {
      if (_instance != this ||
          _playerCount == 0 ||
          !isLive ||
          generation != _mediaOpenGeneration ||
          !identical(source, dataSource) ||
          _liveOwner != playOwner ||
          _liveOwner == null ||
          pauseGeneration != manualPauseGeneration ||
          !playbackRequested.value ||
          _temporarilyPaused ||
          (_isInBackground && !continuePlayInBackground.value)) {
        timer.cancel();
        return;
      }
      if (processing || _isReplacingMedia) return;
      final wasExhausted = recovery.exhausted;
      final reason = recovery.tick(currentPosition);
      if (recovery.exhausted) {
        if (!wasExhausted) {
          Utils.reportLog(() => 'LiveRecovery: retry limit reached');
        }
        if (recovery.ended) _finishPlayback();
        return;
      }
      if (reason == null) return;
      timer.cancel();
      final current = source.videoSource;
      final resolve = _resolveLiveRecoveryUrl;
      final next = resolve == null ? current : resolve(current);
      if (next == null) return;
      Utils.reportLog(
        () => 'LiveRecovery: $reason switched=${next != current}',
      );
      unawaited(_reopenLive(next, recovery: recovery));
    });
  }

  void _startPlaybackRecoveryWatch() {
    _cancelPlaybackRecoveryWatch();
    if (isLive) {
      if (_liveRecovery case final recovery? when dataSource is NetworkSource) {
        _watchLivePlayback(recovery);
      }
      return;
    }
    if (!Pref.adaptivePlayback || dataSource is! NetworkSource) {
      return;
    }

    final watchCid = cid;
    final watchMediaGeneration = _mediaOpenGeneration;
    final watchPauseGeneration = manualPauseGeneration;
    final startPosition = currentPosition;
    final startedAt = DateTime.now();
    DateTime? kickedAt;

    Future<void> checkPlaybackRecovery() async {
      if (_instance != this ||
          cid != watchCid ||
          _mediaOpenGeneration != watchMediaGeneration ||
          manualPauseGeneration != watchPauseGeneration ||
          !playbackRequested.value ||
          _temporarilyPaused ||
          playerStatus.isCompleted) {
        _cancelPlaybackRecoveryWatch();
        return;
      }

      final positionNow = currentPosition;
      final forwardBuffer = currentBuffered > positionNow
          ? currentBuffered - positionNow
          : Duration.zero;
      final progressed =
          (positionNow - startPosition).inMilliseconds.abs() >= 500;
      if (progressed) {
        _cancelPlaybackRecoveryWatch();
        return;
      }

      if (DateTime.now().difference(startedAt) >= const Duration(seconds: 12) &&
          forwardBuffer < const Duration(milliseconds: 500)) {
        // This is genuine network starvation. The adaptive CDN monitor owns
        // it; reopening an empty cache would only discard useful state.
        _cancelPlaybackRecoveryWatch();
        return;
      }

      final kickTime = kickedAt;
      final timeout = kickTime == null
          ? const Duration(seconds: 2)
          : const Duration(seconds: 3);
      final observedFor = DateTime.now().difference(kickTime ?? startedAt);
      if (!AdaptivePlayback.shouldRecoverStalledPlayback(
            playbackRequested: playbackRequested.value,
            temporarilyPaused: _temporarilyPaused,
            inBackgroundWithoutPlayback:
                _isInBackground && !continuePlayInBackground.value,
            processing: processing,
            completed: playerStatus.isCompleted,
            startPosition: startPosition,
            currentPosition: positionNow,
            forwardBuffer: forwardBuffer,
            observedFor: observedFor,
            timeout: timeout,
          ) ||
          _playbackRecoveryActionRunning) {
        return;
      }

      _playbackRecoveryActionRunning = true;
      if (kickTime == null) {
        kickedAt = DateTime.now();
        Utils.reportLog(
          () =>
              'PlaybackRecovery: kick stalled start/resume '
              'positionMs=${positionNow.inMilliseconds} '
              'forwardMs=${forwardBuffer.inMilliseconds}',
        );
        try {
          // Keep the demuxer cache and Relay response. A brief native
          // pause/play edge wakes devices whose decoder stayed paused after
          // an app or audio-focus transition.
          await _videoPlayerController?.pause();
          await Future<void>.delayed(const Duration(milliseconds: 60));
          if (playbackRequested.value &&
              manualPauseGeneration == watchPauseGeneration &&
              cid == watchCid) {
            await _videoPlayerController?.play();
          }
        } finally {
          _playbackRecoveryActionRunning = false;
        }
        return;
      }

      _playbackRecoveryTimer?.cancel();
      _playbackRecoveryTimer = null;
      Utils.reportLog(
        () =>
            'PlaybackRecovery: reload stalled start/resume '
            'positionMs=${positionNow.inMilliseconds} '
            'forwardMs=${forwardBuffer.inMilliseconds}',
      );
      try {
        final refresh = refreshPlayer();
        if (refresh != null) await refresh;
      } finally {
        _playbackRecoveryActionRunning = false;
      }
    }

    _playbackRecoveryTimer = Timer.periodic(const Duration(milliseconds: 500), (
      _,
    ) {
      unawaited(checkPlaybackRecovery());
    });
  }

  Future<void> resumeAfterLifecyclePause({
    required int expectedManualPauseGeneration,
  }) async {
    if (!AdaptivePlayback.shouldAutoplayAfterAsyncOperation(
      autoplay: true,
      playbackRequested: playbackRequested.value,
      pauseGenerationAtStart: expectedManualPauseGeneration,
      currentPauseGeneration: manualPauseGeneration,
    )) {
      return;
    }

    final resumeCid = cid;
    final resumePosition = currentPosition;
    await play();
    _syncWakelock();
    if (isLive || (Pref.adaptivePlayback && dataSource is NetworkSource)) {
      // The adaptive start/resume watchdog performs a cache-preserving kick
      // followed by one guarded reload. Do not race it with a second timer.
      return;
    }
    await Future<void>.delayed(const Duration(seconds: 5));
    if (_isInBackground ||
        processing ||
        cid != resumeCid ||
        playerStatus.isCompleted ||
        !AdaptivePlayback.shouldAutoplayAfterAsyncOperation(
          autoplay: true,
          playbackRequested: playbackRequested.value,
          pauseGenerationAtStart: expectedManualPauseGeneration,
          currentPauseGeneration: manualPauseGeneration,
        )) {
      return;
    }

    final progressed =
        currentPosition > resumePosition + const Duration(milliseconds: 500);
    if (progressed && !isBuffering.value && playerStatus.isPlaying) return;

    Utils.reportLog(() => 'BackgroundReconnect: foreground resume stalled');
    await refreshPlayer();
  }

  bool get _canReconnectInBackground =>
      !isLive &&
      _isInBackground &&
      _wasPlayingOnEnterBackground &&
      continuePlayInBackground.value &&
      _videoPlayerController?.current.isNotEmpty == true &&
      dataSource is! FileSource;

  bool get shouldKeepRelayActive =>
      playbackRequested.value &&
      (!_isInBackground || continuePlayInBackground.value);

  bool get shouldMonitorPlaybackHealth =>
      AdaptivePlayback.shouldAccumulateCdnStall(
        playbackRequested: playbackRequested.value,
        temporarilyPaused:
            _temporarilyPaused ||
            (_isInBackground && !continuePlayInBackground.value),
        hasStartedPlayback: _hasStartedPlayback,
      );

  /// Adaptive VOD: the CDN health monitor and the Relay already handle short
  /// stalls and network errors (and keep running in background playback).
  bool get _adaptiveOwnsRecovery =>
      Pref.adaptivePlayback && !isLive && dataSource is NetworkSource;

  /// Consecutive 8 s background checks without progress.
  int _backgroundStallChecks = 0;

  void _startBackgroundReconnectTimer() {
    _backgroundReconnectTimer?.cancel();
    _backgroundStallChecks = 0;
    if (!_canReconnectInBackground) return;
    _backgroundReconnectTimer = Timer.periodic(
      const Duration(seconds: 8),
      (_) => _checkBackgroundReconnect(),
    );
  }

  void _stopBackgroundReconnectTimer() {
    _backgroundReconnectTimer?.cancel();
    _backgroundReconnectTimer = null;
    _backgroundReconnectRefreshing = false;
    _backgroundStallChecks = 0;
  }

  void _checkBackgroundReconnect() {
    if (!_canReconnectInBackground || processing) return;
    final last = _lastBackgroundReconnectPosition;
    final now = currentPosition;
    _lastBackgroundReconnectPosition = now;
    // VOD: progress is the truth; buffering while the clock advances is fine.
    final stalled = now <= last + const Duration(milliseconds: 500);
    if (!dataStatus.error && !stalled) {
      _backgroundStallChecks = 0;
      return;
    }
    _backgroundStallChecks++;
    // A full reopen discards the demuxer cache and races an in-flight CDN
    // switch. With adaptive playback it is only a last resort after ~24 s
    // without progress; otherwise keep the original single-check behavior.
    final required = _adaptiveOwnsRecovery && !dataStatus.error ? 3 : 1;
    if (_backgroundStallChecks < required) return;
    _backgroundStallChecks = 0;
    _backgroundReconnectNow(
      'background stall error=${dataStatus.error} '
      'positionMs=${now.inMilliseconds} '
      'bufferedMs=${currentBuffered.inMilliseconds} '
      'buffering=${isBuffering.value} playing=${playerStatus.isPlaying}',
    );
  }

  void _backgroundReconnectNow(String reason) {
    if (!_canReconnectInBackground || _backgroundReconnectRefreshing) return;
    EasyThrottle.throttle(
      'pl-player-background-reconnect',
      const Duration(seconds: 10),
      () {
        if (!_canReconnectInBackground) return;
        _backgroundReconnectRefreshing = true;
        Utils.reportLog(() => 'BackgroundReconnect: $reason');
        final refresh = refreshPlayer();
        if (refresh == null) {
          _backgroundReconnectRefreshing = false;
          return;
        }
        refresh.whenComplete(() {
          _backgroundReconnectRefreshing = false;
          _lastBackgroundReconnectPosition = currentPosition;
        });
      },
    );
  }

  bool _isBackgroundNetworkError(String event) {
    final lower = event.toLowerCase();
    return lower.contains('failed to open http') ||
        lower.contains('can not open external file http') ||
        lower.contains('ffurl_read returned') ||
        lower.contains('connection timed out') ||
        lower.contains('failed to resolve hostname') ||
        lower.contains('mbedtls_ssl_read') ||
        lower.contains('mbedtls_ssl_handshake');
  }

  void _cancelSubForSeek() {
    if (_subForSeek != null) {
      _subForSeek!.cancel();
      _subForSeek = null;
    }
  }

  Future<void> seek(Duration position, {bool isSeek = false}) async {
    if (isSeek && AdaptivePlayback.shouldAwaitBufferUpdateBeforeSeek) {
      // Kept only as an explicit policy seam. media_kit's broadcast buffer
      // stream does not replay the current value, so normal network seeks
      // must never wait here before issuing the native seek command.
      try {
        await _videoPlayerController?.stream.buffer.first.timeout(
          const Duration(seconds: 2),
        );
      } catch (_) {}
    }
    danmakuController?.clear();
    try {
      await _videoPlayerController?.seek(position);
      _updateIOSPip(position);
      if (playbackRequested.value && !_temporarilyPaused) {
        _startPlaybackRecoveryWatch();
      }
    } catch (e) {
      if (kDebugMode) debugPrint('seek failed: $e');
    }
  }

  /// 跳转至指定位置
  Future<void> seekTo(Duration position, {bool isSeek = true}) async {
    if (_playerCount == 0) {
      return;
    }
    // An explicit seek supersedes any recovery checkpoint, including a seek
    // from the media notification while a rebuild is pending.
    _clearRebuildCheckpoint();
    _clearPendingResume();
    if (position < Duration.zero) {
      position = Duration.zero;
    }
    _heartDuration = position.inSeconds;

    if (duration.value != 0) {
      seek(position, isSeek: isSeek);
    } else {
      // if (kDebugMode) debugPrint('seek duration else');
      _subForSeek?.cancel();
      _subForSeek = duration.listen((_) {
        seek(position, isSeek: isSeek);
        _cancelSubForSeek();
      });
    }
  }

  /// 设置倍速
  Future<void> setPlaybackSpeed(double speed) async {
    lastPlaybackSpeed = playbackSpeed;

    if (speed == _videoPlayerController?.state.rate) return;

    await _videoPlayerController?.setRate(speed);
    if (!isLive) _playbackSpeed.value = speed;
    _updatePlaybackState();
    if (danmakuController != null) {
      try {
        danmakuController?.updateOption(
          danmakuController!.option.copyWith(
            duration: DanmakuOptions.danmakuDuration / speed,
            staticDuration: DanmakuOptions.danmakuStaticDuration / speed,
          ),
        );
      } catch (_) {}
    }
  }

  /// 播放视频
  Future<void> play({
    bool repeat = false,
    bool hideControls = true,
    bool recoverIfStalled = true,
  }) async {
    if (_playerCount == 0) return;
    if (isLive && !playbackRequested.value && _liveRecovery != null) {
      _liveRecovery = LivePlaybackRecovery();
    }
    playbackRequested.value = true;
    _temporarilyPaused = false;
    // 播放时自动隐藏控制条
    if (hideControls) controls = false;
    // repeat为true，将从头播放
    if (repeat) {
      await seekTo(Duration.zero);
    }

    await _videoPlayerController?.play();

    audioSessionHandler?.setActive(true);

    playerStatus = .playing;
    _syncWakelock();
    if (_isInBackground && continuePlayInBackground.value) {
      _wasPlayingOnEnterBackground = true;
      _lastBackgroundReconnectPosition = currentPosition;
      _startBackgroundReconnectTimer();
    }
    if (recoverIfStalled && !(isLive && processing)) {
      _startPlaybackRecoveryWatch();
    }
    // screenManager.setOverlays(false);
  }

  /// 暂停播放
  Future<void> pause({bool notify = true, bool isInterrupt = false}) async {
    _cancelPlaybackRecoveryWatch();
    _temporarilyPaused = isInterrupt;
    if (!isInterrupt) {
      playbackRequested.value = false;
      manualPauseGeneration += 1;
      _wasPlayingOnEnterBackground = false;
      _stopBackgroundReconnectTimer();
    }
    await _videoPlayerController?.pause();
    playerStatus = .paused;
    _syncWakelock();

    // 主动暂停时让出音频焦点
    if (!isInterrupt) {
      audioSessionHandler?.setActive(false);
    }
  }

  bool tripling = false;

  /// 隐藏控制条
  void hideTaskControls() {
    _timer?.cancel();
    _timer = Timer(showControlDuration, () {
      if (!isSeeking.value && !tripling && hoverDx == null) {
        controls = false;
      }
      _timer = null;
    });
  }

  void onSeekStart(int seekFrom) {
    seekPosition.value = seekFrom;
    isSeeking.value = true;
  }

  void onSeekEnd() {
    hidePreviewIfNeeded();
    hasToasted = false;
    isSeeking.value = false;
    hideTaskControls();
  }

  final RxBool volumeIndicator = false.obs;
  Timer? volumeTimer;
  bool volumeInterceptEventStream = false;

  final double maxVolume = PlatformUtils.isDesktop ? Pref.maxVolume : 1.0;
  Future<void> setVolume(double volume, {bool showIndicator = true}) async {
    if (this.volume.value != volume) {
      this.volume.value = volume;
      try {
        if (PlatformUtils.isDesktop) {
          await setVolumeCapped(_videoPlayerController, volume);
        } else {
          FlutterVolumeController.updateShowSystemUI(false);
          await FlutterVolumeController.setVolume(volume);
        }
      } catch (err) {
        if (kDebugMode) debugPrint(err.toString());
      }
    }
    if (showIndicator) {
      volumeIndicator.value = true;
    }
    volumeInterceptEventStream = true;
    volumeTimer?.cancel();
    volumeTimer = Timer(const Duration(milliseconds: 200), () {
      volumeIndicator.value = false;
      volumeInterceptEventStream = false;
      if (PlatformUtils.isDesktop) {
        setting.put(SettingBoxKey.desktopVolume, volume.toPrecision(3));
      }
    });
  }

  /// Toggle Change the videofit accordingly
  void toggleVideoFit(VideoFitType value) {
    _prefFit = videoFit.value = value;
    video.put(VideoBoxKey.cacheVideoFit, value.index);
  }

  /// 读取fit
  var _prefFit = VideoFitType.values[Pref.cacheVideoFit];
  void _initVideoFit() {
    if (_prefFit == .fill && _isVertical) {
      videoFit.value = .contain;
    } else {
      videoFit.value = _prefFit;
    }
  }

  /// 设置后台播放
  void setBackgroundPlay(bool val) {
    videoPlayerServiceHandler?.enableBackgroundPlay = val;
    if (!tempPlayerConf) {
      setting.put(SettingBoxKey.enableBackgroundPlay, val);
    }
  }

  set controls(bool visible) {
    showControls.value = visible;
    _timer?.cancel();
    if (visible) {
      hideTaskControls();
    }
  }

  Timer? longPressTimer;
  void cancelLongPressTimer() {
    longPressTimer?.cancel();
    longPressTimer = null;
  }

  /// 设置长按倍速状态 live模式下禁用
  Future<void> setLongPressStatus(bool val) async {
    if (isLive) {
      return;
    }
    if (controlsLock.value) {
      return;
    }
    if (longPressStatus.value == val) {
      return;
    }
    if (val) {
      if (playerStatus.isPlaying) {
        longPressStatus.value = val;
        HapticFeedback.lightImpact();
        await setPlaybackSpeed(
          enableAutoLongPressSpeed ? playbackSpeed * 2 : longPressSpeed,
        );
      }
    } else {
      // if (kDebugMode) debugPrint('$playbackSpeed');
      longPressStatus.value = val;
      await setPlaybackSpeed(lastPlaybackSpeed);
    }
  }

  bool get isCompleted =>
      videoPlayerController!.state.completed ||
      durationInMilliseconds - positionInMilliseconds <= 50;

  void toggleDanmaku() {
    final newVal = !enableShowDanmakuAdaptive.value;
    enableShowDanmakuAdaptive.value = newVal;
    if (!tempPlayerConf) {
      setting.put(
        isLive
            ? SettingBoxKey.enableShowLiveDanmaku
            : SettingBoxKey.enableShowDanmaku,
        newVal,
      );
    }
  }

  // 双击播放、暂停
  Future<void> onDoubleTapCenter() async {
    if (!isLive && isCompleted) {
      await videoPlayerController!.seek(Duration.zero);
      await play(repeat: true);
    } else if (videoPlayerController!.state.playing) {
      await pause();
    } else {
      await play(hideControls: false);
    }
  }

  final RxBool mountSeekBackwardButton = false.obs;
  final RxBool mountSeekForwardButton = false.obs;

  void onDoubleTapSeekBackward() {
    mountSeekBackwardButton.value = true;
  }

  void onDoubleTapSeekForward() {
    mountSeekForwardButton.value = true;
  }

  void onForward(Duration duration) {
    onForwardBackward(videoPlayerController!.state.position + duration);
  }

  void onBackward(Duration duration) {
    onForwardBackward(videoPlayerController!.state.position - duration);
  }

  void multiBackwardStart([_]) {
    isSeeking.value = true;
    seekPosition.value = max(0, seekPosition.value - fastForBackwardInSeconds);
  }

  void multiBackwardEnd() {
    if (isSeeking.value) {
      isSeeking.value = false;
      onForwardBackward(Duration(seconds: seekPosition.value));
    } else {
      onBackward(fastForBackwardDuration);
    }
  }

  void onForwardBackward(Duration duration) {
    seekTo(
      duration.clamp(Duration.zero, videoPlayerController!.state.duration),
    ).whenComplete(play);
  }

  void doubleTapFuc(DoubleTapType type) {
    if (!enableQuickDouble) {
      onDoubleTapCenter();
      return;
    }
    switch (type) {
      case DoubleTapType.left:
        // 双击左边区域 👈
        onDoubleTapSeekBackward();
        break;
      case DoubleTapType.center:
        onDoubleTapCenter();
        break;
      case DoubleTapType.right:
        // 双击右边区域 👈
        onDoubleTapSeekForward();
        break;
    }
  }

  /// 关闭控制栏
  void onLockControl(bool val) {
    feedBack();
    controlsLock.value = val;
    if (!val && showControls.value) {
      showControls.refresh();
    }
    controls = !val;
  }

  void _setFullScreen(bool val) {
    isFullScreen.value = val;
    updateSubtitleStyle();
  }

  double screenRatio = 0.0;
  bool isManualFS = true;
  late final FullScreenMode mode = Pref.fullScreenMode;
  late final horizontalScreen = GlobalData().horizontalScreen;
  late final removeSafeArea = Pref.removeSafeArea;

  Future<void>? changeOrientation({
    required bool isVertical,
    DeviceOrientation? orientation,
  }) {
    if (orientation == null && (mode == .none || mode == .gravity)) {
      return null;
    }
    if (orientation == null &&
        (mode == .vertical ||
            (mode == .auto && isVertical) ||
            (mode == .ratio && (isVertical || screenRatio < kScreenRatio)))) {
      return portraitUpMode();
    } else {
      // https://github.com/flutter/flutter/issues/73651
      // https://github.com/flutter/flutter/issues/183708
      if (Platform.isAndroid) {
        if ((orientation ?? _orientation) == .landscapeRight) {
          return landscapeRightMode();
        } else {
          return landscapeLeftMode();
        }
      } else {
        if (orientation == .landscapeLeft) {
          return landscapeLeftMode();
        } else {
          return landscapeRightMode();
        }
      }
    }
  }

  // 全屏
  bool _fsProcessing = false;
  Future<void> triggerFullScreen({
    bool status = true,
    bool inAppFullScreen = false,
    DeviceOrientation? orientation,
    bool isManualFS = true,
  }) async {
    if (isDesktopPip) return;
    if (isFullScreen.value == status) return;

    if (_fsProcessing) return;
    _fsProcessing = true;
    this.isManualFS = isManualFS;
    try {
      if (status) {
        if (PlatformUtils.isMobile) {
          hideSystemBar();
          await changeOrientation(
            isVertical: isVertical,
            orientation: orientation,
          );
        } else {
          enterDesktopFullScreen(inAppFullScreen: inAppFullScreen);
        }
      } else {
        if (PlatformUtils.isMobile) {
          if (!removeSafeArea) {
            showSystemBar();
          }
          if (orientation == null && mode == .none) {
            return;
          }
          await resetScreenRotation();
        } else {
          exitDesktopFullScreen();
        }
      }
    } finally {
      _setFullScreen(status);
      _fsProcessing = false;
    }
  }

  void addPositionListener(ValueChanged<Duration> listener) {
    if (_playerCount == 0) return;
    _positionListeners.add(listener);
  }

  void removePositionListener(ValueChanged<Duration> listener) =>
      _positionListeners.remove(listener);

  void addStatusLister(ValueChanged<PlayerStatus> listener) {
    if (_playerCount == 0) return;
    _statusListeners.add(listener);
  }

  void removeStatusLister(ValueChanged<PlayerStatus> listener) =>
      _statusListeners.remove(listener);

  // 记录播放记录
  Future<void>? makeHeartBeat(
    int progress, {
    HeartBeatType type = .playing,
    bool isManual = false,
    dynamic aid,
    dynamic bvid,
    dynamic cid,
    dynamic epid,
    dynamic seasonId,
    dynamic pgcType,
    VideoType? videoType,
  }) {
    if (isLive ||
        !enableHeart ||
        progress == 0 ||
        (playerStatus.isPaused && !isManual)) {
      return null;
    }

    Future<void> send() {
      final targetCid = cid ?? this.cid;
      if (targetCid == null) return Future.value();
      return VideoHttp.heartBeat(
        aid: aid ?? _aid,
        bvid: bvid ?? _bvid,
        cid: targetCid,
        progress: progress,
        epid: epid ?? _epid,
        seasonId: seasonId ?? _seasonId,
        subType: pgcType ?? _pgcType,
        videoType: videoType ?? _videoType,
      );
    }

    switch (type) {
      case .playing:
        if (progress - _heartDuration >= 5) {
          _heartDuration = progress;
          return send();
        }
      case .status:
        if (progress - _heartDuration >= 2) {
          _heartDuration = progress;
          return send();
        }
      case .completed:
        if (playerStatus.isCompleted &&
            (durationInMilliseconds - positionInMilliseconds) <= 1000) {
          progress = -1;
        }
        Utils.reportLog(
          () =>
              'Resume: heartbeat sent cid=${cid ?? this.cid} progress=$progress '
              'manual=$isManual',
        );
        return send();
    }
    return null;
  }

  void setPlayRepeat(PlayRepeat type) {
    playRepeat = type;
    if (!tempPlayerConf) video.put(VideoBoxKey.playRepeat, type.index);
  }

  void putSubtitleSettings() {
    setting.putAllNE({
      SettingBoxKey.subtitleFontScale: subtitleFontScale,
      SettingBoxKey.subtitleFontScaleFS: subtitleFontScaleFS,
      SettingBoxKey.subtitlePaddingH: subtitlePaddingH,
      SettingBoxKey.subtitlePaddingB: subtitlePaddingB,
      SettingBoxKey.subtitleBgOpacity: subtitleBgOpacity,
      SettingBoxKey.subtitleStrokeWidth: subtitleStrokeWidth,
      SettingBoxKey.subtitleFontWeight: subtitleFontWeight,
    });
  }

  bool _isCloseAll = false;
  bool get isCloseAll => _isCloseAll;

  Future<void>? resetScreenRotation() {
    if (horizontalScreen) {
      return fullMode();
    } else {
      return portraitUpMode();
    }
  }

  void onCloseAll() {
    _isCloseAll = true;
    if (PlatformUtils.isDesktop) exitDesktopFullScreen();
    dispose();
    Get.until((route) => route.isFirst);
  }

  void dispose() {
    // 每次减1，最后销毁
    resetScreenRotation();
    cancelLongPressTimer();
    _cancelSubForSeek();
    if (!_isCloseAll && _playerCount > 1) {
      _playerCount -= 1;
      _heartDuration = 0;
      return;
    }

    _playerCount = 0;
    _resolveLiveRecoveryUrl = null;
    _liveRecovery = null;
    _liveOwner = null;
    _cancelPlaybackRecoveryWatch();
    if (removeSafeArea) {
      showSystemBar();
    }
    danmakuController = null;
    _stopOrientationListener();
    _disableAutoEnterPip();
    setPlayCallBack(null);
    dmState.clear();
    if (showSeekPreview) {
      _clearPreview();
    }
    if (Platform.isAndroid) {
      AndroidHelper$ToDart.onUserLeaveHint = null;
    } else if (Platform.isIOS) {
      IOSPipHelper.dispose();
    }
    _timer?.cancel();
    // _position.close();
    // _playerEventSubs?.cancel();
    // _sliderPosition.close();
    // _sliderTempPosition.close();
    // _isSliderMoving.close();
    // _duration.close();
    // _buffered.close();
    // _showControls.close();
    // _controlsLock.close();

    // playerStatus.close();
    // dataStatus.close();

    if (PlatformUtils.isDesktop && isAlwaysOnTop.value) {
      WindowController.instance.window?.isAlwaysOnTop = false;
    }

    _removeListeners();
    _positionListeners.clear();
    _statusListeners.clear();
    unawaited(_wakelockHoldManagerCache?.forceDisable());
    if (kDebugMode) {
      debugPrint('dispose player');
    }
    _videoPlayerController?.dispose();
    _videoPlayerController = null;
    _videoController = null;
    _instance = null;
    videoPlayerServiceHandler?.clear();
  }

  static void updatePlayCount() {
    if (_instance?._playerCount == 1) {
      _instance?.dispose();
    } else {
      _instance?._playerCount -= 1;
    }
  }

  void setContinuePlayInBackground() {
    continuePlayInBackground.toggle();
    if (!tempPlayerConf) {
      setting.put(
        SettingBoxKey.continuePlayInBackground,
        continuePlayInBackground.value,
      );
    }
  }

  late final Map<String, ui.Image?> previewCache = {};
  LoadingState<VideoShotData>? videoShot;
  double? hoverDx;
  late final RxBool showPreview = false.obs;
  late final showSeekPreview = Pref.showSeekPreview;
  late final previewIndex = RxnInt();

  void updatePreviewIndex(int seconds) {
    if (videoShot == null) {
      videoShot = LoadingState.loading();
      getVideoShot();
      return;
    }
    if (videoShot case Success(:final response)) {
      showPreview.value = true;
      final index = max(
        0,
        (response.index.where((item) => item <= seconds).length - 2),
      );
      if (previewIndex.value != index) {
        previewIndex.value = index;
      } else if (hoverDx != null) {
        previewIndex.refresh();
      }
    }
  }

  void hidePreviewIfNeeded() {
    if (showSeekPreview) {
      hidePreview();
    }
  }

  void hidePreview() {
    hoverDx = null;
    showPreview.value = false;
  }

  void _clearPreview() {
    hidePreview();
    previewIndex.value = null;
    videoShot = null;
    for (final i in previewCache.values) {
      i?.dispose();
    }
    previewCache.clear();
  }

  Future<void> getVideoShot() async {
    videoShot = await VideoHttp.videoshot(bvid: bvid, cid: cid!);
  }

  int _screenshotState = 0;
  Future<void> takeScreenshot() async {
    if (_screenshotState > 0) return;
    _screenshotState = 1;
    SmartDialog.showToast('截图中');
    final image = await videoPlayerController?.screenshot();
    if (image != null) {
      SmartDialog.showToast('点击弹窗或按 Enter 保存截图');
      await showDialog(
        context: Get.context!,
        requestFocus: true,
        builder: (context) {
          Future<void> save() async {
            if (_screenshotState > 1) return;
            _screenshotState = 2;
            final bytes = await image.toByteData(format: .png);
            if (bytes != null) {
              final time = DurationUtils.formatDuration(
                positionInMilliseconds / 1000,
              ).replaceAll(':', '-');
              ImageUtils.saveByteImg(
                bytes: bytes.buffer.asUint8List(),
                fileName: 'screenshot_${cid}_$time',
              );
            } else {
              SmartDialog.showToast('保存失败');
            }
            Get.back();
          }

          return Focus(
            autofocus: true,
            onKeyEvent: (node, event) {
              if (event is KeyDownEvent) {
                final key = event.logicalKey;
                if (key == .keyS || key == .enter || key == .numpadEnter) {
                  save();
                  return .handled;
                }
              }
              return .ignored;
            },
            child: GestureDetector(
              onTap: save,
              child: ScreenshotLayout(
                color: ColorScheme.of(context).onInverseSurface,
                child: RawImage(image: image),
              ),
            ),
          );
        },
      );
      image.dispose();
    } else {
      SmartDialog.showToast('截图失败');
    }
    _screenshotState = 0;
  }

  void onPopInvokedWithResult(bool didPop, Object? result) {
    if (didPop) {
      if (playerStatus.isPlaying) {
        pause();
      }

      setPlayCallBack(null);

      if (Platform.isAndroid && _playerCount <= 1) {
        _disableAutoEnterPip();
        if (!setSystemBrightness) {
          ScreenBrightnessPlatform.instance.resetApplicationScreenBrightness();
        }
      }

      return;
    }

    if (controlsLock.value) {
      onLockControl(false);
      return;
    }
    if (isDesktopPip) {
      exitDesktopPip();
      return;
    }
    if (isFullScreen.value) {
      triggerFullScreen(status: false);
      return;
    }
    Get.back();
  }
}
