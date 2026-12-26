# 项目状态快照

更新：2026-12-27
只保留当前真相，状态变化时改写；历史看 `git log -- docs/PROJECT_STATUS.md`。

## 1. 基准

| 项 | 值 |
|---|---|
| 下游 | `amountnothing/PiliPlus-Adaptive-CDN`，`main` 为唯一源码基准 |
| 上游 | `bggRGjQaUbCoE/PiliPlus` 的 `main` 已同步到 `531510cc8`（2.2.2-pre），见 `.github/upstream-release.txt` |
| CI 必过 job | `Analyze + unit tests`、`Build Android APK (dev)`（`pr-check.yml`，已在 PR #5 实际跑通） |
| 推送与合并 | 无冲突直接推 `main`；有冲突由人决定（见 `AGENTS.md`） |

## 2. 进行中的任务

- 直播缓冲与断流恢复已完成本地验证。定向 `flutter analyze` 9 文件 0 issue，发布范围内的 `flutter test` 168/168 通过。本机 arm64-v8a 测试包已校验签名、架构及 `LiveRecovery:` 标记。
- 正式版通过 GitHub Actions 的 `Adaptive CDN Release` 工作流构建，包名为 `com.example.piliplus`。本机测试包使用独立包名 `com.example.piliplus.dev` 和调试签名。

## 3. 已知风险

1. macOS 构建未验证：PR #5 加入的 CocoaPods `#include?` 只经过 Android/单测 CI，`mac.yml` 未运行。
2. 上游同步后的播放器（seek、后台暂停恢复、音频中断、多段 durl）与 2.2.2-pre 新播放器布局、离线音频、预测返回尚需 Android 真机回归。
3. 直播缓冲与断流恢复（1 秒首播/断流预缓冲、前后台共用恢复、`ffmpeg/video` 损坏帧触发换线、手动线路与暂停/换房保护）尚需 Android 真机对照验收。
4. Flutter `analyze` 全项目基线不干净，CI 只作参考；判断改动质量需看相关文件的新增告警。
5. 构建与测试通过只证明对应层；Android 播放、后台暂停、PiP、弱网、CDN 切换和浏览器 MSE 行为需真机或真实浏览器验证。
6. 推送 `.github/workflows/` 需要带 `workflow` 作用域的 GitHub 令牌。
7. PR #7 的真机验证只覆盖一部分：2026-11-14 OnePlus 日志（4 个视频切换）显示续播起点与服务器进度一致、离开心跳进度与已播时长吻合、无异常或堆栈。但每次点播都出现 `Player: resync playing=true after open (event was dropped)`，且起播后约 1.5–2.3 秒触发 `PlaybackRecovery: kick stalled start/resume`（既有看门狗）；没有合入前基线，未判定是否回归，需要时用同一批视频对比。直播弹幕断线重连未见真机日志验证。

## 4. 下一步

1. 在 Android 真机安装本次 Release 的对应架构 APK，开启「关于」页的日志模式。
2. 复核直播恢复（`LiveRecovery:` 日志、首帧等待、断网重连、短卡/碎块、受损码流换线、手动线路、暂停与换房）及直播弹幕重连。
3. 在 Android 实机验证 2.2.2-pre 新播放器工具栏、预测返回、离线播放及网络切换恢复。
4. 需要时手动触发 `mac.yml` 验证 macOS 构建。
