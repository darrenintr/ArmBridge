# ArmBridge

在 Intel 版 macOS 26 上安裝及執行符合條件的 ARM64 Mac 應用程式。安裝後，直接在 Finder 雙擊應用程式。每份相容版都包含自己的 HAO 轉譯引擎，毋須開啟選單或選擇執行模式。

**目前是實驗版。** 在這部 Intel Mac 已驗證 Gemini 能恢復現有 Google 帳戶登入，並在臨時對話完成兩輪問答。尚未驗證登出後重新授權或其他帳戶的首次登入。[查看這次實測](Documentation/Validation.md)。

## 日常使用

1. 把一個含單一應用程式的 `.dmg` 或已解壓的 `.app` 放進 `~/Applications/ArmBridge/Install`。保留原檔的話，可在 Finder 按住 Option 拖放複製。
2. 等候檔案複製、架構判斷及簽章檢查完成。這次 Gemini 約需 77 秒。安裝過程不會自動開啟應用程式。
3. 返回上一層 `~/Applications/ArmBridge`，雙擊同名的相容版。可把這一份拖到 Dock。安裝完成後可以移走 Install 內的來源檔。

背景服務亦會留意 `/Applications` 及 `~/Applications` 第一層新增或更新的 ARM App。它會保留原件並建立上述獨立相容版。原本的純 ARM App 仍受 macOS 架構限制，雙擊時請選 ArmBridge 目錄內的版本。

啟動服務時，已存在的項目只作比對基準。已有的安裝包可以移出再放回 Install，或用下方指令安裝。Downloads 不會自動處理。含 Intel 切片的通用程式及純 Intel 程式由系統直接執行。

## 安裝範圍

| 輸入 | 處理方式 |
| --- | --- |
| macOS ARM64 或 ARM64e Mach-O | 檢查平台、最低系統、簽章和啟動要求，再嘗試轉譯 |
| 含單一頂層 App 的 DMG | 在私有目錄唯讀掛載，完成後卸載，略過連結 |
| 同一開發者簽署的直接內附 Helpers App | 獨立驗證，為支援的 ARM 輔助程式建立相容入口 |
| 多個頂層 App、需輸入密碼或接受條款的 DMG | 請先在 Finder 處理，再把需要的 App 放入 Install |
| PKG、iOS IPA、加密執行檔、要求 App Sandbox 或無法保留的限制 | 不自動轉譯 |

相容版使用獨立的套件識別碼和本機簽章。原版保存在相容版的 `Contents/Resources/ArmBridgeOriginal`，保留發行者簽章。下載的 App 須通過 macOS 評估。啟動前再次驗證原件和四個執行元件。發行者的帳戶權限、鑰匙圈群組以及系統授權不會轉授給轉譯器。只安裝信任的來源，請勿移除隔離屬性或關閉系統保護。

此版本沒有安裝核心擴充、修改 LaunchServices 預設處理程式，或攔截其他 App 的啟動。App 內的 XPC、外掛、獨立更新器、受限服務和依賴 ARM 專有框架的功能仍可能無法運作。已有的相容版包含安裝時的引擎。引擎更新後請重新安裝需要更新的應用程式。

## 建置、驗證及管理

在本目錄以 Intel macOS 26、Xcode 及對應 macOS SDK 執行。測試會建立本機 ARM 樣本與測試映像，使用獨立的暫存路徑，不會登入 Google。

```sh
./build.sh
./test.sh
./Tools/enable.sh --dry-run
./Tools/enable.sh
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

### 停用與移除

執行 `./Tools/disable.sh` 會卸載個人 LaunchAgent 並移除對應 plist。已安裝的程式、Install 內的原件和工具會保留。可用 `./Tools/enable.sh` 恢復。兩者都毋須重新啟動。

如需完整移除，先停用，然後在 Finder 檢查並移走要保留的原檔，再刪除不需要的相容版及 `~/Library/Application Support/ArmBridge`。本專案不會自動刪除應用程式個人資料。

## 原始碼

- `gui2/` 是從原工作區搬來的完整示範目錄。`Tests/` 另含 Objective-C、Swift、C++ 測試與安裝驗證。
- `Sources/` 包含 Mach-O 分析、磁碟映像、安裝交易、Finder 入口及 FSEvents 背景服務。
- `Runtime/` 來自舊專案的 HAO 原始碼，保留 [MIT 授權](Runtime/LICENSE) 及 [第三方說明](Runtime/NOTICE.md)。本版新增大型 Swift 中繼資料、libc++ 字串與串流、Objective-C 可變參數及內附輔助程式的相容處理。
- `Tools/` 管理使用者層級的 `dev.local.ArmBridge.watch`。本機 Git 專案不包含 Gemini 或其安裝包。
