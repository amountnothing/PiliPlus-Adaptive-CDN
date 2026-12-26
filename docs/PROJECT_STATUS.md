# 项目状态快照

更新：2026-12-26
只保留当前真相，状态变化时改写；历史看 `git log -- docs/PROJECT_STATUS.md`。

## 1. 基准

| 项 | 值 |
|---|---|
| 下游 | `amountnothing/PiliPlus-Adaptive-CDN`，`main` 为唯一源码基准 |
| 上游 | `bggRGjQaUbCoE/PiliPlus` 的 `main` 已同步到 `531510cc8`（2.2.2-pre），见 `.github/upstream-release.txt` |
| CI 必过 job | `Analyze + unit tests`、`Build Android APK (dev)`（`pr-check.yml`，已在 PR #5 实际跑通） |
| 推送与合并 | 无冲突直接推 `main`；有冲突由人决定（见 `AGENTS.md`） |

## 2. 进行中的任务

- 2.2.2-pre 同步包含上游 62 个提交。按用户确认的规则，保留 Adaptive CDN、播放保护、弹幕重连和动画，完整单测和 Android 构建均通过后才合入 main。代码索引已随本次同步重建。

## 3. 已知风险

1. macOS 构建未验证：PR #5 加入的 CocoaPods `#include?` 只经过 Android/单测 CI，`mac.yml` 未运行。
2. 上游同步后的播放器（seek、后台暂停恢复、音频中断、多段 durl）需 Android 真机回归。
3. 2.2.2-pre 的新播放器布局、离线音频和预测返回尚需真机验证。
4. Flutter `analyze` 全项目基线不干净，CI 只作参考；判断改动质量需看相关文件的新增告警。
5. 构建与测试通过只证明对应层；Android 播放、后台暂停、PiP、弱网、CDN 切换和浏览器 MSE 行为需真机或真实浏览器验证。
6. 推送 `.github/workflows/` 需要带 `workflow` 作用域的 GitHub 令牌。
7. PR #7 的真机验证只覆盖一部分：2026-11-14 OnePlus 日志（4 个视频切换）显示续播起点与服务器进度一致、离开心跳进度与已播时长吻合、无异常或堆栈。但每次点播都出现 `Player: resync playing=true after open (event was dropped)`，且起播后约 1.5–2.3 秒触发 `PlaybackRecovery: kick stalled start/resume`（既有看门狗）；没有合入前基线，未判定是否回归，需要时用同一批视频对比。直播弹幕断线重连未见真机日志验证。

## 4. 下一步

1. 真机确认 PR #7 直播弹幕：进房几秒内出现弹幕；续播若再丢，看 `Resume: leave heartbeat` 的 `login=`/`historyPause=`。
2. 起播约 2 秒的 `PlaybackRecovery: kick` 在 PR #7 之前的日志（2026-11-14 07:28/07:29）里已出现，不是 resync 引入；是否需要调整看门狗另行判断。
3. 在 Android 实机验证新播放器工具栏、预测返回、离线播放及网络切换恢复。
4. 需要时手动触发 `mac.yml` 验证 macOS 构建。
