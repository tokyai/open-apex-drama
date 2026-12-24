# 贡献指南

感谢愿意为 ApexDrama 出力！本文件是贡献规范的唯一详细来源：开发环境、本地运行、
分支与提交规范、PR 要求与代码约定都以这里为准。README 首页只保留摘要并链接到本文件，
请不要在两处重复维护细则。完整的构建、签名、打包与版本规则见 [docs/build.md](docs/build.md)。

## 快速开始

欢迎任何形式的贡献：修 Bug、加功能、改进文档、补充测试。动手前请先开一个 Issue
说明你想做什么，避免和别人重复劳动。

### 开发环境

| 项目 | 要求 |
|---|---|
| Flutter | 稳定版，Dart SDK `^3.13.7`（以 `pubspec.yaml` 为准），CI 使用 3.47.9 |
| Android | Android SDK 与构建工具链，JDK 17；`flutter doctor` 全绿即可 |
| Windows | Visual Studio 2022，勾选「使用 C++ 的桌面开发」工作负载 |
| iOS / macOS | Mac + 完整 Xcode + CocoaPods；macOS SDK 静态库构建还需要 Go |
| Linux | Flutter Linux 桌面工具链、GTK 3 开发库、libmpv，以及 Go（构建期编 SDK 原生桥） |
| Git | 依赖里有 git 仓库形式的 SDK，需要能访问 GitHub |

安装好 Flutter 后先确认环境：

```bash
flutter doctor
```

### 本地运行

```bash
git clone https://github.com/Sxuan-Coder/open-apex-drama.git
cd open-apex-drama
flutter pub get          # 拉取依赖（含 git 依赖的 SDK 与预编译原生库）
flutter run              # 调试运行，有多个设备时会让你选
flutter run -d windows   # 只跑 Windows 桌面版
flutter run -d linux     # 只跑 Linux 桌面版（需 GTK 3 / libmpv / Go）
flutter run --dart-define=USE_MOCK=true   # 用内置假数据启动，不连真实接口
```

SDK 通过 git 依赖自动拉取，无需额外步骤；构建签名等细节见 [docs/build.md](docs/build.md)。

## 提交 PR 前必须通过

```bash
flutter analyze          # 静态检查，必须零 issue
flutter test             # 全部单元 / widget 测试
```

PR 里请写清你实际跑过的验证：命令、结果，以及没验证到的部分。只跑了其中一项时，
请在 PR 描述里说明，不要默认写“已验证”。

## 分支与提交约定

- 从最新的 `master` 拉功能分支，不要直接在 `master` 上提交。按改动类型加前缀：
  `feat/`（新功能）、`fix/`（修 Bug）、`docs/`（文档）、`refactor/`（重构）、
  `test/`（测试）、`chore/`（杂项）。
- 大功能必须收在一个独立分支上完成，不要长期并行多条功能分支改同一批文件；
  合并后先把本地 `master` 对齐远端，再开下一个分支或需求。
- Commit 使用语义化格式 `<type>(scope): <摘要>`，例如 `feat(player): 支持长按临时倍速`；
  摘要用中文、动词开头，一个 commit 只做一件事。
- 一个 PR 聚焦一件事，粒度尽量细；大功能请拆成多个可以独立合并的小 PR，
  大改动先开 Issue 讨论。

## 贡献流程与合并门禁

1. **Fork** 本仓库，然后 clone 到本地。
2. **新开分支**：从最新的 `master` 拉出并按上节命名。
3. **提交**：按上节的语义化格式写 commit。
4. **提 PR**：合并目标为 `master`。如果这个 PR 要关闭某个 Issue，在描述里写
   `Closes #编号`，否则合并后 Issue 不会自动关闭，看板会失真。
5. **等待 CI**：`flutter analyze` 与 `flutter test` 全绿后由维护者合并。

仓库级硬门禁（与 [AGENTS.md](AGENTS.md) 一致）：

- 单次改动（`git diff --stat` 新增 + 删除行数合计）**超过 400 行必须走 PR**，
  不能直接推 `master`。
- 合并使用 **merge commit，不用 squash**，保留分支历史。

## PR 描述格式

PR 描述固定分三块，**可以附图片或 GIF 辅助说明**（界面改动建议带上前后对比截图）。

```markdown
## Why to do

为什么要做这个改动？说明背景和要解决的问题，例如：
- 用户反馈横屏时容易误触
- Issue #123：选集面板点不中

## How to do

怎么做的？说明实现思路和改了哪些地方，例如：
- 新增控制层锁定状态，锁定后屏蔽手势
- 改动文件：`lib/screens/player_screen.dart`、`lib/widgets/...`

## How to test

怎么验证的？写清实际跑过的命令和结果，没验证到的也要说明，例如：
- `flutter analyze` 零 issue
- `flutter test` 全量通过
- Android 模拟器实测：锁定后手势不响应（见下图）
- iOS 模拟器实测：播放与基本使用正常
```

## 代码约定

- 行文与注释中平台一律称「水果」，不直接点名；SDK 相关表述用「端侧 SDK」「水果端 SDK」
- UI 文案中文，代码标识符英文
- 主题色使用 `lib/theme/app_colors.dart` 的语义化令牌（ThemeExtension），
  通过 `context.colors` 取值，不写死颜色
- 界面层不要直接引用底层 SDK，数据访问统一走仓库层
- 新增用户可见的行为变化时，请同时补充或更新对应的测试
- 不引入任何签名材料（keystore / key.properties / 密码）、密钥、本机绝对路径——
  `.gitignore` 会拦截 `*.jks` / `*.keystore` / `key.properties`，PR 里也不允许出现


## SDK 版本

SDK（`openhongguo`）是 git 依赖，指向维护者的 fork，`ref` 锁定 commit。
贡献者**不需要**也不应该改动该依赖的 `ref`；如果 PR 依赖 SDK 的新能力，
请在 PR 描述里说明，由维护者同步 fork 后更新。

## 发版

发版由维护者执行：推送 `v*.*.*` tag 后由 CI 自动构建各平台安装包并发布到本仓
Release，贡献者无需关心。版本号规则见 [docs/build.md](docs/build.md)。

## 协议

提交即表示你同意以 [AGPL-3.0](LICENSE) 授权你的贡献。
