<p align="center">
  <img src="../../../Sources/ChipmunkApp/Resources/Chipmunk.png" width="140" alt="Chipmunk 應用程式圖示" />
</p>

<h1 align="center">Chipmunk</h1>

<p align="center"><strong>你的模型、你的工作區、一切由你決定。</strong></p>

<p align="center">為 macOS 打造的本機優先（local-first）AI 工作區，iPhone 搭配 App 也在開發中。</p>

<p align="center">
  <a href="#快速開始">快速開始</a> ·
  <a href="#工作區">功能介紹</a> ·
  <a href="#模型選擇">模型</a> ·
  <a href="../../../docs/User-guide.md">使用者指南</a> ·
  <a href="#專案狀態">專案狀態</a> ·
  <a href="CONTRIBUTING.md">參與貢獻</a>
</p>

<p align="center"><a href="../../../README.md">English</a> · <a href="../../../README.ko.md">한국어</a> · <a href="../../../README.zh-CN.md">简体中文</a> · <strong>繁體中文</strong> · <a href="../es/README.md">Español</a> · <a href="../fr/README.md">Français</a> · <a href="../de/README.md">Deutsch</a> · <a href="../hi/README.md">हिन्दी</a> · <a href="../ar/README.md">العربية</a> · <a href="../bn/README.md">বাংলা</a> · <a href="../pt-BR/README.md">Português (Brasil)</a> · <a href="../id/README.md">Bahasa Indonesia</a> · <a href="../ur/README.md">اردو</a> · <a href="../ru/README.md">Русский</a> · <a href="../ja/README.md">日本語</a> · <a href="../pcm/README.md">Nigerian Pidgin</a> · <a href="../ar-EG/README.md">العربية (مصر)</a> · <a href="../README.md">所有語言</a></p>

Chipmunk 將日常對話、個人助理、文件和「先確認再執行」（approval-first）的編碼流程整合在同一款原生 App。你可以使用 Mac 上的模型、將工作整齊地保存在本機；主機可用時，也能透過已配對的裝置繼續使用。
助理能存取哪些檔案、帳號與操作，都由你決定。

> **開發狀態：** macOS 1.0.0 (100) 已在 GitHub 發布為 New Year Preview，供使用者在可信任的專案中自行操作及評估，並非通過客戶驗收或已公證的正式發行版。iPhone 搭配 App 已通過模擬器與未簽章建置驗證；實機安裝與配對仍有待驗證。

## 快速開始

### macOS

已經有編譯好的 Mac App 了嗎？直接開啟。符合條件的新設定檔 會在模型可用時自動選擇 Apple 免費的裝置端模型，不需要伺服器、API 金鑰、帳號或自動切換到雲端。若無法使用，Chipmunk 會說明原因，並提供明確的本機伺服器設定；即使沒有模型，也能瀏覽聊天記錄、Artifacts 與專案檔案。

從原始碼建置需要選用完整的 Xcode，且經測試的本機套件適用於 Apple silicon Mac。App 的最低 macOS 部署目標為 13.0；部分功能對作業系統、硬體或連線有額外需求。

在儲存庫根目錄執行：

```bash
swift build
bash Tools/qualify-local.sh
CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh
open .build/out/Chipmunk.app
```

若要建置並驗證最佳化的本機候選版本（含選用的、獨立受限的 Python 工作程序）：

```bash
python3 Tools/IsolatedRunner/prepare-runtime.py --fetch
CHIPMUNK_ISOLATED_RUNNER=require CODESIGN_IDENTITY=- NOTARYTOOL_PROFILE='' bash Tools/make-app.sh release --candidate
bash Tools/verify-candidate.sh --launch
bash Tools/verify-candidate.sh --isolated
bash Tools/verify-candidate.sh --local-startup
python3 Tools/build-input-manifest.py --write .build/out/v1/Build-Inputs.sha256
python3 Tools/build-input-manifest.py --verify .build/out/v1/Build-Inputs.sha256
```

本機啟動診斷會以模擬的 loopback 串流啟動一次性設定檔，驗證儲存的對話紀錄與回報的 token 等資訊。它不會查詢模型或實際的供應商帳號。需要選用的原生版面配置與本機工具鏈測試資料，請用 `bash Tools/qualify-local.sh --help`。

固定版本的 Python 執行階段由明確的建置步驟取得，而非在 App 使用時才取得。內嵌的候選版本進行隔離檢查時不需安裝 Python。一般 App 也能在沒有這個選用快取的情況下建置。

想先用一份一次性的資料庫開始嗎（請先結束任何 Chipmunk 程序）：

```bash
open -n .build/out/v1/Chipmunk.app --args --temporary-library
```

暫時模式只分離 App 資料；**不是** OS 沙盒。選用的[隔離 Python 檢查](../../../docs/Isolated-Python.md)是另一個受 App Sandbox 限制的工作程序，只在內嵌已驗證執行階段的建置中提供。它在一次性複本中執行一項明確審查過的同步 unittest，絕不寫入原始專案，也不退回一般可信任專案的檢查。其他專案執行仍保有正常的 Mac 權限。

安裝、回溯與支援系統請讀[Mac 發布指南](../../../docs/Mac-release.md)。公開預覽版以 ZIP 搭配對應校驗碼檔案的形式提供，不是已公證的安裝程式。

### 安裝 GitHub 發布版本

從[官方 GitHub Releases 頁面](https://github.com/ChipmunkLabs/chipmunk/releases)下載目前預覽版的 ZIP 與對應 SHA-256 校驗碼。經測試的 Mac 套件為 Apple silicon（arm64）；macOS 13.0 是部署目標，不代表每個功能都能在該 OS 上運作。Apple Intelligence 需要 macOS 26 或更新版本的符合條件的 Mac。優先選擇 **Developer ID 簽章並經 Apple 公證**的發布版本。

在 Mac 上，用同一個發布版本的校驗碼驗證檔案（例如在「下載」的終端機執行 `shasum -a 256 -c "YOUR-ARCHIVE.zip.sha256"`，把範例換成下載的校驗碼檔案名稱）。數值不符時不要安裝。雙擊已驗證的 ZIP 解壓縮，再將完整的 `Chipmunk.app` 應用程式套件移到「應用程式」。若要取代舊版本，請先結束 Chipmunk、備份資料庫，並在開啟新版前保留舊 App 副本。

明確標示的本機或社群預覽版可能只是 ad-hoc 簽章，未經 Apple 公證。macOS 可能警告無法驗證開發者。校驗碼相符只驗證下載內容與發布的校驗碼一致；本身並不足以建立對發布者的信任。

只有在信任來源並已驗證下載後，才嘗試開啟 App；若該選項可用，再依 [Apple 的個別 App 核准說明](https://support.apple.com/en-us/102445)在 **System Settings → Privacy & Security → Open Anyway** 中操作。這是選用的，公證建置不需要，也不代表 App 已獲 Apple 信任。不要關閉 Gatekeeper，也不要忽略惡意軟體警告。不確定時，請從原始碼建置或等待公證發布版本。

Settings → Help & shortcuts 有選用的 **Check for updates** 按鈕。它只在你點擊時檢查 GitHub 上最新的公開穩定版，絕不下載或執行更新，也不使用你的 GitHub 認證。預覽/預發布版本不屬於這個穩定版檢查；預覽版請手動查看 Releases 頁面。公開發布與本機供審閱的候選版本彼此獨立。維護者可參考[發布簽章指南](../../../docs/Release-signing.md)，了解另行的 Apple 公證建置與選用的受保護 GitHub 工作流程。

### iPhone 搭配 App

在 Xcode 開啟 [Phone/Chipmunk.xcodeproj](../../../Phone/Chipmunk.xcodeproj)。模擬器測試與未簽章的通用 iOS 建置請依[iPhone 搭配 App 指南](../../../Phone/README.md)。實際 iPhone 安裝、簽章與私有裝置配對仍是需要由擁有者分別核准的步驟。

## 工作區

設計參考與模擬介面預覽請見[原生桌面功能與發布審查](../../../docs/Desktop-product-research.md)；較新的原生截圖與驗證範圍請見[整合產品開發紀錄](../../../docs/Sustained-product-sprint.md)。

| 功能 | 你可以做什麼 |
| --- | --- |
| Chat | 串流回覆、精準選擇本機上下文、從已儲存的對話回合建立分支、收藏訊息、用鍵盤切換聊天、開啟唯讀參考視窗、復原草稿，並在 Sections 中分組 Projects。 |
| Chip | 具聊天、輔導、測驗與腦力激盪模式的個人助理。已儲存的對話依服務供應商分開保存。 |
| MiniChips | 在共用聊天室或私訊中與具名的隊友協作。依序進行獨立審查，或在相容的本機 API 上自行選擇範圍受限的平行批次，彙整並儲存註明貢獻者的任務報告。 |
| Code | 搜尋已索引的檔案/符號、檢視本機 Git 提交與確切 diff、建立經明確審查的多檔案原始碼計畫、復原 Guided coding task 設定、預覽編輯，並以實際結束狀態與實際測試證據核准指定名稱的檢查。 |
| Code Review | 檢視本機與 GitHub pull request 的 diff、比較修訂版本、記錄行級註記，並要求本機模型評審。 |
| Artifacts | 原生原始碼/預覽分割編輯、本機 Find 與大綱、審查後的選取文字修訂、專案/標籤篩選與相關 Artifact 連結、附有來源依據的備忘錄與引用檢閱、清單進度、範圍受限的 Markdown/CSV 表格編輯、版本歷史與文字、列印樣式 PDF、可攜式單一 Artifact 匯出，或經勾選的多 Artifact 封包。 |
| Schedule | 以本機來源、時區與勿擾時段建立審查過的個人排程；檢視收件匣，選用暫停自動執行或啟用不含詳細內容的一般 macOS 結果通知。 |
| Activity | 從同一個本機頁面開啟待評審、任務、結果與最近的本機收據，或檢閱選取的摘要，以複製、儲存為 Artifact 或用作 Chip 草稿。 |
| Device Link | 明確配對 Mac 或 iPhone、瀏覽即時活動與確切提供的 diff、比較草稿、明確分享已完成儲存文字，並使用在限定範圍內讀取僅存於記憶體的快取。Coding Monitor、完整唯讀與控制權限是分開的。 |
| Menu bar、Scratchpad 與 Desktop Chip | 開啟工作區捷徑、查看模型狀態、本機用量與已遮蔽敏感資訊的待辦活動、編輯選取的 Scratchpad 文字、選用裝置端聽寫，並使用浮動伴侶。 |
| Stats | 實際請求、供應商回報的輸入/輸出 token（如有）、各路由用量、最近 24 小時與 7 天的移動統計，以及選用的 App 層級請求上限與下個時段時間。 |
| 儲存與備份 | 依類別查看儲存空間、預覽清理符合條件的舊唯讀結果或中間 Artifact 版本，並備份或還原本機資料庫。絕不自動刪除。 |

**常用快捷鍵：** `⌘N` 開啟聊天、`⌘F` 在當前對話中尋找文字、`⌘G` 與 `⇧⌘G` 在符合搜尋結果的項目間移動、`⌘K` 開啟命令、`⌥⌘J` 切換聊天，`⌥⌘F` 跨聊天、Artifacts、當前供應商的 Chip 對話、MiniChips 聊天室與 Schedule 搜尋已儲存的本機工作區。
插入參照前，用檔案按鈕或 `@file` 預覽文字、本機解出的 PDF 文字或裝置端圖片 OCR。只有審查過的文字會被插入；原始文件或圖片絕不會自動上傳。支援的 API 金鑰雲端路由另提供確切圖片預覽與單次上傳審查。二進位檔會正規化，不保留在聊天歷史中。
用 `@` 選擇審查過的參照或隊友，用 `/` 叫用動作或提示詞範本。
在聊天或 MiniChips 開啟 **Saved prompts**（書籤圖示），建立及重複使用自訂的填空範本；預覽填妥的文字後，插入輸入欄而不直接送出。
在專案聊天中，備註圖示開啟個別專案簡報；用上下文審查按鈕明確將該版本納入一次本機回覆。雲端評閱另有獨立且未勾選的簡報控制。一般傳送及連線傳送都不會自動納入。

在 **Settings → Sidebar** 或 **More → Customize sidebar** 中選擇與重新排序選用工具。一般 More 選單只包含隱藏的工具與自訂動作。

用 `⌘,` 開啟設定。**General** 儲存你偏好的傳送快捷鍵、選用的預設回覆指示、文字大小、閱讀寬度、啟動行為與即時回覆自動捲動。**Local models** 包含手動搜尋僅限 loopback 連線的伺服器清單；**Cloud models** 管理選用 API 路由；**Usage & limits** 顯示實際記錄用量與選用的本機請求上限。**Privacy & access** 直接連結至外掛程式授權、配對裝置與排程；**Data & backup** 處理資料庫位置與還原。Menu bar 面板提供工作區快捷操作、安全的模型狀態摘要、近期用量、需設定或重新連線時可直接前往模型設定，以及 Desktop Chip 顯示/隱藏控制。
在 **Settings → Appearance** 選擇自訂強調色，或匯入/匯出內容與大小受限、僅含資料的 `.chiptheme` 檔案，並預覽淺色/深色對比。在 **Menu bar & Chip** 中，選擇經典 Pixel 吉祥物、全身版 Plush Chip，或將最多八張個人 PNG/JPEG 圖片匯入本機資料庫。既有 Pixel 選擇會保留。個人圖片使用輕柔的動作與狀態標記。

<p align="center">
  <img src="../../../docs/images/desktop-chip-plush-preview.png" width="540" alt="原創全身版 Plush Chip 的十二種活動姿勢" />
  <br /><sub>原生渲染器呈現的 Plush Chip 活動狀態。</sub>
</p>

側邊欄依 **Sections → Projects → chats** 的層級整理。建立區段後，可以在其中新增專案或將既有專案移入；未分區的專案仍會留在 Sections 區域。單獨對話也可直接歸入區段。釘選或封存聊天享有顯示優先權。移除區段 絕不刪除其專案、對話、草稿、資料夾連結或權限原則。

<p align="center">
  <img src="../../../docs/images/stats-preview.png" width="720" alt="顯示範例請求數、token 與選用的移動時間窗用量上限的 Chipmunk Stats" />
  <br /><sub>深色模式的 Stats，使用模擬的用量資料。</sub>
</p>

Stats 包含支援無障礙功能的移動時間窗活動圖，顯示實際記錄的請求嘗試與完成結果，而非推測的供應商帳號配額。

<p align="center">
  <img src="../../../docs/images/usage-activity-preview.png" width="620" alt="顯示已完成與其他記錄嘗試的原生滾動用量活動圖" />
  <br /><sub>實際的原生用量活動，搭配模擬的請求紀錄。</sub>
</p>

**Data &amp; backup → Optimize library storage** 預覽符合條件的舊排程結果與中間 artifact 修訂。每個類別都須分別確認；當前的聊天、Artifacts、專案檔案、認證與其他位置的備份都不會被這個功能刪除。

<p align="center">
  <img src="../../../docs/images/storage-optimization-preview.png" width="690" alt="列出確切符合條件的舊排程結果與 artifact 修訂選項的原生資料庫儲存最佳化檢閱" />
  <br /><sub>實際的本機儲存檢閱，使用一次性的合成記錄。</sub>
</p>

<p align="center">
  <img src="../../../docs/images/settings-preview.png" width="720" alt="具工作區、模型、隱私與資料庫類別的可搜尋 Chipmunk 設定" />
  <br /><sub>設定：常用偏好在一處即可取得。</sub>
</p>

各項控制項、快捷鍵、個別功能與限制請見[工作區使用者指南](../../../docs/User-guide.md#workspace)。

<p align="center">
  <img src="../../../docs/images/workspace-search-preview.png" width="650" alt="具合成文件與任務結果的統一本機工作區搜尋" />
  <br /><sub>工作區搜尋在本機私密執行，不使用模型呼叫。</sub>
</p>

**Chip 個人備註：** 可選擇為每個服務供應商手動撰寫並在本機儲存個人偏好。檢閱或編輯備註後，可選擇納入 Mac 上的下一次回覆。Chip 不會自動挖掘記憶、跨供應商分享備註或因此授予遠端裝置權限。

### MiniChips 團隊審查

在 MiniChips 聊天室使用 **Team review**，即可選擇多位獨立參與審查的隊友，亦可另行指定一位負責最終彙整的隊友。每位都會收到同一份任務簡報，不受先前報告影響；負責彙整的隊友會整合已完成的貢獻，指出分歧或仍須驗證之處。送出前請檢閱接收者安排。你可以停止或繼續未完成的工作，並在 Artifacts 儲存註明貢獻者的任務報告。
本機 HTTP 路由可明確同時執行兩到三個獨立請求；相容伺服器可能將其排隊。Apple Intelligence 使用依序執行。部分完成的批次不會自動重新執行，也不會彙整未完成的報告。重試會驗證原本的平行路由與設定檔。

一般依序交接與隊友私聊仍然可用。結構化團隊審查在重試時保留該回合原有的設定檔及模型。若未完成隊友的角色、指示或最終選定的模型改變，請還原這些選擇或開始新評閱。
一般依序交接可能沿用目前的設定檔及模型繼續未完成的工作；比較結果前請先確認報告的貢獻者資訊。[MiniChips 工作流程指南](../../../docs/User-guide.md#minichips)。

<p align="center">
  <img src="../../../docs/images/minichips-plan-preview.png" width="720" alt="具三位選取的隊友、獨立評閱計劃與任務草案的 MiniChips 團隊聊天室" />
  <br /><sub>MiniChips 評閱計劃，使用合成任務文字與本機模型標籤。</sub>
</p>

### 以測試證據引導程式撰寫

從新的聊天試試 **Code**（⌘6）。**Create practice project…** 提供兩個小型 Python 挑戰。選取 **Count pages**，在暫存資料夾中檢視每個檔案，然後選取 **Review guided repair**。11 筆記錄每頁 5 筆應需要 3 頁。檢視基線，看原始程式碼為何少算了一頁。

在自己信任的專案資料夾中，開啟 **More → Code → Guided coding task**。

1. 選擇專案、相關既有檔案與支援的指定名稱的檢查。
2. 檢閱確切命令並核准基線執行。
3. 草擬變更，或讓本機模型只用你審查過的原始碼快照與實際測試輸出摘錄提出替換建議。
4. 檢視每個 diff。對符合條件的 Python 提案，**Test a copy…** 讓你在寫入前於內嵌受限的工作程序執行一項受保護的 unittest。可回到編輯器或明確套用編輯。
5. 分開核准驗證執行。檢視實際結束狀態，以及執行器是否回報已執行的測試。若沒有符合的測試，或無法確認輸出中的測試數量，就不能視為已驗證的指定檢查。若失敗且有證據支持後續修改，可以由使用者掌控最多三輪修復。

**Save checkpoint… → Minimal JSON** 記錄檔案數量與實際觀察到的結果，不含命令、路徑、記錄、目標或專案文字。**Preview receipt…** 顯示 iPhone 搭配 App 離線也能讀取的同份摘要。匯出描述過去的一次執行，不授予執行、編輯或配對權限。

Code 專用設定可調整字型大小、語法色彩、行號欄與預設縮排，而不變更專案的檔案內容。

<p align="center">
  <img src="../../../docs/images/code-settings-preview.png" width="380" alt="具字型大小、行號欄、語法與縮排控制的原生 Code 設定" />
  <br /><sub>原生 Code 編輯器偏好，以合成原始碼拍攝。</sub>
</p>

原生 Code 工作區包含分頁、語法醒目提示的原始碼，以及具行號、Find、縮排與原生復原/重做的工作副本編輯器。儲存工作副本會開啟確切 diff；不會默默變更專案。Guided task 可在提出修復前要求明確審查過的具名測試或符合條件的隔離 Python 檢查結果。

<p align="center">
  <img src="../../../docs/images/coding-workspace-preview.png" width="720" alt="顯示 Guided task、檔案分頁、語法醒目提示的原始碼與明確檢閱控制的原生 Chipmunk Code 工作區" />
  <br /><sub>實際的原生 Code 工作區，以一次性的合成原始碼拍攝。</sub>
</p>

Code 還包括在既有專案資料夾下建立一個已審查的原始碼或文字檔案（不覆寫既有檔案）、可辨識的診斷導覽，以及在儲存檔案版本仍吻合時依編輯紀錄進行多檔案復原或撤銷修改。

編輯日誌支撐已儲存編輯的確切版本復原與撤銷。Guided task 復原功能會儲存檢視過的目標/路徑/執行器設定、範圍受限的執行紀錄與檔案指紋；復原設定後仍需重新審查原始碼並執行基準測試。不會沿用先前的核准。**Plan** 只要求審查過的候選項目，附明確的原始碼預覽。**Git history** 提供唯讀的本機提交/分支比較與可複製、大小受限且不含原始碼的摘要；**Working changes** 另支援審查後僅在 Git 索引中取消暫存與精確復原已儲存的操作，不變更磁碟檔案。**Project Search** 提供精確版本的文字與符號定位。

沒有任何套用或重試僅因模型建議而發生。檢查執行器使用支援的命令預設，而非任意模型生成的 shell 命令。專案指令碼以你帳號的權限執行；只在信任的專案中執行檢查。親自檢閱變更與測試結果。

Gradle 與 Maven 檢查需要相容的本機 JDK 及可執行的工具或受支援的專案 wrapper。Rust 與 Go 檢查使用離線依賴設定；pytest 需要已安裝的執行器與明確的根設定。.NET VSTest 與僅建置預設需要明確的根 manifest 與已事先還原的相依套件。離線旗標不是網路沙盒；建置程式碼與 wrapper 啟動程序仍保有 Mac 帳號的權限。

[真實任務編碼指南](../../../docs/Coding-real-task-guide.md) ·
[當前 roadmap 與基準測試計劃](../../../docs/ROADMAP-delivery-audit.md) · [可重現的編碼比較測試資料](../../../docs/Coding-comparison-fixtures.md)

### Code Subagents

目前實作在 Code 中加入了 **Subagents**，用於對明確選擇的原始碼快照進行引導式評閱（最多六個檔案、48 KB）。選擇 2–6 個不同的審查角色，檢視原始碼與提議的呼叫次數，再核准範圍受限的審查。每個角色收到獨立的上下文。
Apple Intelligence 依序執行；在相容的本機 HTTP 路由上可自行選擇每批由兩至三位貢獻者進行的平行審查。伺服器可排隊請求。選用的彙整步驟只在所有必要貢獻者成功後執行。停止評閱，或在 Artifacts 中儲存註明貢獻者的結果。最多 24 份範圍限定的報告以完成與中斷狀態在本機儲存為檢查點，支援檢視/重新命名/刪除與明確的 Artifact 匯出，絕不自動重播。Subagents 不執行測試、不編輯檔案、不叫用工具、不傳送訊息、不做外部寫入。本機測試資料與一次實際的 Apple 裝置端評審/綜合任務已驗證獨立呼叫與 artifact 交接。模型提出的發現仍須由人員確認。並行評閱提供獨立串流與持久保存的部分進度檢查點，而非自動重試或速度保證。這不是自主編碼，也不是 OpenCode/Grok 同等性的證明。

## 模型選擇

| 模型來源 | 設定 | 推論執行位置 |
| --- | --- | --- |
| Apple Intelligence | 可用時，在模型選擇器中選取 Apple Intelligence。 | Mac 上 Apple 的裝置端系統模型 |
| 相容的本機模型 | 連線 loopback 的 OpenAI 相容伺服器（例如 oMLX、Ollama 或 LM Studio）並選擇模型。 | 你選取的本機伺服器 |
| OpenAI / Anthropic / Gemini / Grok API | 提供自己的 API 金鑰，並檢閱每個提議的雲端請求。選用：將金鑰儲存在此 Mac 的 Keychain，再手動重新連線。 | 選取的外部供應商；可能產生費用 |

Chipmunk 已驗證本機 oMLX/Qwen 與 Apple 裝置端工作流程。伺服器、模型與工具相容性取決於所選執行階段；表格並不意味每種模型或組態都已驗收。
雲端請求是選用的，本機推論到付費路由沒有自動切換。
選用的 Gemini 與 Grok 文字路由及各供應商記住 API 金鑰的工作流程已透過本機模擬傳輸驗證，而非實際付費帳號。聊天訂閱不會自動賦予 API 存取。

**Apple 裝置端用量：** Apple 文件指出本機模型[不按每次請求收取推論費用](https://www.apple.com/newsroom/2025/09/apples-foundation-models-framework-unlocks-new-intelligent-app-experiences/)，也沒有公布的固定前景訊息配額。[系統狀況可能限制速率](https://developer.apple.com/videos/play/wwdc2026/8016/?time=977)。
Chipmunk 內建的 Apple 路由不需要另外的 API 金鑰。它需要 macOS 26 或更新版本、可用的 Mac、啟用 Apple Intelligence，以及其語言資產就緒。上下文大小、語言支援、模型可用性、系統資源與並行仍有限制。這不是無限上下文，也不保證生成過程不中斷，且 Chipmunk 在此功能不使用 Apple 的 Private Cloud Compute 路由。

[模型設定、認證與計費細節](../../../docs/User-guide.md#model-choices)

開啟 **More → Stats**（或 `/stats`）檢視 Chipmunk 記錄的計數、供應商回報時的實際 token 用量，以及你可選擇的滾動請求上限。服務供應商若未提供配額或重置時間，Chipmunk 不會自行推估；改變 App 上限不會改變外部訂閱、帳單或供應商上限。

## 外掛程式

擴充使用明確的專案授權與服務連線。寫入操作須與搜尋權限分開審查，且每次核准只適用於該項操作。

| 整合 | 可用的工作流程 |
| --- | --- |
| GitHub | 搜尋 issue/PR 並檢閱 diff；透過授權的 GitHub CLI 連線進行審查過的 issue 建立與 issue/PR 評論。 |
| Gmail | 搜尋郵件對話；檢閱並建立草稿，或使用已授權的手動 token，明確確認後寄信給單一收件者。 |
| Slack | 搜尋授權訊息；檢閱並在你已加入的既有非共用頻道發布獨立訊息。 |
| Linear | 搜尋 issue；檢閱並在授權團隊中建立 issue。 |
| Sentry | 搜尋組織錯誤；檢閱並在連線的組織中新增 issue 評論。 |
| Context7 | 查詢程式庫文件與範例。 |
| Brave Search | 擷取網頁結果連結與摘要。 |

設定帳號前請先讀[服務表格與連線指南](../../../docs/User-guide.md#plugins)。每次寫入都需要明確的專案級授權、擁有者已提供且具備服務供應商對應權限的 token（或授權的 GitHub CLI 登入），以及確切的一次性核准。Chipmunk 不會自動要求更廣的權限。僅搜尋的連線保持唯讀；Brave 與 Context7 沒有寫入動作。大量傳送、Slack DM/共用頻道發布、任意 API 變更、PR 審查提交與其他未於文件記載的寫入都不支援。實際供應商帳號驗收仍是獨立步驟。

另行的原生 **Plugins → On this Mac · Calendar & Reminders** 轉接器支援明確的 OS 授權、範圍受限的本機行程審查，以及逐一核准建立行事曆事件與提醒事項。它不編輯或刪除既有項目，也不建立邀請。選取的行事曆帳號可能在外部同步；OS 權限與實際帳號行為仍待驗證。請見[原生行程指南](../../../docs/User-guide.md#native-calendar-and-reminders)。

對你自己的擴充，開啟 **Plugins → Manage custom plugins…** 來註冊本機 loopback HTTP MCP 伺服器、探索其公開的工具、檢視完整描述資訊與確切 JSON 引數，並明確核准一次呼叫。本機協定路徑已以一次性回顯伺服器與測試資料驗證。它不是一般遠端連接器或自動工具執行器；自訂伺服器必須由其擁有者啟動，其自身的動作可能存取其他檔案或網路。不支援任意標頭，也不會自動呼叫工具。

## 資料、隱私與權限

- 本機路由使用你選取的主機與本機資料庫。雲端請求與外掛程式搜尋明確揭露其目的地。
- 連結專案資料夾不授予不受限制的模型存取。提交前檢閱檔案內容或選取的摘錄。
- Device Link 在本機綁定；任何遠端存取都需要你自己的私人連線、比對的指紋，以及明確的裝置授權。
- 排程工作只在 Chipmunk 開啟且其 Mac 可用時執行。
- 模型輸出與工具結果不視為授權或已完成動作的證明。

### 在資料庫間移轉 Artifact（待驗證）

使用 artifact 的選項選單 **Export portable artifact…**。匯出目前的標題、類型與文字；選用包含儲存版本或複製的來源依據。另外的 `.chipartifact` 副本未加密，請檢閱選取的欄位與目的地。在 Artifacts 中選取 **Transfer → Import portable artifact…**，檢閱預覽並以新的未連結 artifact 匯入。
既有 artifact 絕不被覆寫，副本不含專案存取、釘選、本機身分或供應商認證。純文字匯出仍可供一般編輯器使用。

對一組相關文件，選取 **Transfer → Export artifact packet…** 並明確勾選 2–20 個 artifact。檢閱當前文字，選用包含儲存版本、複製的來源備註與勾選文件間的關係；三個額外選項預設皆為關閉。未加密的 `.chippacket`（16 MB 上限）不含原始本機 ID、標籤、釘選、專案授權或認證。**Transfer → Import artifact packet…** 預覽 manifest 並在單一交易中建立全新的未分類 Artifact、修訂版本和來源識別碼。只有納入的關係會在這些新副本間重新對應。這些工作流程等待最終整合候選版本的驗收。

### 備份與還原資料庫

使用 **Settings → Data & backup → Back up** 匯出未加密的 `.chipbackup` 檔案。先還原至另一個資料庫，並在 App 啟動時選擇該資料庫。還原後的排程會暫停，請在重新啟用前先檢閱內容。
妥善保管備份檔案，絕不作為一般 bug 報告附件分享。[備份、還原與復原指南](../../../docs/User-guide.md#back-up-and-restore-a-library)。

## 專案狀態

Chipmunk 由個人獨立開發，目前僅作為本機 Mac 候選版本完成驗證。實作包含原生 Swift 元件與保留的原始 Node/web 原型。
最新開發回合包含實際測試輸出的實際的本機程式撰寫測試資料，以及有界的修復工作流程。這並不代表產品優於其他工具，也不保證普遍相容。

- [1.0.0 預覽版發布說明](../../../docs/Release-notes-1.0.0.md)
- [進度與驗證記錄](../../../V1_PROGRESS.md)
- [當前範圍與剩餘驗收](../../../docs/Mac-roadmap-status.md)
- [Roadmap 交付稽核與競品基準測試計劃](../../../docs/ROADMAP-delivery-audit.md)
- [Mac 發布與回溯指南](../../../docs/Mac-release.md)
- [Device Link](../../../docs/Workspace-Device-Link.md) · [Single-item Mac Link](../../../docs/Mac-Link.md)
- [原始 Node 原型測試筆記](../../../docs/User-guide.md#original-nodeweb-prototype)

實體裝置互通、實際供應商/帳號檢查、無障礙與更廣泛散布仍是開放的驗收步驟。
如發現可重現的問題，請使用[bug 報告範本](../../../.github/ISSUE_TEMPLATE/bug_report.md)。請將紀錄中的敏感資訊去除，切勿包含憑證、私人聊天或配對碼。

## 我為什麼開始做 Chipmunk

我開始做 Chipmunk，是因為我先在 Mac Studio 上執行本機模型，再用 MacBook 連線到它。那套工作流程需要分開的設定、隧道連線與命令列介面（CLI），而我無法在手機上可靠地繼續同一個對話。我希望能在同一個地方提問、請個人助理協助並處理專案，不必每次重新設定環境。Chipmunk 正是我試著把這些工具整合成一個工作區的成果。

## 開發署名

Chipmunk 中 Claude Code 的貢獻使用我在本機託管的 AI 模型。Claude Code 是用來與這些模型工作的工具。

Donghui Kim 決定產品方向。AI 貢獻只在 Donghui 明確要求時以共同作者署名方式註明；預設不加共同作者署名。開發與驗證記錄於[進度記錄](../../../V1_PROGRESS.md)。

## 授權

[MIT](../../../LICENSE)

<sub>譯自英文版原始碼 commit <a href="https://github.com/ChipmunkLabs/chipmunk/commit/5d27b54">5d27b54</a>；以英文版文件為準。</sub>
