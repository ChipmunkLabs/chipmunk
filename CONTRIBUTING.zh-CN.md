# Chipmunk 贡献指南

<p align="center"><a href="README.zh-CN.md">README</a> · <a href="CONTRIBUTING.md">English</a> · <a href="CONTRIBUTING.ko.md">한국어</a> · <strong>简体中文</strong> · <a href="docs/i18n/zh-TW/CONTRIBUTING.md">繁體中文</a> · <a href="docs/i18n/es/CONTRIBUTING.md">Español</a> · <a href="docs/i18n/fr/CONTRIBUTING.md">Français</a> · <a href="docs/i18n/de/CONTRIBUTING.md">Deutsch</a> · <a href="docs/i18n/hi/CONTRIBUTING.md">हिन्दी</a> · <a href="docs/i18n/ar/CONTRIBUTING.md">العربية</a> · <a href="docs/i18n/bn/CONTRIBUTING.md">বাংলা</a> · <a href="docs/i18n/pt-BR/CONTRIBUTING.md">Português (Brasil)</a> · <a href="docs/i18n/id/CONTRIBUTING.md">Bahasa Indonesia</a> · <a href="docs/i18n/ur/CONTRIBUTING.md">اردو</a> · <a href="docs/i18n/ru/CONTRIBUTING.md">Русский</a> · <a href="docs/i18n/ja/CONTRIBUTING.md">日本語</a> · <a href="docs/i18n/pcm/CONTRIBUTING.md">Nigerian Pidgin</a> · <a href="docs/i18n/ar-EG/CONTRIBUTING.md">العربية (مصر)</a> · <a href="docs/i18n/README.md">全部语言</a></p>

感谢你关注 Chipmunk —— 一个为 macOS 打造的优先在本地运行（local-first）的 AI 工作区，iPhone 配套应用也在开发中。
本指南说明如何在本地构建应用、运行项目检查，以及如何将想法落实为最终合并的拉取请求。

Chipmunk 是独立开发的项目，其 macOS 应用以公开预览版的形式提供，供用户在可信项目中自行评估，
尚不是经过完整验证的正式发行版。新贡献者面对的是一个仍在活跃演进的代码库，
小而经过充分验证的改动比大规模重写更有价值。

## 贡献方式

- 使用[缺陷报告模板](.github/ISSUE_TEMPLATE/bug_report.md)**报告可复现的问题**。
- 在 issue 中**提出功能或改进**，说明动机、预期行为，以及你将如何验证。
- 改进 `docs/`、[用户指南](docs/User-guide.md)或 [README](README.zh-CN.md) 中的**文档**。
- 在原生应用、共享核心、iPhone 配套应用或保留下来的 Node/web 原型中**修复或实现代码**。

开始较大的工作之前，请先查看现有 issue 以避免重复，并浏览[当前支持范围和待验证事项](docs/Mac-roadmap-status.md)
与[进度与验证记录](V1_PROGRESS.md)，确保改动符合当前路线图，避免在开发方向已调整的部分投入重复工作。

## 环境要求

macOS 应用经过测试的开发环境是：

- 一台 **Apple 芯片的 Mac**，并**选用完整版 Xcode**（Swift 工具链、模拟器和 `xcodebuild`
  来自 Xcode，而不是仅靠 Command Line Tools）。
- **macOS 13.0** 作为应用的最低部署目标。个别功能有更高的系统、硬件或连接要求 ——
  例如 Apple Intelligence 需要搭载 macOS 26 或更高版本且符合条件的 Mac。
- **Node.js 20 或更高版本**，用于运行或测试最初的 Node/web 原型。
- **Python 3** 仅用于可选工具，例如获取隔离 Python 运行时和构建输入清单脚本。

Windows 与 Linux 的应用构建不属于当前已验证的环境。共享核心（参见[架构概览](#架构概览)）
的组织方式使得未来共享的 C++ 或 Rust 核心可以在不触碰 UI 的情况下与之并存或取代当前的 Swift 核心。

## 本地设置

克隆组织仓库，并从仓库根目录构建：

```bash
git clone https://github.com/ChipmunkLabs/chipmunk.git
cd chipmunk
swift build
```

然后运行应用：

```bash
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

如果设备符合条件，全新的配置会在模型可用时自动选择 Apple 免费的端侧模型，
无需服务器、API 密钥、账户或云端回退。想用一份临时资料库而不是你的真实资料库
来体验（请先退出所有已运行的 Chipmunk 进程）：

```bash
open -n .build/out/Chipmunk.app --args --temporary-library
```

临时模式仅用于分离应用数据；它不是操作系统级沙盒。

## 构建、运行与测试命令

下面的所有命令都从仓库根目录运行。

### 原生 macOS 应用

```bash
# 编译 Swift 包并运行单元测试。跳过设计比较测试样例，
# 与用户指南和发布指南中文档记录的命令保持一致。
swift build
swift test --skip ZZDesignCompareTests

# 发布工作之前使用的本地验证流程。
# 加 --help 可了解可选的原生界面布局与工具链测试样例。
bash Tools/qualify-local.sh

# 以 ad-hoc 签名构建 .app 包并打开。
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

`ChatViewModelOrchestrationTests` 中的一些流式用例对时间敏感：在本指南的一次验证运行中，
它们在默认的并行测试执行下报告了 "time out waiting" 失败，而同一套件使用
`swift test --no-parallel --filter ChatViewModelOrchestrationTests` 串行运行时，58 个用例全部通过。
如果你在那个套件里看到成片的超时失败，请先串行重跑，再决定是否视为回归。

经过优化的发布候选版本还涉及一些额外的可选步骤：获取固定版本的 Python 运行时
（`python3 Tools/IsolatedRunner/prepare-runtime.py --fetch`）、用 `make-app.sh release --candidate`
构建，以及 `Tools/verify-candidate.sh` 检查。这些步骤依赖平台和工具链；
[README 快速开始](README.zh-CN.md#快速开始)和 [Mac 发布指南](docs/Mac-release.md)
记录了完整顺序。

### iPhone 配套应用（可选）

配套应用是一个独立的 Xcode 项目。以未签名方式编译它并运行其模拟器测试：

```bash
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build

# 如有必要，替换为已安装模拟器的设备名称和系统版本。
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -parallel-testing-enabled NO test
```

详见 [Phone/README.md](Phone/README.md)。真机安装、签名和私有设备配对
仍是需要设备所有者分别批准的独立步骤。

### Node/web 原型（可选）

最初的原型已归档到 `Legacy/prototype/`，并仍在那里接受测试：

```bash
cd Legacy/prototype
npm start   # 运行 loopback 主机 (node src/host.js)
npm test    # 运行 node --test tests/
```

其运行时会话数据仍使用 Git 忽略的仓库根目录 `data/sessions` 存储，
因此归档之前的会话仍然可用；嵌套的 `Legacy/prototype/data/` 路径也作为
防御性规则保持被忽略。

原型的测试笔记在[用户指南](docs/User-guide.md#original-nodeweb-prototype)中。

### 持续集成

这个仓库没有付费 CI：验证在本地运行，并避免会产生付费 GitHub 托管运行器费用的工作流。
在你的机器上运行相关检查，并报告哪些检查通过了。

## 架构概览

- **`Sources/ChipmunkCore/`** —— 与平台无关的逻辑：模型、本地模型目录、会话存储和推理契约。
  目前是 SwiftUI 库目标；其设计使得共享核心（C++ 或 Rust，仍是未决事项）可以在不触碰 UI
  的情况下与之并存或取代它。
- **`Sources/ChipmunkApp/`** —— 仅 SwiftUI macOS 界面，加上应用资源。
- **`tests/ChipmunkCoreTests/`** 与 **`tests/ChipmunkAppTests/`** —— 针对核心逻辑，
  以及通过真实的 `ChatViewModel`、`SessionStoring` 和 `OMLXClient` 的视图模型编排的单元测试。
- **`Phone/`** —— iPhone 配套应用 Xcode 项目，带有自己的契约测试和 `Phone/Tests/`
  下的可视化样例测试。
- **`Legacy/prototype/`**（`src/`、`public/`、`tests/*.test.js`、`package.json`）——
  最初的 Stage-0 Node/web 原型，已归档于此并刻意保留。其文件和行为可作为迁移参考；
  讨论方案之前，请不要删除或替换。
- **`Tools/`** —— 构建、签名、验证和检查脚本（shell 与 Python），包括 `make-app.sh`、
  `qualify-local.sh` 和 `verify-candidate.sh`。
- **`docs/`** —— 指南与记录：[用户指南](docs/User-guide.md)、[发布与回滚](docs/Mac-release.md)、
  [路线图状态](docs/Mac-roadmap-status.md)、[隔离 Python](docs/Isolated-Python.md) 等。
- **`.github/ISSUE_TEMPLATE/`** —— [缺陷报告模板](.github/ISSUE_TEMPLATE/bug_report.md)。

该包使用 Swift Package Manager 构建（而不是手工搭建的 `.xcodeproj`），
因此应用可以用 `swift build` 和 `swift test` 无界面构建。

## 编码约定

- **小而可评审的改动。** 每个拉取请求只做一件有意义的改动，明确输入与验收标准。
  在功能分支上频繁提交，而不是攒成一个大提交。
- **让平台 UI 与共享逻辑分离。** 不依赖 SwiftUI 的新逻辑放在 `ChipmunkCore`；
  `ChipmunkApp` 专注于界面。
- **符合周边风格。** Swift 文件沿用所在区域现有的命名与组织方式；Node 原型保持其
  朴素的 ECMAScript 模块风格。提交信息使用简短的祈使句摘要，例如
  "Fix workspace navigation" 或 "Add the Chip local chat prototype"。
- **行为变化要同步添加或更新测试。** 核心与视图模型测试位于 `tests/`；
  配套应用有自己的测试，位于 `Phone/Tests/`。可行时通过正常用户流程测试。
- **让数据留在仓库之外。** 不要提交会话记录、个人聊天数据、秘密、模型文件或资料库备份。
  运行时 `/data/` 目录、`.build/` 和 `node_modules/` 均被 Git 忽略。
- **对证明材料进行脱敏。** 在 issue 和评论中，去掉姓名、路径、电子邮件地址、账户信息、凭据、
  配对码和私有仓库细节。尽可能使用虚构文本和一次性项目。
- **如实报告。** 除非测试、构建或验证确实运行并通过，否则不要声称它通过；
  列出你实际运行的检查，以及仍未验证的部分。

## 分支与拉取请求工作流

所有改动都通过拉取请求进入 `main`：仓库的 **Protect Main** 规则集要求默认分支的
每项改动都走 PR，并阻止对默认分支的删除和强制推送（force push）。

1. **打开或找到一个 issue。** 缺陷报告使用[缺陷报告模板](.github/ISSUE_TEMPLATE/bug_report.md)；
   功能提案可以是说明动机、预期行为和验证方式的普通 issue。
2. **从 `main` 创建命名清晰的分支**，例如 `local-chat`、`session-menu` 或 `fix-streaming`。
   不要直接在 `main` 上工作。
3. **做小而有意义的提交**，检查每个已暂存的 diff，并在本地运行相关检查
   （`swift test`、`npm test`，或你改动到的工具脚本）。
4. **发起拉取请求**，指向 `main`，说明改动内容、你运行的验证以及剩余的限制。
   当 PR 完全解决问题时，用 `Fixes #123` 之类的关闭关键字引用 issue；
   只有该引用落到默认分支时，issue 才会关闭。
5. **评审。** 由所有者评审并把 PR 合并进 `main`。首次推送之后，向已批准的分支推送属于常规操作；
   force push 需要明确批准。在相关讨论串中持续回应评审反馈。

## 安全与隐私报告

Chipmunk 把个人数据留在本地：凭据、会话记录和配对码都不应出现在公开 issue、提交
或测试样例中。可能的安全或隐私问题，请私下联系所有者（如[缺陷报告模板](.github/ISSUE_TEMPLATE/bug_report.md)
所建议），而不是带着细节开一个包含敏感细节的公开 issue。

## AI 贡献

AI 工具可以辅助开发。当你借助 AI 助手贡献时：

- **核实助手声称的一切。** 运行构建、测试和用户流程，并在 PR 描述中报告实际结果。
- **保持改动可评审。** 请让 AI 按输入和验收标准清晰的小范围改动开展工作，而不是一次生成大量改动。
- **署名。** AI 贡献仅在维护者明确请求时以共同作者署名的方式注明；贡献者默认不添加
  共同作者署名。完整说明见 README 的[开发署名](README.zh-CN.md#开发署名)一节。

## 许可证

提交贡献即表示你同意按与项目相同的 [MIT 许可证](LICENSE)授权。

## 下一步

- [README](README.zh-CN.md) —— 功能、快速开始、模型选择和隐私。
- [用户指南](docs/User-guide.md) —— 日常使用，包括最初的原型。
- [Mac 路线图状态](docs/Mac-roadmap-status.md) —— 当前支持范围和待验证事项。
- [V1_PROGRESS.md](V1_PROGRESS.md) —— 开发与验证日志。
- [发行说明](docs/Release-notes-1.0.0.md) —— 1.0.0 预览版的范围。

<sub>译自英文源提交 <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a>；如有出入，以英文文档为准。</sub>
