<p align="center">
  <img src="Sources/ChipmunkApp/Resources/Chipmunk.png" width="140" alt="Chipmunk 应用图标" />
</p>

<h1 align="center">Chipmunk</h1>

<p align="center"><strong>你的模型。你的工作区。你的决定。</strong></p>

<p align="center">面向 macOS 的本地优先（local-first）AI 工作区，iPhone 伴侣应用正在开发中。</p>

<p align="center">
  <a href="#快速开始">快速开始</a> ·
  <a href="#工作区">功能特性</a> ·
  <a href="#模型选择">模型</a> ·
  <a href="docs/User-guide.md">用户指南</a> ·
  <a href="#项目状态">项目状态</a>
</p>

<p align="center"><a href="README.md">English</a> | <a href="README.ko.md">한국어</a> | <strong>简体中文</strong></p>

Chipmunk 将日常对话、个人助理、文档以及审批优先（approval-first）的编码体验
整合到同一款原生应用中。使用运行在你 Mac 上的模型，让工作在本地井然有序；
当主机可用时，还可以通过配对设备继续。助手可以访问哪些文件、账户和操作，
都由你来选择。

> **开发状态：** macOS 1.0.0 (100) 构建是面向可信项目、由所有者自主运营评估的
> 本地候选版本，不是公开发布或经客户认证的版本。iPhone 伴侣应用已完成模拟器
> 与未签名构建验证；实际安装与真机配对仍有待认证。

## 快速开始

### macOS

已经有构建好的 Mac 应用？直接打开它。全新的合格配置文件会在可用时自动选择
Apple 免费的端侧模型，无需服务器、API 密钥、账户或云端回退。如果不可用，
Chipmunk 会说明原因，并提供明确的本地服务器设置指引；即使没有模型，浏览
聊天记录、制品（Artifacts）和项目文件仍然可用。

从源码构建需要选择完整版 Xcode，经过测试的本地包要求 Apple silicon Mac。
应用的最低 macOS 部署目标为 13.0；个别功能另有操作系统、硬件或连接要求。

在仓库根目录执行：

```bash
swift build
bash Tools/qualify-local.sh
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

构建并验证优化后的本地候选版本（包括可选的、单独受限的 Python worker）：

```bash
python3 Tools/IsolatedRunner/prepare-runtime.py --fetch
CHIPMUNK_ISOLATED_RUNNER=require CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh release --candidate
bash Tools/verify-candidate.sh --launch
bash Tools/verify-candidate.sh --isolated
bash Tools/verify-candidate.sh --local-startup
python3 Tools/build-input-manifest.py --write .build/out/v1/Build-Inputs.sha256
python3 Tools/build-input-manifest.py --verify .build/out/v1/Build-Inputs.sha256
```

本地启动诊断会用一个一次性配置文件对着合成的回环（loopback）流运行，
包括已保存的历史与上报的 token 数。它不会查询模型或真实的 provider 账户。
使用 `bash Tools/qualify-local.sh --help` 可选择启用原生布局与本地工具链
fixtures。

固定版本的 Python 运行时由显式的构建步骤获取，而不是在应用使用时获取。
打包好的候选版本无需安装 Python 即可进行隔离检查。普通应用也可以在没有
该可选缓存的情况下构建。

从一个一次性的库开始（先退出所有正在运行的 Chipmunk 进程）：

```bash
open -n .build/out/v1/Chipmunk.app --args --temporary-library
```

临时模式只是分离应用数据；它**不是**操作系统沙盒。可选的
[隔离 Python 检查](docs/Isolated-Python.md)是一个独立的、受 App Sandbox
限制的 worker，仅在捆绑了已验证运行时的构建中可用。它在一份一次性副本中
运行一个经显式审查的同步 unittest，从不写入原始项目，也不会回退到普通的
trusted 检查。其他项目运行保留正常的 Mac 权限。

关于安装、回滚与支持的系统，请阅读
[Mac 发布指南](docs/Mac-release.md)。本开发阶段没有公开安装器，也没有
经过公证（notarized）的发行版。

### 安装 GitHub 发行版

发行版发布后，从[官方 GitHub Releases 页面](https://github.com/ChipmunkLabs/chipmunk/releases)
下载其 ZIP 及配套的 SHA-256 校验和。经过测试的 Mac 包为 Apple silicon
（arm64）；macOS 13.0 是其部署目标，并不保证所有功能都能在该系统上运行。
Apple Intelligence 需要 macOS 26 或更高版本上的合格 Mac。
优先选择经 **Developer ID 签名并经 Apple 公证**的发行版。

在 Mac 上，用同一发行版的校验和验证压缩包（例如，在「下载」文件夹的终端中
运行 `shasum -a 256 -c "YOUR-ARCHIVE.zip.sha256"`，把示例替换为你下载的
校验和文件名）。数值不一致时不要安装。双击已验证的 ZIP 解压，然后将整个
`Chipmunk.app` 移到「应用程序」。如果要替换旧构建，先退出 Chipmunk、备份
你的库，并保留一份旧版应用的副本，再打开新版。

明确标注的本地或社区预览版可能是 ad-hoc 签名，而非 Apple 公证。macOS 可能
警告无法验证开发者。校验和匹配只是将下载内容与发布的校验和进行比对；它本身
并不确立对发布者的信任。

只有在信任来源且已验证下载的情况下，才尝试打开应用；如果该选项可用，再按
[Apple 的按应用批准说明](https://support.apple.com/en-us/102445)
在**系统设置 → 隐私与安全性 → 仍要打开**中操作。这一步是可选的，公证构建
并不要求它，也不会让应用获得 Apple 信任。不要停用 Gatekeeper，也不要覆盖
恶意软件警告。如有疑问，从源码构建，或等待公证发行版。

Settings → Help & shortcuts 中有一个可选的 **Check for updates** 按钮。
它只在你点击时检查 GitHub 上最新的公开稳定发行版，绝不下载或执行更新，也
不使用你的 GitHub 凭据。预览版/预发布版本不属于此稳定版检查；预览版请手动
查看 Releases 页面。公开发行版与本地候选版本相互独立。维护者可使用
[发布签名指南](docs/Release-signing.md)完成单独的 Apple 公证构建与可选的
受保护 GitHub workflow。

### iPhone 伴侣应用

在 Xcode 中打开 [Phone/Chipmunk.xcodeproj](Phone/Chipmunk.xcodeproj)。
模拟器测试与未签名的通用 iOS 构建，请遵循
[iPhone 伴侣指南](Phone/README.md)。实际的 iPhone 安装、签名与私有设备
配对仍是单独的所有者批准步骤。

## 工作区

设计参考与合成界面预览见
[原生桌面功能与发布评审](docs/Desktop-product-research.md)；更新的原生截图
与验证范围见[整合产品冲刺](docs/Sustained-product-sprint.md)。

| 功能 | 你可以做什么 |
| --- | --- |
| Chat | 流式回复、精确选择本地上下文、从已保存的回合分支、收藏消息、用键盘切换聊天、打开只读参考窗口、恢复草稿，以及在 Sections 内分组 Projects。 |
| Chip | 带聊天、辅导、测验和头脑风暴模式的个人助理。已保存的线程按 provider 相互隔离。 |
| MiniChips | 在共享房间或私信中与具名队友协作。在兼容的本地 API 上按序独立评审，或显式使用有界的并行批次，然后综合并保存可归属的任务报告。 |
| Code | 搜索已索引的文件/符号，查看本地 Git 提交与精确 diff，构建经显式审查的多文件源码计划，恢复引导式编码任务设置，预览编辑，并以真实的退出码和观察到的测试证据批准具名 check run。 |
| Code Review | 查看本地与 GitHub pull request 的 diff，比较修订版本，做行级笔记并请求本地模型评审。 |
| Artifacts | 原生源码/预览分栏编辑、本地查找与大纲、经审查的选中文本修订、项目/标签过滤与关联制品链接、基于源码的备忘录与引用审查、清单进度、有界的 Markdown/CSV 表格编辑、版本历史与文本、打印式 PDF、可移植的单制品导出，或经检查的多制品打包。 |
| Schedule | 用本地来源、时区和安静时间创建经审查的个人例程，查看收件箱，可选择暂停自动运行或启用通用 macOS 结果通知。 |
| Activity | 从同一个本地页面打开待评审、任务、结果与近期本地回执的去处，或把选中的摘要评审为复制到 Artifact 或 Chip 的草稿。 |
| Device Link | 显式配对 Mac 或 iPhone，浏览实时活动与精确的提议 diff，比较草稿，显式分享已完成的已保存文本，并使用有界的仅内存缓存读取。Coding Monitor、完整只读与控制授权各自独立。 |
| Menu bar、Scratchpad 与 Desktop Chip | 打开工作区快捷方式，查看模型状态、本地用量与脱敏的待办活动，编辑选中的 Scratchpad 文本，可选地进行端侧听写并使用浮动伴侣。 |
| Stats | 真实请求数、provider 上报的输入/输出 token（可用时）、按路由的用量、滚动 24 小时/7 天总计，以及可选的应用级请求上限与下一时段计时。 |
| Storage and backups | 度量分类存储，预览清理符合条件的旧只读结果或中间 Artifact 版本，备份或恢复本地库。不会自动删除。 |

**日常快捷键：** `⌘N` 新建聊天，`⌘F` 在当前对话中查找文本，`⌘G` 与 `⇧⌘G`
在匹配项之间移动，`⌘K` 打开命令，`⌥⌘J` 切换聊天，`⌥⌘F` 跨聊天、制品、
当前 provider 的 Chip 对话、MiniChips 房间与日程搜索已保存的本地工作区。
使用文件按钮或 `@file` 在插入引用前预览文本、本地提取的 PDF 文本或端侧
图像 OCR。只有经审查的文本会被插入；原始文档/图像绝不会隐式上传。支持的
基于密钥的云端路由另行提供精确的图像预览与单次上传审查。二进制文件会被
规范化，且不保留在聊天历史中。用 `@` 选择经审查的引用或队友，用 `/` 执行
操作或调用提示词模板。在聊天或 MiniChips 中打开 **Saved prompts**（书签
图标）创建并复用你自己的填空工作流，预览填充后的文本并在不发送的情况下
插入。在项目聊天中，笔记图标打开按项目的简报；用上下文审查按钮把该确切
修订显式纳入一次本地回复。云端评审有单独的未勾选简报控件。普通发送与关联
发送都不会自动包含它。

在 **Settings → Sidebar** 或 **More → Customize sidebar** 中选择并重新
排序可选工具。常规的 More 菜单只包含隐藏的工具和自定义操作。

用 `⌘,` 打开设置。**General** 保存你偏好的发送快捷键、可选的默认回复指令、
文本大小、阅读宽度、启动行为与实时回复跟随。**Local models** 包含显式的
仅回环服务器目录查找器；**Cloud models** 管理可选的 API 路由；
**Usage & limits** 显示实际记录的用量与可选的本地请求上限。
**Privacy & access** 直接链接到插件授权、配对设备与日程；**Data & backup**
处理库位置与恢复。菜单栏面板提供快捷的工作区操作、安全的模型状态摘要、
近期用量、需要设置或重连时的直达模型设置，以及 Desktop Chip 的显示/隐藏
控制。在 **Settings → Appearance** 中选择自定义强调色，或导入/导出有界的、
仅含数据的 `.chiptheme` 文件，并带浅色/深色对比预览。在 **Menu bar & Chip**
中，选择经典 Pixel 吉祥物、全身版 Plush Chip，或最多导入八张个人 PNG/JPEG
图像到你的本地库。已有的 Pixel 选择会保留。个人图像使用柔和的动作与状态
标记。

<p align="center">
  <img src="docs/images/desktop-chip-plush-preview.png" width="540" alt="十二种活动姿势中的原创全身版 Plush Chip" />
  <br /><sub>原生渲染器中的 Plush Chip 活动状态。</sub>
</p>

在侧边栏中按 **Sections → Projects → chats** 组织。先创建一个分区（section），
再把项目创建或移入其中；未分区的项目留在 Sections 区域内。独立聊天可以直接
属于某个分区。置顶或归档的聊天优先显示。删除分区绝不会删除其中的项目、
对话、草稿、文件夹链接或权限策略。

<p align="center">
  <img src="docs/images/stats-preview.png" width="720" alt="Chipmunk Stats 显示示例请求数、token 与可选的滚动用量上限" />
  <br /><sub>深色模式下的 Stats，使用合成示例数据。</sub>
</p>

Stats 包含可访问的滚动活动图，记录真实的尝试与完成结果，而不是推断的
provider 账户配额。

<p align="center">
  <img src="docs/images/usage-activity-preview.png" width="620" alt="原生滚动用量活动图，显示已完成与其他记录的尝试" />
  <br /><sub>实际的原生用量活动，使用合成记录数据。</sub>
</p>

**Data &amp; backup → Optimize library storage** 预览符合条件的旧日程结果与
中间制品修订。每个类别都有单独的确认；当前聊天、制品、项目文件、凭据与其他
位置的备份都不会被此功能删除。

<p align="center">
  <img src="docs/images/storage-optimization-preview.png" width="690" alt="原生库存储优化评审，列出确切的符合条件旧日程结果与制品修订选项" />
  <br /><sub>实际的本地存储评审，使用一次性的合成记录。</sub>
</p>

<p align="center">
  <img src="docs/images/settings-preview.png" width="720" alt="可搜索的 Chipmunk 设置，含工作区、模型、隐私与库类别" />
  <br /><sub>设置：常用偏好设置集中一处。</sub>
</p>

控件、快捷键、各项功能与限制见
[工作区用户指南](docs/User-guide.md#workspace)。

<p align="center">
  <img src="docs/images/workspace-search-preview.png" width="650" alt="统一的本地工作区搜索，含合成的文档与任务结果" />
  <br /><sub>工作区搜索在本地私密运行，不调用模型。</sub>
</p>

**Chip 个人备注：** 可选的、按所选 provider 保存的所有者手写本地偏好。
审查/编辑备注，并在下一次 Mac 回复中显式纳入；没有自动的记忆挖掘、跨
provider 共享或远程设备授权。

### MiniChips 团队评审

在 MiniChips 房间中使用 **Team review**，选择多位独立的贡献者，并可选地
指定一位独立的最终综合者。每位贡献者收到相同的简报，且不受更早报告的影响；
综合者随后合并已完成的贡献，并指出分歧或尚未验证的部分。发送前审阅接收者
计划，可停止或恢复未完成的工作，并把可归属的任务报告保存到 Artifacts。
本地 HTTP 路由可以显式地同时运行两到三个独立请求；兼容的服务器可能会将其
排队。Apple Intelligence 使用串行执行。部分完成的批次绝不会自动重跑，也不会
综合不完整的报告。重试会验证原始的并行路由与 profile。

普通的顺序交接与私有队友对话仍然可用。对于结构化团队评审，重试会保留原始的
回合 profile 与模型。如果未完成队友的角色、指令或已解析的模型发生了变化，
请恢复这些选择，或开始一次新的评审。普通的顺序交接可能对未完成的工作使用
当前的 profile/模型，因此比较运行结果时请先检查报告归属。
[MiniChips 工作流指南](docs/User-guide.md#minichips)。

<p align="center">
  <img src="docs/images/minichips-plan-preview.png" width="720" alt="MiniChips 团队房间，含选中的三位队友、独立评审计划与一份任务草稿" />
  <br /><sub>MiniChips 评审计划，使用合成任务文本与本地模型标签。</sub>
</p>

### 用证据编码

从新聊天试试 **Code**（⌘6）。**Create practice project…** 提供两个小型
Python 挑战。选择 **Count pages**，在临时文件夹中评审每个文件，然后选择
**Review guided repair**。每页五条、共十一条记录应该需要三页。查看基线，
就能看到原始代码在哪里丢掉了一条。

对你自己的可信文件夹，打开 **More → Code → Guided coding task**。

1. 选择项目、相关的现有文件和一个受支持的具名 check。
2. 审查确切命令并批准一次基线运行。
3. 起草更改，或让本地模型仅使用你审查过的源码快照与实际的测试输出摘录
   来提议替换。
4. 评审每个 diff。对于符合条件的 Python 提议，**Test a copy…** 让你先在
   捆绑的受限 worker 中运行一个受保护的 unittest，再写入。你可以回到编辑器，
   或显式应用该编辑。
5. 单独批准验证运行。检查真实的退出状态，以及 runner 是否报告了已执行的
   测试。零个匹配的测试或未确认的输出数量不算经过验证的具名 check。如果
   失败，在证据支持时最多可进行三轮由所有者控制的修复。

**Save checkpoint… → Minimal JSON** 记录文件数与观察到的结果，不含命令、
路径、日志、目标或项目文本。**Preview receipt…** 显示 iPhone 伴侣应用可
离线读取的同一份摘要。导出描述的是过去的运行，不携带运行、编辑或配对的
权限。

Code 专属设置让你调整字号、语法颜色、行号槽与默认缩进，而不改变项目的
任何字节。

<p align="center">
  <img src="docs/images/code-settings-preview.png" width="380" alt="原生 Code 设置，含字号、行号槽、语法与缩进控件" />
  <br /><sub>原生 Code 编辑器偏好设置，使用合成源码截取。</sub>
</p>

原生 Code 工作区包含标签页、语法着色的源码，以及带行号、查找、缩进和原生
撤销/重做的活动副本编辑器。保存活动副本会打开精确的 diff；它不会悄悄改变
项目。引导式任务可以在提出修复之前，请求一个经显式审查的具名测试，或一个
符合条件的隔离 Python 观察。

<p align="center">
  <img src="docs/images/coding-workspace-preview.png" width="720" alt="原生 Chipmunk Code 工作区，显示引导式任务、文件标签页、语法着色源码与显式审查控件" />
  <br /><sub>实际的原生 Code 工作区，使用一次性的合成源码截取。</sub>
</p>

Code 还包括：在现有项目文件夹下独占创建一个经审查的源码/文本文件、可识别
的诊断导航，以及在已保存的文件版本仍然匹配时基于日志的多文件恢复/撤销。

编辑日志支持精确版本恢复与已保存编辑的撤销。引导式任务恢复会保存已检查的
目标/路径/runner 设置、有界的回执与文件指纹；恢复一套设置仍需要新的源码
审查与基线。不会复用之前的批准。**Plan** 只请求经审查的候选，并带显式的
源码预览。**Git history** 提供只读的本地提交/分支比较，以及有界的、不含
源码的副本摘要；**Working changes** 另行支持经审查的仅索引 unstage 与精确
的已保存撤销，而不改变磁盘文件。**Project Search** 提供精确版本的文本/
符号导航。

没有内容仅仅因为模型提议就应用或重试。check runner 使用受支持的命令预设，
而不是任意的模型生成 shell 命令。项目脚本以你账户的权限执行；只在可信项目
中运行 check。变更与测试结果由你自己评审。

Gradle 与 Maven check 需要兼容的本地 JDK 和可执行的 runner，或受支持的项目
wrapper。Rust 与 Go check 使用离线依赖设置；pytest 需要已安装的 runner 与
显式的根配置。.NET VSTest 与仅构建预设需要无歧义的根清单和事先恢复过的
依赖。离线标志不是网络沙盒；构建代码与 wrapper 引导保留 Mac 账户的权限。

[真实任务编码指南](docs/Coding-real-task-guide.md) ·
[当前路线图与基准计划](docs/ROADMAP-delivery-audit.md) ·
[可复现的编码对比 fixtures](docs/Coding-comparison-fixtures.md)

### Code Subagents

当前实现在 Code 中加入了 **Subagents**，用于对显式选择的源码快照（最多六个
文件、48 KB）进行引导式评审。选择 2–6 个不同的评审角色，检查源码与提议的
调用次数，然后批准这次有界评审。每个角色获得独立的上下文。Apple Intelligence
串行运行；在兼容的本地 HTTP 路由上显式选择两到三位贡献者的波次。服务器可能对
请求排队。可选的综合只在所有必需的贡献者成功后运行。可以停止评审，或把其
带归属的结果保存到 Artifacts。最多 24 份限定范围的报告以完成与中断状态在本地
做 checkpoint，可检查/重命名/删除并显式导出为 Artifact，绝不自动重放。
Subagents 不运行测试、不编辑文件、不调用工具、不发送消息、不做外部写入。
本地 fixture 测试与一次实际的 Apple 端侧评审/综合任务验证了独立调用与制品
交接。模型的发现仍需要人工验证。并行评审提供独立的流与持久的部分 checkpoint，
而不是自动重试或速度保证。这不是自主编码，也不证明与 OpenCode/Grok 对等。

## 模型选择

| 模型来源 | 设置 | 推理运行位置 |
| --- | --- | --- |
| Apple Intelligence | 可用时在模型选择器中选择 Apple Intelligence。 | 你 Mac 上 Apple 的端侧系统模型 |
| 兼容的本地模型 | 连接回环 OpenAI 兼容服务器（例如 oMLX、Ollama 或 LM Studio）并选择一个模型。 | 你选择的本地服务器 |
| OpenAI / Anthropic / Gemini / Grok API | 提供你自己的 API 密钥，并审查每个提议的云端请求。可选地把密钥记在此 Mac 的 Keychain 中；显式重连。 | 所选的外部 provider；可能产生费用 |

Chipmunk 已验证本地 oMLX/Qwen 与 Apple 端侧工作流。服务器、模型与工具的
兼容性取决于所选运行时；此表并不意味着每个模型或配置都经过认证。云端请求
是可选的，也不会从本地推理自动切换到付费路由。可选的 Gemini 与 Grok 文本
路由及按 provider 记忆密钥的工作流是通过本地合成传输验证的，而非真实的付费
账户。聊天订阅不会自动赋予 API 访问权。

**Apple 端侧用量：** Apple 的文档记载本地模型
[没有按请求的推理费用](https://www.apple.com/newsroom/2025/09/apples-foundation-models-framework-unlocks-new-intelligent-app-experiences/)，
且没有公布的固定前台消息配额。
[系统状况可能对工作限速](https://developer.apple.com/videos/play/wwdc2026/8016/?time=977)。
Chipmunk 内置的 Apple 路由不需要单独的 API 密钥。它要求 macOS 26 或更高
版本、合格的 Mac、启用 Apple Intelligence 且其语言资产就绪。上下文大小、
语言支持、模型可用性、系统资源与并发仍然施加着限制。这不是无限上下文，也不
保证不中断的生成，而且 Chipmunk 在此功能中不使用 Apple 的 Private Cloud
Compute 路由。

[模型设置、凭据与计费详情](docs/User-guide.md#model-choices)

打开 **More → Stats**（或 `/stats`）查看 Chipmunk 记录的计数、provider 上报
时的实际 token 用量，以及你可以自选的滚动请求上限。未知的 provider 配额或
配额续期时间仍然未知；改变应用上限不会改变外部订阅、账单或 provider 限制。

## 插件

扩展使用显式的项目授权与服务连接。经审查的写入与搜索权限相互独立，且都是
一次性决定。

| 集成 | 可用的工作流 |
| --- | --- |
| GitHub | 搜索 issue/PR 并查看 diff；通过已授权的 GitHub CLI 连接进行经审查的 issue 创建与 issue/PR 评论。 |
| Gmail | 搜索会话；审查并创建草稿，或用已授权的手动 token 显式确认一封单收件人邮件。 |
| Slack | 搜索获准的消息；审查并向你所在的现有非共享频道发布一条独立消息。 |
| Linear | 搜索 issue；审查并在已授权的团队中创建 issue。 |
| Sentry | 搜索组织错误；审查并在已连接的组织中添加 issue 评论。 |
| Context7 | 查阅库文档与示例。 |
| Brave Search | 获取网页结果链接与摘要。 |

配置账户之前先阅读[服务表与连接指南](docs/User-guide.md#plugins)。每次写入
都需要显式的项目级授权、一个带 provider 权限的现有所有者提供的 token（或
已授权的 GitHub CLI 登录），以及一次精确的一次性批准。Chipmunk 不会自动请求
更大的权限。仅搜索的连接保持只读；Brave 与 Context7 没有写操作。批量发送、
Slack 私信/共享频道发布、任意 API 变更、PR review 提交及其他未记录在案的
写入都不受支持。真实的 provider 账户认证仍属独立的步骤。

单独的原生 **Plugins → On this Mac · Calendar & Reminders** 适配器支持显式的
系统授权、有界的本地日程评审，以及逐个批准的事件/提醒创建。它不编辑/删除
现有条目，也不创建邀请。选中的日历账户可能在外部同步；系统权限与真实账户
行为仍有待认证。见[原生日程指南](docs/User-guide.md#native-calendar-and-reminders)。

对你自己的扩展，打开 **Plugins → Manage custom plugins…** 注册一个本地回环
HTTP MCP 服务器，发现其公开的工具，检查完整的描述符与精确的 JSON 参数，并
显式批准一次调用。本地协议路径已用一次性回显服务器与 fixture 测试验证。
它不是通用的远程连接器，也不是自动工具 runner；自定义服务器必须由其所有者
启动，其自身的操作可能访问其他文件或网络。没有任意的 header，也没有自动的
工具调用。

## 数据、隐私与权限

- 本地路由使用你选择的主机与本地库。云端请求与插件搜索显式披露其目的地。
- 链接项目文件夹不会授予不受限的模型访问。提交前审查文件内容或选中的摘录。
- Device Link 在本地绑定；任何远程访问都需要你自己的私有连接、匹配的指纹
  与显式的设备授权。
- 日程工作只在 Chipmunk 打开且其 Mac 可用时运行。
- 模型输出与工具结果不被视为授权，也不是已完成操作的证明。

### 在库之间携带制品（待认证）

用制品的选项菜单 **Export portable artifact…**。导出当前的标题、类型与文本；
可选地包含已保存的版本或复制的源码证据。单独的 `.chipartifact` 副本不加密，
因此请审查所选字段与目的地。在 Artifacts 中选择 **Transfer → Import portable
artifact…**，预览评审并作为新的未链接制品导入。现有制品绝不会被覆盖，副本也
不包含项目访问、置顶、本地身份或 provider 凭据。面向普通编辑器的纯文本导出
仍然可用。

对于相关的文档集合，选择 **Transfer → Export artifact packet…** 并显式勾选
2–20 个制品。评审当前文本，可选地包含已保存的版本、复制的源码笔记与所勾选
文档之间的关系；三个附加选项默认都是关闭的。未加密的 `.chippacket`（16 MB
上限）不包含原始的本地 ID、标签、置顶、项目授权或凭据。**Transfer → Import
artifact packet…** 预览清单，并在单个事务中创建全新的未归档制品、修订与来源
身份。只有被包含的关系会在这些新副本之间重映射。这些工作流等待最终的组合
候选认证。

### 备份与恢复库

使用 **Settings → Data & backup → Back up** 导出未加密的 `.chipbackup` 文件。
将其恢复到另一个库；在启动时选择库，并在启用之前审查处于暂停状态的恢复日程。
保管好备份文件，不要把它们当作普通的 bug 报告附件分享。
[备份、恢复与修复说明](docs/User-guide.md#back-up-and-restore-a-library)。

## 项目状态

Chipmunk 由独立开发，目前认证为本地 Mac 候选版本。实现包含原生 Swift 组件
与保留下来的原始 Node/web 原型。最近的开发阶段包含带真实测试输出的真实本地
编码 fixtures，以及一个有界的修复工作流。不暗示产品优越性或通用兼容性的声明。

- [1.0.0 预览版发行说明](docs/Release-notes-1.0.0.md)
- [进度与验证记录](V1_PROGRESS.md)
- [当前范围与剩余认证](docs/Mac-roadmap-status.md)
- [路线图交付审计与竞争基准计划](docs/ROADMAP-delivery-audit.md)
- [Mac 发布与回滚指南](docs/Mac-release.md)
- [Device Link](docs/Workspace-Device-Link.md) · [单项 Mac Link](docs/Mac-Link.md)
- [原始 Node 原型测试笔记](docs/User-guide.md#original-nodeweb-prototype)

真机互操作、真实的 provider/账户检查、辅助功能与更广泛的分发仍是开放的认证
步骤。可复现的发现请使用 [bug 报告模板](.github/ISSUE_TEMPLATE/bug_report.md)。
保持日志脱敏，绝不包含凭据、私人聊天或配对码。

## 我为什么开始做 Chipmunk

我开始做 Chipmunk，是在我的 Mac Studio 上运行本地模型、再从 MacBook 连接
它们之后。那套工作流需要单独的配置、一条隧道和一个 CLI，而我没法在手机上
可靠地继续同一个对话。我想要一个统一的地方来处理日常提问、个人协助与项目，
而不用每次重建那套设置。Chipmunk 是我让这些工具像一个工作区的尝试。

## 开发署名

Chipmunk 中由 Claude Code 作出的贡献，使用的是我本地托管的 AI 模型。
Claude Code 是用来与这些模型协作的工具。

Donghui Kim 把握产品方向。AI 贡献仅在 Donghui 显式要求时以共同作者署名
致谢。默认不添加共同作者署名。开发与验证记录在[进度日志](V1_PROGRESS.md)
中。

## 许可证

[MIT](LICENSE)
