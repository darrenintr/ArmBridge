# 開源 iOS App 實測

本輪使用 Intel Mac、macOS 26.7.4、Xcode 26.5 及 iPhoneOS 26.5 SDK。五個專案都以原始碼建置 Release 真機版，保留專案的裝置設定，沒有修改 App 原始碼或專案檔。表格連結固定至測試的 Git 版本。

| 上游專案 | 版本 | 裝置 | 在 ArmBridge 內操作及觀察的結果 |
| --- | --- | --- | --- |
| [SwiftUI Calculator](https://github.com/c12n/swiftui-calculator/tree/eb6097733c9d5191437508ce61f7f1af408e4cab) | 1.1.1 (3) | iPhone、iPad | 依序按 7、加、8、等號，答案和歷史紀錄均顯示 15 |
| [FocusFlow](https://github.com/jmarchena/FocusFlow/tree/5233d0bb31aaa406dd02f5d9cda7b0bb08490a3b) | 1.0 (1) | iPhone、iPad | 開始後從 25 分鐘倒數，暫停後能開啟統計頁。SwiftData 建立本機資料庫 |
| [OpenNotes](https://github.com/edouaz/OpenNotes/tree/771e577504e4adb77b9748ab3a885e0f40549b01) | 0.1.0 (36) | iPhone、iPad | 建立筆記本並新增頁面。第二次啟動恢復第二頁，再新增第三頁，結束後重開仍在第三頁 |
| [Pomodoro Timer](https://github.com/AngelF4/Pomodoro-Timer/tree/78578d4a72d8c0f4c9c05dea62c6a93e16e2010a) | 1.0 (1) | iPhone | 按下開始後從 25 分鐘倒數。重設、再次開始及再次重設均成功 |
| [Stopwatch](https://github.com/leonardobilia/Stopwatch/tree/5328e999be14398a3d2549b6612ff57aedd1a1f6) | 1.0 (1) | iPhone、iPad | 選用 UIKit - DiffableDatasource 方案。開始、記圈兩次再停止，列表可見兩筆圈速。測試時放大了初始視窗 |

測試程式透過 LaunchServices 開啟各份已安裝的 App，用 macOS 輔助使用介面確認視窗、按鍵和狀態變化。每個測試程序使用獨立暫存的 HOME 和 CFFIXED_USER_HOME，避免不同 App 寫入同一個預設資料庫。這是測試環境的設定，相容層沒有提供 iOS 系統沙盒。未驗證裝置硬件、雲端同步、背景更新、所有畫面或長時間穩定性。

## ActivityKit 的實際差異

原版 Pomodoro Timer 的開始按鈕會先呼叫 `Activity.request`。使用 Catalyst 系統實作時，記錄顯示 [unsupportedTarget](https://developer.apple.com/documentation/activitykit/activityauthorizationerror/unsupportedtarget)，計時器保持停止。單獨傳遞 `NSSupportsLiveActivities` 仍有相同結果。加入程序內的活動支援後，同一份 IPA 可以繼續倒數。

[LocalActivities.swift](../Sources/LocalActivities.swift) 提供本機活動的建立、列舉、內容查詢、過期狀態、更新及結束。它支援舊式 contentState 和較新的 ActivityContent，使用 Swift 的型別區分不同活動，不依賴 App 的名稱或套件識別碼。未宣告支援時拒絕建立，要求遠端推送時回報不支援。資料僅存在 App 程序記憶體，不會註冊或操作系統即時動態、授予權限、執行 Widget 或在鎖定畫面和動態島顯示內容。可透過 `activityUpdates` 訂閱同一類型的新活動，並透過 `activityStateUpdates`、`contentUpdates` 和 `contentStateUpdates` 取得後續變更。支援定時過期和結束通知。目前沒有提供推送權杖或系統權限變更通知。

獨立的 [IPAActivities.swift](../Tests/IPAActivities.swift) 使用 iPhoneOS SDK 編譯，分別測試有及沒有宣告的兩個 IPA。它會檢查兩種類型的同時操作、狀態讀寫、過期、結束後忽略更新及拒絕推送。執行 `/usr/bin/python3 -I Tests/IPA.py` 即可重測，毋須下載表中的第三方 App。

## 重建方法

取得表格中指定的版本後，選擇包含 Xcode 專案檔的目錄。下列指令以 Calculator 為例。其餘專案的 scheme 與專案檔主名相同，分別是 FocusFlow、OpenNotes、PomodoroTimer 及 Stopwatch。Stopwatch 使用上游的 `UIKit - DiffableDatasource` 子目錄。

```sh
set -eu
name=Calculator
work=$(mktemp -d "$PWD/ipa-build.XXXXXXXX")
xcodebuild -project "$name.xcodeproj" -scheme "$name" \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath "$work/dd" -jobs 4 CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO COMPILER_INDEX_STORE_ENABLE=NO build
mkdir -p "$work/pkg/Payload"
cp -R "$work/dd/Build/Products/Release-iphoneos/$name.app" "$work/pkg/Payload/"
(cd "$work/pkg" && /usr/bin/zip -qry "$work/$name.ipa" Payload)
echo "$work/$name.ipa"
```

用 ArmBridge 的 [IPA 指令](IPA.md) 檢查及安裝產物。上游附帶的擴充功能留在來源 IPA，安裝器只安裝主程式及其支援的程式庫。建置時沒有刪改上游目標或插入自訂程式碼。
