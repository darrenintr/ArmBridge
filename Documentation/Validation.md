# ArmBridge 本機驗證紀錄

測試於 2026 年 12 月 31 日在 Intel x86_64、macOS 26.7.4（25G429）進行。這個版本可重現一般 ARM 安裝和啟動流程。Gemini 的驗收範圍止於登入視窗。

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

第一次監測用程序路徑辨識生命週期。啟動入口執行 exec 時路徑短暫變化，導致一次誤報。隨後核對相同 PID 37510、實際執行路徑、WindowServer 的「登入 Gemini」視窗及輔助程序 PID 37586，持續追蹤同一次啟動。第 28 至 187 秒的 11 次取樣都確認登入視窗和輔助程式存在。第 192 秒由監測器主動終止，並結束測試輔助程式。詳見[本機測試輸出](TestResults.txt)。

## 尚未通過的驗收

- 裝置測試期間回報螢幕已鎖定。登入狀態停在 `waitingForKeychain`。獨立測試環境的兩次查詢回報 `-25300`，只表示查無相符項目，無法據此判斷使用者解鎖後的登入結果。
- 這部 Mac 既有的 GeminiCallbackForwarder.app 仍是 `googlegemini` 與 `comgooglegemini` 的預設處理程式。測試只查詢了處理程式，沒有發送登入回呼、切換預設值、讀取帳密或登入帳戶。
- 請在解鎖後開啟相容版 Gemini。確認畫面可由載入轉到登入、Google 登入能返回 App、可以收發訊息，最後結束並重開驗證登入狀態。如持續載入，請記下發生時間及畫面文字，毋須提供回呼 URL、驗證碼或帳戶資料。
- 本機簽署的 Intel 程序沒有 Google 的鑰匙圈群組權限。關於群組與簽署身分的關係，參見 [Apple 的 Keychain 說明](https://developer.apple.com/forums/thread/114456)。不會替第三方 App 偽造權限。
- 本機 Swift 執行環境仍缺少三個 Float16 相關匯入。Foundation.Data 及部分 SwiftUI 型別有未確認的表示方式。登入後對話、麥克風、圖像、更新、XPC、Finder 外掛、Widgets 和 GPU 加速均未獲完整驗證。

## 通用回歸測試

從乾淨的原始碼副本執行 `./build.sh` 和 `./test.sh` 全部通過。編譯仍有 HAO 的過時 API 與有號數比較警告。測試不用 Google 登入，也不會把 Gemini 打包進原始碼。

| 範圍 | 核對內容 |
| --- | --- |
| 架構 | ARM64、x86_64、Universal、FAT64，以及異常 Mach-O、錯誤平台、過高最低版本與不安全路徑 |
| 安裝 | 直接安裝、唯讀 DMG、跨來源重裝、同名保護、多 App 映像拒絕、重簽或改動原件後拒絕啟動 |
| Objective-C | 原 gui2 程式透過 AppKit、Foundation 測得 91 及正確 bundle ID。NSMutableString 可變參數格式修正前失敗，修正後字元、整數、浮點、物件與跨暫存器參數通過 |
| C++ | std::string、ostringstream、stringstream 寫入及讀回 |
| Swift | 原始 bundle 身分、網址解碼、UTC 時間、SwiftUI 版面尺寸、Binding 與顏色 |
| 自動化 | 複製完成判定、更名、重試、更新、忽略目錄外 DMG、服務啟用與停用。實機曾停用服務，已安裝的 Demo 仍能通過測試，之後已重新啟用 |

原本會在約 68 秒後發生的背景例外來自錯讀 Objective-C 可變參數。修正後獨立測試持續 175 秒，最後由監測器主動停止。相容層內沒有針對 Gemini 名稱或套件識別碼的分支。
