# ApexDrama UI 设计规范

> 状态：事实标准（基于 2026-12-28 代码审计）。本文件不是愿景稿，是现行实现应当遵守的契约；
> 已知偏离集中列在第 13 节，收敛时按优先级处理，不要在文档外另立标准。
> 任何颜色 / 字号 / 间距的新增，先看第 3–6 节有没有现成令牌；没有，先补令牌或组件，再用。

## 1. 审计结论：统一到什么程度

| 维度 | 统一程度 | 证据 | 主要缺口 |
| --- | --- | --- | --- |
| 颜色 | 基本统一 | `AppColors` 语义令牌在 37 个文件以 `context.colors` 取用；原生 `AppBar` 零使用 | 主题外硬编码约 90 处（多为沉浸式/图片遮罩的合法例外，见 3.4）；`downloads_screen` 的强调蓝、`home_screen` 的桃色等是真偏离 |
| 组件 | 基本统一 | 设置页一带已共用 `SettingTile` / `SettingsGroup` / `AppPillButton` 等原语 | 骨架屏每页自写一份（5+ 处重复）；输入框 / 对话框 / SnackBar 无主题级统一样式 |
| 排版 | 名义统一、执行散落 | `AppTheme` 定义了完整的 `TextTheme` 与平台字体策略 | 全仓 `textTheme` 实际取用为 0 次；268 处内联 `TextStyle(fontSize: …)`，含大量 11.5 / 12.5 / 17.5 等半档字号 |
| 间距 / 圆角 | 半统一 | 页面边距、内容最大宽度、网格列数已有函数收敛 | 无间距令牌表，`EdgeInsets` 数值由作者自由填；圆角 10 / 12 / 14 / 16 / 18 并存，无语义映射 |
| 页面结构 | 统一 | 一级 Tab（底部导航 / 桌面侧边栏）、二级页 `PageHeader`、设置表单页模式明确 | 一级页各自手写顶栏是预期内的（见 8.1），但新页容易无意中再造一套 |
| 动效 | 弱统一 | 时长集中在 160–350ms、曲线以 `easeOutCubic` 为主 | 无动效令牌，数值逐个手填 |
| 状态（加载/空/错误） | 部分统一 | `EmptyState` 已共用；错误文案统一走 `ApiException.userMessage` | 加载态骨架重复实现；错误反馈在 SnackBar / 整页空态 / 行内小字三种形态间无选择规则（本文第 11 节补上） |
| 无障碍 / TV | 局部统一 | 全局 `FocusRingOverlay` 焦点描边、导航焦点节点、组件 `Semantics` | `AppIconButton` 默认 40dp 触控目标低于移动端 44/48 下限；焦点描边色未令牌化 |

一句话：**颜色与组件层已经统一，排版、间距、圆角、动效令牌没有跟上，靠本文收敛。**

## 2. 设计原则

1. **令牌优先**：界面代码只取语义令牌（`context.colors`、`AppTokens`、`DetailPalette`），不写主题相关色值。取不到色先判断是不是已有令牌的别名，不要先写十六进制。
2. **深色沉浸例外**：播放器永远深色、详情页深色取沉浸令牌、浅色跟随全局——这是有意设计，不是没统一（见 3.4 / 8.4）。
3. **组件优先于拼装**：按钮、芯片、设置行、空态、弹层优先用 `lib/widgets/` 既有原语；新原语进 `widgets/` 并补本文条目，不在页面里长出第二份同类实现。
4. **内容优先**：封面、海报、视频是主角；chrome（导航、顶栏、控件）克制、低对比、毛发线分割，不加装饰性渐变（环境光晕 AmbientGlow 与品牌渐变是仅有的两个例外，见 3.3）。
5. **状态必备**：任何数据区必须同时设计加载、成功、空、错误（含重试）、禁用五态，缺一不算完成（见第 11 节）。
6. **平台自适应而非平台分叉**：同一页面在手机 / 平板 / 桌面 / TV 上的差异只允许发生在导航形态、内容宽度、列数与焦点呈现上（见第 12 节），不为某平台另写一套页面。

## 3. 颜色

唯一事实来源：[app_colors.dart](../lib/theme/app_colors.dart) 的 `AppColors`（`ThemeExtension`）与 [app_theme.dart](../lib/theme/app_theme.dart)（Material 3 `ColorScheme` 由同一组令牌派生）。

### 3.1 语义令牌表

| 令牌 | 浅色 | 深色 | 用途 |
| --- | --- | --- | --- |
| `page` | `#FFF8F3` | `#0B0B0E` | 页面底色（`Scaffold.backgroundColor`） |
| `surface` | `#FFFFFF` | `#16161B` | 卡片、面板、分组容器底 |
| `surfaceMuted` | `#F7EFE8` | `#222228` | 次级底：骨架、未选中控件、进度轨道 |
| `navBar` | `#FFFCFA` | `#0E0E12` | 底部导航与系统导航栏底 |
| `textPrimary` | `#1D1917` | `#F5F3F5` | 主文字、图标 |
| `textSecondary` | `#6F635C` | `#A7A3AD` | 次文字、值文本 |
| `textTertiary` | `#7E7066` | `#85818C` | 辅助文字、尾部提示、未选图标 |
| `hairline` | `#F0E5DD` | `#26262D` | 描边、分割线、输入框边框 |
| `brand` | `#F04A15` | `#FF3B5C` | 主操作 / 选中态（浅色暖橙、深色玫瑰，是有意分叉） |
| `brandBright` | `#FF7A3D` | `#FF6B85` | 品牌高亮（渐变亮端、发光） |
| `brandStrong` | `#D0410E` | `#D91B41` | 实心品牌底（配白字）——`SoftChip` 选中、徽章、小 CTA；保证白字对比度达标，**不要**用 `brand` 配白字小字 |
| `brandDeep` | `#C63C0F` | `#E01F45` | 品牌渐变动端 |
| `onBrand` | `#FFFFFF` | `#FFFFFF` | 品牌底上的文字 / 图标 |
| `accentText` | `#C63C0F` | `#FF8FA0` | 软底上的品牌色文字（比 `brand` 更深 / 更亮以保对比度） |
| `accentSoft` | `#FFEDE2` | `#2A1219` | 品牌色浅底（标签、选中容器） |
| `accentSoftBorder` | `#FFD8C4` | `#4A1E2B` | 浅底描边 |
| `goldText` / `goldSoft` | `#8A5A12` / `#FFF3DD` | `#F0C078` / `#2A2114` | 金色文字与浅底（评分、会员入口） |
| `rankGold` | `#C98A35` | `#F0B45C` | 榜单二三名名次数字 |
| `shadow` | `#14000000` | `#33000000` | 统一柔影色（见第 6 节） |
| `glowPrimary` / `glowSecondary` | `#2EFF6A3D` / `#24FFB067` | `#33FF3B5C` / `#1FFF6B85` | 环境光晕（见 3.3） |

固定不随主题变的金色三值在 `AppTokens`：`gold #E9AE5B`、`goldDeep #C98A35`、`goldLight #F8D79C`，及会员横幅的 `gradientGold` / `gradientCrown` / `gradientChampagne`。会员金是品牌资产色，只许出现在会员 / 皇冠场景，不要外溢到普通强调。

### 3.2 取色规则

- 业务代码取色三选一：`context.colors.xxx`（常规页）、`DetailPalette.of(context)`（详情系，见 8.4）、`AppTokens.xxx`（金色与沉浸底，见 3.4）。禁止绕过令牌直接写 `Color(0xFF…)`（例外见 3.4，且必须能在 PR 说明里对应到例外条款）。
- 选中态：文字用 `accentText`、图标用 `brand`、实心填充用 `brandStrong`（侧边栏与底部导航现行约定，见 [app_side_nav.dart](../lib/widgets/app_side_nav.dart)）。
- 状态色：成功 / 警告 / 错误没有专属令牌。现状是复用 `brand` + SnackBar 文案与图标区分——**不新造红绿状态色**；确需错误强调时用 `accentText` 一档，不得引入第二强调色系。

### 3.3 仅有的两个渐变例外

- `brandGradient`：主 CTA 的对角渐变（`brandStrong → brandDeep`），只用于 `AppPillButton` primary 填充，不要复制到其他面。
- `AmbientGlow`：Tab 页背景的双光晕（[ambient_glow.dart](../lib/widgets/ambient_glow.dart)），宽窗下由外壳统一铺一层供玻璃侧边栏取景。业务页不自绘背景光晕，要氛围就套 `AmbientGlow`。

### 3.4 合法硬编码（例外白名单）

以下场景的硬编码是设计而非偏离，新增同类必须落入其中之一并写明理由：

| 场景 | 形式 | 例 |
| --- | --- | --- |
| 沉浸深色面（播放器） | `AppTokens.playerBackground` 等沉浸令牌 + 黑/白半透明遮罩 | 控件底 `#8C141418`、遮罩黑、`Colors.white` alpha 叠层 |
| 图片上叠字 / 角标 | 黑白 scrim（`Colors.black.withValues(alpha: …)` / `Colors.white…`） | `DramaCard` 角标、`PosterArtwork` scrim、`watch_feed_page` |
| 封面兜底色板 | 每部剧的三色由数据生成 | `mock_data.dart` 的 `coverColors`、`GradientArtwork` |
| 会员金资产 | `AppTokens` 渐变与深浅金 | 会员页横幅、皇冠徽章 |
| 弹幕文字阴影 | 黑色投影保可读性 | `danmaku_layer.dart` 的 `Shadow(Color(0xCC000000)…)` |
| 玻璃侧边栏 | 半透明渐变面（宽窗专用，色与光晕配套） | `app_side_nav.dart` 的玻璃渐变与描边 alpha |

不在白名单的现行偏离见第 13 节（如下载页强调蓝、首页桃色点、个人页紫色头像渐变），收敛时改走令牌或移入白名单并备案。

## 4. 排版

### 4.1 字体族（已统一，不要另选）

见 [app_theme.dart](../lib/theme/app_theme.dart) 的 `_platformFontFamily` / `_fontFamilyFallback`：

- Windows：`Microsoft YaHei UI`；macOS / iOS：`PingFang SC`；Android / Linux：系统默认（Noto 系）。回退链：YaHei UI → YaHei → PingFang SC → Noto Sans CJK SC → Source Han Sans SC。
- 不内置字体、不引入第二字族。数字与英文跟随同一字族（这是固定中文字体而非默认 Segoe UI 回退拼凑的原因，注释见源文件）。

### 4.2 字阶（规范值，收敛目标）

`AppTheme` 的 `TextTheme` 已定义下列层级：

| 角色 | 字号 | 字重 | 行高 | 典型用法 |
| --- | --- | --- | --- | --- |
| `displaySmall` | 28 | w800 | 1.22 | 大标题（罕用） |
| `headlineSmall` | 22 | w700 | 1.30 | 页面主标题（新页顶栏外的大标题） |
| `titleLarge` | 18 | w700 | 1.35 | 区块标题、弹层标题 |
| `titleMedium` | 16 | w600 | 1.40 | 卡片标题、列表行标题 |
| `titleSmall` | 14 | w600 | 1.35 | 小标题、强调正文 |
| `bodyLarge` | 15 | w400 | 1.50 | 正文 |
| `bodyMedium` | 14 | w400 | 1.50 | 默认正文 |
| `bodySmall` | 12 | w400 | 1.45 | 辅助说明 |
| `labelLarge` | 14 | w600 | — | 按钮文字 |
| `labelMedium` | 12 | w500 | — | 标签、小按钮 |
| `labelSmall` | 10 | w500 | — | 角标、徽章 |

现状（既成事实）：页面大量使用内联 `TextStyle`——全仓 268 处 `fontSize:` 中 111 处是 `.5` 半档，集中在 12.5（35 次）、11.5（31）、10.5（17）、13.5（11）、14.5（6）；字重以 w600（42）/ w700（32）/ w800（19）为主；浮动 `letterSpacing` 仅 12 处（标题的 0.1–0.3 与负字距的 -0.5 两簇）。这不是每处都调错了，而是同一语义档位被每页微调了 0.5：辅助字在 11 / 11.5 / 12 / 12.5 之间游走，标题在 13.5 / 14 / 14.5 / 15.5 之间游走。`TextTheme` 的数值是当初的意图值，页面是后续视觉调校的结果——收敛以页面聚类校准 `TextTheme` 为准，不以现行 `TextTheme` 数值反向压页面（压回去每处差 0.5–1px，等于全量视觉回归）。

### 4.3 收敛路径（字号 / 字体只许按此推进，禁止大爆炸替换）

**第一步，先校准令牌对齐聚类（只改 [app_theme.dart](../lib/theme/app_theme.dart) 一处）：**

| 语义档 | 存量聚类 | 规范值 | 对应角色 |
| --- | --- | --- | --- |
| 大标题 | 21 / 22（详情）、30（首页展示字，见豁免） | 22 w700 | `headlineSmall` |
| 页标题 | 17 w600（`PageHeader`）、17.5 w700（`SectionHeader`） | 18：`PageHeader` 保持组件内 17 w600 备案，`SectionHeader` 归 `titleLarge` 18 w700 | `titleLarge` |
| 卡片 / 行标题 | 16 w600、15.5、14.5（设置行）、13.5 w600（剧卡） | 16 w600 / 14 w600 两档 | `titleMedium` / `titleSmall` |
| 正文 | 14 / 15 | 14（`bodyMedium`）、15（`bodyLarge`）维持 | `bodyMedium` / `bodyLarge` |
| 辅助字（最大簇） | 12.5 / 12 / 11.5 / 11 | 统一 12（说明类 w400、标签类 w500 靠字重区分，不再靠字号区分）；密集处 11 只许作为组件内备案值（`DramaCard` 元信息行、`SoftChip.dense`） | `bodySmall` / `labelMedium` |
| 微字 | 10.5 / 10 / 9.5 / 9（角标、导航标签） | 统一 10；底部导航与侧边栏标签同为 10（侧边栏选中态靠 w600→w700，不靠放大到 15） | `labelSmall` |

迁移容差：每处改档幅度 ≤0.5px（11.5→12、12.5→12、13.5→14、14.5→14 或 15、10.5→10），需要 >1px 的改动停下来单独评审，不要顺手带走。

**第二步，按杠杆顺序迁移（改一个共享组件 = 全站生效）：**

1. 共享组件先行（11 个文件）：`page_header`（备案值不动）、`section_header`、`setting_tile`（14.5→15 的 `bodyLarge` 或 14 的 `titleSmall`，二选一定档后全设置页生效）、`drama_card`、`soft_chip`、`underline_tabs`、`app_bottom_nav` / `app_side_nav`、`empty_state`、`app_pill_button`（默认改走 `labelLarge`，参数保留但文档标 deprecated）。
2. 常规页面随后：设置系（靠第一步已大部生效，只处理页面自有文字）、搜索、首页、分类、个人、追剧。
3. 详情系收尾：`drama_detail_screen`（21 处）+ `drama_detail_desktop_body`（19 处）按第一步映射表一次扫净；两文件共用 `DetailPalette`，字号同步改避免双栏与移动端不一致。

**第三步，豁免白名单（写死在棘轮测试里，不迁移、不计数）：**

| 豁免 | 位置 | 理由 |
| --- | --- | --- |
| 播放器沉浸控件字 | `player_screen.dart`（26 处）、`watch_feed_page.dart` | 压在视频上，靠字号在控件密度与可读性间调校，另立紧凑沉浸档（整数 11/12/13/14/15）管理，不套正文 `TextTheme`；颜色必须继续走半透明叠层 |
| 弹幕字号 | `danmaku_layer`、`danmaku_prefs` 的 `settings.fontSize` | 是用户偏好值，不是 UI 层级；弹幕设置面板内的 UI 文字不在豁免内 |
| 展示衬线字 | 首页堆叠标题 30px、`GradientArtwork` 水印字 | 品牌展示字体（Songti / STSong / Noto Serif 回退链），是有意为海报式标题引入的第二字族，备案保留 |
| 代码字体 | `simple_markdown.dart` 的 `monospace` | 代码块语义，备案保留 |
| 内部调试页 | `sdk_debug_screen.dart` | 工具页不进用户视线，豁免但不得反向影响正式页 |

**第四步，棘轮防回潮（做完第一步立刻上，不等迁移完成）：**

- 新增 `test/design_typography_test.dart`：扫描 `lib/` 下的 `fontSize:` 字面量，断言①非豁免文件不出现 `.5` 小数位（允许值只有整数档 8–30 内的规范集合）；②违规总数 ≤ 基线值（以立规当日计数写入测试常量，如 111），基线只许下调、不许上调。迁移每完成一页就把基线往下调一格。
- 不引入 analyzer 自定义规则插件（成本高于收益）；颜色同理的数量棘轮留待需要时同法扩展。
- 字体族不需要再做什么：族名全仓只有 `app_theme`（正文字族链）+ 上表两个展示回退链 + `monospace`，无页面自选族；内联 `TextStyle` 不写 `fontFamily` 时继承主题字族，新增同类例外必须进豁免表。

收敛规则（评审口径）：

- **新代码必须取 `TextTheme` 角色**（`Theme.of(context).textTheme.titleMedium` 等），继承语义；或复用已收敛组件的内部样式；新内联 `TextStyle(fontSize: …)` 视为评审问题，确需时在组件内备案并写明语义档位。
- 半档字号不新增，存量按 4.3 第一步的映射表就近归档。
- 颜色不在文字样式里写死：样式只定字号/字重/行高，颜色在取用处从令牌叠加（详情 / 沉浸面走各自调色层）。
- 一屏信息层级不超过三层：`textPrimary`（主）→ `textSecondary`（次）→ `textTertiary`（辅），靠深浅与字重分层，不靠多色。
- 文案语言：中文文案、标识符英文；平台在文字与注释中统称「水果」，不点名（仓库既有约定）。

## 5. 间距与布局

### 5.1 页面框架令牌（事实标准）

见 [page_layout.dart](../lib/widgets/page_layout.dart)：

| 令牌 / 函数 | 值 | 用途 |
| --- | --- | --- |
| `AppTokens.pagePadding` | 16 | 页面水平边距（窄屏） |
| `AppTokens.maxContentWidth` | 720 | 移动 / 平板内容最大宽度与表单页居中上限 |
| `horizontalPagePadding(context)` | 桌面最大 1200、其余 720，居中 | 内容页边距（桌面放宽是既成决策，勿改 720 全平台统一） |
| `horizontalFormPadding(context)` | 默认 720 居中 | 设置 / 表单单列页边距，避免标题与开关相距过远 |
| `dramaGridColumns(width)` | <300→2、≥600→4、≥880→5、≥1160→6 列 | 海报网格列数阶梯 |
| 宽窗断点 | ≥720 用左侧导航，否则底部导航 | 见 [app_shell.dart](../lib/screens/app_shell.dart) |

### 5.2 间距阶梯（收敛目标）

现状是无令牌表、各页手填，常见值有 4 / 6 / 8 / 10 / 12 / 14 / 16 / 18 / 24。规范阶梯（只允许从中取值，含组件内边距）：

`4 · 8 · 12 · 16 · 24 · 32`（页面区块纵向间距用 24 / 32，卡片内边距用 16，行内小间隔用 4 / 8）。

- 10 / 14 / 18 等中间值不新增；存量组件的 18（如 `AppPillButton.horizontalPadding` 默认）保留为组件默认值，不扩散到页面层。
- 页面级边距一律走 5.1 函数，禁止自写 `EdgeInsets.symmetric(horizontal: 16)` 充当页面边距（组件内部 padding 不受此限）。
- 触控目标：常规交互 ≥ 44×44（页面返回键、设置行高 54 即此例）；图标按钮默认 40 是已知偏离（见第 13 节），新图标按钮不得小于 44，密集工具栏确需缩小时在组件参数里显式声明并保证不小于 40。

### 5.3 安全区与系统栏

状态栏透明、导航栏色取 `navBar`，由 `AppShell` 统一以 `SystemUiOverlayStyle` 设定；页面不自设系统栏颜色。内容避让刘海 / 手势条用 `SafeArea`（`PageHeader` 已内建 `bottom: false` 的 `SafeArea`）。

## 6. 圆角、描边与阴影

| 语义 | 规范值 | 现状对应 |
| --- | --- | --- |
| 大卡片 / 分组容器 | 18（`AppTokens.cardRadius`）或 16（`SettingsGroup`） | `SettingsGroup` 用 16 + 0.8 描边，是设置页标准；新卡片选 16 或 18 之一并保持全页一致，不在 14 / 20 之间新开档 |
| 海报 / 中卡 | 12（`AppTokens.smallRadius`） | `DramaCard` 12 |
| 控件（芯片、输入、菜单项） | 8–12，同一组件内固定 | `SoftChip` 10（dense 8）、设置菜单项多用 12 |
| 胶囊按钮 | 高度的一半（普通）或显式小圆角（大 CTA） | `AppPillButton` 默认 `height / 2` |
| 把手 / 指示条 | 2 | `CastSheetHandle`（36×4） |
| 描边 | `hairline` 色、0.8 粗（组件边框的既成惯例） | `SettingsGroup`、`AppIconButton`、`SoftChip` |
| 分割线 | `hairline` 0.8（`SettingTile`、`UnderlineTabs` 底线） | 不用深色分割线 |
| 阴影 | `colors.softShadow`：`shadow` 色、blur 20、offset (0, 8) | 仅主浮层使用；列表与普通卡片靠描边分层，不叠重影 |

禁止：组件内部再发明新圆角档（现状 10 / 11 / 13 / 14 的零散值只许存量维持，改到哪页收敛到哪页）。

## 7. 组件目录

新代码只许用下表组件或在其上组合；「不要再造」指功能等价的第二实现。

| 组件 | 文件 | 规范要点 | 用在哪 |
| --- | --- | --- | --- |
| `AppPillButton` | `widgets/app_pill_button.dart` | 全应用唯一 CTA 原语。五种调子 Tone：`primary`（品牌渐变+白字，唯一主按钮级别）、`tonal`、`white`、`gold`（会员场景）、`dark`（沉浸面）。默认高 40、左右内边距 18、字 14 w600；大 CTA 可传 `radius` 收小圆角，`expand` 撑满 | 所有页面的提交 / 确认 / 引导动作 |
| `AppIconButton` | `widgets/app_icon_button.dart` | 40dp 圆面 + 0.8 描边 + 20 号图标；`plain` 裸图标用于图片顶栏。必带 `tooltip` | 搜索 / 设置入口、顶栏小动作 |
| `SoftChip` | `widgets/soft_chip.dart` | 选中实心 `brandStrong`+白字，未选 `surface`+描边+`textSecondary`；圆角 10（dense 8），字 12.5/11.5（收敛目标 12/11，见 4.2） | 分类筛选、搜索历史（dense 可长按删除） |
| `UnderlineTabs` | `widgets/underline_tabs.dart` | 下划线 Tab，底部 `hairline` 线，间距默认 24，支持 dense 与无底线模式 | 内容分类切换（追剧、榜单子页等） |
| `SectionHeader` | `widgets/section_header.dart` | 标题 17.5（收敛至 `titleLarge` 18）+ 可选尾部文字/图标/箭头；动作型尾部（如「清空」）必须 `showChevron: false` | 首页等内容分区的区头 |
| `PageHeader` | `widgets/page_header.dart` | 高 56、居中标题 17 w600、左返回键（44 触控）、可选尾部动作；内建 `SafeArea` | 所有二级 push 页（设置系、搜索、关于等）。**禁止**用原生 `AppBar`（全仓零使用是约定不是巧合） |
| `SettingTile` | `widgets/setting_tile.dart` | 高 54、左图标 20 + 标题、右值文本（最多占行宽 55%，超长省略号）、默认箭头，`trailing` 可替换为开关；底部 0.8 分割线可关 | 设置类列表行（全局标准行） |
| `SettingsGroup` / `SettingsSectionTitle` | `widgets/settings_group.dart` | 分组容器：`surface` + 16 圆角 + 0.8 描边 + 裁剪；组标题 12 w600 `textSecondary` | 设置页分组（设置主页、播放设置共用） |
| `EmptyState` | `widgets/empty_state.dart` | 156×118 插画区（光晕 + 图标）+ 标题 + 说明 + 可选 `AppPillButton` 动作；强调色默认 `brand`，可用 `accent` 覆盖（仅场景色） | 空态统一形态，见第 11 节 |
| `DramaCard` | `widgets/drama_card.dart` | 海报圆角 12、左上徽章与季标二选一不叠加、左下「全N集 / 共X季N集」、标题下「评分 · 分类」单行；无评分/在追数时隐藏对应段 | 首页、分类、搜索、追剧的剧集格 |
| `PosterArtwork` / `GradientArtwork` | `widgets/poster_artwork.dart`、`gradient_artwork.dart` | 真实封面优先，加载/失败/无图回落三色渐变（`coverColorsSeed` 重建），任何情况不空屏；三档 scrim 强度 card/thumb/full 向下递增 | 全应用封面渲染唯一入口 |
| `AppBottomNav` / `AppSideNav` | `widgets/app_bottom_nav.dart`、`app_side_nav.dart` | 同一套 `AppNavEntry`（label + outlined / selected 用 rounded），页索引映射同一 `IndexedStack`。移动 5 页，桌面 7 页（多榜单 / 最近更新）。桌面液态玻璃：宽 178、收起 76；选中文字 `accentText`、图标 `brand` | 一级导航唯一实现，见 8.1 |
| `AmbientGlow` / `AmbientGlowBackdrop` | `widgets/ambient_glow.dart` | Tab 页背景双光晕；宽窗外壳铺满全窗供玻璃侧边栏取景，内容页各自再叠（不透明底盖住） | AppShell 与各 Tab 页 |
| `FocusRingOverlay` | `widgets/focus_ring_overlay.dart` | 全局焦点描边（`MaterialApp.builder` 挂载），解决遥控/键盘焦点被封面盖住不可见 | 全应用自动生效，页面不自绘焦点 |
| 弹层外壳（把手 / 标题 / 提示） | `widgets/cast_sheet_chrome.dart`、`player_sheet_header.dart` 等 | 拖动把手 36×4 圆角 2、底部运行提示 11.5 字（收敛至 `bodySmall`）；新弹层复用同类 chrome，不另画把手 | 投屏、播放器动作面板 |
| 骨架（目标组件，未统一） | 现状：`widgets/rank_skeletons.dart` + 各页私有 `_Skeleton*` | 收敛方向见第 13 节：抽 `SkeletonCard` / `SkeletonRow` 到 `widgets/` 后各页只传形状 | 分类、首页、搜索、榜单加载态 |

输入框与弹层对话框现状无共享组件：全仓仅 5 处 `TextField`，各自写 `InputDecoration`（搜索、资料编辑、WebDAV 同步、投屏手动添加、SDK 调试页）。规范（收敛目标）：新输入框必须以搜索页的组合为模板——`surfaceMuted` 底或 `surface` 底 + `hairline` 边、圆角 12、聚焦边 `brand`、提示字 `textTertiary`；第 2 次复用同一组合时先抽成 `widgets/` 组件再写页面（见第 14 节）。

## 8. 页面模式

### 8.1 一级 Tab 页（外壳内，custom 顶栏）

`AppShell` 的 `IndexedStack` 常驻 7 页保活（0 首页 / 1 分类 / 2 看剧 / 3 榜单 / 4 最近更新 / 5 追剧 / 6 我的），不随切换销毁。导航形态按宽窗断点 720 切换：宽用左侧玻璃栏，窄用底部导航；榜单 / 最近更新移动端无导航入口，只能从首页入口进入。一级页顶栏是页面自绘的（搜索入口、标题等），不套 `PageHeader`，但返回键语义、图标按钮、边距必须走第 5 / 7 节。

### 8.2 二级页（push 进入）

标准骨架：`PageHeader`（标题居中 + 返回）→ 内容区走 `horizontalPagePadding`（阅读/列表页）或 `horizontalFormPadding`（表单页）。滚动区底部留白与页面边距同级，不贴边、不顶到手势条。

### 8.3 设置 / 表单页

`SettingsSectionTitle` 分组 → `SettingsGroup` 容器 → `SettingTile` 行（值 / 箭头 / `Switch` 三选一尾部）。开关取色走 `AppTheme.switchTheme`（选中 `brand` 轨道），页面不自定开关色。危险动作（清空、退出）用文字红色语义：现有实现以 `accentText` / 错误文案 + 确认弹层表达，不引入独立-danger 色（见 3.2）。

### 8.4 沉浸页（详情 / 播放 / 看剧流）

- 详情页取色走 `DetailPalette`（[detail_palette.dart](../lib/theme/detail_palette.dart)）：深色取沉浸令牌（近黑底、半透明白字、浅底深字 chip 选中态），浅色回落全局令牌；详情页及桌面双栏主体只许从这里取色，不直接读 `context.colors` 的页面底。
- 播放器永远深色（`AppTokens.playerBackground`），控件叠层用白 / 黑半透明（3.4 白名单）；播放器页的既有硬编码色在看护范围内，不外溢到普通页面。
- 封面色板：历史 / 收藏快照刻意不存真实封面 URL（签名会过期），只存种子，展示时 `paletteFor` 重建三色渐变——这是数据契约，UI 不得绕过。

### 8.5 弹层与对话框

底部弹层（投屏、播放动作）用把手 + 圆角顶 + `side` 描边模式（见 `cast_sheet_chrome.dart`），确认类走 `AlertDialog` 的 Material 默认并只改取色。遮罩、圆角与动效收敛目标见第 9 / 10 节；新弹层先搜「有没有同类弹层可复用外壳」。

## 9. 图标与影像

- 图标库只有 Material Icons：未选态 `*_outlined`、选中态 `*_rounded`（导航条目既成约定）；其余用 `*_rounded`。禁止 emoji 作图标（`Icons.emoji_events_*` 是 Material 图标名，不是 emoji，属合规）。
- 图标尺寸：行内 20、顶栏 19–20、紧凑尾部 13–15（`SectionHeader`）、空态插画内放大的以组件为准。同页同层级图标不混尺寸。
- 封面唯一入口 `PosterArtwork`：真实图（磁盘缓存 + HEIC 回退）→ 失败回落渐变，加载中露渐变不露白（细节契约在组件注释，改动先读）。
- 影像上的文字必须有 scrim：海报角标、流画面标题等按 3.4 的 alpha 叠层执行，禁止无遮罩白字压图。

## 10. 动效

现状：时长以 160–350ms 为主（300 / 180 最常见），曲线以 `easeOutCubic` 为主，>500ms 只见于播放器过渡与光晕类慢动画。规范：

| 场景 | 时长 | 曲线 |
| --- | --- | --- |
| 点击即时反馈（水波纹由 `InkSparkle` 全局提供） | 系统默认 | — |
| 控件状态切换、弹层进出、Tab 切换 | 180–300ms | `easeOutCubic` |
| 页面转场 | 250–350ms | `easeOutCubic` |
| 列表项入场 | ≤300ms，错开 ≤30ms | `easeOutCubic` |
| 播放器 / 小窗等沉浸过渡 | ≤600ms，且必须可被新操作打断 | 存量曲线维持 |

禁止 >400ms 的普通 UI 动画（沉浸过渡除外）、弹跳 / 旋转装饰动画、闪烁。全局水波纹工厂在 `AppTheme`（`InkSparkle.splashFactory`），页面不自换 splash。

## 11. 状态设计（每页必查）

| 状态 | 规范形态 | 收敛说明 |
| --- | --- | --- |
| 加载 | 骨架占位（形状贴近真实内容：海报格用 `_SkeletonCard` 式、行用灰条） | 骨架实现尚未统一（第 13 节）。新页先复用最接近的现成骨架，并登记待抽取；纯转圈只准用于按钮内短操作与无法定型的整页加载 |
| 成功 | 数据区正常呈现；长任务完成用轻反馈（SnackBar / 按钮文案变化），不弹模态打断 | — |
| 空 | 全页空态用 `EmptyState`（图标 + 标题 + 说明 + 动作按钮，如「去逛逛」）；局部无数据显示克制小字，不留白洞 | 引导动作必须可达，不只说「暂无数据」 |
| 错误 | 行内可恢复：小字提示 + 点按整区重试（如详情页聚合失败、首页降级条）；整页失败：说明原因（统一取 `ApiException.userMessage`，禁止把原始异常抛给用户）+ 重试入口；瞬时失败：SnackBar 一句人话 | 三种形态按「能否保留已有内容」选：能保留主体→行内；不能→整页；已完成动作的后续失败→SnackBar |
| 禁用 | 按钮 `onPressed: null` 的 Material 禁用态；耗时动作进行中禁用并显示进度（线性进度走主题色，见 `progressIndicatorTheme`） | 禁用不得仅靠变灰到不可读：文字仍 ≥ `textTertiary` 对比 |
| 部分加载 | 列表分页追加保持已载内容，失败只提示追加失败，不清屏 | 多页接口按 cursor 翻页，页数有上限（数据层约定，UI 呈现到底停止） |

## 12. 平台与无障碍

| 维度 | 约定 |
| --- | --- |
| 手机 ↔ 桌面 | ≥720 宽切左侧玻璃侧边栏（178 / 收起 76），<720 用底部导航（5 页）。内容边距与列数走第 5 节函数。桌面额外：鼠标拖拽滚动已在 `MaterialApp.scrollBehavior` 放开，页面不另接管 |
| TV / 遥控 | 焦点层级：内容 → 导航 → 首页 → 退系统（`AppShell._handleBack`，仅遥控/键鼠输入模式生效，触屏返回交系统）。焦点可见性靠全局 `FocusRingOverlay`，页面不自绘选中框；需要焦点回流的区域（看剧流翻页）按 [app_pill_button.dart](../lib/widgets/app_pill_button.dart) 的 `focusNode` 注释接线。TV 搜索输入走强制调起键盘的既有接线（参考 search 的 TV 焦点测试），裸 `TextField` 在电视不可用 |
| 深浅色 | 三档（跟随系统 / 浅 / 深，`appearanceMode` 持久化）全局生效；详情页跟随（见 8.4），播放器恒深。切换无需重启，靠 `ValueListenableBuilder<ThemeMode>` 重建 `MaterialApp` |
| 对比度 | 小字文字 ≥ 4.5:1：这正是 `brandStrong` / `accentText` 存在的原因——配白字小字用 `brandStrong` 不用 `brand`。`textTertiary` 只许用于辅助大字距信息，不承载关键操作文案 |
| 触控 | 常规目标 ≥44（见 5.2），相邻目标间距 ≥8。`AppIconButton` 的 40 是存量偏离，新场景不得沿用小于 44 的自定义尺寸（密集顶栏的 40 存量维持） |
| 屏幕阅读 | 可点卡片与组件必须有 `Semantics`（`DramaCard` 的组合标签、`SoftChip` 的 selected 态是范例）；图标按钮必备 `tooltip` |
| 动态字体 | 字号走逻辑像素与 `TextTheme`，系统字体缩放自动生效；不用固定像素封顶截断标题（省略号截断只发生在 `PageHeader` 这类单行居中标题） |

## 13. 已知偏离与收敛清单

按性价比排序；处理时只改对应条目，不顺手重构无关界面。

| # | 偏离 | 位置 | 收敛动作 |
| --- | --- | --- | --- |
| 1 | `textTheme` 定义完整但取用为 0，268 处内联字号（含 111 处半档） | 全仓 screens/widgets | 按 4.3 四步收敛：先以页面聚类校准 `TextTheme` → 共享组件先行 → 页面随后 → 详情系收尾，并以棘轮测试（`test/design_typography_test.dart`）防回潮。禁止大爆炸全量替换，也不要用 `dart format` 全文件格式化（会制造大量无关 diff） |
| 2 | 骨架屏 5+ 份私有实现 | `home_screen._SkeletonCard`、`category_screen`（含 `_PanelSkeleton`）、`search_screen` 三个、`rank_skeletons.dart` | 抽 `SkeletonCard` / `SkeletonRow` 到 `widgets/`，各页替换；先抽海报卡骨架（复用面最大） |
| 3 | 主题外强调色硬编码 | `downloads_screen.dart` 的 `#7E9BE0`（两处）、`home_screen.dart` 的 `#FFB199` | 改走 `accentText` / `brandBright`，或判定为场景色移入 3.4 白名单备案 |
| 4 | 紫色头像渐变与通用品牌色冲突 | `profile_screen.dart` 的 `#F1DFFF → #C7A9F2` | 换不过期头像策略（金色系或 `accentSoft` 底），不要以「头像好看」保留第二色系 |
| 5 | 输入框 / 对话框 / SnackBar 无主题级样式 | `app_theme.dart`（缺 `inputDecorationTheme` 等） | 在 `AppTheme` 补 `InputDecorationTheme`（按第 7 节输入框模板）、`dialogTheme` / `bottomSheetTheme` / `snackBarTheme`，新页自动继承；存量逐页跟随 |
| 6 | 玻璃侧边栏色值为字面量 | `app_side_nav.dart` 玻璃渐变与 alpha | 移入 `AppColors` 两个玻璃面令牌（明暗各一对），或在该文件顶部集中为具名常量并注明与光晕配套关系 |
| 7 | 无间距 / 动效令牌 | `page_layout.dart` 只有框架令牌 | 按 5.2 / 第 10 节补常量阶梯（可先落文档值、随用随加常量），不一次性改全仓 |
| 8 | `AppIconButton` 触控 40dp | `widgets/app_icon_button.dart` | 评估顶栏密度后默认改 44，`plain` 模式可保留小尺寸但点击区不变（扩命中区） |

## 14. 治理：新增东西怎么进体系

1. **新增颜色**：先查第 3 节。确需新语义时在 `AppColors` 加令牌并同时给浅 / 深两值（+ `copyWith` / `lerp`），在本文 3.1 表登记一行；只服务单一场景的色（如会员金）进 `AppTokens` 并在 3.4 备案。
2. **新增组件**：第 2 次出现同类拼装时抽到 `widgets/`，文件名即组件名，样式走令牌，在第 7 节目录登记。组件必须自带空/加载/错误/禁用中适用者的表现。
3. **新增页面**：三问——顶栏走 `PageHeader` 还是套一级页模式（8.1/8.2）？边距走哪个 `page_layout` 函数？五态齐了吗（第 11 节）？
4. **改既有令牌值**：视为全应用视觉变更，PR 说明中附改动前后对照（明暗双截或色值表 diff），并跑布局回归（见下）。
5. **禁止项速查**：另外写一套按钮/芯片/设置行；原生 `AppBar`；emoji 图标；蓝紫渐变与第二强调色系；字面量颜色进业务页（3.4 例外除外）；整页加载只转圈；错误原文抛给用户。

### 完成前验证

```bash
flutter analyze        # 必须零 issue（CI 门禁）
flutter test test/ui_layout_check_test.dart   # 改共享 widget / 主题后必跑；本机全量跑有并发 OOM 风险时用 --concurrency=1
```

目视自查清单：浅 / 深两档各看一遍目标页；窄屏（360dp 宽）与桌面宽窗（≥1200）各看一遍；TV 焦点路径点一遍（返回键逐级收敛）；空 / 错误 / 加载三态各触发一次。

## 15. 速查卡

```
取色    context.colors.*            沉浸底 AppTokens.*        详情 DetailPalette.of(context)
底色    page 页 / surface 卡 / surfaceMuted 次级            描边 hairline 0.8
文字    textPrimary 主 / textSecondary 次 / textTertiary 辅  字走 TextTheme，颜色在样式外叠加
主操作  brandStrong 填充（小字白字）   软底 accentSoft+accentText   渐变仅 AppPillButton primary
边距    页 horizontalPagePadding / 表单 horizontalFormPadding（16 起、720 居中，桌面 1200）
间距    4 / 8 / 12 / 16 / 24 / 32      圆角 卡 16–18 · 海报 12 · 控件 8–12 · 胶囊 半高
页面    一级页自绘顶栏（保活 IndexedStack） 二级页 PageHeader（56 高） 设置 SettingsGroup+SettingTile(54)
导航    ≥720 左侧玻璃栏 178（收起 76）  <720 底部 5 页   选中：图标 brand、文字 accentText
影像    PosterArtwork 唯一入口        图上字必带 scrim       图标 Material（未选 outlined / 选中 rounded）
动效    180–300ms easeOutCubic        水波纹 InkSparkle 全局   >400ms 仅播放器沉浸过渡
状态    加载骨架 / 空 EmptyState / 错误 row+重试或整页+重试 / 瞬时 SnackBar（禁抛原文）
```
