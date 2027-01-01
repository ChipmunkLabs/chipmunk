<p align="center">
  <img src="Sources/ChipmunkApp/Resources/Chipmunk.png" width="140" alt="Chipmunk 应用图标" />
</p>

<h1 align="center">Chipmunk</h1>

<p align="center"><strong>你的模型，你的工作区，一切由你决定。</strong></p>

<p align="center">为 macOS 打造的优先在本地运行（local-first）的 AI 工作区，iPhone 配套应用也在开发中。</p>

<p align="center">
  <a href="#快速开始">快速开始</a> ·
  <a href="#工作区">功能介绍</a> ·
  <a href="#模型选择">模型</a> ·
  <a href="docs/User-guide.md">用户指南</a> ·
  <a href="#项目状态">项目状态</a> ·
  <a href="CONTRIBUTING.zh-CN.md">参与贡献</a>
</p>

<p align="center"><a href="README.md">English</a> · <a href="README.ko.md">한국어</a> · <strong>简体中文</strong> · <a href="docs/i18n/zh-TW/README.md">繁體中文</a> · <a href="docs/i18n/es/README.md">Español</a> · <a href="docs/i18n/fr/README.md">Français</a> · <a href="docs/i18n/de/README.md">Deutsch</a> · <a href="docs/i18n/hi/README.md">हिन्दी</a> · <a href="docs/i18n/ar/README.md">العربية</a> · <a href="docs/i18n/bn/README.md">বাংলা</a> · <a href="docs/i18n/pt-BR/README.md">Português (Brasil)</a> · <a href="docs/i18n/id/README.md">Bahasa Indonesia</a> · <a href="docs/i18n/ur/README.md">اردو</a> · <a href="docs/i18n/ru/README.md">Русский</a> · <a href="docs/i18n/ja/README.md">日本語</a> · <a href="docs/i18n/pcm/README.md">Nigerian Pidgin</a> · <a href="docs/i18n/ar-EG/README.md">العربية (مصر)</a> · <a href="docs/i18n/README.md">全部语言</a></p>

Chipmunk 将日常聊天、个人助理、文档和先确认后执行（approval-first）的编码流程融入同一款原生应用。
你可以使用 Mac 上的本地模型，把工作集中在本地有序整理；主机可用时，也可以通过已配对的设备接着使用。
助手能访问哪些文件、账户，能执行哪些操作，都由你来决定。

> **开发状态：** macOS 1.0.0 (100) 已在 GitHub 发布新年预览版（New Year Preview），
> 供用户在可信项目中自行体验和评估，并非已经通过客户使用验证或 Apple 公证的正式发行版。
> iPhone 配套应用已经过模拟器和未签名构建验证，真机安装及配对仍有待验证。

## 快速开始

### macOS

已经有编译好的 Mac 应用了吗？直接打开就可以。
如果设备符合条件，首次使用全新的配置时，Chipmunk 会在该模型可用时自动选择 Apple 免费的端侧模型，无需服务器、API 密钥或账户，也不会自动切换到云端。
如果端侧模型不可用，Chipmunk 会告诉你原因，并引导你手动设置本地服务器。
即使暂时没有配置模型，也能浏览聊天记录、工作成果（Artifacts）和项目文件。

从源码构建时，需要选用完整的 Xcode；经过测试的本地应用包适用于搭载 Apple 芯片的 Mac。
应用的最低 macOS 部署目标为 13.0，但部分功能对系统、硬件或连接方式有额外要求。

在仓库根目录执行：

```bash
swift build
bash Tools/qualify-local.sh
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

如果想构建和验证经过优化的本地候选版本（包括可选的、单独受限的 Python 工作进程）：

```bash
python3 Tools/IsolatedRunner/prepare-runtime.py --fetch
CHIPMUNK_ISOLATED_RUNNER=require CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh release --candidate
bash Tools/verify-candidate.sh --launch
bash Tools/verify-candidate.sh --isolated
bash Tools/verify-candidate.sh --local-startup
python3 Tools/build-input-manifest.py --write .build/out/v1/Build-Inputs.sha256
python3 Tools/build-input-manifest.py --verify .build/out/v1/Build-Inputs.sha256
```

本地启动诊断会使用一份临时配置和模拟的回环（loopback）响应流，其中包含已保存的历史记录和上报的 token 数量。
这个过程不会查询模型，也不会访问真实的模型服务商账户。
运行 `bash Tools/qualify-local.sh --help`，可以了解如何启用可选的原生界面布局和本地工具链测试样例。

固定版本的 Python 运行时只在明确执行构建步骤时下载，不会等到使用应用时再获取。
打包后的候选版本无需额外安装 Python，即可执行隔离检查；普通应用也可以在没有这个可选缓存的情况下构建。

想先用一份临时资料库体验？请退出所有已运行的 Chipmunk 进程，再执行：

```bash
open -n .build/out/v1/Chipmunk.app --args --temporary-library
```

临时模式仅用于分离应用数据，**不是**操作系统级沙盒。
可选的[隔离 Python 检查](docs/Isolated-Python.md)由独立的工作进程执行，受 App Sandbox 限制，并且仅在内置了已验证运行时的构建中可用。
它会在一次性副本中运行一项经过明确审查的同步 unittest，既不会写入原始项目，也不会自动退回到普通的可信项目检查。
其他项目运行仍保留正常的 Mac 账户权限。

有关安装、版本回退和支持的系统，请参阅[Mac 发布指南](docs/Mac-release.md)。
公开预览版以 ZIP 压缩包和相应校验和的形式提供，不是经过 Apple 公证的安装器。

### 安装 GitHub 发行版

请从[官方 GitHub Releases 页面](https://github.com/ChipmunkLabs/chipmunk/releases)
下载当前预览版的 ZIP 压缩包及对应的 SHA-256 校验和文件。
经过测试的 Mac 应用包适用于 Apple 芯片（arm64）；macOS 13.0 是部署目标，并不代表所有功能都能在该版本系统上运行。
Apple Intelligence 需要搭载 macOS 26 或更高版本且符合条件的 Mac。
建议优先选择经过 **Developer ID 签名和 Apple 公证** 的发行版。

在 Mac 上，请先用同一发行版提供的校验和验证下载的压缩包。
例如，在「下载」文件夹中打开终端，运行 `shasum -a 256 -c "YOUR-ARCHIVE.zip.sha256"`，并将示例文件名换成实际下载的校验和文件名。
如果校验结果不一致，请不要安装。双击验证通过的 ZIP 解压，再将完整的 `Chipmunk.app` 移到「应用程序」文件夹。
若要替换旧版本，请先退出 Chipmunk、备份资料库，并保留一份旧版应用，再打开新版。

明确标注的本地或社区预览版可能只使用 ad-hoc 签名，未经过 Apple 公证。此时 macOS 可能会提示无法验证开发者。
校验和一致表示下载内容与发布时提供的校验和相符，但这并不能证明发布者值得信任。

请仅在信任来源并完成下载验证后尝试打开应用。若系统提供相关选项，可按照
[Apple 关于单个应用的批准说明](https://support.apple.com/en-us/102445)，在 **系统设置 → 隐私与安全性 → 仍要打开** 中操作。
这一步是可选的，经过公证的构建不需要此操作，它也不会让应用获得 Apple 的信任。
请不要关闭 Gatekeeper，也不要忽略恶意软件警告。如有疑虑，建议从源码构建，或等待经过公证的发行版。

Settings → Help & shortcuts 中提供可选的 **Check for updates** 按钮。
只有在你主动点击时，才会检查 GitHub 上最新的公开稳定版；它不会下载或执行更新，也不会使用你的 GitHub 凭据。
这项检查不包含预览版或预发布版本；想查看这些版本，请手动访问 Releases 页面。
公开发行版和本地候选版本彼此独立。维护者可参考[发布签名指南](docs/Release-signing.md)，
了解如何单独构建 Apple 公证版本，以及如何使用可选的受保护 GitHub 工作流。

### iPhone 配套应用

在 Xcode 中打开 [Phone/Chipmunk.xcodeproj](Phone/Chipmunk.xcodeproj)。
如需进行模拟器测试或构建未签名的通用 iOS 版本，请参考[iPhone 配套应用指南](Phone/README.md)。
真机安装、签名和私有设备配对仍需要设备所有者分别批准。

## 工作区

想查看设计参考资料和模拟界面预览，可以查看[原生桌面功能与发布评审](docs/Desktop-product-research.md)；
最新的原生界面截图和验证范围详见[整合产品开发记录](docs/Sustained-product-sprint.md)。

| 功能 | 你可以做什么 |
| --- | --- |
| Chat | 实时接收流式回复，精准选择本地上下文，从已保存的对话回合创建分支，收藏消息，用键盘切换聊天，打开只读参考窗口，恢复草稿，并在 Sections 中整理 Projects。 |
| Chip | 个人助理，支持聊天、辅导、测验和头脑风暴。不同模型服务商的历史对话分别保存。 |
| MiniChips | 在共享房间或私信中与具名队友协作。在兼容的本地 API 上依次进行独立评审，也可手动启用有限的并行评审，最后汇总并保存注明贡献者的任务报告。 |
| Code | 搜索已建立索引的文件和符号，查看本地 Git 提交与精确差异（diff），拟定并明确审查多文件源码计划，恢复引导式编码任务配置，预览修改，并在批准具名检查任务后查看真实退出状态和实际测试结果。 |
| Code Review | 查看本地及 GitHub 拉取请求（PR）的 diff，对比不同版本，记录行级备注，也可以请本地模型协助评审。 |
| Artifacts | 原生源码与预览分栏编辑、本地查找和大纲、审查后修改选中文本、按项目或标签筛选与关联成果、附有来源依据的备忘录和引用检查、清单进度、有限范围的 Markdown/CSV 表格编辑、版本历史及文本、打印样式 PDF、单项成果的便携导出，或将选中的多项成果打包。 |
| Schedule | 结合本地来源、时区和免打扰时段，创建经过审查的个人定时任务，查看收件箱，还可以暂停自动运行或启用不含细节的 macOS 结果通知。 |
| Activity | 在同一个本地页面跳转至待评审事项、任务、结果及最近的本地运行回执，或审查选中的摘要，以便复制、保存为 Artifact 或作为 Chip 草稿。 |
| Device Link | 手动配对 Mac 或 iPhone，查看实时活动和提出的确切 diff，对比草稿，主动分享已完成且已保存的文本，并在有限范围内读取仅存于内存的缓存。Coding Monitor、完整只读访问和控制权限需要分别授权。 |
| Menu bar、Scratchpad 与 Desktop Chip | 使用工作区快捷入口，查看模型状态、本地用量和已脱敏的待办活动，编辑 Scratchpad 中选中的文本，可选用端侧听写功能，也可以让桌面小伙伴浮动显示。 |
| Stats | 查看实际请求次数、模型服务商上报的输入/输出 token 数量（如有）、各路由用量、最近按最近 24 小时和 7 天持续滚动的统计，还可设置应用级请求上限并查看下次可用时间。 |
| Storage and backups | 按类别查看存储用量，预览清理符合条件的旧只读结果或中间 Artifact 版本，并备份或恢复本地资料库。不会自动删除数据。 |

**常用快捷键：** `⌘N` 新建聊天，`⌘F` 在当前对话中查找文本，`⌘G` 和 `⇧⌘G` 在匹配项间切换，
`⌘K` 打开命令，`⌥⌘J` 切换聊天，`⌥⌘F` 则可搜索已保存的本地工作区内容，涵盖聊天、工作成果、当前模型服务商下的 Chip 对话、MiniChips 房间和日程。
在插入文件引用前，可以通过文件按钮或 `@file` 预览文本、本地提取的 PDF 文本或经端侧 OCR 识别的图片文字。
只有审查过的文本才会被插入，原始文档或图片不会被默认上传。支持的 API 密钥云端路由另有准确的图片预览及单次上传确认流程。
二进制文件会经过规范化处理，不会保留在聊天记录中。
输入 `@` 选择已审查的引用或队友，输入 `/` 则可调用操作或提示词模板。
在聊天或 MiniChips 中打开 **Saved prompts**（书签图标），即可创建和复用自己的填空模板，预览填好后的内容，再插入输入框而不发送。
在项目聊天中，点击笔记图标可打开项目简报；通过上下文审查按钮，你可以明确将所见的这个版本纳入一次本地回复。
云端评审另有独立且默认不勾选的简报选项，普通发送和关联发送都不会自动附上简报。

在 **Settings → Sidebar** 或 **More → Customize sidebar** 中自由选择、排列可选工具。
常规的 More 菜单只显示被隐藏的工具和自定义入口。

按 `⌘,` 即可打开设置。在 **General** 中调整发送快捷键、可选的默认回复指令、字号、阅读宽度、启动行为及实时回复的自动跟随方式。
**Local models** 提供手动启用的本地服务器查找器，仅支持回环连接；**Cloud models** 用于管理可选的 API 路由；
**Usage & limits** 显示实际记录的用量和可选的本地请求上限。
**Privacy & access** 提供插件授权、配对设备和日程的快捷入口；**Data & backup** 则用于管理资料库位置及恢复操作。
菜单栏面板提供工作区快捷操作、不会泄露敏感内容的模型状态摘要和近期用量；需要设置模型或重新连接时，可以直接跳转至模型设置。
你也可以在此控制 Desktop Chip 的显示与隐藏。在 **Settings → Appearance** 中选择个性化强调色，
或导入/导出大小及内容受限、仅包含数据的 `.chiptheme` 文件，并预览浅色和深色模式下的对比效果。
在 **Menu bar & Chip** 中，可以选择经典的 Pixel 像素吉祥物、全身版 Plush Chip，或将最多八张自己的 PNG/JPEG 图片导入本地资料库。
已有的 Pixel 选择会保留；使用个人图片时，仍会有轻柔的动作和状态标记。

<p align="center">
  <img src="docs/images/desktop-chip-plush-preview.png" width="540" alt="原创全身版 Plush Chip 的十二种活动姿势" />
  <br /><sub>由原生渲染器呈现的 Plush Chip 活动状态。</sub>
</p>

侧边栏采用 **Sections → Projects → chats** 的组织层级。先创建一个分区（section），再在其中创建项目或移入现有项目；尚未分区的项目仍会留在 Sections 区域。
单独的聊天也可以直接归入某个分区。置顶或已归档的聊天拥有显示优先级。
删除分区不会删除其中的项目、对话、草稿、文件夹链接或权限策略。

<p align="center">
  <img src="docs/images/stats-preview.png" width="720" alt="Chipmunk Stats 显示示例请求数、token 与可选的滚动用量上限" />
  <br /><sub>深色模式下的 Stats，图中展示的是模拟用量数据。</sub>
</p>

Stats 还包含支持无障碍访问的滚动活动图，展示实际记录的请求尝试与完成情况，而不是推测模型服务商的账户配额。

<p align="center">
  <img src="docs/images/usage-activity-preview.png" width="620" alt="原生滚动用量活动图，显示已完成与其他记录的尝试" />
  <br /><sub>原生用量活动图，采用模拟记录展示。</sub>
</p>

通过 **Data &amp; backup → Optimize library storage** 可以预览可清理的旧日程结果及中间成果版本。
每个类别都需单独确认；此功能不会删除当前聊天、工作成果、项目文件、凭据或其他位置的备份。

<p align="center">
  <img src="docs/images/storage-optimization-preview.png" width="690" alt="原生资料库存储优化界面，列出可以清理的旧日程结果和成果版本" />
  <br /><sub>实际的本地存储清理确认界面，使用临时模拟记录。</sub>
</p>

<p align="center">
  <img src="docs/images/settings-preview.png" width="720" alt="可搜索的 Chipmunk 设置，含工作区、模型、隐私与库类别" />
  <br /><sub>常用偏好设置，都可以在这里找到。</sub>
</p>

更多各项控件、快捷键、功能的使用方法与限制，请查阅[工作区用户指南](docs/User-guide.md#workspace)。

<p align="center">
  <img src="docs/images/workspace-search-preview.png" width="650" alt="统一的本地工作区搜索，含合成的文档与任务结果" />
  <br /><sub>工作区搜索完全在本地运行，无需调用模型。</sub>
</p>

**Chip 个人备注：** 你可以为选定的模型服务商手动编写并在本地保存个人偏好（可选）。
查看或编辑备注后，可主动选择将它纳入 Mac 上的下一次回复；Chip 不会自动挖掘记忆、跨服务商共享备注，也不会因此授予远程设备权限。

### MiniChips 团队评审

在 MiniChips 房间中使用 **Team review**，可以选择多位独立参与评审的队友，也可以另外指定一位负责最终汇总的队友。
每位参与者都会收到同一份任务简报，独立开展评审，不受先前报告影响；汇总者会整合已完成的成果，并指出分歧或仍需验证的地方。
发送前先检查参与者名单与任务安排。你可以暂停或恢复尚未结束的工作，并将注明贡献者的任务报告保存至 Artifacts。
本地 HTTP 路由可手动选择同时发起两到三个独立请求；兼容服务器可能会将这些请求排队处理。Apple Intelligence 则依次执行。
部分完成的批次既不会自动重试，也不会汇总尚未完成的报告。重试时会验证原来选择的并行路由及配置。

常规的顺序交接和与队友的私聊功能仍然可用。
结构化团队评审在重试时会保留该轮原有的配置和模型。如果尚未完成任务的队友角色、指令或最终选定的模型发生了变化，请先恢复原有设置，或者发起新的评审。
常规顺序交接则可能使用当前配置和模型继续未完成的工作，因此对比运行结果前，请先确认报告注明的贡献者与运行信息。
详见[MiniChips 工作流指南](docs/User-guide.md#minichips)。

<p align="center">
  <img src="docs/images/minichips-plan-preview.png" width="720" alt="MiniChips 团队房间，含选中的三位队友、独立评审计划与一份任务草稿" />
  <br /><sub>MiniChips 评审计划，图中使用模拟任务文本和本地模型标签。</sub>
</p>

### 以测试证据指导编码

想试试 **Code**（⌘6）？从新建聊天开始，通过 **Create practice project…** 可以找到两个小型 Python 练习。
选择 **Count pages**，查看临时文件夹中的每个文件，然后选择 **Review guided repair**。
11 条记录、每页 5 条，应该一共需要 3 页。先查看基线测试，找找原始代码为什么少算了一页。

如果要在自己的可信项目文件夹中操作，请打开 **More → Code → Guided coding task**。

1. 选择项目、相关的现有文件，以及一个受支持的具名检查任务。
2. 核对完整的运行命令，并批准一次基线检查。
3. 自己起草修改，或者请本地模型依据你已审查的源码快照和真实测试输出片段，提出代码替换建议。
4. 逐一查看 diff。对于符合条件的 Python 修改建议，**Test a copy…** 可在写入原文件之前，通过内置的受限工作进程运行一项受保护的 unittest。你可以返回编辑器，或主动确认应用修改。
5. 单独批准验证运行。检查真实的退出状态，并确认执行器是否报告了实际运行的测试。没有匹配到任何测试，或无法从输出确认实际运行的测试数量，都不能视为已验证的具名检查。如果检查失败，并且有证据支持下一步修改，你可亲自控制最多三轮修复。

**Save checkpoint… → Minimal JSON** 只记录文件数量和实际观察到的结果，不包含命令、路径、日志、任务目标或项目文本。
通过 **Preview receipt…** 可以查看 iPhone 配套应用离线时也能读取的同一份摘要。
导出的数据只记录过去的运行情况，并不授予任何运行、编辑或配对的权限。

使用 Code 专属设置可调整字号、语法高亮颜色、行号栏和默认缩进，不会更改项目中的任何文件内容。

<p align="center">
  <img src="docs/images/code-settings-preview.png" width="380" alt="原生 Code 设置中的字号、行号栏、语法高亮和缩进选项" />
  <br /><sub>原生 Code 编辑器设置，使用模拟源代码截图展示。</sub>
</p>

原生 Code 工作区支持文件标签页、源码语法高亮，以及带行号、查找、缩进和原生撤销／重做功能的工作副本编辑器。
保存工作副本时，会先显示确切的 diff，而不会在你不知情的情况下修改项目。
引导式任务可以在提出修复建议前，请求运行一项已明确审查的具名测试，或获取一项符合条件的隔离 Python 检查结果。

<p align="center">
  <img src="docs/images/coding-workspace-preview.png" width="720" alt="原生 Chipmunk Code 工作区，显示引导式任务、文件标签页、语法着色源码与显式审查控件" />
  <br /><sub>实际的原生 Code 工作区，使用临时模拟源代码截图展示。</sub>
</p>

Code 还支持在现有项目文件夹内新建单个经审查的源码或文本文件（不会覆盖已有文件）、跳转到可识别的诊断位置，以及在保存的文件版本仍匹配时，依据编辑日志恢复或撤销多文件修改。

编辑日志支持精确恢复文件版本，也可以撤销已保存的修改。
引导式任务恢复功能会保存已审查的目标、路径和执行器配置、有限范围的运行回执及文件指纹；恢复配置后，仍需要重新审查源码和进行基线检查，不会沿用之前的批准。
**Plan** 只请求已审查的候选内容，并明确预览源码。
**Git history** 支持只读的本地提交／分支对比，也可以复制不含源码、大小受限的摘要；
**Working changes** 另行支持经审查后只在 Git 索引中取消暂存，以及精确撤销已保存操作，不会改变磁盘文件。
**Project Search** 可跳转至确切版本的文本或符号。

模型给出建议，并不意味着 Chipmunk 会自动应用修改或重试。
检查执行器使用受支持的命令预设，不会执行模型随意生成的 shell 命令。
项目脚本以你的用户账户权限运行，请务必只在可信项目中执行检查，并亲自确认修改内容和测试结果。

Gradle 和 Maven 检查需要兼容的本地 JDK，以及可执行的相应构建工具或受支持的项目 wrapper。
Rust 和 Go 检查使用离线依赖设置；pytest 需要已安装的执行器以及明确的根目录配置。
.NET VSTest 和仅构建预设需要可唯一确定的根清单，并且依赖必须事先完成还原。
离线选项并不等同于网络沙盒，构建代码及 wrapper 启动过程仍拥有 Mac 账户的正常权限。

[真实任务编码指南](docs/Coding-real-task-guide.md) ·
[当前路线图与基准计划](docs/ROADMAP-delivery-audit.md) ·
[可复现的编码对比测试样例](docs/Coding-comparison-fixtures.md)

### Code Subagents

当前版本在 Code 中提供了 **Subagents**，可针对你明确选中的源码快照进行引导式评审（最多六个文件、48 KB）。
选择 2–6 个不同的评审角色，确认源码和计划调用次数，再批准这次范围有限的评审。每个角色都会收到独立的上下文。
Apple Intelligence 按顺序执行；如果使用兼容的本地 HTTP 路由，则可以手动选择每批两到三位参与者，服务器可能会对请求排队。
可选的汇总步骤只有在所有必需的参与者均成功完成后才会执行。
你可以停止评审，也可以把注明贡献者的结果保存到 Artifacts。
本地最多保存 24 份限定范围的报告及其完成或中断状态，支持查看、重命名、删除和手动导出为 Artifact，从不自动重新执行。
Subagents 不会运行测试、编辑文件、调用工具、发送消息或执行外部写操作。
本地测试样例和一次实际的 Apple 端侧评审及汇总任务验证了独立调用与成果交接流程，模型提出的发现仍需人工核实。
并行评审提供独立的响应流及持久保存的未完成任务检查点，但不保证自动重试或速度提升。
这不是自主编码功能，也不能证明 Chipmunk 已达到 OpenCode 或 Grok 的能力水平。

## 模型选择

| 模型来源 | 设置 | 推理运行位置 |
| --- | --- | --- |
| Apple Intelligence | 可用时，在模型选择器中选择 Apple Intelligence。 | Mac 上 Apple 的端侧系统模型 |
| 兼容的本地模型 | 连接支持 OpenAI 接口的本地回环服务器（如 oMLX、Ollama 或 LM Studio），再选择模型。 | 你选定的本地服务器 |
| OpenAI / Anthropic / Gemini / Grok API | 使用自己的 API 密钥，并逐一审查拟发送的云端请求。你也可以选择将密钥保存在本机 Keychain 中，再主动重新连接。 | 选定的外部模型服务商，可能产生费用 |

Chipmunk 已验证本地 oMLX/Qwen 和 Apple 端侧的使用流程。服务器、模型与工具能否兼容，取决于所选运行环境；表中列出的选项并不代表每种模型或配置都已通过验证。
云端请求完全由你选择，Chipmunk 不会从本地推理自动切换到付费服务。
可选的 Gemini、Grok 文本请求以及分别记住各模型服务商密钥的流程，均通过本地模拟传输测试验证，尚未使用真实付费账户验证。
已有的聊天订阅并不会自动包含 API 访问权限。

**Apple 端侧模型用量：** 根据 Apple 的说明，使用本地模型
[不收取按请求计算的推理费用](https://www.apple.com/newsroom/2025/09/apples-foundation-models-framework-unlocks-new-intelligent-app-experiences/)，
目前也没有公布固定的前台消息配额。不过，[系统状况可能限制请求速率](https://developer.apple.com/videos/play/wwdc2026/8016/?time=977)。
Chipmunk 内置的 Apple 路由无需单独的 API 密钥，但需要 macOS 26 或更高版本、符合条件的 Mac、已开启的 Apple Intelligence，以及准备就绪的语言资源。
上下文大小、语言支持、模型可用性、系统资源和并发数仍有限制，这并不意味着上下文不受限制，也不保证生成过程始终不中断。
Chipmunk 的这项功能也不使用 Apple 的 Private Cloud Compute 路由。

[模型设置、凭据与计费详情](docs/User-guide.md#model-choices)

打开 **More → Stats**（或输入 `/stats`），即可查看 Chipmunk 实际记录的请求次数、服务商上报的 token 用量，并设置自己需要的滚动请求上限。
如果服务商未提供账户配额或配额重置时间，Chipmunk 不会擅自推测。调整应用内的请求上限，也不会改变外部订阅、账单或服务商限制。

## 插件

扩展功能需要你明确授权项目并连接相应服务。写操作必须单独审查及授权，与搜索权限相互独立，每次批准仅对该次操作有效。

| 集成 | 可用的工作流 |
| --- | --- |
| GitHub | 搜索 issue/PR、查看 diff，并通过已授权的 GitHub CLI 连接，经审查后创建 issue 或在 issue/PR 中发表评论。 |
| Gmail | 搜索邮件会话，审查并创建草稿；或使用已授权的手动 token，在明确确认后向单个收件人发送邮件。 |
| Slack | 搜索有权访问的消息；审查后向你已加入的现有非共享频道发布一条独立消息。 |
| Linear | 搜索 issue；审查后在已授权的团队内创建 issue。 |
| Sentry | 搜索组织中的错误；审查后为已连接组织中的 issue 添加评论。 |
| Context7 | 查阅程序库文档和使用示例。 |
| Brave Search | 获取网页搜索结果的链接与摘要。 |

配置账户之前，请先阅读[服务列表与连接指南](docs/User-guide.md#plugins)。
每次写操作都需要明确的项目级授权、账户所有者已提供的、具备服务商相应权限的 token（或已授权的 GitHub CLI 登录），以及针对该项操作的精确单次确认。
Chipmunk 不会自动申请更大范围的权限。仅用于搜索的连接始终保持只读；Brave 和 Context7 不提供写操作。
暂不支持批量发送、Slack 私信或共享频道发消息、任意 API 写操作、提交 PR 评审，以及其他没有文档说明的写操作。
真实服务商账户的使用验证仍是独立的后续环节。

单独的原生 **Plugins → On this Mac · Calendar & Reminders** 适配器支持手动授予系统权限、在有限范围内查看本地日程，以及逐项批准创建日历事件或提醒事项。
它不会编辑或删除已有条目，也不会发送邀请。所选日历账户可能与外部服务同步；系统权限及真实账户的实际行为仍需验证。
请参阅[原生日程指南](docs/User-guide.md#native-calendar-and-reminders)。

如果想接入自己的扩展，请打开 **Plugins → Manage custom plugins…**，注册本地回环 HTTP MCP 服务器，发现服务器提供的工具，检查完整的工具描述及确切的 JSON 参数，再明确批准单次调用。
本地协议流程已通过一次性回显服务器和测试样例验证。它并不是通用的远程连接器，也不会自动执行工具。
自定义服务器需要由其所有者自行启动；服务器自身的操作可能访问其他文件或网络。不支持任意 HTTP 请求头（header），也不会自动调用工具。

## 数据、隐私与权限

- 本地路由使用你选定的主机和本地资料库。云端请求及插件搜索都会明确告知数据将发往哪里。
- 关联项目文件夹不代表模型获得了不受限的访问权限。在提交前，请先审查文件内容或所选片段。
- Device Link 在本地完成绑定；远程访问需要你自己的私有连接、匹配的指纹及明确的设备授权。
- 定时任务只在 Chipmunk 正在运行且所在 Mac 可用时执行。
- 模型输出和工具结果既不会被视作授权，也不能作为操作已完成的证明。

### 在资料库之间转移工作成果（待验证）

在工作成果的选项菜单中选择 **Export portable artifact…**，即可导出当前标题、类型和文本，也可以选择附上已保存的版本或复制的来源依据。
独立的 `.chipartifact` 副本不加密，因此请先核对所选字段和保存位置。
在 Artifacts 中选择 **Transfer → Import portable artifact…**，检查预览后，将其作为未关联项目的新成果导入。
导入不会覆盖原有成果；副本也不包含项目访问权限、置顶状态、本地身份或模型服务商凭据。普通编辑器仍可使用纯文本导出。

若想打包一组相关文档，请选择 **Transfer → Export artifact packet…** 并明确勾选 2–20 项成果。
审查当前文本后，可选择包含已保存的版本、复制的来源笔记和所选文档间的关联关系；这三个附加选项默认关闭。
未加密的 `.chippacket`（最大 16 MB）不包含原始本地 ID、标签、置顶状态、项目权限或凭据。
选择 **Transfer → Import artifact packet…**，先预览清单，再通过一次事务创建全新的未归类成果、版本和来源标识。
只有打包时一并附上的关联关系，才会在新副本间重新建立映射。
这些流程仍有待最终的综合候选版本验证。

### 备份与恢复资料库

在 **Settings → Data & backup → Back up** 中，可以导出未加密的 `.chipbackup` 文件。
请将备份恢复到单独的资料库，启动时选择该资料库，并检查恢复后处于暂停状态的日程，再决定是否启用。
请妥善保管备份文件，不要在普通 bug 报告中作为附件分享。
详见[备份、还原和恢复指南](docs/User-guide.md#back-up-and-restore-a-library)。

## 项目状态

Chipmunk 是一个独立开发的项目，目前仅作为本地 Mac 候选版本通过验证。
项目包括原生 Swift 组件，以及保留下来的早期 Node/web 原型。
最近一轮开发使用真实的本地编码测试样例和实际测试输出，验证了范围有限的修复流程。
这些结果并不代表产品优于其他同类工具，也不保证兼容所有环境。

- [1.0.0 预览版发行说明](docs/Release-notes-1.0.0.md)
- [进度与验证记录](V1_PROGRESS.md)
- [当前支持范围和待验证事项](docs/Mac-roadmap-status.md)
- [路线图交付审查及竞品基准测试计划](docs/ROADMAP-delivery-audit.md)
- [Mac 发布与回滚指南](docs/Mac-release.md)
- [Device Link](docs/Workspace-Device-Link.md) · [单项 Mac Link](docs/Mac-Link.md)
- [原始 Node 原型测试笔记](docs/User-guide.md#original-nodeweb-prototype)

真机互操作、真实服务商账户检查、无障碍功能和更广泛的分发仍有待验证。
如果遇到了可以复现的问题，欢迎使用 [bug 报告模板](.github/ISSUE_TEMPLATE/bug_report.md)。
请确保日志已脱敏，切勿包含账户凭据、私人聊天内容或配对码。

## 我为什么开始做 Chipmunk

我开始开发 Chipmunk，是因为以前一直在 Mac Studio 上运行本地模型，再用 MacBook 连接它。
每次使用都要单独配置，还得设置隧道、打开命令行，而且很难在手机上接着同一段对话聊下去。
我想有一个地方，可以随时问问题、让助理帮忙，顺手处理自己的项目，而不用每次都重新搭建环境。
这就是我做 Chipmunk 的初衷：希望这些工具真正融入同一个工作区。

## 开发署名

开发 Chipmunk 时，借助 Claude Code 完成的贡献使用我在本地托管的 AI 模型。Claude Code 是我用来与这些模型协作的工具。

项目的产品方向由 Donghui Kim 决定。仅在 Donghui 明确要求时，才会通过共同作者署名来注明 AI 参与的贡献；默认不添加共同作者署名。
开发和验证过程均记录在[进度日志](V1_PROGRESS.md)中。

## 许可证

[MIT](LICENSE)

<sub>译自英文源提交 <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a> 并已同步；如有出入，以英文文档为准。</sub>
