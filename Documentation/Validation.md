# ArmBridge 本機驗證紀錄

測試於 2026 年 12 月 31 日在 Intel x86_64、macOS 26.7.4（25G429）進行。這次以使用者提供的安裝包和本機原有登入狀態測試。Gemini 已能恢復登入並進行文字對話。

## Gemini 實測

| 步驟 | 證據 |
| --- | --- |
| 來源 | 使用者提供的 Gemini.dmg，232,654,930 bytes，SHA-256 為 `a0110589c8e04eda1867ccbffd7a60d8721bb6a90866ff4d951acb9b658a73ff` |
| 版本 | `1.159.5.1849`，`com.google.GeminiMacOS`，僅有 arm64，最低 macOS 15 |
| 來源驗證 | 系統評估為 Notarized Developer ID，Google LLC，Team ID 為 `EQHXZ8M8AV` |
| 自動安裝 | 15:05:54 將 DMG 副本放入 Install。15:07:11 出現完整的 Gemini.app，期間沒有手動呼叫安裝指令 |
| 簽章 | Intel 入口及 ARM 原版分別通過 `codesign --verify --deep --strict`。原版 CDHash 保持 `f4e745d6212bdd9cec5297dd15831ec4cbf658b7`。主執行檔與來源逐位元組比對相同 |
| 登入前 | LaunchServices 背景開啟連結成功。Gemini 記錄 `applicationDidFinishLaunching`、`login_window_shown`、`Application started.`、`postLaunch` |
| 輔助程式 | 修正前啟動回報 NSCocoaErrorDomain 3584。修正後由主程式透過 NSWorkspace 啟動已安裝的 GeminiAppLauncher，兩個 ARM 執行檔各有獨立的 Intel 轉譯程序 |

## 解鎖後的登入與對話

第一次在鎖定畫面下只驗證到登入視窗持續存在 192 秒。解鎖後，這部 Mac 曾在多次開啟時詢問轉譯程序存取鑰匙圈的權限。已針對 Gemini 的相容版及其直接輔助程式啟用 `--no-keychain-ui`。轉譯器會先設定並讀回互動旗標，系統仍決定每項存取請求是否獲准。不會修改存取控制清單、輸入密碼或代替使用者完成 Google 驗證。

- 已修正載入系統簽章解析器時重複進入驗證的問題，以及 Swift 陣列、泛型列舉和字串空值的轉換錯誤。修正均位於通用相容層。
- 使用更新後的引擎執行已安裝的 ARM 原件，Gemini 自行從 `needsCookieExchange` 進入 `signedIn`，顯示「新對話」。在選用的螢幕內容推論提示選了「暫時不要」。
- 在「臨時對話」測試 `23 × 17`，讀到回覆 `391`。追問把上個答案加 8，讀到 `399`。兩次操作都在同一視窗完成。只使用無個人資料的算術題。Gemini 畫面說明臨時對話不會列入近期對話，基於安全理由仍可能保留約兩個月。
- 從 DMG 更新正式安裝的相容版後，經 LaunchServices 兩次開啟 `~/Applications/ArmBridge/Gemini.app`。第一次自動更新登入狀態並在臨時對話答對 `314 + 159 = 473`。嘗試使用結束快捷鍵後主程式仍在，測試工具以終止訊號結束這次測試的主程式及輔助程式。第二次由新程序恢復 `signedIn`，畫面有新對話、可編輯的提問欄及模型選單。兩次均未偵測到新的 SecurityAgent 程序，也沒有要求使用者輸入密碼。這只涵蓋本機當時的帳戶及鑰匙圈狀態。
- [本機測試輸出](TestResults.txt) 記錄獨立測試、安裝與啟動結果，未包含帳戶識別資料、既有對話或登入回呼網址。

## 尚未通過的驗收

- 現有登入狀態能自動恢復，因此沒有將使用者登出。首次登入、登出再登入、切換 Google 帳戶及憑證失效後的重新授權尚未驗證。
- 這部 Mac 的 `googlegemini` 和 `comgooglegemini` 預設處理程式仍是 GeminiCallbackForwarder.app。若日後需要瀏覽器重新授權，回呼能否正確返回仍待確認。本次沒有切換預設值或傳送測試回呼。
- 本機簽署的 Intel 程序沒有 Google 的鑰匙圈群組權限。相容層不會偽造這類權限。參見 [Apple 的 Keychain 說明](https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains)。
- 本機 Swift 執行環境仍缺少三個 Float16 相關匯入。Foundation.Data 及部分 SwiftUI 型別尚未完整驗證。語音、圖片、更新器、XPC、Finder 外掛、Widgets 和 GPU 加速都不在文字對話的測試範圍內。

## 通用回歸測試

從乾淨的原始碼副本執行 `./build.sh` 和 `./test.sh` 全部通過。編譯仍有 HAO 的過時 API 與有號數比較警告。測試不用 Google 登入，也不會把 Gemini 打包進原始碼。

| 範圍 | 核對內容 |
| --- | --- |
| 架構 | ARM64、x86_64、Universal、FAT64，以及異常 Mach-O、錯誤平台、過高最低版本與不安全路徑 |
| 安裝 | 直接安裝、唯讀 DMG、跨來源重裝、同名保護、多 App 映像拒絕、重簽或改動原件後拒絕啟動 |
| Objective-C | 原 gui2 程式透過 AppKit、Foundation 測得 91 及正確 bundle ID。NSMutableString 可變參數格式修正前失敗，修正後字元、整數、浮點、物件與跨暫存器參數通過 |
| 鑰匙圈 | 獨立 ARM 測試只查詢互動旗標。主執行緒和背景佇列均受設定控制。另驗證同版重裝、版本升級、拒絕自動改選、手動恢復及反向測試 |
| 系統框架 | 有效與錯誤的簽章要求字串、暫存 WebKit 網頁 DOM 和完成回呼 |
| Swift 記憶體 | 可選元組陣列的配置與釋放、具有關聯型別的泛型列舉、跨編譯單元的字串列舉及巢狀空值 |
| C++ | std::string、ostringstream、stringstream 寫入及讀回 |
| Swift | 原始 bundle 身分、網址解碼、UTC 時間、SwiftUI 版面尺寸、Binding 與顏色 |
| 自動化 | 複製完成判定、更名、重試、更新、忽略目錄外 DMG、服務啟用與停用。實機曾停用服務，已安裝的 Demo 仍能通過測試，之後已重新啟用 |

原本會在約 68 秒後發生的背景例外來自錯讀 Objective-C 可變參數。修正後獨立測試持續 175 秒，最後由監測器主動停止。相容層內沒有針對 Gemini 名稱或套件識別碼的分支。

## 由 Homebrew 安裝的相容性測試

在同一台 Intel Mac 上，使用 Homebrew 7.0.25 和 `~/.local/homebrew` 使用者目錄。沒有變更 Homebrew 原始碼或系統安全性設定。原版 Homebrew 在 Intel 上回報 SpeedCrunch 需要 ARM64，在放置 App 之前停止。因此，僅靠監察 Applications 資料夾不足以安裝這類套件。

| 檢查 | 結果 |
| --- | --- |
| 終端路徑 | 以乾淨環境啟動 zsh 登入工作階段，`brew` 指向 `~/.local/bin/brew`，原版命令位於 `~/.local/homebrew/bin/brew` |
| 首次安裝 | `brew install --cask speedcrunch` 下載 1.2.0。DMG 摘要符合清單，安裝至 `~/Applications/ArmBridge/SpeedCrunch.app` |
| 簽章與架構 | 原件為 arm64，套件 ID 為 `org.speedcrunch`，Team ID 為 `LL3YR2LX39`。相容版入口為 x86_64，兩份套件均通過嚴格簽章核對。圖示已複製 |
| 開啟與操作 | 使用 LaunchServices 開啟相容版，視窗顯示 SpeedCrunch。輸入 `23*17` 後按畫面的等號，介面和可存取性文字都顯示 `= 391` |
| 重複安裝 | 全新 zsh 環境執行 `brew install speedcrunch` 也會自動選擇 ARM 路徑，原有相容版目錄的檔案識別值不變 |
| 另一套 App | `brew install --cask google-gemini` 取得的 DMG 與先前使用者提供的版本逐位元組摘要相同。原有相容版目錄未被取代，主程式持續運行，`NoKeychainUI` 保留為 true |
| 其他種類 | `brew install --dry-run tree` 由 Homebrew 處理。另用模擬套件測試一般公式、Intel 和 Universal cask 原樣轉交及拒絕不符合條件的安裝包 |

共同的分流依據是 Homebrew 官方資料與實際套件檢查，沒有寫入已測程式的名稱或 ID 作為條件。這次實測不涵蓋任意終端安裝腳本、ARM 命令列執行檔、ZIP、PKG 或必須安裝系統服務的 App。這些套件的處理方式詳見 [使用說明](../README.md)。
