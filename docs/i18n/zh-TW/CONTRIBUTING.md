<p align="center"><a href="README.md">README</a> · <a href="../../../README.md">English</a> · <a href="../README.md">索引</a></p>

# 為 Chipmunk 貢獻

感謝你對 Chipmunk 的興趣 — 一個在地優先（local-first）的 macOS AI 工作區，iPhone 伴侶 App 也在開發中。這份指南說明如何建立本地建置、執行專案的檢查，以及把一個變更從想法帶到合併的 pull request。

Chipmunk 由個人獨立開發，其 macOS App 以公開預覽版提供，供信任的專案評估，而非已驗收的正式發行版。新貢獻者應預期一個活躍演進的程式碼庫，並重視小而充分驗證的變更勝過大型重寫。

## 貢獻方式

- 用[bug 報告範本](../../../.github/ISSUE_TEMPLATE/bug_report.md)**報告可重現的問題**。
- 在 issue 中**提案功能或改進**，描述動機、預期行為，以及你會如何驗證。
- 改善 `docs/`、[使用者指南](../../../docs/User-guide.md)或 [README](../../../README.md)的**文件**。
- 在原生 App、共用核心、iPhone 伴侶 App 或保留的 Node/web 原型中**修正或實作程式碼**。

開始大量工作前，先查看既有 issue 以避免重複，並看[當前範圍與剩餘驗收](../../../docs/Mac-roadmap-status.md)與[進度與驗證記錄](../../../V1_PROGRESS.md)，讓你的變更針對當前 roadmap，而非已移動的區域。

## 先決條件

macOS App 的經測試開發環境為：

- **Apple silicon Mac**，選用**完整的 Xcode**（Swift 工具鏈、模擬器與 `xcodebuild` 來自 Xcode，而非只有 Command Line Tools）。
- **macOS 13.0** 為 App 的最低部署目標。個別功能有更高的 OS、硬體或連線需求 — 例如 Apple Intelligence 需要 macOS 26 或更新版本的可用 Mac。
- **Node.js 20 或更新版本**，以執行或測試原始 Node/web 原型。
- **Python 3** 僅用於選用工具，例如隔離 Python 執行階段擷取與建置輸入 manifest 指令碼。

Windows 與 Linux App 建置不屬於當前驗證過的環境。共用核心（請見[架構總覽](#架構總覽)）的組織方式是讓未來的共用 C++ 或 Rust 核心能在不觸碰 UI 的情況下置於旁側或取代當前 Swift 核心。

## 本地設定

複製組織儲存庫並從儲存庫根目錄建置：

```bash
git clone https://github.com/ChipmunkLabs/chipmunk.git
cd chipmunk
swift build
```

然後執行 App：

```bash
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

全新的可用 profile 會在模型可用時自動選擇 Apple 免費的裝置端模型，不需要伺服器、API 鍵、帳號或雲端後援。想以可捨棄資料庫而非你的實際資料庫開始（請先結束任何 Chipmunk 程序）：

```bash
open -n .build/out/Chipmunk.app --args --temporary-library
```

暫時模式只分離 App 資料；不是 OS 沙盒。

## 建置、執行與測試命令

以下命令都從儲存庫根目錄執行。

### 原生 macOS App

```bash
# 編譯 Swift 套件並執行單元測試。跳過設計比較測試資料
# 與使用者指南和發布指南中文檔化的命令一致。
swift build
swift test --skip ZZDesignCompareTests

# 發布作業前使用的本地驗收路徑。
# 加 --help 可選用原生版面配置與工具鏈測試資料。
bash Tools/qualify-local.sh

# 以 ad-hoc 簽章建置 .app 卷宗並開啟。
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

`ChatViewModelOrchestrationTests` 的部分串流案例對時間敏感：在本指南的一次驗證執行中，它們在預設並行測試執行下回報 "time out waiting" 失敗，而同一套 test 以 `swift test --no-parallel --filter ChatViewModelOrchestrationTests` 通過了全部 58 個案例。若你在該套 test 看到一集群 timeout 失敗，請先序列重跑，再視為回歸。

最佳化發布候選涉及額外選用步驟：擷取釘選版本的 Python 執行階段（`python3 Tools/IsolatedRunner/prepare-runtime.py --fetch`）、以 `make-app.sh release --candidate` 建置，以及 `Tools/verify-candidate.sh` 檢查。這些依賴平台與工具鏈；[README 快速開始](../../../README.md#quick-start)與[Mac 發布指南](../../../docs/Mac-release.md)記錄了完整順序。

### iPhone 伴侶 App（選用）

伴侶 App 是另外的 Xcode 專案。以未簽章方式編譯並執行其模擬器 test：

```bash
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build

# 必要時，換成已安裝模擬器的裝置名稱與 OS。
xcodebuild -project Phone/Chipmunk.xcodeproj \
  -scheme ChipmunkPhone -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -parallel-testing-enabled NO test
```

細節請見 [Phone/README.md](../../../Phone/README.md)。實體安裝、簽章與實機配對仍是擁有者分別核准的步驟。

### Node/web 原型（選用）

原始原型保留中，仍在測試：

```bash
npm start   # 執行 loopback 主機 (node src/host.js)
npm test    # 執行 node --test tests/
```

原型的測試筆記在[使用者指南](../../../docs/User-guide.md#original-nodeweb-prototype)。

### 持續整合

這個儲存庫沒有付費 CI：驗證在本地執行，並避免會產生付費 GitHub 代管 runner 費用的工作流程。在你的機器上執行相關檢查，並回報哪些通過了。

## 架構總覽

- **`Sources/ChipmunkCore/`** — 平台無關邏輯：模型、本地模型目錄、session store 與推論契約。目前是 SwiftUI 函式庫 target；設計上讓未來的共用核心（C++ 或 Rust，仍是未決決定）能在不觸碰 UI 的情況下置於旁側或取代它。
- **`Sources/ChipmunkApp/`** — 只有 SwiftUI macOS 介面，外加 App 資源。
- **`tests/ChipmunkCoreTests/`** 與 **`tests/ChipmunkAppTests/`** — 透過真實的 `ChatViewModel`、`SessionStoring`、`OMLXClient` 對核心邏輯與 view-model 調度的單元 test。
- **`Phone/`** — iPhone 伴侶 App Xcode 專案，含自己的契約與 `Phone/Tests/` 下的視覺測試資料。
- **`src/`、`public/`、`tests/*.test.js`** — 原始 Stage-0 Node/web 原型，刻意保留。其檔案與行為供移行參考；未討論計劃前不要刪除或取代。
- **`Tools/`** — 建置、簽章、驗收與驗證指令碼（shell 與 Python），含 `make-app.sh`、`qualify-local.sh`、`verify-candidate.sh`。
- **`docs/`** — 指南與記錄：[使用者指南](../../../docs/User-guide.md)、[發布與回溯](../../../docs/Mac-release.md)、[roadmap 狀態](../../../docs/Mac-roadmap-status.md)、[隔離 Python](../../../docs/Isolated-Python.md)等。
- **`.github/ISSUE_TEMPLATE/`** — [bug 報告範本](../../../.github/ISSUE_TEMPLATE/bug_report.md)。

套件以 Swift Package Manager 建置（而非手作的 `.xcodeproj`），讓 App 能用 `swift build` 與 `swift test` 以無頭方式建置。

## 程式碼規約

- **小而可評閱的變更。** 每個 pull request 一個有意義的變更，附明確輸入與接受標準。在 feature 分支上頻繁提交，而非產生一個大型 commit。
- **讓平台 UI 與共用邏輯分離。** 不依賴 SwiftUI 的新邏輯放在 `ChipmunkCore`；讓 `ChipmunkApp` 專注於介面。
- **符合周圍風格。** Swift 檔案沿用其區域既有的命名與組織；Node 原型維持其素樸的 ECMAScript 模組風格。Commit 訊息是簡短命令式摘要，例如 "Fix workspace navigation" 或 "Add the Chip local chat prototype"。
- **隨行為變更加入或更新 test。** 核心與 view-model test 在 `tests/`；伴侶 App 有自己的 test 在 `Phone/Tests/`。可行時透過一般使用者工作流程測試。
- **讓資料留在儲存庫外。** 絕不 commit session 逐字稿、個人聊天資料、secret、模型檔案或資料庫備份。執行期的 `/data/` 目錄、`.build/` 與 `node_modules/` 由 Git ignore。
- **去識別化證據。** 在 issue 與評論中，移除名稱、路徑、電子郵件地址、帳號資訊、認證、配對碼與私人儲存庫細節。盡可能使用虛構文字與可捨棄專案。
- **誠實回報。** 除非 test、建置或驗證實際執行並通過，否則不要聲稱其通過；點名你實際執行的檢查與任何仍未驗證的項目。

## 分支與 pull request 工作流程

所有變更透過 pull request 到達 `main`：儲存庫的 **Protect Main** ruleset 要求每個預設分支變更需要 PR，並封鎖那裡的分支刪除與 force push。

1. **開啟或尋找 issue。** bug 報告使用[bug 報告範本](../../../.github/ISSUE_TEMPLATE/bug_report.md)；功能提案可以是描述動機、預期行為與驗證的一般 issue。
2. **建立命名清楚的分支**，從 `main` 分出，例如 `local-chat`、`session-menu` 或 `fix-streaming`。絕不在 `main` 上直接工作。
3. **建立小而有意義的 commit**，檢視每個 staged diff 並在本地執行相關檢查（`swift test`、`npm test`，或你動到的工具指令碼）。
4. **開啟 pull request**，對 `main` 描述變更、你執行的驗證，以及任何剩餘限制。PR 完全解決時，以 `Fixes #123` 等 closing keyword 參照 issue；issue 只在參照落地預設分支時關閉。
5. **評閱。** 擁有者評閱並合併 PR 到 `main`。首次之後的推送至已核准分支為例行；force push 需要明確核准。持續在相關執行緒回應評閱意見。

## 安全性與隱私回報

Chipmunk 讓個人資料留在本地：認證、逐字稿或配對碼不屬於公開 issue、commit 或測試資料。對可能的安全性或隱私問題，請像[bug 報告範本](../../../.github/ISSUE_TEMPLATE/bug_report.md)建議的那樣私下聯絡擁有者，而非開啟一個附詳細內容的完全公開 issue。

## AI 貢獻

AI 工具能協助開發。當你使用 AI 助理貢獻時：

- **驗證助理聲稱的一切。** 執行建置、test 與使用者工作流程，並在 PR 描述中回報實際結果。
- **讓變更可評閱。** 要求小而、輸入與接受標準明確的區塊，而非一次大型產生。
- **歸屬。** AI 貢獻只在維護者明確要求時以共同作者歸屬致謝；貢獻者預設不應加共同作者歸屬。完整陳述請見 README 的[開發歸屬](../../../README.md#development-attribution)章節。

## 授權

貢獻時，你同意你的貢獻以與專案相同的[MIT 授權](../../../LICENSE)授權。

## 下一步

- [README](../../../README.md) — 功能、快速開始、模型選擇與隱私。
- [使用者指南](../../../docs/User-guide.md) — 日常使用，含原始原型。
- [Mac roadmap 狀態](../../../docs/Mac-roadmap-status.md) — 當前範圍與剩餘驗收。
- [V1_PROGRESS.md](../../../V1_PROGRESS.md) — 開發與驗證記錄。
- [發布說明](../../../docs/Release-notes-1.0.0.md) — 1.0.0 預覽範圍。

<sub>譯自英文版原始碼 commit <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a>；以英文版文件為準。</sub>