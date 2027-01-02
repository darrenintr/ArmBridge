# ArmBridge

在 Intel 版 macOS 26 上安裝及執行符合條件的 ARM64 Mac 應用程式及[本機 iOS 開發版 IPA](Documentation/IPA.md)。安裝後，直接在 Finder 雙擊應用程式。每份相容版都包含自己的 HAO 轉譯引擎，毋須開啟選單或選擇執行模式。

**目前是實驗版。** 在這部 Intel Mac 已驗證 Gemini 能恢復現有 Google 帳戶登入，並在臨時對話完成兩輪問答。尚未驗證登出後重新授權或其他帳戶的首次登入。[查看這次實測](Documentation/Validation.md)。

## 日常使用

1. 把一個含單一應用程式的 `.dmg`、`.zip`、已解壓的 `.app` 或自己建置的未簽署 `.ipa` 放進 `~/Applications/ArmBridge/Install`。保留原檔的話，可在 Finder 按住 Option 拖放複製。
2. 等候檔案複製、架構判斷及簽章檢查完成。這次 Gemini 約需 77 秒。安裝過程不會自動開啟應用程式。
3. 返回上一層 `~/Applications/ArmBridge`，雙擊同名的相容版。可把這一份拖到 Dock。安裝完成後可以移走 Install 內的來源檔。

背景服務亦會留意 `/Applications` 及 `~/Applications` 第一層新增或更新的 ARM App。它會保留原件並建立上述獨立相容版。原本的純 ARM App 仍受 macOS 架構限制，雙擊時請選 ArmBridge 目錄內的版本。

啟動服務時，已存在的項目只作比對基準。已有的安裝包可以移出再放回 Install，或用下方指令安裝。Downloads 不會自動處理。含 Intel 切片的通用程式及純 Intel 程式由系統直接執行。

## Finder、Dock 與安裝路徑

- 已執行 `./build.sh` 和 `./Tools/enable.sh` 後，可用 `./Tools/enable-ipa.sh` 把 ArmBridge 設為目前使用者的 IPA 預設程式。在 Finder 雙擊 `.ipa` 即可檢查、安裝並開啟。首次開啟下載檔會要求確認信任，失敗時顯示原因。[使用方式及限制](Documentation/IPA.md#在-finder-雙擊-ipa)
- 也可在 Finder 選一個受信任的 App、DMG、ZIP 或 IPA，右鍵選「服務」裡的「使用 ArmBridge 安裝並開啟」。已安裝雙擊入口時，IPA 會交給同一入口處理。
- 把純 ARM 的 `.app` 直接複製到 `~/Applications/ArmBridge` 時，監察服務會在複製完成、簽章檢查通過後把它換成同名相容版。等候安裝完成才雙擊。這條路徑會將原件保存在同一層的隱藏 `.armbridge-saved-*` 目錄，請保留它，以便還原。若已有同名原件備份，服務會保留現狀。
- 想保留來源路徑不變，請使用 `Install` 收件夾。外面的 `/Applications` 和 `~/Applications` 也只會建立額外一份相容版。
- Dock 請釘選 `~/Applications/ArmBridge` 裡的相容版。安裝、更新或啟動時，ArmBridge 會檢查對應的釘選。若指向內層 ARM 原件或書籤失效，會核對簽章、備份該項目，再於原位重建釘選。安裝時也會處理指向本次安裝來源且簽章吻合的釘選。備份位於 `~/Library/Application Support/ArmBridge/Dock Backups`。
- 啟用監察服務後，每 30 秒會檢查有沒有新釘選指向相容版目錄內的原件。一般 AppKit 程式在啟動和切回前景時也會套用相容版圖示。沒有獨立圖示檔時，會使用 macOS 提供給相容版的圖示。直接查看純 ARM 原件仍可能看到禁止符號。

以下指令假設已啟用下方的終端入口。原位切換只接受目前使用者擁有的 App 與私人目錄。還原前請先結束該 App。還原後保留另一份相容版，監察服務不會立即改回去。`fix-dock` 供手動檢查或修復舊釘選，平時毋須執行。

```sh
armbridge open "$HOME/Downloads/Example.zip"
armbridge open "$PWD/Example-iPad.ipa"
armbridge integrate "$HOME/Applications/Example.app"
armbridge restore "$HOME/Applications/Example.app"
armbridge fix-dock "$HOME/Applications/ArmBridge/Example.app" --dry-run
armbridge fix-dock "$HOME/Applications/ArmBridge/Example.app"
```

## 終端工具

```sh
armbridge-run --check-arm "$HOME/Tools/example"
armbridge-run "$HOME/Tools/example" --version
./Tools/enable-cli.sh "$HOME/Tools/example" example-arm
example-arm --version
./Tools/enable-cli.sh --disable example-arm
```

`armbridge-run` 接受路徑或 PATH 上的命令。原生 Intel、Universal 和有 shebang 的腳本沿用正常執行。獨立 ARM64 macOS 命令須具有效簽章，不能要求特權、沙盒、其他額外權限或 Hardened Runtime。程式或上層目錄帶下載隔離時會停止。註冊命令會在 `~/.local/bin` 建立入口，無需修改原件，每次都會重新驗證。普通 `./example`、第三方程式的任意子程序、套件管理員腳本與未註冊的 ARM 命令不會自動改道。

## 系統整合的界線

macOS 的 [Endpoint Security 執行授權事件](https://developer.apple.com/documentation/endpointsecurity/es_event_type_auth_exec)提供[允許或拒絕的回覆](https://developer.apple.com/documentation/endpointsecurity/es_auth_result_t)，沒有把這次執行改成另一個程式的回覆。ArmBridge 採用 [Finder Services](https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/SysServices/Articles/providing.html)、檔案監察、已簽署的相容入口和命令列分流。沒有安裝 Kext、關閉系統保護、改寫原版 App 或更換全機的 DMG、ZIP 預設處理程式。

一般 `--arm-app` 會在背景為符合條件的主程式產生持久化 AOT 快取。無可用快取時會繼續使用 JIT。要求程式庫驗證的 `--hosted-app` 只信任受保護的系統快取。Gemini 與 SpeedCrunch 在此機仍用 JIT。詳見 [AOT 限制和離線檢查](Documentation/HostedAOT.md)。


## 從終端用 Homebrew 安裝

本機已啟用這個選項。每次安裝一個 App，等終端印出路徑後，就能在 Finder 雙擊圖示或拖到 Dock。也可以用 `open` 打開包含所有相容版的資料夾。

```sh
brew install --cask speedcrunch
brew install --cask google-gemini
open "$HOME/Applications/ArmBridge"
```

Google 的 Gemini 套件名是 `google-gemini`。`gemini` 是另一個開發者的磁碟清理工具。沒有同名公式時也可以用 `brew install speedcrunch`。

**如何判斷誰負責安裝**

- ArmBridge 的 `brew` 入口只處理 Intel Mac 上的單一 `install` 或 `reinstall`，可帶 `--cask`。它先讀取 Homebrew 的套件資料。純命令列公式、Intel 或 Universal 軟件、已由 Homebrew 管理的套件、第三方 tap、多套件指令及其他選項交回 Homebrew。命令列工具通常沒有可雙擊的 App 圖示。
- 若 Homebrew 官方 cask 標明僅支援 ARM64，且提供單一頂層 App 的 HTTPS DMG 或 ZIP，入口會執行 `brew fetch --cask --arch=arm`。有固定 SHA-256 時再次比對下載副本。接著 ArmBridge 唯讀掛載映像或解壓到私有目錄、核對檔名和實際架構，並要求 macOS 驗證簽章和評估下載來源。沒有固定摘要的 `no_check` 套件仍須通過 macOS 評估。安裝不會自動啟動取得的程式。
- 由 ArmBridge 安裝的相容版在 `~/Applications/ArmBridge`，可用 `./Tools/status.sh` 檢查。因為是 Homebrew 下載、ArmBridge 安裝，這些 App 不會出現在 `brew list`，也不由 `brew upgrade` 更新。重新執行原安裝指令可核對或更新，移除時將該相容版放入垃圾桶即可。
- 目前這條下載路徑不處理 PKG、額外依賴、安裝腳本、附帶命令列工具或背景服務的套件。已解壓的單一 App 可以放進 Install。能通過架構檢查不保證所有功能可用。

### 在另一部 Intel Mac 啟用

先完成下方的建置及 `./Tools/enable.sh`。Homebrew 整合需要 Xcode 的 `/usr/bin/python3`，以及 `~/.local/homebrew/bin/brew`。以下是這次驗證的使用者目錄配置。若該目錄已經裝有 Homebrew，就跳過 clone 和 checkout。已有其他 Homebrew 安裝時，請先確認路徑，避免建立重複安裝。

```sh
git clone --filter=blob:none --no-checkout https://github.com/Homebrew/brew.git "$HOME/.local/homebrew"
git -C "$HOME/.local/homebrew" checkout 7.0.25
"$HOME/.local/homebrew/bin/brew" config
./Tools/enable-brew.sh
export PATH="$HOME/.local/bin:$HOME/.local/homebrew/bin:$HOME/.local/homebrew/sbin:$PATH"
command -v brew
brew --version
```

要讓新終端沿用設定，可將上面的 `export PATH` 一行放入 `~/.zprofile`。確認 `command -v brew` 指向 `~/.local/bin/brew`。程式不會覆寫其他工具建立的同名檔案。要單次直接使用原版 Homebrew，可執行 `~/.local/homebrew/bin/brew`。要關閉自動分流，執行 `./Tools/enable-brew.sh --disable`，原版 Homebrew 和已裝好的 App 仍會保留。這個開關與檔案監察服務獨立。

這是 Intel Mac 的實驗性配置。Homebrew 將 Intel macOS 列為 [Tier 3](https://docs.brew.sh/Support-Tiers#tier-3)，自訂路徑也可能無法使用部分預編譯套件。參見 [Homebrew 安裝說明](https://docs.brew.sh/Installation) 和 [brew fetch 說明](https://docs.brew.sh/Manpage#fetch-options-formulacask-)。

## 安裝範圍

| 輸入 | 處理方式 |
| --- | --- |
| macOS ARM64 或 ARM64e Mach-O | 檢查平台、最低系統、簽章和啟動要求，再嘗試轉譯 |
| 含單一頂層 App 的 ZIP | 上限 4 GiB、10 萬個項目。拒絕加密、有越界連結、名稱碰撞或特權檔案的封裝 |
| 含單一頂層 App 的 DMG | 在私有目錄唯讀掛載，完成後卸載，略過連結 |
| 同一開發者簽署的直接內附 Helpers App | 獨立驗證，為支援的 ARM 輔助程式建立相容入口 |
| 多個頂層 App、需輸入密碼或接受條款的 DMG | 請先在 Finder 處理，再把需要的 App 放入 Install |
| 本機未簽署或具有效臨時簽章的 iPhoneOS 開發版 IPA | 實驗性支援 ARM64、ARM64e 和兩者合併的主程式、內附的平面 framework 及 dylib。iPhone 和 iPad App 均以 Catalyst 的 iPad 介面開啟 |
| PKG、App Store 發行版、含描述檔的 IPA、加密執行檔、要求 App Sandbox 或無法保留的限制 | 不自動轉譯 |

**IPA 只供自己建置的受信任程式測試。** 相容版使用目前 Mac 使用者的權限，沒有 iOS App 沙盒。ArmBridge 保留來源 IPA 和原有的本機臨時簽章，只在私人暫存目錄簽署未簽署的開發副本。`armbridge inspect Example.ipa` 可列出裝置類型、簽署狀態和內附程式庫。詳見[建置方法、已驗證項目和限制](Documentation/IPA.md)。

相容版使用獨立的套件識別碼和本機簽章。Mac App 原版或 IPA 開發副本保存在相容版的 `Contents/Resources/ArmBridgeOriginal`。Mac App 保留發行者簽章。下載的 Mac App 須通過 macOS 評估。啟動前再次驗證內層程式和四個執行元件。發行者的帳戶權限、鑰匙圈群組以及系統授權不會轉授給轉譯器。只安裝信任的來源，請勿移除隔離屬性或關閉系統保護。

已實測 ARM64 用戶端呼叫原生沙盒 XPC 服務。本機 ad hoc 簽署且沒有額外權限的開發程式，可在獨立開發副本中建立對應的 ARM64 應用內 XPC 服務入口。原件及發行者簽章會保留。第三方 ARM XPC、外掛、獨立更新器、受限服務和依賴 ARM 專有框架的功能仍可能無法運作。已有的相容版包含安裝時的引擎。引擎更新後請重新安裝需要更新的應用程式。

## 建置、驗證及管理

在本目錄以 Intel macOS 26、Xcode 及對應 macOS SDK 執行。測試會建立本機 ARM 樣本與測試映像，使用獨立的暫存路徑，不會登入 Google。

```sh
./build.sh
./test.sh
./Tools/enable.sh --dry-run
./Tools/enable.sh
./Tools/commands.sh
./Tools/enable-service.sh
./Tools/status.sh
```

只檢視架構與明確安裝的指令如下。前者僅作初步辨識，安裝時另外核對簽章和引擎要求。

```sh
./build/bin/armbridge inspect "$HOME/Downloads/Gemini.dmg"
./build/bin/armbridge install "$HOME/Downloads/Gemini.dmg" --no-keychain-ui
./build/bin/armbridge install 'gui2/ARM64 Demo.app' --destination "$PWD/build/Local Apps"
'build/Local Apps/ARM64 Demo.app/Contents/MacOS/ArmBridgeHost' --probe
```

如背景安裝後沒有產生 App，可用上面的 `install` 指令重試，終端機會顯示拒絕原因。同名的其他 App 不會被取代。重新安裝已驗證且相同的版本會回報 `current`。

### 鑰匙圈互動

這部 Mac 的 Gemini 已啟用 `--no-keychain-ui`。這個選項隨每個相容版儲存，在啟動 ARM 程式碼前，要求 macOS 在這個程序內停止顯示傳統鑰匙圈互動視窗。相容版內由 ArmBridge 建立的直接輔助程式也會套用。安裝或啟動時如果不能確認設定生效，便會停止。它不會替程式授權，也不會變更鑰匙圈項目或系統設定。需要互動才能取得的資料可能無法使用。Google 自己的帳戶登入及系統其他授權視窗仍可出現。

同一來源的更新會保留此選擇。新安裝的其他 App 預設維持正常互動。如果要恢復指定 App 的預設行為，可在手動安裝時改用 `--default-keychain-ui`。自動安裝服務不能改變選擇。這項設定不適用於 App 自行啟動的外部程序和 XPC 服務。詳見 [Apple 的 macOS 鑰匙圈說明](https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains)。

### 分享視窗與 macOS 授權

macOS 會按程式的簽署身分核對隱私授權。ArmBridge 相容版與內層的 ARM 原版可以有相同的名稱和圖示，但各有自己的身分。安裝器目前以臨時簽章封裝，更新後即使路徑相同，舊授權仍可能失效。[Apple 對臨時簽章的說明](https://developer.apple.com/forums/thread/739988)解釋了這項限制。

1. 只為你信任且需要分享視窗的程式啟用權限。結束程式，在「系統設定 → 隱私權與安全性」檢查「螢幕與系統音訊錄製」。若該功能另有要求，再檢查「輔助使用」。[Google 的視窗分享說明](https://support.google.com/gemini/thread/425384124/introducing-gemini-for-mac-a-native-ai-experience-for-your-desktop?hl=en-gb)列出 Gemini 需要這兩項權限。
2. 如果權限已經有效，保留原有設定。若選錯同名原版或舊相容版項目失效，按「＋」，再按 ⇧⌘G 輸入安裝路徑，例如 `~/Applications/ArmBridge/Gemini.app`。選外層相容版。不要從程式的權限提示框拖入圖示，這可能會傳出內層原版的暫存副本。若無法重新加入，只移除該程式已失效的項目再試。
3. 從 Finder 開啟同一份相容版。依 [Google 的 Mac 版說明](https://support.google.com/gemini/answer/17011627?hl=en-45)，在 Gemini 按「＋」選「分享視窗」。建議先選空白測試視窗，檢查預覽再決定是否送出。

可執行 `./Tools/accessibility.sh --reveal "$HOME/Applications/ArmBridge/Gemini.app"` 在 Finder 顯示經核對的外層程式並開啟「輔助使用」。其他相容版請換用其實際安裝路徑。省略 `--reveal` 只列印路徑和內外識別碼，這個工具不讀取或變更授權。

轉譯器不會代替使用者核准隱私權限。`--no-keychain-ui` 只影響鑰匙圈互動。[Apple 螢幕錄製設定](https://support.apple.com/guide/mac-help/control-access-screen-system-audio-recording-mchld6aa7d23/mac)列出系統提供的控制項。

### 停用與移除

執行 `./Tools/disable.sh` 會卸載個人 LaunchAgent 並移除對應 plist。已安裝的程式、Install 內的原件和工具會保留。可用 `./Tools/enable.sh` 恢復。兩者都毋須重新啟動。

可用 `./Tools/enable-ipa.sh --restore-default` 將 IPA 交回系統的 iOS App 安裝程式，再移走 `~/Applications/ArmBridge.app`。可用 `./Tools/enable-service.sh --disable` 移除 Finder 服務，並用 `./Tools/commands.sh --disable` 移除終端入口。先解除已登記的 CLI 別名，並按需要還原原位安裝的 App。

如需完整移除，先停用檔案監察和已啟用的 Homebrew 分流，然後在 Finder 檢查並移走要保留的原檔，再刪除不需要的相容版及 `~/Library/Application Support/ArmBridge`。本專案不會自動刪除應用程式個人資料。

## 原始碼

- `gui2/` 是從原工作區搬來的完整示範目錄。`Tests/` 另含 Objective-C、Swift、C++ 測試與安裝驗證。
- `Sources/` 包含 Mach-O 分析、磁碟映像、安裝交易、Finder 入口及 FSEvents 背景服務。
- `Runtime/` 來自舊專案的 HAO 原始碼，保留 [MIT 授權](Runtime/LICENSE) 及 [第三方說明](Runtime/NOTICE.md)。本版新增大型 Swift 中繼資料、libc++ 字串與串流、Objective-C 可變參數及內附輔助程式的相容處理。
- `Tools/` 管理使用者層級的 `dev.local.ArmBridge.watch`。本機 Git 專案不包含 Gemini 或其安裝包。
