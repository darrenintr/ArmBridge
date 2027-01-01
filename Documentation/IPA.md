# 在 Intel Mac 執行本機 iOS 開發版 IPA

這條實驗路徑適用於 Intel macOS 26 及 Xcode 26。請只測試自己建置、可以信任的程式。相容版以目前 Mac 使用者的權限執行，沒有 iOS 的 App 沙盒或獨立資料容器。請勿用來測試來源不明的程式。

## 安裝與開啟

在 ArmBridge 專案根目錄執行下列指令。使用剛建置的工具不需要更新背景服務。

```sh
./build.sh
./build/bin/armbridge inspect "$PWD/Example.ipa"
./build/bin/armbridge install "$PWD/Example.ipa" --destination "$PWD/build/iPad Apps"
./build/bin/armbridge open "$PWD/Example.ipa" --destination "$PWD/build/iPad Apps"
```

- `inspect` 顯示 `hao-ios` 表示主程式格式符合條件。安裝時還會檢查簽章及引擎要求。
- `install` 不會啟動程式。`open` 會先安裝或核對版本，再經 LaunchServices 開啟。之後可在 Finder 雙擊產生的 App。直接執行內層檔案無法建立 UIKit 場景。
- 未指定目的地時使用 `~/Applications/ArmBridge`。已安裝舊版監察服務或 Finder 服務的電腦，需要更新相應工具才可用收件夾或右鍵服務處理 IPA。背景監察只處理 Install 內的 IPA，不會自動執行或替換內容已變更的本機開發版。

## 封裝條件

用 Xcode 為 generic iOS Device 建置，設定 `CODE_SIGNING_ALLOWED=NO`。要測試 iPad，可設定 `TARGETED_DEVICE_FAMILY=2`。將建置出的 `.app` 放入空的 `Payload` 目錄，於上一層執行 `/usr/bin/zip -qry Example.ipa Payload`。

- 只接受本人擁有、其他用戶不可寫入、沒有下載隔離的普通檔案。來源 IPA 保持原樣。
- 封包內需有單一 `Payload/Example.app`，包含 `Info.plist` 和未簽署、未加密的單一 ARM64 iPhoneOS 真機主程式。拒絕模擬器、Mac Catalyst 及 macOS 程式冒充 IPA。
- 保留 ZIP 對容量、項目數、路徑和重名的限制。IPA 另外拒絕符號連結、發行簽章、描述檔、Frameworks、App Clips 和 Watch 套件。主程式的 `PlugIns` 目錄會略過，Widget 等擴充功能不會安裝。
- 不支援直接透過 App Store 下載、安裝或更新。沒有轉授發行者權限、鑰匙圈群組、App Groups、iCloud 或商店授權。

## 執行原理

安裝器在私人暫存目錄整理開發副本的資源和目錄，保留主程式的 iPhoneOS 平台標記，以本機臨時簽章封裝，再使用與 Mac App 共用的檢查及原子替換流程。外層 App 有獨立識別碼。UIKit 使用外層的資源和場景設定，內層的已簽署副本保存在 `Contents/Resources/ArmBridgeOriginal`。

系統直接啟動 Intel Mac Catalyst 入口。入口核對外層、內層和 HAO 元件，再在同一個程序執行 ARM64 程式。另行 exec 會失去 UIKit 建立場景需要的啟動環境。HAO 只把系統共享快取中存在的 iOSSupport 路徑納入系統框架查找。Intel 版 HAO 函式庫是 macOS 目標，連結 Catalyst 入口時會出現平台警告。這組合已在 macOS 26.7.4 實測。

相容層沒有按 App 名稱或識別碼選擇行為。Catalyst 缺少 MarketplaceKit，入口只提供本機開發版使用的 `AppDistributor.current` 查詢，回傳 `.other`。此實作不處理購買或交易。需要其他未提供 API 的 App 仍可能在載入或使用功能時失敗。

## 實測範圍

`/usr/bin/python3 -I Tests/IPA.py` 使用 iPhoneOS SDK 編譯獨立 UIKit 測試程式，檢查封包拒絕條件、簽署、重裝、更新及資源變更。它會在已登入的圖形桌面短暫開啟測試視窗，確認 iPad 介面、UIWindowScene、資源讀取及主執行緒回呼，完成後自行結束。

Paladala 0.5.52（352）的 Release iPad 真機版可由 IPA 安裝並顯示引導頁、首頁側欄、三欄推薦、縮圖和「我的」。未修改的 App 從「我的」開啟登入頁時，SwiftUI 取不到 AuthStore 而崩潰。另以獨立測試副本在 LoginSheet 明確傳入 AuthStore 和 repository，並只在 QR 圖片產生時選用 Core Image 軟件渲染。該副本可打開及關閉登入頁並返回首頁。兩項調整都在測試 App 原始碼，安裝器不會修改任意 IPA 來套用它們。未驗證實際帳戶登入、完整影音播放、背景服務及其他機型。
