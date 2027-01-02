# 在 Intel Mac 執行本機 iOS 開發版 IPA

這條實驗路徑適用於 Intel macOS 26 及 Xcode 26。請只測試自己建置、可以信任的程式。相容版以目前 Mac 使用者的權限執行，沒有 iOS 的 App 沙盒或獨立資料容器。請勿用來測試來源不明的程式。

## 在 Finder 雙擊 IPA

在專案根目錄執行以下指令。macOS 詢問時選「使用 ArmBridge」。這只會更改目前使用者的 `com.apple.itunes.ipa` 關聯。

```sh
./build.sh
./Tools/enable.sh
./Tools/enable-ipa.sh
./Tools/enable-ipa.sh --status
```

雙擊任何名稱的 `.ipa` 或將檔案拖到 `~/Applications/ArmBridge.app`。每份檔案會分開檢查。已通過檢查的相容版裝在 `~/Applications/ArmBridge/`，再次開啟相同版本會重用現有安裝。選檔、解壓、驗證、安裝或啟動失敗時會顯示錯誤。若程式已退出或 30 秒內仍看不到一般視窗，也會提示。

開啟帶有下載隔離標記或位於 `~/Downloads` 的 IPA 時，ArmBridge 先檢查私人暫存副本。通過初步檢查後，首次會列出檔名、套件識別碼及 SHA-256。只在信任來源時選「信任並開啟」。安裝成功後按檔案內容記住選擇，改名不影響，更新內容須重新確認。原檔與下載隔離標記保持不變。可在結束入口程式後用 `defaults delete dev.local.ArmBridge.IPAOpener` 清除本機信任記錄及選檔偏好。

執行 `./Tools/enable-ipa.sh --restore-default` 可將預設程式改回系統的 iOS App 安裝程式。命令列與背景監察仍拒絕帶有下載隔離的 IPA。

## 命令列安裝與開啟

在 ArmBridge 專案根目錄執行下列指令。使用剛建置的工具不需要更新背景服務。

```sh
./build.sh
./build/bin/armbridge inspect "$PWD/Example.ipa"
./build/bin/armbridge install "$PWD/Example.ipa" --destination "$PWD/build/iPad Apps"
./build/bin/armbridge open "$PWD/Example.ipa" --destination "$PWD/build/iPad Apps"
```

- `inspect` 顯示 `hao-ios` 表示封裝、主程式和列出的內附程式庫已通過初步檢查。安裝時還會檢查簽章及引擎要求。只有實際啟動才會載入相依項目及建立視窗。
- `install` 不會啟動程式。`open` 會先安裝或核對版本，再經 LaunchServices 開啟。之後可在 Finder 雙擊產生的 App。直接執行內層檔案無法建立 UIKit 場景。
- 未指定目的地時使用 `~/Applications/ArmBridge`。已安裝舊版監察服務或 Finder 服務的電腦，需要更新相應工具才可用收件夾或右鍵服務處理 IPA。背景監察只處理 Install 內的 IPA，不會自動執行或替換內容已變更的本機開發版。

## 封裝條件

用 Xcode 為 generic iOS Device 建置，設定 `CODE_SIGNING_ALLOWED=NO`。要測試 iPad，可設定 `TARGETED_DEVICE_FAMILY=2`。將建置出的 `.app` 放入空的 `Payload` 目錄，於上一層執行 `/usr/bin/zip -qry Example.ipa Payload`。

- 只接受本人擁有、其他用戶不可寫入的普通檔案。來源 IPA 保持原樣。帶有下載隔離的檔案請用 Finder 雙擊。
- 封包內需有單一 `Payload/Example.app`，包含 `Info.plist` 和未加密的 iPhoneOS 真機主程式。可用 ARM64、ARM64e，或同時包含兩者。每個切片都會檢查平台和加密狀態。模擬器、Mac Catalyst、macOS 及 32 位元切片不適用。
- 可使用未簽署的開發包，或已在本機臨時簽署（ad hoc，無發行團隊、描述檔和額外權限）的完整開發包。後者需有有效的套件資源簽章。單獨簽署主程式不足以驗證整個套件。
- 可載入 `Frameworks/Name.framework/Name`、`Frameworks/*.dylib` 和與主程式並排的 dylib。Framework 的 `Info.plist` 需以 `CFBundleExecutable` 指向同名程式庫。`CFBundlePackageType` 和 `CFBundleSupportedPlatforms` 可省略，若提供則須分別是 `FMWK` 和僅包含 `iPhoneOS` 的陣列。ArmBridge 仍會檢查實際的真機動態程式庫。暫不接受框架內再套 Frameworks、符號連結或超過 512 個程式庫。
- `SwiftSupport`、`Symbols`、`META-INF` 等匯出資料，以及 `Payload` 下與主程式並列、無執行權限的普通空白標記檔，不會裝進 App。壓縮檔仍須只有一個主程式。
- 未簽署的開發包會略過 PlugIns、Extensions、Watch 和 AppClips。完整簽署的開發包會保留這些目錄在原始套件內，並驗證整個套件的簽章。ArmBridge 只啟動主程式，不會把擴充套件註冊到 macOS。目前不支援執行 Widget、Watch App、App Clip 或使用按需下載資源。
- 不支援直接透過 App Store 下載、安裝或更新。沒有轉授發行者權限、鑰匙圈群組、App Groups、iCloud 或商店授權。

## 判讀檢查結果

| 欄位 | 含義 |
| --- | --- |
| `deviceFamilies` | 原包宣告的裝置，1 代表 iPhone，2 代表 iPad。空陣列表示沒有宣告 |
| `hostInterface` | Catalyst 使用 iPad 場景。只宣告 iPhone 的 App 會優先採用其手機版故事板及方向設定，畫面尺寸與手機可能不同 |
| `sourceSigning` | `unsigned` 表示主程式未簽署，`ad-hoc` 表示已有本機臨時簽章 |
| `embeddedLibraries` | 已檢查的隨附程式庫相對路徑。執行時仍需要相應的系統框架及 API |

## 執行原理

安裝器保留 iOS 原有的平面目錄，讓 `@executable_path`、`@loader_path` 和 `@rpath` 沿用原本的相對路徑。未簽署的開發副本會先簽署內附程式庫，再簽署主程式套件。已有臨時簽章的套件會驗證後原樣複製。內層套件保存在 `Contents/Resources/ArmBridgeOriginal`。外層使用獨立的識別碼，僅複製主程式所需的資源和指定的介面設定。內附程式庫由 HAO 載入，不會裝進 Intel 主程式的 Frameworks 目錄。

系統直接啟動 Intel Mac Catalyst 入口。入口核對外層、內層和 HAO 元件，再在同一個程序執行 ARM64 程式。另行 exec 會失去 UIKit 建立場景需要的啟動環境。HAO 只把系統共享快取中存在的 iOSSupport 路徑納入系統框架查找。Intel 版 HAO 函式庫是 macOS 目標，連結 Catalyst 入口時會出現平台警告。這組合已在 macOS 26.7.4 實測。

相容層沒有按 App 名稱或識別碼選擇行為。Catalyst 缺少 MarketplaceKit，入口只提供本機開發版使用的 `AppDistributor.current` 查詢，回傳 `.other`。此實作不處理購買或交易。需要其他未提供 API 的 App 仍可能在載入或使用功能時失敗。

### 資源、動態載入和圖形

由 iOS 程式碼呼叫的 `+[NSBundle mainBundle]` 和 `CFBundleGetMainBundle()` 都會取得原本的平面套件，可經由 `privateFrameworksURL` 找到內附資源。UIKit 仍以 Catalyst 外層套件建立場景。使用 `dlopen("Name.framework/Name", …)` 時，載入器會依呼叫者的 `@rpath` 尋找對應的內附程式庫，並套用原有的驗證。顯示名稱取自 iOS 套件資料，安裝目錄仍沿用原始的 `.app` 檔名。

Intel 系統缺少 OpenGLES 時，入口會用桌面 OpenGL 建立 EAGL context。直接連結、以 `CFBundleGetBundleWithIdentifier` 查詢 OpenGLES，以及單筆或批次取得繪圖函式都能使用這條路徑。查無套件時，函式指標查詢會回傳空值。另有 90 個擴充入口轉送至桌面 GL，並支援定點數矩陣、裁切平面、光照、材質、霧化、紋理參數和狀態讀回。實際支援仍取決於 context 和驅動程式。

`CAEAGLLayer` 和 `GLKView` 能透過 framebuffer 讀回像素並顯示。支援快照、調整大小和深度／模板附件。`GLKViewController` 透過顯示連結驅動更新與繪製，可暫停或恢復。這些操作使用 CPU 複製，尚未驗證精準排程顯示、所有像素格式或完整的 ES 著色器相容性。

Core Video 支援 32 位元 BGRA／RGBA、8 位元單通道或雙通道，以及 NV12 全範圍與影片範圍。NV12 用 `GL_RED` 和 `GL_RG` 分別存取亮度和色度。背景執行緒可以使用共用 context 建立紋理，呼叫端的原有 context 會保留。切換繪圖 framebuffer 或 context 前，以及呼叫 `glFlush` 或 `glFinish` 時，會把目前 framebuffer 的第一個顏色附件寫回對應平面。尚未涵蓋 10 位元及所有 YUV 格式。

ES 1.x 增加 [OES_draw_texture](https://registry.khronos.org/OpenGL/extensions/OES/OES_draw_texture.txt) 的八個繪圖入口。裁切矩形按共用群組與紋理名稱保存，負寬度或高度可翻轉圖像。測試涵蓋向量與純量參數、負寬度、無效尺寸和矩陣狀態還原。

若 Metal 紋理缺少 CGL 所需的 `swizzleKey`，EAGL 群組會採用 Apple 軟體繪圖。ES 3 的全畫面紋理合成可以交由 [Metal 運算核心](../Sources/DeviceGLMetal.m) 處理，限於四個角落構成的矩形、仿射紋理座標、受支援的取樣和算術，以及 RGBA8 的 Core Video 輸出。已有 Core Video 紋理快取的軟體 GL 環境會在程式連結成功後提前編譯。其他程式可在第一次符合條件的繪圖時觸發編譯。編譯期間繼續使用 GL。核心可用後，首幀及尺寸改變時會同步執行 GL 和 Metal 兩條路徑，畫面仍採用 GL 的結果。通過像素比對後才使用 Metal 輸出。每個核心按濾鏡和兩軸的環繞設定重用取樣器。任何通道差異超過 16 級或整幀均方根誤差超過半級便停用該路徑。這條路徑仍有像素複製。執行 `Tests/IPAMetalPass.sh` 可在有 Metal 的機器驗證輸出與退回 GL 的條件。

對提供線性紋理的裝置，R8、RG8 和 RGBA8 輸入可直接寫入共用的 Metal 緩衝區，省去一次逐幀拷貝。列距按裝置要求對齊，畫完後還原 GL 的像素傳輸狀態。裝置未提供這項能力或無法驗證紋理的底層儲存時，沿用一般紋理上傳。輸入尺寸或格式改變時，即使輸出大小相同也會重新比對像素。這條路徑仍需讀回 GL 紋理並等候 GPU 完成。

### 可選的 Vulkan Video 解碼

若已備妥 RedNavi 及其配套 FFmpeg 和 Vulkan 標頭，可在建置時指定原始碼根目錄。一般建置不需要這些相依項目。只會引用已由系統驅動載入的硬體後端，不安裝驅動，也不改動客體程式。

```sh
export ARMBRIDGE_RED_NAVI_SOURCE=/path/to/RedNavi_navi33
./build.sh
fixture=$(mktemp -d)
clang -O2 -fobjc-arc Tests/IPAVideoFixture.m -framework AVFoundation -framework Foundation \
  -framework VideoToolbox -framework CoreMedia -framework CoreVideo -o "$fixture/generate"
"$fixture/generate" "$fixture/test.mp4"
Tests/IPAVideo.sh "$fixture/test.mp4"
/usr/bin/python3 -I -u Tests/IPAVideoGuest.py "$fixture/test.mp4"
```

上述產生器會製作 30 秒的 1080p30 無聲測試片。自行提供的測試檔應為短片，採用 H.264 逐行掃描及 8 位元影片範圍 NV12。兩項測試均將每幀的亮度及色度資料計算校驗值，依顯示時間排序，與 AVAssetReader 的輸出逐幀比較。第一項另會在播放途中切回非同步解碼，第二項會將測試程式及短片打包為 ARM64 IPA。耗時包含解碼和等待回呼，未包含同步顯示及聲音輸出。

只有系統已成功建立要求硬體解碼的 VideoToolbox 工作階段、傳入無時間戳記的同步 H.264 畫面並接受相容格式時，才會嘗試按解碼順序交付。這讓呼叫端在每幀等候時可以保留參考畫面。若要求非同步處理、格式不符或超出歷史資料上限，會回到系統路徑。為了恢復參考畫面，每個工作階段最多保留 600 個壓縮封包、合計最多 64 MiB。切換時可能短暫停頓。

對於以值傳遞的結構，Catalyst 使用獨立的[函式簽名表](../Runtime/src/ipa_signatures.inc)，涵蓋 UIKit、Core Graphics、Core Text、Core Media、AVFoundation、VideoToolbox、SceneKit 和 Vision 等介面。原有的 macOS 表格保留給 Mac 程式。例如，`SCNMatrix4MakeRotation` 在裝置和 Catalyst 使用 16 個單精度數值，套用桌面版的雙精度簽名會給出錯誤的回傳大小。

## 對照本機 SDK

在已安裝完整 Xcode 的 Intel Mac 執行 `./build.sh`，再執行以下指令。最後可加上一個或多個平面 iOS App 或已安裝的 ArmBridge App 目錄，檢查主程式及內附程式庫使用的匯入符號。

```sh
Tools/ipa-coverage.rb build/ipa-coverage
Tools/ipa-coverage.rb build/ipa-coverage "$HOME/Applications/ArmBridge/Example.app"
```

工具從 iPhoneOS SDK 讀取最上層 Framework 和 Swift 動態程式庫的連結描述，追蹤檔案內可見的重新匯出。另開 Intel Catalyst 程序查詢系統映像，並比對 ArmBridge 入口匯出。指定的 App 只交由 `dyld_info` 讀取，掃描時不會執行它們。

- `summary.json` 按程式庫列出 SDK、系統、入口、執行環境和未解析數量。App 部分的 `outside_scope` 包含其他系統程式庫和 App 自帶的符號，`weak` 標示可選匯入。
- `runtime.tsv` 列出已建置的執行環境實際可解析的 Swift 暫存器變體及浮點數入口。暫存器變體還需找到對應的系統 Swift 基底函式。
- `unresolved.tsv` 列出未解析的程式庫及符號名稱，供後續比對。

計數單位為「程式庫與符號名稱」配對，包含 Swift 中繼資料、類別、常數及部分非公開符號。同名重新匯出可能在不同程式庫各計一次。掃描未涵蓋 Objective-C 方法、執行時組成的名稱、所有 HAO 替代路徑、硬體、權限或服務行為。找到名稱仍需測試參數、回傳值和實際功能。

在 macOS 26.7.4 和 iPhoneOS 26.5 SDK 的一次複掃中，共有 356 個映像、740,252 個配對。系統解析 672,199 個，宿主提供 366 個，執行環境提供 319 個，仍有 67,368 個未解析。相對前一輪新增 13 個 Float16 修改存取器和 4 個可驗證的 Accelerate 入口，其中一個原已有實作。PiliNara 的 31 個映像中，掃描範圍內 1,848 個配對全數解析，另有 612 個在範圍外。

Intel 上缺少的 Swift 浮點數入口會依匯入的程式庫和完整名稱解析。[浮點數轉接](../Runtime/src/float16.c) 涵蓋純量 Float16 運算、類型轉換、儲存格式、雜湊、捨入、部分向量儲存操作、SIMD 數學運算，以及 Float 和 Double 的裝置端浮點常值。純量及 SIMD2 到 SIMD64 儲存屬性可直接借用原位址修改。下標修改使用呼叫端的協程空間，在正常或拋錯返回時寫回原來的分量。[Accelerate 轉接](../Runtime/src/swift_compat.swift) 支援 vDSP 的 Float 與 Float16 雙向陣列轉換和寫入既有緩衝區。未實作的協定、中繼資料和泛型操作仍列入缺口。

舊版 Metal 的 iOS GPUFamily1 v1 至 v3 查詢使用相容性判斷。沒有回報通用或 Mac GPU 家族的裝置會實際提交一次離屏色彩繪製，按結果決定是否開放這些基本繪圖路徑。通過此檢查不代表裝置支援該家族的全部功能。

## 實測範圍

另見[五個開源 iPhone 和 iPad App 的實測及重建方法](IPA-Compatibility.md)。相容層提供 ActivityKit 的本機子集，支援在程序內建立、更新、查詢及結束活動。沒有呼叫系統服務建立即時動態，也沒有鎖定畫面、動態島或推送功能。

`/usr/bin/python3 -I Tests/IPA.py` 使用 iPhoneOS SDK 建置測試程式，在已登入的圖形桌面短暫開啟視窗，完成後自行結束。涵蓋以下情形。

- iPad UIKit 的 UIWindowScene、資源讀取和主執行緒回呼。
- 只宣告 iPhone 的 UIKit 主程式載入 framework、讀取框架資源並呼叫第二層 dylib。未簽署及已臨時簽署兩種版本均會執行。
- 從平面套件讀取 Framework 資源、透過相對名稱動態載入及 Swift `getVaList` 混合字串、整數和浮點數的格式化。
- [EAGL、GLKit 及 Core Video](../Tests/IPADeviceGL.m) 的動態查詢、快照方向、像素讀回、NV12 兩平面的步幅與越界拒絕、跨執行緒紋理上傳、切換 framebuffer 後的寫回、多重取樣解析、視窗更新及暫停。
- [OpenGL ES 1.x](../Tests/IPADeviceGLFixed.m) 的定點數矩陣、顏色、光照、材質和紋理參數，以及[結構傳遞](../Tests/IPADeviceABI.m)的文字、繪圖、時間、字幕、視覺座標及 3D 運算。
- 同時包含 ARM64 和 ARM64e 的真機主程式，以及未選用切片的拒絕條件。
- [Swift 浮點數](../Tests/IPAFloat16.c) 測試直接連結裝置端符號，遍歷 65,536 種 binary16 位元組合，檢查位元往返、訊號 NaN，以及非 NaN 值的 nextUp 和 Float 精確往返。另測試跨暫存器向量、間接回傳、[系統雜湊器和捨入規則](../Tests/IPAFloat16.swift)。
- [Accelerate](../Tests/IPAAccelerate.swift) 以未內聯的四個 vDSP 入口檢查位元表示、空陣列、複製後寫入及寫入子範圍時的邊界。SIMD 測試同時借用兩個不同的儲存區，分別從正常和錯誤路徑返回。
- SwiftUI WindowGroup 搭配放在主程式旁的 Swift 動態程式庫。
- ActivityKit 新舊兩種呼叫方式、不同活動類型、非同步內容及狀態事件、定時過期、結束及拒絕遠端推送。
- 重裝、更新、簽章和資源完整性，以及不相容程式庫的拒絕條件。

### PiliNara 2.2.2（6344）

原始 IPA 的 30 個 Framework 均通過檢查。已安裝的 Intel Mac 版本能顯示「推薦」和「熱門」內容。補上 OpenGLES 的動態查詢後，視窗從 780 × 790 縮至 515 × 698 時可由四欄變成三欄。未測試登入。

在 RX 7600 上使用相同的 iOS 套件，僅為測試版宿主加上計時紀錄。用內建的 ali 節點播放 30 秒的 1920 × 1080 H.264 對時影片，播放器顯示 1080P。冷啟動和重播各有 900 次硬體解碼，沒有切回軟體解碼。兩輪均使用 Metal 合成。測試時原來的備用節點曾回傳 HTTP 567，ArmBridge 不選擇或改寫影音網址。

| 測試 | 每秒圖層更新估計值 | 首秒後的更新間隔中位數／第 95 百分位 | 超過兩幀的間隔 | 第一個標記的音訊減畫面時間 | 其後 14 個標記的絕對偏差中位數／最大值 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 冷啟動 | 30.04 | 33.2／42.8 ms | 121 ms | −34.5 ms | 3.5／32.8 ms |
| 重播 | 29.79 | 33.3／42.6 ms | 150、72 ms | +82.1 ms | 1.9／28.9 ms |

每兩秒比對一次畫面和測試音。按像素緩衝區追蹤標記幀到 Metal 紋理，再取下一次送交 Core Animation 的 IOSurface 時間，音訊則用 Audio Unit 回呼的主機時戳加上樣本偏移。圖層更新可以重複或略過影格。表內數值不代表螢幕實際顯示幀率或揚聲器的實際聲學延遲。起播和偶發的停頓仍有改善空間。

安裝版保留相同的 iOS 套件，未加入測試版的計時程式。相同的 30 秒串流曾兩次停在載入畫面。改播另一段 1 分 56 秒的對時片後，控制列顯示 1080P 和 1.0 倍速。程序取樣落在 Vulkan 影片解碼和 Metal 合成，系統回送音訊可聽到測試音，Core Audio 的同一次輸出從啟動到停止相隔 116.092 秒。這只能驗證輸出時長，無法單憑時長判斷聲畫偏差。

#### 共用線性紋理路徑的後續量測

同一台 RX 7600 上的另一輪測試，安裝版的長片已到 01:55／01:56，返回短片也看到了 00:29:29 的片尾畫面。但另一次啟動短片後超過 80 秒仍在 00:00，期間沒有收到 VideoToolbox 的解碼請求。無法由這一次卡住判定是哪個網路或播放器步驟失敗。

在僅加入診斷計時的宿主中重測 1920 × 1080、30 Hz 的同一短片。三輪皆有 900 次硬體解碼，沒有切回軟體解碼。負值代表測試音早於圖層提交。首秒後以兩個幀週期（66.67 ms）為門檻，分開記錄長間隔次數和最大值。

| 場景 | 每秒配對的圖層更新 | 首秒後長間隔次數 | 首秒後最長間隔 | 第一個音訊偏差 | 後 14 個標記的絕對偏差中位數／最大值 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 冷啟動，期間擷取視窗 | 29.65 | 9 | 174.9 ms | −116.7 ms | 6.3／30.5 ms |
| 重播，期間不擷取視窗 | 29.83 | 0 | 48.6 ms | +42.5 ms | 4.4／28.0 ms |
| 再次冷啟動，期間不擷取視窗 | 29.66 | 4 | 166.0 ms | −176.1 ms | 2.7／27.9 ms |

兩次成功的冷啟動從點播放至第一個畫面緩衝區約 6.0 秒和 5.6 秒，第一個解碼請求前已分別經過約 5.5 秒和 5.0 秒。同期另有其他工作負載，三輪的差異不能單獨歸因於繪圖路徑。另取第一輪系統回送音訊的三次測試音，間距均為 2 秒。這項檢查只量測音訊間距。

較長的 01:56 對時片實際編碼為 1440 × 1080。全片 3,480 次硬體解碼，在第 108 秒附近觀察到約 591 ms 的畫面間隔及 Core Audio 的過載紀錄。另一次重播中，音訊用戶端曾兩度停止再啟動，隨後測試視窗關閉，該輪未計入完整播放。仍需驗證長時間起播、首幀聲畫偏差及負載下的停頓。

#### 安裝版重測

移除診斷計時後，1920 × 1080 短片在 ali 上首播及重播均顯示 1080P、1.0 倍速，最後畫面時間碼為 00:29:29。Core Audio 兩次輸出歷時 30.072 秒和 30.069 秒。每輪系統回送錄音各檢出 15 次測試音，間距中位數均為 2 秒，最短分別為 1.977 秒、1.976 秒。錄音無法直接測出實體螢幕的影音偏差。

長片另一次在 00:00 等待時，播放器提示影片連結開啟失敗。內建測速顯示基礎網址回傳 HTTP 567，ali 和 alib 在交握時中斷。同一支片改用內建 alio1 後，約 2.8 秒開始音訊輸出。進度到達 01:56／01:56。這是當次連線的觀察，節點可用性會變動。ArmBridge 沒有為個別節點或應用程式改寫網路請求。

這輪的測試音通常每秒出現一次。第 48 秒附近間隔達 2.211 秒，Core Audio 在同一時段記錄預設輸出裝置改變，並明確記錄插入 1 秒靜音。這和診斷版第 108 秒的過載紀錄屬於不同的事件。未改動系統音訊設定。

同一片源在 alio1 重播後再次到達 01:56／01:56。系統回送錄音共檢出 116 次測試音，115 個間距均在 999 至 1,001 ms 之間。第 48 和第 108 秒附近都沒有漏音，紀錄中也未見新的裝置切換或過載。這一輪沒有逐幀量測螢幕輸出，不能由音訊連續推論畫面完全沒有停頓。

### Paladala 0.5.52（352）

以沒有修改原始碼的兩個 iPhoneOS 版本實測。iPad Release 版能顯示首頁、側欄和推薦內容。iPhone Debug 版保留 Xcode 產生的 `Paladala.debug.dylib` 和 `__preview.dylib`，也能開啟首頁。兩者的套件識別碼相同。測試時使用不同安裝目錄，等前一個程序完全退出再切換版本。曾在立即切換的測試中未能找到第二個視窗，等待退出後依次開啟 iPhone、iPad、iPhone 三次均讀到首頁。

先前測試未修改的 iPad 版時，從「我的」開啟登入頁會因 SwiftUI 取不到 AuthStore 而崩潰。獨立測試副本在 LoginSheet 明確傳入 AuthStore 和 repository，並只在 QR 圖片產生時選用 Core Image 軟件渲染。該副本可打開及關閉登入頁並返回首頁。這兩項改動沒有加入 ArmBridge。以上啟動測試未驗證帳戶登入、完整影音播放或背景服務。
