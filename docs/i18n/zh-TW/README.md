<p align="center">
  <img src="../../../Sources/ChipmunkApp/Resources/Chipmunk.png" width="140" alt="Chipmunk 應用程式圖示" />
</p>

<h1 align="center">Chipmunk</h1>

<p align="center"><strong>你的模型、你的工作區、一切由你決定。</strong></p>

<p align="center">為 macOS 打造的在地優先（local-first）AI 工作區，iPhone 伴侶 App 也在開發中。</p>

<p align="center">
  <a href="#快速開始">快速開始</a> ·
  <a href="#工作區">功能介紹</a> ·
  <a href="#模型選擇">模型</a> ·
  <a href="../../../docs/User-guide.md">使用者指南</a> ·
  <a href="#專案狀態">專案狀態</a> ·
  <a href="CONTRIBUTING.md">參與貢獻</a>
</p>

<p align="center"><a href="../../../README.md">English</a> · <a href="../../../README.ko.md">한국어</a> · <a href="../../../README.zh-CN.md">简体中文</a> · <strong>繁體中文</strong> · <a href="../es/README.md">Español</a> · <a href="../fr/README.md">Français</a> · <a href="../de/README.md">Deutsch</a> · <a href="../hi/README.md">हिन्दी</a> · <a href="../ar/README.md">العربية</a> · <a href="../bn/README.md">বাংলা</a> · <a href="../pt-BR/README.md">Português (Brasil)</a> · <a href="../id/README.md">Bahasa Indonesia</a> · <a href="../ur/README.md">اردو</a> · <a href="../ru/README.md">Русский</a> · <a href="../ja/README.md">日本語</a> · <a href="../pcm/README.md">Nigerian Pidgin</a> · <a href="../ar-EG/README.md">العربية (مصر)</a> · <a href="../README.md">索引</a></p>

Chipmunk 將日常對話、個人助理、文件和「先確認再執行」（approval-first）的編碼流程整合在同一款原生 App。你可以使用 Mac 上的模型、在本地有序整理工作；主機可用時，也能透過已配對的裝置繼續使用。
助理能存取哪些檔案、帳號與操作，都由你決定。

> **開發狀態：** macOS 1.0.0 (100) 已在 GitHub 發布為 New Year Preview，供信任的專案以擁有者自行操作的方式評估，並非通過客戶驗收或已公證的正式發行版。iPhone 伴侶 App 已通過模擬器與未簽章建置驗證；實機安裝與配對仍有待驗證。

## 快速開始

### macOS

已經有編譯好的 Mac App 了嗎？直接開啟。全新的可用 profile 會在模型可用時自動選擇 Apple 免費的裝置端模型，不需要伺服器、API 鍵、帳號或雲端後援。若無法使用，Chipmunk 會說明原因，並提供明確的本地伺服器設定；即使沒有模型，也能瀏覽聊天記錄、Artifacts 與專案檔案。

從原始碼建置需要選用完整的 Xcode，且經測試的本地套件適用於 Apple silicon Mac。App 的最低 macOS 部署目標為 13.0；個別功能對 OS、硬體或連線有額外需求。

在儲存庫根目錄執行：

```bash
swift build
bash Tools/qualify-local.sh
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

若要建置並驗證最佳化的本地候選版本（含選用的、獨立受限的 Python 工作序）：

```bash
python3 Tools/IsolatedRunner/prepare-runtime.py --fetch
CHIPMUNK_ISOLATED_RUNNER=require CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh release --candidate
bash Tools/verify-candidate.sh --launch
bash Tools/verify-candidate.sh --isolated
bash Tools/verify-candidate.sh --local-startup
python3 Tools/build-input-manifest.py --write .build/out/v1/Build-Inputs.sha256
python3 Tools/build-input-manifest.py --verify .build/out/v1/Build-Inputs.sha256
```

本地啟動診斷會以合成 loopback 串流開啟一份可捨棄的 profile，包括已儲存歷史與回報的 token。它不會查詢模型或實際的供應商帳號。需要選用的原生版面配置與本地工具鏈測試資料，請用 `bash Tools/qualify-local.sh --help`。

釘選版本的 Python 執行階段由明確的建置步驟取得，而非在 App 使用時才取得。內嵌的候選版本進行隔離檢查時不需安裝 Python。一般 App 也能在沒有這個選用快取的情況下建置。

想先用一份可捨棄的資料庫開始嗎（請先結束任何 Chipmunk 程序）：

```bash
open -n .build/out/v1/Chipmunk.app --args --temporary-library
```

暫時模式只分離 App 資料；**不是** OS 沙盒。選用的[隔離 Python 檢查](../../../docs/Isolated-Python.md)是另一個受 App Sandbox 限制的工作序，只在內嵌已驗證執行階段的建置中提供。它在一次性複本中執行一項明確審查過的同步 unittest，絕不寫入原始專案，也不退回一般信任檢查。其他專案執行仍保有正常的 Mac 權限。

安裝、回溯與支援系統請讀[Mac 發布指南](../../../docs/Mac-release.md)。公開預覽版以 ZIP 加對應檢查碼的形式提供，不是已公證的安裝程式。

### 安裝 GitHub 發布版本

從[官方 GitHub Releases 頁面](https://github.com/ChipmunkLabs/chipmunk/releases)下載目前預覽版的 ZIP 與對應 SHA-256 檢查碼。經測試的 Mac 套件為 Apple silicon（arm64）；macOS 13.0 是部署目標，不代表每個功能都能在該 OS 上運作。Apple Intelligence 需要 macOS 26 或更新版本的可用 Mac。優先選擇 **Developer ID 簽章並經 Apple 公證**的發布版本。

在 Mac 上，用同一個發布版本的檢查碼驗證檔案（例如在「下載」的終端機執行 `shasum -a 256 -c "YOUR-ARCHIVE.zip.sha256"`，把範例換成下載的檢查碼檔案名稱）。數值不符時不要安裝。雙擊已驗證的 ZIP 解壓縮，再將整個 `Chipmunk.app` 卷宗移到「應用程式」。若要取代舊版本，請先結束 Chipmunk、備份資料庫，並在開啟新版前保留舊 App 副本。

明確標示的本地或社群預覽版可能只是 ad-hoc 簽章，未經 Apple 公證。macOS 可能警告無法驗證開發者。檢查碼相符只驗證下載內容與發布的檢查碼一致；本身並不足以建立對發布者的信任。

只有在信任來源並已驗證下載後，才嘗試開啟 App；若該選項可用，再依 [Apple 的逐一 App 核准說明](https://support.apple.com/en-us/102445)在 **System Settings → Privacy & Security → Open Anyway** 中操作。這是選用的，公證建置不需要，也不會讓 App 成為 Apple 信任。不要關閉 Gatekeeper，也不要忽略惡意軟體警告。不確定時，請從原始碼建置或等待公證發布版本。

Settings → Help & shortcuts 有選用的 **Check for updates** 按鈕。它只在你點擊時檢查 GitHub 上最新的公開穩定版，絕不下載或執行更新，也不使用你的 GitHub 認證。預覽/預發布版本不屬於這個穩定版檢查；預覽版請手動查看 Releases 頁面。公開發布與本地評選候選彼此獨立。維護者可參考[發布簽章指南](../../../docs/Release-signing.md)，了解另行的 Apple 公證建置與選用的受保護 GitHub 工作流程。

### iPhone 伴侶 App

在 Xcode 開啟 [Phone/Chipmunk.xcodeproj](../../../Phone/Chipmunk.xcodeproj)。模擬器測試與未簽章的通用 iOS 建置請依[iPhone 伴侶 App 指南](../../../Phone/README.md)。實際 iPhone 安裝、簽章與私有裝置配對仍是擁有者分別核准的步驟。

## 工作區

設計參考與合成介面預覽請見[原生桌面功能與發布評審](../../../docs/Desktop-product-research.md)；較新的原生截圖與驗證範圍請見[整合產品衝刺](../../../docs/Sustained-product-sprint.md)。

| 功能 | 你可以做什麼 |
| --- | --- |
| Chat | 串流回覆、精準選擇本地上下文、從已儲存的輪次建立分支、收藏訊息、用鍵盤切換聊天、開啟唯讀參考視窗、回復草稿，並在 Sections 中分組 Projects。 |
| Chip | 具聊天、輔導、測驗與腦力激盪模式的個人助理。已儲存的主題線依供應商分開保存。 |
| MiniChips | 在共用房間或私訊中與具名隊友協作。在相容的本地 API 上依序獨立評審，或明確使用有界的並行批次，然後綜合並儲存可歸屬的任務報告。 |
| Code | 搜尋已索引的檔案/符號、檢視本地 Git 提交與確切 diff、建立明確審查過的多檔案原始碼計劃、回復 Guided coding task 設定、預覽編輯，並以實際結束狀態與觀察到的測試證據核准具名檢查執行。 |
| Code Review | 檢視本地與 GitHub pull request 的 diff、比較修訂版本、記錄行級註記，並要求本地模型評審。 |
| Artifacts | 原生原始碼/預覽分割編輯、本地 Find 與大綱、審查後的選取文字修訂、專案/標籤篩選與相關 Artifact 連結、有原始碼依據的備忘錄與引用檢閱、清單進度、有界的 Markdown/CSV 表格編輯、版本歷史與文字、列印樣式 PDF、可攜式單一 Artifact 匯出，或已檢查的多 Artifact 封包。 |
| Schedule | 以本地來源、時區與安靜時段建立審查過的個人排程；檢視收件匣，選用暫停自動執行或啟用一般 macOS 結果通知。 |
| Activity | 從同一個本地頁面開啟待評審、任務、結果與最近的本地收據，或檢閱選取的摘要以進行複製、Artifact 或 Chip 草稿。 |
| Device Link | 明確配對 Mac 或 iPhone、瀏覽即時活動與確切提供的 diff、比較草稿、明確分享已完成儲存文字，並使用有界的僅記憶體快取讀取。Coding Monitor、完整唯讀與控制授權是分開的。 |
| Menu bar、Scratchpad 與 Desktop Chip | 開啟工作區捷徑、查看模型狀態、本地用量與遮罩後的待辦活動、編輯選取的 Scratchpad 文字、選用裝置端聽寫，並使用浮動伴侶。 |
| Stats | 實際請求、供應商回報的輸入/輸出 token（如有）、各路由用量、滾動 24 小時/7 天合計，以及選用的 App 層級請求上限與下個時段時間。 |
| 儲存與備份 | 度量分類儲存空間、預覽清理符合條件的舊唯讀結果或中間 Artifact 版本，並備份或回復本地資料庫。絕不自動刪除。 |

**常用快捷鍵：** `⌘N` 開啟聊天、`⌘F` 在當前對話中尋找文字、`⌘G` 與 `⇧⌘G` 在符合項間移動、`⌘K` 開啟命令、`⌥⌘J` 切換聊天，`⌥⌘F` 跨聊天、Artifacts、當前供應商的 Chip 對話、MiniChips 房間與 Schedule 搜尋已儲存的本地工作區。
插入參照前，用檔案按鈕或 `@file` 預覽文字、本地解出的 PDF 文字或裝置端圖片 OCR。只有審查過的文字會被插入；原始文件/圖片絕不隱含上傳。支援的按鍵雲端路由另提供確切圖片預覽與單次上傳審查。二進位檔會正規化，不保留在聊天歷史中。
用 `@` 選擇審查過的參照或隊友，用 `/` 叫用動作或提示詞範本。
在聊天或 MiniChips 開啟 **Saved prompts**（書籤圖示），建立並復用你自己的填入式工作流程、預覽填入後文字並插入而不傳送。
在專案聊天中，備註圖示開啟每專案簡報；用上下文審查按鈕把那個確切修訂明確納入一次本地回覆。雲端評閱另有獨立且未勾選的簡報控制。一般傳送與連結傳送都不會自動納入。

在 **Settings → Sidebar** 或 **More → Customize sidebar** 中選擇與重新排序選用工具。一般 More 選單只包含隱藏的工具與自訂動作。

用 `⌘,` 開啟設定。**General** 儲存你偏好的傳送快捷鍵、選用的預設回覆指示、文字大小、閱讀寬度、啟動行為與即時回覆跟隨。**Local models** 包含明確的 loopback 專用伺服器目錄查詢器；**Cloud models** 管理選用 API 路由；**Usage & limits** 顯示實際記錄用量與選用的本地請求上限。**Privacy & access** 直接連結至外掛程式授權、配對裝置與排程；**Data & backup** 處理資料庫位置與回復。Menu bar 面板提供快速工作區動作、安全的模型狀態摘要、近期用量、需要設定或重連時的直接模型設定，以及 Desktop Chip 顯示/隱藏控制。
在 **Settings → Appearance** 選擇自訂強調色，或匯入/匯出有界、僅資料的 `.chiptheme` 檔案，並預覽淺色/深色對比。在 **Menu bar & Chip** 中，選擇經典 Pixel 吉祥物、全身版 Plush Chip，或將最多八張個人 PNG/JPEG 圖片匯入本地資料庫。既有 Pixel 選擇會保留。個人圖片使用柔和動作與狀態標記。

<p align="center">
  <img src="../../../docs/images/desktop-chip-plush-preview.png" width="540" alt="原創全身版 Plush Chip 的十二種活動姿勢" />
  <br /><sub>原生算繪器呈現的 Plush Chip 活動狀態。</sub>
</p>

在側邊欄以 **Sections → Projects → chats** 組織。建立一個 section，再建立專案或將專案移入；未分區的專案留在 Sections 區域。單獨聊天可直接屬於某個 section。釘選或封存聊天享有顯示優先權。移除 section 絕不刪除其專案、對話、草稿、資料夾連結或權限原則。

<p align="center">
  <img src="../../../docs/images/stats-preview.png" width="720" alt="顯示範例請求數、token 與選用滾動用量上限的 Chipmunk Stats" />
  <br /><sub>深色模式的 Stats，使用合成範例用量。</sub>
</p>

Stats 包含可存取的滾動活動圖，顯示記錄的嘗試與完成的結果，而非推測的供應商帳號配額。

<p align="center">
  <img src="../../../docs/images/usage-activity-preview.png" width="620" alt="顯示已完成與其他記錄嘗試的原生滾動用量活動圖" />
  <br /><sub>實際的原生用量活動，搭配合成的記錄嘗試。</sub>
</p>

**Data &amp; backup → Optimize library storage** 預覽符合條件的舊排程結果與中間 artifact 修訂。每個類別都有獨立的確認；當前的聊天、Artifacts、專案檔案、認證與其他位置的備份都不會被這個功能刪除。

<p align="center">
  <img src="../../../docs/images/storage-optimization-preview.png" width="690" alt="列出確切符合條件的舊排程結果與 artifact 修訂選項的原生資料庫儲存最佳化檢閱" />
  <br /><sub>實際的本地儲存檢閱，使用可捨棄的合成記錄。</sub>
</p>

<p align="center">
  <img src="../../../docs/images/settings-preview.png" width="720" alt="具工作區、模型、隱私與資料庫類別的可搜尋 Chipmunk 設定" />
  <br /><sub>設定：常用偏好在一處即可取得。</sub>
</p>

各項控制項、快捷鍵、個別功能與限制請見[工作區使用者指南](../../../docs/User-guide.md#workspace)。

<p align="center">
  <img src="../../../docs/images/workspace-search-preview.png" width="650" alt="具合成文件與任務結果的統一本地工作區搜尋" />
  <br /><sub>工作區搜尋在本地私密執行，不使用模型呼叫。</sub>
</p>

**Chip 個人備註：** 選用的、擁有者書寫的每供應商本地偏好。檢閱/編輯備註並明確納入下一次 Mac 回覆；沒有自動記憶探勘、跨供應商分享或遠端裝置授權。

### MiniChips 團隊評閱

在 MiniChips 房間使用 **Team review**，可選擇多位獨立貢獻者，以及選用的另一位最終綜合者。每位收到相同簡報，不受先前報告影響；綜合者再整合完成的貢獻，指出分歧或仍需驗證之處。傳送前檢閱受眾計劃，停止或繼續未完成的工作，並在 Artifacts 中儲存可歸屬的任務報告。
本地 HTTP 路由可明確同時執行兩到三個獨立請求；相容伺服器可能將其排隊。Apple Intelligence 使用序列執行。部分批次絕不自動重跑或綜合未完成的報告。重試會驗證原本的並行路由與 profile。

一般序列交接與私有隊友對話仍然可用。結構化團隊評閱的重試保留原始輪次 profile 與模型。若未完成隊友的角色、指示或已解析模型改變，請還原這些選擇或開始新評閱。
一般序列交接可能對未完成工作使用當前 profile/模型，比較執行前請檢視報告歸屬。[MiniChips 工作流程指南](../../../docs/User-guide.md#minichips)。

<p align="center">
  <img src="../../../docs/images/minichips-plan-preview.png" width="720" alt="具三位選取的隊友、獨立評閱計劃與任務草案的 MiniChips 團隊房間" />
  <br /><sub>MiniChips 評閱計劃，使用合成任務文字與本地模型標籤。</sub>
</p>

### 用證據編碼

從新聊天試試 **Code**（⌘6）。**Create practice project…** 提供兩個小型 Python 挑戰。選取 **Count pages**，在暫存資料夾中檢視每個檔案，然後選取 **Review guided repair**。11 筆記錄每頁 5 筆應需要 3 頁。檢視基線，看原始程式碼在哪裡少了一筆。

在自己的信任資料夾中，開啟 **More → Code → Guided coding task**。

1. 選擇專案、相關既有檔案與支援的具名檢查。
2. 檢閱確切命令並核准基線執行。
3. 草擬變更，或讓本地模型只用你審查過的原始碼快照與實際測試輸出摘錄提出替換。
4. 檢視每個 diff。對符合條件的 Python 提案，**Test a copy…** 讓你在寫入前於內嵌受限工作序執行一項受保護的 unittest。可回到編輯器或明確套用編輯。
5. 分開核准驗證執行。檢視實際結束狀態，以及執行器是否回報已執行的測試。零個符合的測試或未確認的輸出數量不算已驗證的具名檢查。若失敗，在證據支持處最多有三次擁有者控制的修復輪次。

**Save checkpoint… → Minimal JSON** 記錄檔案數量與觀察到的結果，不含命令、路徑、記錄、目標或專案文字。**Preview receipt…** 顯示 iPhone 伴侶 App 離線也能讀取的同份摘要。匯出描述過去的一次執行，不帶執行、編輯或配對的權限。

Code 專用設定可調整字型大小、語法色彩、行號欄與預設縮排，而不變更專案位元組。

<p align="center">
  <img src="../../../docs/images/code-settings-preview.png" width="380" alt="具字型大小、行號欄、語法與縮排控制的原生 Code 設定" />
  <br /><sub>原生 Code 編輯器偏好，以合成原始碼拍攝。</sub>
</p>

原生 Code 工作區包含標籤頁、語法著色原始碼，以及具行號、Find、縮排與原生復原/重做的作業副本編輯器。儲存作業副本會開啟確切 diff；不會默默變更專案。Guided task 可在提出修復前要求明確審查過的具名測試或符合條件的隔離 Python 觀察。

<p align="center">
  <img src="../../../docs/images/coding-workspace-preview.png" width="720" alt="顯示 Guided task、檔案標籤頁、語法著色原始碼與明確檢閱控制的原生 Chipmunk Code 工作區" />
  <br /><sub>實際的原生 Code 工作區，以可捨棄的合成原始碼拍攝。</sub>
</p>

Code 還包括在既有專案資料夾下專屬建立一個審查過的原始碼/文字檔案、可辨識的診斷導覽，以及在儲存檔案版本仍吻合時以編輯日誌支撐的多檔案回復與撤銷。

編輯日誌支撐已儲存編輯的確切版本回復與撤銷。Guided task 回復會儲存檢視過的目標/路徑/執行器設定、有界收據與檔案指紋；回復設定後仍需新的原始碼審查與基線。之前的核准不再使用。**Plan** 只要求審查過的候選項目，附明確的原始碼預覽。**Git history** 提供唯讀的本地提交/分支比較與有界、無原始碼的複製摘要；**Working changes** 另支援審查後僅索引的 unstage 與確切的儲存撤銷，不變更磁碟檔案。**Project Search** 提供確切版本的文字/符號導覽。

沒有任何套用或重試僅因模型建議而發生。檢查執行器使用支援的命令預設，而非任意模型生成的 shell 命令。專案指令碼以你帳號的權限執行；只在信任的專案中執行檢查。親自檢閱變更與測試結果。

Gradle 與 Maven 檢查需要相容的本地 JDK 與可執行執行器或支援的專案 wrapper。Rust 與 Go 檢查使用離線依賴設定；pytest 需要已安裝的執行器與明確的根設定。.NET VSTest 與僅建置預設需要明確的根 manifest 與先前已還原的依賴。離線旗標不是網路沙盒；建置程式碼與 wrapper 開機程式仍保有 Mac 帳號的權限。

[真實任務編碼指南](../../../docs/Coding-real-task-guide.md) ·
[當前 roadmap 與基準測試計劃](../../../docs/ROADMAP-delivery-audit.md) · [可重現的編碼比較測試資料](../../../docs/Coding-comparison-fixtures.md)

### Code Subagents

目前實作在 Code 中加入了 **Subagents**，用於對明確選擇的原始碼快照進行引導式評閱（最多六個檔案、48 KB）。選擇 2–6 個不同的評審角色，檢視原始碼與提議的呼叫次數，再核准有界的評閱。每個角色收到獨立的上下文。
Apple Intelligence 序列執行；在相容的本地 HTTP 路由上明確選擇兩或三位貢獻者的一波。伺服器可排隊請求。選用的綜合只在所有必要貢獻者成功後執行。停止評閱，或在 Artifacts 中儲存其歸屬結果。最多 24 份範圍限定的報告以完成與中斷狀態在本地儲存為檢查點，支援檢視/重新命名/刪除與明確的 Artifact 匯出，絕不自動重播。Subagents 不執行測試、不編輯檔案、不叫用工具、不傳送訊息、不做外部寫入。本地測試資料與一次實際的 Apple 裝置端評審/綜合任務已驗證獨立呼叫與 artifact 交接。模型發現仍需人工驗證。並行評閱提供獨立串流與持久部分檢查點，而非自動重試或速度保證。這不是自主編碼，也不是 OpenCode/Grok 同等性的證明。

## 模型選擇

| 模型來源 | 設定 | 推論執行位置 |
| --- | --- | --- |
| Apple Intelligence | 可用時，在模型選擇器中選取 Apple Intelligence。 | Mac 上 Apple 的裝置端系統模型 |
| 相容的本地模型 | 連線 loopback 的 OpenAI 相容伺服器（例如 oMLX、Ollama 或 LM Studio）並選擇模型。 | 你選取的本地伺服器 |
| OpenAI / Anthropic / Gemini / Grok API | 提供自己的 API 鍵，並檢閱每個提議的雲端請求。選用：將鍵記在此 Mac 的 Keychain；明確重新連線。 | 選取的外部供應商；可能產生費用 |

Chipmunk 已驗證本地 oMLX/Qwen 與 Apple 裝置端工作流程。伺服器、模型與工具相容性取決於所選執行階段；表格並不意味每種模型或組態都已驗收。
雲端請求是選用的，本地推論到付費路由沒有自動切換。
選用的 Gemini 與 Grok 文字路由及各供應商記憶鍵值的工作流程已透過本地合成傳輸驗證，而非實際付費帳號。聊天訂閱不會自動賦予 API 存取。

**Apple 裝置端用量：** Apple 文件指出本地模型[無逐請求推論費用](https://www.apple.com/newsroom/2025/09/apples-foundation-models-framework-unlocks-new-intelligent-app-experiences/)，也沒有公布的固定前景訊息配額。[系統狀況可能限制速率](https://developer.apple.com/videos/play/wwdc2026/8016/?time=977)。
Chipmunk 內建的 Apple 路由不需要另外的 API 鍵。它需要 macOS 26 或更新版本、可用的 Mac、啟用 Apple Intelligence，以及其語言資產就緒。上下文大小、語言支援、模型可用性、系統資源與並行仍有極限。這不是無限上下文，也不保證不中斷的產生，且 Chipmunk 在此功能不使用 Apple 的 Private Cloud Compute 路由。

[模型設定、認證與計費細節](../../../docs/User-guide.md#model-choices)

開啟 **More → Stats**（或 `/stats`）檢視 Chipmunk 記錄的計數、供應商回報時的實際 token 用量，以及你可選擇的滾動請求上限。未知的供應商配額或配額更新時間保持未知；改變 App 上限不會改變外部訂閱、帳單或供應商上限。

## 外掛程式

擴充使用明確的專案授權與服務連線。審查過的寫入與搜尋權限分開，且為單次決定。

| 整合 | 可用的工作流程 |
| --- | --- |
| GitHub | 搜尋 issue/PR 並檢閱 diff；透過授權的 GitHub CLI 連線進行審查過的 issue 建立與 issue/PR 評論。 |
| Gmail | 搜尋主題線；檢閱並建立草稿，或以授權的手動 token 明確確認單一收件者郵件。 |
| Slack | 搜尋授權訊息；檢閱並在你的既有非共用頻道發布獨立訊息。 |
| Linear | 搜尋 issue；檢閱並在授權團隊中建立 issue。 |
| Sentry | 搜尋組織錯誤；檢閱並在連線的組織中新增 issue 評論。 |
| Context7 | 查詢程式庫文件與範例。 |
| Brave Search | 擷取網頁結果連結與摘要。 |

設定帳號前請先讀[服務表格與連線指南](../../../docs/User-guide.md#plugins)。每次寫入都需要明確的專案級授權、供應商權限的既有擁有者提供 token（或授權的 GitHub CLI 登入），以及確切的一次性核准。Chipmunk 不會自動要求更廣的權限。僅搜尋的連線保持唯讀；Brave 與 Context7 沒有寫入動作。大量傳送、Slack DM/共用頻道發布、任意 API 變更、PR 評閱提交與其他未文件化的寫入都不支援。實際供應商帳號驗收仍是獨立步驟。

另行的原生 **Plugins → On this Mac · Calendar & Reminders** 轉接器支援明確的 OS 授權、有界的本地行程檢閱，以及逐一核准的事件/提醒建立。它不編輯/刪除既有項目，也不建立邀請。選取的行事曆帳號可能在外部同步；OS 權限與實際帳號行為仍需驗收。請見[原生行程指南](../../../docs/User-guide.md#native-calendar-and-reminders)。

對你自己的擴充，開啟 **Plugins → Manage custom plugins…** 來註冊本地 loopback HTTP MCP 伺服器、探索其宣告的工具、檢視完整描述子與確切 JSON 引數，並明確核准一次呼叫。本地協定路徑已以一次性回顯伺服器與測試資料驗證。它不是一般遠端連接器或自動工具執行器；自訂伺服器必須由其擁有者啟動，其自身的動作可能存取其他檔案或網路。沒有任意標頭或自動工具呼叫。

## 資料、隱私與權限

- 本地路由使用你選取的主機與本地資料庫。雲端請求與外掛程式搜尋明確揭露其目的地。
- 連結專案資料夾不授予不受限制的模型存取。提交前檢閱檔案內容或選取的摘錄。
- Device Link 在本地綁定；任何遠端存取都需要你自己的私人連線、比對的指紋，以及明確的裝置授權。
- 排程工作只在 Chipmunk 開啟且其 Mac 可用時執行。
- 模型輸出與工具結果不視為授權或已完成動作的證明。

### 在資料庫間攜帶 artifact（驗收待完成）

使用 artifact 的選項選單 **Export portable artifact…**。匯出目前的標題、類型與文字；選用包含儲存版本或複製的原始碼證據。另外的 `.chipartifact` 副本未加密，請檢閱選取的欄位與目的地。在 Artifacts 中選取 **Transfer → Import portable artifact…**，檢閱預覽並以新的未連結 artifact 匯入。
既有 artifact 絕不被覆寫，副本不含專案存取、釘選、本地身分或供應商認證。純文字匯出仍可供一般編輯器使用。

對一組相關文件，選取 **Transfer → Export artifact packet…** 並明確勾選 2–20 個 artifact。檢閱當前文字，選用包含儲存版本、複製的原始碼註記與勾選文件間的關係；三個額外選項預設皆為關閉。未加密的 `.chippacket`（16 MB 上限）不含原始本地 ID、標籤、釘選、專案授權或認證。**Transfer → Import artifact packet…** 預覽 manifest 並在單一交易中建立全部新的未歸檔 artifact、修訂與原始碼身分。只有納入的關係會在這些新副本間重新對應。這些工作流程等待最終合併候選版本的驗收。

### 備份與回復資料庫

使用 **Settings → Data & backup → Back up** 匯出未加密的 `.chipbackup` 檔案。回復到分開的資料庫；啟動時選擇資料庫，並在啟用前檢閱暫停的回復排程。
妥善保管備份檔案，絕不作為一般 bug 報告附件分享。[備份、回復與復原指南](../../../docs/User-guide.md#back-up-and-restore-a-library)。

## 專案狀態

Chipmunk 由個人獨立開發，目前以本地 Mac 候選版本驗收。實作包含原生 Swift 元件與保留的原始 Node/web 原型。
最新開發回合包含實際測試輸出的真實本地編碼測試資料，以及有界的修復工作流程。不意味產品優越性或普遍相容性的主張。

- [1.0.0 預覽版發布說明](../../../docs/Release-notes-1.0.0.md)
- [進度與驗證記錄](../../../V1_PROGRESS.md)
- [當前範圍與剩餘驗收](../../../docs/Mac-roadmap-status.md)
- [Roadmap 交付稽核與競品基準測試計劃](../../../docs/ROADMAP-delivery-audit.md)
- [Mac 發布與回溯指南](../../../docs/Mac-release.md)
- [Device Link](../../../docs/Workspace-Device-Link.md) · [Single-item Mac Link](../../../docs/Mac-Link.md)
- [原始 Node 原型測試筆記](../../../docs/User-guide.md#original-nodeweb-prototype)

實體裝置互通、實際供應商/帳號檢查、無障礙與更廣泛散布仍是開放的驗收步驟。
要可重現的發現，請使用[bug 報告範本](../../../.github/ISSUE_TEMPLATE/bug_report.md)。記錄保持去識別化，絕不含認證、私人聊天或配對碼。

## 我為什麼開始做 Chipmunk

我開始做 Chipmunk，是因為我先在 Mac Studio 上執行本地模型，再用 MacBook 連線到它。那套工作流程需要分開的設定、一個通道與一個 CLI，而我無法在手機上可靠地繼續同一個對話。我想要一個地方，承載一般提問、個人支援與專案，而不必每次重建那套環境。Chipmunk 是我讓這些工具感覺像同一個工作區的努力。

## 開發歸屬

Chipmunk 中 Claude Code 的貢獻使用我在本地託管的 AI 模型。Claude Code 是用來與這些模型工作的工具。

Donghui Kim 決定產品方向。AI 貢獻只在 Donghui 明確要求時以共同作者歸屬致謝；預設不加共同作者歸屬。開發與驗證記錄於[進度記錄](../../../V1_PROGRESS.md)。

## 授權

[MIT](../../../LICENSE)

<sub>譯自英文版原始碼 commit <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a>；以英文版文件為準。</sub>
