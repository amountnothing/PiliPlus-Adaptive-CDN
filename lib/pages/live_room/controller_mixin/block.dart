part of 'package:PiliPlus/pages/live_room/controller.dart';

mixin _LiveBlockMixin on _LiveMedalMixin {
  late final List<String> _keywordList = [];
  late final Set<int> _shieldUids = {};

  @pragma('vm:notify-debugger-on-exception')
  Future<void> _fetchBlockRules() async {
    try {
      await _fetchBlockRulesInner();
    } catch (e, s) {
      // 屏蔽规则拉取失败只记录，不影响直播流地址初始化
      if (kDebugMode) Utils.reportError(e, s);
    }
  }

  Future<void> _fetchBlockRulesInner() async {
    medalController = Get.putOrFind(FansMedalController.new);

    final res = await LiveHttp.getLiveInfoByUser(roomId);
    if (res case Success(:final response)) {
      final medal = response.medal;
      if (medal != null) {
        _handleMedalInfo(medal, isInit: true);
      }

      final shieldInfo = response.shieldInfo;
      if (shieldInfo == null) return;
      if (shieldInfo.keywordList case final keywordList?) {
        _keywordList.assignAll(keywordList);
      }
      if (shieldInfo.shieldUserList case final shieldUserList?) {
        _shieldUids.assignAll(shieldUserList.map((e) => e.uid));
      }
    }
  }

  void updateBlockRules(List<String> keywords, Iterable<int> uids) {
    _keywordList.assignAll(keywords);
    _shieldUids.assignAll(uids);
  }

  bool isBlocked(String text, Object uid) {
    // 空串关键词会被 text.contains 恒判为命中，吞掉全部弹幕，必须跳过。
    return _keywordList.any((k) => k.isNotEmpty && text.contains(k)) ||
        _shieldUids.contains(uid);
  }
}
