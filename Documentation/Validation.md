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

共同的分流依據是 Homebrew 官方資料與實際套件檢查，沒有寫入已測程式的名稱或 ID 作為條件。這次 Homebrew 實機下載採用 DMG。ZIP 分流及獨立 ARM 命令另用測試檔案驗證。任意終端安裝腳本、PKG 或必須安裝系統服務的 App 仍不在驗收範圍內。這些套件的處理方式詳見 [使用說明](../README.md)。

## 2026-12-31 第二輪整合

這次在 Intel macOS 26.7.4 本機驗證。所有自動安裝都保留來源，只有明確選取「安裝並開啟」才接著啟動。

| 項目 | 觀察結果 |
| --- | --- |
| 同一路徑安裝 | 監察器在受管理目錄內換成 Intel 入口，原始 ARM App 內容相同。還原後 inode 與原本一致，重新掃描不會重新接管 |
| Finder Services | 用私有貼上板呼叫系統服務，安裝並由 LaunchServices 開啟新建的 ARM64 背景測試 App，讀到它輸出的完成標記 |
| Dock | 固定項目的 URL 和書籤原指向內層 ARM App。修正後，兩者都解析到外層相容版，保留原本位置。重新載入 Dock 並啟動 Gemini，實際 Dock 畫面只有一個彩色圖示和執行指示點。直接查詢 ARM 原件或系統回報的原件圖示仍可能看到禁止標記 |
| CLI | ARM64、Intel、Universal、腳本、PATH、引數、環境、輸入輸出、結束狀態和命令註冊均有測試。拒絕已變更、未簽章、受隔離、特權或受限的 ARM 命令 |
| ZIP、Homebrew | 21 項套件分流測試。另有實際 ZIP 安裝、執行和比對，以及多 App、路徑越界、連結、同名及下載檢查 |
| AOT | 首次執行後建立快取，第二次由引擎確認命中。損壞快取會回退並修復，內容改變但 UUID 不變時重建。另測試目錄權限、儲存及單檔上限。Gemini 不適用這條自動快取路徑 |
| XPC | 原生對照、ARM 用戶端加原生沙盒服務、ARM 用戶端加本機開發用 ARM 服務，三組均在不同 PID 回傳 361。原生沙盒服務檢查了容器內的 home 路徑。未能維持沙盒的 ARM 服務不建立入口，要求 App Sandbox 的主程式會被拒絕 |
| SwiftUI | NSHostingView 佈局由 8×4 改為 10×4。ImageRenderer 的 32 個 RGBA 像素與原生參考相符 |
| Metal | 原生 x86_64 的預設裝置及列舉均沒有結果。使用獨立 RedNavi 離屏測試後端，原生和 ARM64 兩次 GPU 提交均得到 32 筆運算結果，總和 13936，16 個繪圖像素及 48 個清除像素，完成回呼各一次。僅限 RX 7600 的指定測試後端，沒有證明一般程式的 GPU 加速或螢幕幀率 |

Gemini 附帶的 backup_manager.xpc 要求 Endpoint Security 權限，沒有建立轉譯入口。這次新版只重驗啟動、視窗、圖示和本機設定，未重新傳送對話或登出帳戶。

## 跨應用程式性能測量

所有改動都在共用的引擎和安裝程式。以下是測試程式的局部耗時，不能換算為整個 App 的加速幅度。

| 工作量 | 改動前 | 改動後 | 方法 |
| --- | ---: | ---: | --- |
| 10 萬輪記憶體與字串操作 | 56.54 ms | 38.98 ms | 實際 C 函式位址與已知簽名都符合時，改用整數與指標呼叫路徑。新舊交錯各 5 次取中位數 |
| SwiftUI 八行內容更新 | 220 µs | 215 µs | 每次檢查佈局。排除前 20 次，每組 2,800 次，新舊各 5 組的 p50 中位數。靜態同步 getter 不再掃描無關的回呼參數 |
| 同一頁密集 Swift 閉包 JIT | 424.0 ms | 325.8 ms | 16,000 個，10 對。寫入視窗次數由 33,277 降至 18,307 |
| 分散閉包 JIT 對照 | 25.53 ms | 25.48 ms | 每區塊一個，15 對，差異很小 |
| 密集閉包延遲載入 AOT | 66.11 ms | 11.50 ms | 8 對。兩版都修正 9,344 個項目，17,027 個 AOT 區塊且沒有 JIT 區塊。一般 SwiftUI 測試沒有命中這個批次處理條件 |

在小型主程式上，完整簽章驗證和系統來源評估並行可節省部分等候時間。在大型程式上反而較慢，因此只有不超過 16 MiB 的主程式才採用並行，兩項檢查仍須通過。Gemini 兩次獨立觀察由開啟要求到第一個可見視窗分別約 39.4 秒和 21.6 秒。舊版在取樣、系統負載與快取狀態不同的條件下執行，不能把差異歸因於新引擎。這一輪只量到啟動時間。

### 介面排版與回呼

共用引擎縮小了部分 Objective-C 和 Swift 系統函式的回呼參數掃描範圍。函式來源、位址或名稱不符時仍使用原有檢查。一般回呼入口由 32 縮至 16 位元組，同一段 8 MiB 可執行記憶體可容納 524,288 個入口，另多預留 2 MiB 可寫資料。

| 工作量 | 改動前 | 改動後 |
| --- | ---: | ---: |
| 登記和反查 45 萬個一般回呼，交錯各三輪的中位數 | 1,988.63 ms | 134.12 ms |
| Gemini 視窗重新排版，中位數 | 88.3 ms | 55.8 ms |
| 同一批排版，第 95 百分位 | 112.6 ms | 63.0 ms |

視窗測量用兩個加上計時程式的本機版本，各跑一輪。每次微調實際視窗內容寬度再還原，兩步均同步排版。各完成 64 組，排除頭 8 組後每版各有 112 筆。兩輪背景負載不同。新版每筆排版仍超過 16.7 ms，未量度從輸入到畫面顯示的延遲或實際幀率。

另用獨立測試程式驗證列表更新和文字編輯，各 400 次。兩項的原生和轉譯結果校驗值一致，這次轉譯耗時中位數分別為 3.05 ms 和 0.30 ms。下方指令可重跑這兩個工作量和回呼測試。Gemini 視窗的臨時計時程式沒有打包到發行版本。

### 重現方式

先建置新舊版本，各保留完整的 bin 目錄。以下從專案根目錄執行。Metal 測試另需對應的工具鏈和裝置，並獨立於預設測試套件。

```sh
./build.sh
./test.sh
./Tests/InteractionPerf.sh
./Tests/ThunkPerf.sh /path/to/previous/bin/libhao.dylib "$PWD/build/bin/libhao.dylib"
COUNT=2800 ./Tests/UIBenchmark.sh /path/to/previous/bin/hao build/bin/hao
./Tests/MemoryPerf.sh /path/to/previous/bin/hao build/bin/hao
python3 Tests/ClosurePerf.py /path/to/previous/bin/hao build/bin/hao --pairs 10
python3 Tests/ClosurePerf.py /path/to/previous/bin/hao build/bin/hao --pairs 8 --aot
clang -O2 -fobjc-arc -ISources -framework Foundation -framework Security Tests/Admission.m -o build/admission
build/admission "$HOME/Applications/ArmBridge/SpeedCrunch.app"
./Tests/Metal.sh
```

選用已驗證的本機 RedNavi 離屏後端時，測試宿主會先初始化原生裝置和依賴。ARM64 測試程式另行配置緩衝、編碼命令、提交並讀回結果，不會修改系統驅動程式。

```sh
bundle=/path/to/Offscreen/RedNaviMTLDriver.bundle
vk="$bundle/Contents/Resources/vk"
RN_METAL_COMPUTE=1 REDNAVI_OFFSCREEN_BUNDLE="$bundle" RN_VK_DIR="$vk" RN_AIR_TRANSLATOR_DIR="$vk" ./Tests/Metal.sh
```

## Dock 圖示回歸測試

舊版只在啟動後嘗試設定一次圖示。效能測試版曾漏載這段程式，退出後也觀察到 Dock 沿用舊釘選的禁止標記。這次同時測試執行中的圖示與結束後的釘選。

- `Tests/Dock.m` 使用隔離的偏好設定，涵蓋錯指內層原件、來源遷移、失效書籤、同名其他 App 及有效但互相衝突的書籤。連續兩次檢查只寫入一次，留下一份備份，其他釘選不變。
- `Tests/DockIcon.sh` 安裝兩個識別碼不同的 ARM64 App，延遲建立 AppKit 並切換為一般視窗程式。兩者都通過圖像比對，分別使用獨立圖示檔及系統提供的相容版圖示。測試期間沒有切到前景。
- 實機更新 Gemini 後，安裝器自動重建失效書籤，解析到外層相容版。29 個釘選的排列維持不變。實際畫面已核對 Gemini 結束後、執行中及經 Homebrew 安裝的 SpeedCrunch 執行中，均未見禁止標記。排查舊快取時曾兩次重新載入使用者的 Dock。安裝器及監察服務不會自動重啟 Dock。
