import 'package:PiliPlus/models_new/live/live_room_play_info/codec.dart';
import 'package:PiliPlus/utils/video_utils.dart';

/// One server-selected quality and codec. Keep each CDN's own signature.
class LiveStreamRoutes {
  LiveStreamRoutes(this.item, int initialIndex, {required bool manual})
    : index = item.urlInfo.asMap().containsKey(initialIndex) ? initialIndex : 0,
      _locked = manual || VideoUtils.liveCdnUrl != null {
    url = VideoUtils.getLiveCdnUrl(item, index: index);
    _seen.add(Uri.tryParse(url)?.authority);
  }

  final CodecItem item;
  final bool _locked;
  final _seen = <String?>{};
  int index;
  late String url;
  int _checked = 1;

  String? recover(String currentUrl) {
    if (currentUrl != url) return null;
    if (_locked || VideoUtils.liveCdnUrl != null) return url;
    final count = item.urlInfo.length;
    var next = index;
    while (_checked < count) {
      _checked++;
      next = (next + 1) % count;
      final candidate = VideoUtils.getLiveCdnUrl(item, index: next);
      final uri = Uri.tryParse(candidate);
      if (uri == null ||
          !const {'http', 'https'}.contains(uri.scheme) ||
          uri.host.isEmpty ||
          !_seen.add(uri.authority)) {
        continue;
      }
      index = next;
      url = candidate;
      break;
    }
    return url;
  }
}
