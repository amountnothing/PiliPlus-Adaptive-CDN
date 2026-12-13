part of 'package:PiliPlus/pages/live_room/controller.dart';

mixin _LiveDMStreamMixin
    on
        GetxController,
        _LiveDMTrimMixin,
        _LiveSCMixin,
        _LiveDMMixin,
        _LiveBlockMixin {
  LiveMessageStream? _msgStream;
  LiveMessageStream? get msgStream => _msgStream;

  /// True between startLiveMsgStream and stopLiveMsgStream.
  bool _wantLiveMsg = false;
  Timer? _msgReconnectTimer;
  int _msgReconnectAttempt = 0;

  late final headerKey = GlobalKey<TimeBatteryMixin>();
  late final RxString title = ''.obs;
  late final RxnString onlineCount = RxnString();
  late final RxnString watchedShow = RxnString();
  Widget get watchedWidget => Obx(() {
    if (watchedShow.value case final watchedShow?) {
      return Text(
        watchedShow,
        style: const TextStyle(
          fontSize: 12,
          color: Colors.white,
        ),
      );
    }
    return const SizedBox.shrink();
  });

  void startLiveMsgStream() {
    if (messages.isEmpty) {
      prefetchDM();
      if (showSuperChat) getSuperChatMsg();
    }
    _wantLiveMsg = true;
    if (_msgStream != null || _msgReconnectTimer != null) {
      return;
    }
    if (dmInfo != null) {
      initDm(dmInfo!);
      return;
    }
    LiveHttp.liveRoomGetDanmakuToken(roomId: roomId).then((res) {
      if (res case Success(:final response)) {
        initDm(dmInfo = response);
      } else if (_msgReconnectAttempt > 0) {
        _scheduleMsgReconnect('token-fetch-failed');
      }
    });
  }

  Future<void> initDm(LiveDmInfoData info) async {
    if (info.hostList.isEmpty) {
      if (_msgReconnectAttempt > 0) _scheduleMsgReconnect('empty-host-list');
      return;
    }
    late final LiveMessageStream stream;
    stream = _msgStream =
        LiveMessageStream(
            streamToken: info.token,
            roomId: roomId,
            uid: Accounts.heartbeat.mid,
            servers: info.hostList
                .map((host) => 'wss://${host.host}:${host.wssPort}/sub')
                .toList(),
            onUnexpectedClose: (reason) => _onMsgStreamLost(stream, reason),
            showConnectErrorToast: _msgReconnectAttempt == 0,
          )
          ..addEventListener(_danmakuListener)
          ..init();
  }

  /// Fork: the danmaku socket dropped by itself (server/network). Without this
  /// the dead stream stayed in [_msgStream], startLiveMsgStream never
  /// reconnected, and all danmaku stopped until the room was reopened.
  void _onMsgStreamLost(LiveMessageStream stream, String reason) {
    if (!identical(_msgStream, stream)) return;
    _msgStream = null;
    _scheduleMsgReconnect(reason);
  }

  void _scheduleMsgReconnect(String reason) {
    if (!_wantLiveMsg || isClosed) {
      Utils.reportLog(() => 'LiveDm: socket closed reason=$reason (inactive)');
      return;
    }
    final attempt = ++_msgReconnectAttempt;
    // Refresh the token/host list after repeated failures.
    if (attempt >= 3) dmInfo = null;
    final delay = Duration(seconds: math.min(30, 1 << math.min(attempt, 5)));
    Utils.reportLog(
      () =>
          'LiveDm: socket lost reason=$reason; reconnect #$attempt in '
          '${delay.inSeconds}s',
    );
    _msgReconnectTimer?.cancel();
    _msgReconnectTimer = Timer(delay, () {
      _msgReconnectTimer = null;
      if (_wantLiveMsg && !isClosed) startLiveMsgStream();
    });
  }

  // ---- Fork diagnostics (log mode only): why the overlay shows no danmaku.
  // Summarized per state change, never per message.
  /// Current live layout, set by the view, e.g. `PP fs=false dm=false`.
  String dmLayout = '';

  /// The DanmakuScreen controller that is currently mounted, if any.
  DanmakuController<DanmakuExtra>? mountedDmScreen;
  String? _dmBlocker;
  int _dmBlockedCount = 0;
  DateTime? _dmBlockedSince;

  String? _dmOverlayBlocker() {
    if (!plPlayerController.showDanmaku) return 'app-background';
    if (!plPlayerController.enableShowLiveDanmaku.value) return 'switch-off';
    final ctr = danmakuController;
    if (ctr == null) return 'no-screen';
    if (!identical(ctr, mountedDmScreen)) return 'screen-not-mounted';
    if (!ctr.running) return 'screen-paused';
    return null;
  }

  void _noteDmOverlay(String? blocker) {
    if (blocker == _dmBlocker) {
      if (blocker != null) _dmBlockedCount++;
      return;
    }
    if (_dmBlocker case final prev?) {
      final count = _dmBlockedCount;
      final ms = DateTime.now().difference(_dmBlockedSince!).inMilliseconds;
      Utils.reportLog(
        () =>
            'LiveDm: overlay unblocked (was $prev, $count msgs, ${ms}ms) '
            'layout=$dmLayout',
      );
    }
    _dmBlocker = blocker;
    _dmBlockedCount = blocker == null ? 0 : 1;
    _dmBlockedSince = DateTime.now();
    if (blocker != null) {
      Utils.reportLog(
        () =>
            'LiveDm: overlay blocked reason=$blocker layout=$dmLayout '
            'player=${plPlayerController.playerStatus.name}',
      );
    }
  }

  void addDm(dynamic msg, [DanmakuContentItem<DanmakuExtra>? item]) {
    _trimDm();

    if (item != null) _noteDmOverlay(_dmOverlayBlocker());

    if (plPlayerController.showDanmaku) {
      if (item != null && plPlayerController.enableShowLiveDanmaku.value) {
        danmakuController?.addDanmaku(item);
      }
      if (autoScroll && !disableAutoScroll.value) {
        messages.add(msg);
        scrollToBottom();
        return;
      }
    }

    messages.addOnly(msg);
  }

  @pragma('vm:notify-debugger-on-exception')
  void _danmakuListener(dynamic obj) {
    if (_msgReconnectAttempt != 0) {
      final attempts = _msgReconnectAttempt;
      _msgReconnectAttempt = 0;
      Utils.reportLog(
        () => 'LiveDm: socket recovered after $attempts attempt(s)',
      );
    }
    try {
      // logger.i(' 原始弹幕消息 ======> ${jsonEncode(obj)}');
      switch (obj['cmd']) {
        case 'DANMU_MSG':
          final info = obj['info'];
          final first = info[0];
          final content = first[15];
          final user = content['user'];
          // final midHash = first[7];
          final uid = user['uid'] as int;
          final msg = info[1];
          if (isBlocked(msg, uid)) {
            return;
          }
          final Map<String, dynamic> extra = jsonDecode(content['extra']);
          final name = user['base']['name'];
          BaseEmote? uemote;
          if (first[13] case Map<String, dynamic> map) {
            uemote = BaseEmote.fromJson(map);
          }
          final checkInfo = info[9];
          final liveExtra = LiveDanmaku(
            id: extra['id_str'],
            mid: uid,
            dmType: extra['dm_type'],
            ts: checkInfo['ts'],
            ct: checkInfo['ct'],
          );
          Owner? reply;
          final replyMid = extra['reply_mid'];
          if (replyMid != null && replyMid != 0) {
            reply = Owner(
              mid: replyMid,
              name: extra['reply_uname'],
            );
          }
          addDm(
            DanmakuMsg(
              name: name,
              text: msg,
              emots: (extra['emots'] as Map<String, dynamic>?)?.map(
                (k, v) => MapEntry(k, BaseEmote.fromJson(v)),
              ),
              uemote: uemote,
              extra: liveExtra,
              reply: reply,
              medalInfo: GlobalData().showMedal
                  ? UinfoMedal.lightMedal(user['medal'])
                  : null,
            ),
            DanmakuContentItem(
              msg,
              color: DanmakuOptions.blockColorful
                  ? Colors.white
                  : DmUtils.decimalToColor(extra['color']),
              type: DmUtils.getPosition(extra['mode']),
              // extra['send_from_me'] is invalid
              selfSend: isMainLogin && uid == mid,
              extra: liveExtra,
            ),
          );
          break;
        case 'SUPER_CHAT_MESSAGE' when showSuperChat:
          final item = SuperChatItem.fromJson(obj['data'], roomId);
          superChatMsg.insert(0, item);
          addDm(item);
          if (!enableFSSC) return;
          if (Platform.isAndroid && AndroidHelper.isPipMode) return;
          if (plPlayerController.showDanmaku &&
              (isFullScreen || plPlayerController.isDesktopPip)) {
            fsSC.value = item.copyWith(
              endTime: math.min(
                item.endTime,
                DateTime.now().millisecondsSinceEpoch ~/ 1000 + 10,
              ),
            );
          }
          break;
        // case 'SUPER_CHAT_MESSAGE_DELETE' when showSuperChat:
        //   if (obj['roomid'] == roomId) {
        //     final ids = obj['data']?['ids'] as List?;
        //     if (ids != null && ids.isNotEmpty) {
        //       if (superChatType == .valid) {
        //         superChatMsg.removeWhere((e) => ids.contains(e.id));
        //       } else {
        //         bool? refresh;
        //         for (final id in ids) {
        //           if (superChatMsg.firstWhereOrNull((e) => e.id == id)
        //               case final item?) {
        //             item.deleted = true;
        //             refresh ??= true;
        //           }
        //         }
        //         if (refresh ?? false) {
        //           superChatMsg.refresh();
        //         }
        //       }
        //     }
        //   }
        case 'WATCHED_CHANGE':
          watchedShow.value = obj['data']['text_large'];
          break;
        case 'ONLINE_RANK_COUNT':
          onlineCount.value = NumUtils.numFormat(obj['data']['count']);
          break;
        case 'ROOM_CHANGE':
          title.value = obj['data']['title'];
          break;
        case 'MESSAGEBOX_USER_MEDAL_CHANGE':
          if (kDebugMode) {
            debugPrint(Utils.jsonEncoder.convert(obj));
          }
          if (isMainLogin) {
            final json = obj['data']['uinfo_medal'];
            final updateRuid = json['ruid'];
            final medalRuid = medal.rawValue?.ruid;
            if (medalRuid == updateRuid ||
                (medalRuid == null && updateRuid == ruid)) {
              medal.value = .fromJson(json);
            }
          }
          break;
      }
    } catch (e, s) {
      if (kDebugMode) {
        Utils.reportError(e, s);
      }
    }
  }

  void stopLiveMsgStream() {
    _wantLiveMsg = false;
    _msgReconnectTimer?.cancel();
    _msgReconnectTimer = null;
    _msgStream?.close();
    _msgStream = null;
  }
}
