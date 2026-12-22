# Interlude · 時中 原生 macOS 介面

SwiftUI + AppKit 原生選單欄、小窗與系統材質，Rust 靜態庫透過 JSON C ABI 管理紀錄和計時。無需第三方 UI 包。

- `Interlude.swift`：SwiftUI 介面、選單欄、獨立視窗、睡眠暫停、通知動作、匯出和目錄選擇。
- `Info.plist`：macOS App bundle 配置，macOS 13+，選單欄應用。
- `--smoke`：呼叫 Rust snapshot 後輸出 JSON 退出，不初始化 AppKit/通知。
- `--cli`：stdin 每行一條 JSON 命令，stdout 每行輸出 Rust 響應，用於隔離整合測試。

構建請使用倉庫根目錄 scripts/build.sh。命令列編譯採用 Swift 5 語言模式與 macOS 13 deployment target；ViewState 型別別名規避新 SDK 同名 State 宏的查詢歧義。

通知許可權僅由使用者點選「開啟提醒」時請求。授權關閉時可以跳轉系統設定。通知確認動作呼叫 ack，正文或「檢視紀錄」開啟紀錄。系統通知外觀由 macOS 決定；應用內採用 ultraThinMaterial 加六種皮膚。

每日紀錄按本機日曆和每輪開始時間歸檔，暫停/中斷紀錄保留實際專注時長；匯出覆蓋全部歷史資料。睡眠時顯式 suspend，喚醒後由使用者恢復。同步由 Rust 寫入所選目錄，iCloud/網盤檔案傳送由相應客戶端負責。

執行期 C ABI 請求透過獨立序列佇列執行，主執行緒只更新快照和檢視；每秒 tick 合併排隊，避免網路盤 I/O 阻塞介面。選擇同步目錄後，非執行時每約 60 秒及專注完成時自動嘗試合併，另保留手動重試。UI 明確區分本地目錄合併與雲端傳送，不宣稱雲端已接收。

通知 userInfo 繫結 timer.id；確認攜帶 expected_id，應用與 Rust 雙重拒絕舊提醒誤確認新一輪。正常退出先排空佇列並 suspend 儲存。應用首次顯示獨立視窗，收起視窗後繼續駐留選單欄；選單提供退出。

獨立視窗採用無邊框 InterludePanel：不顯示紅黃綠按鈕、不保留標題欄空白，370×590，20pt 連續圓角毛玻璃，背景可拖動。右上角選單可「收起視窗」，選單欄仍可隨時撥出；同一選單可退出應用。

介面追加：單一無邊框視窗；頂部原生拖動區；極簡220×96純倒計時視窗，右鍵選單恢復/計時/退出；十檔系統Material即時調整，玻璃程度用UserDefaults儲存。專注頁去除解釋性文字。

紀錄頁名稱/鉛筆可開啟改名彈層，儲存使用record ID+expected_name比較，失敗保留草稿；任務快照在timer ID變化時更新，以顯示核心生成的預設名。匯出CSV/JSON備份只在設定頁。圖示新增IconPark Edit SVG。

三語：Localization.swift載入三份JSON字典（147鍵）；介面語言選擇儲存為interfaceLanguage，預設簡體中文，品牌「時中」固定。UI文字、通知動作、權限/核心錯誤依語言轉譯；紀錄、路徑及ID保持原文。語言切換也更新日期locale。

時鐘：主畫面取消負字距，使用等寬數字、單行自動縮放與104pt高度，避免裁切；極簡數字使用FrostedDigits系統材質填充與上下高光，減少左右不均的透明程度。選單欄僅保留倒數數字，無前置時鐘圖示。
