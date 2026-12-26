# Offload Deck

為 Sony 與 DJI Pocket 拍攝流程設計的 macOS 記憶卡備份工具。插卡後辨識素材，依專案日期整理資料夾，再讀回複製的檔案確認內容。

需要 **Apple Silicon（M 系列）Mac 和 macOS 14 或以上版本**。

## 安裝

1. 從 GitHub 專案的 **Releases** 頁面下載 `Offload-Deck-1.0.5-arm64.zip`。GitHub 自動產生的 **Source code** ZIP 是給要自行建置的人使用。
2. 解壓縮，把 `Offload Deck.app` 拖到「應用程式」並開啟。
3. 允許通知與系統提示的卸除式磁碟存取。之後可從畫面右上角的記憶卡圖示開啟視窗。

目前的 App 使用 ad-hoc 簽章，尚未經 Apple 公證。如果首次開啟時 macOS 擋下，確認下載來源後，依 Apple 的說明處理該 App 的「強制打開」選項。 [Apple 官方開啟 App 說明](https://support.apple.com/zh-tw/102445)

**第一次使用**請看 [繁體中文快速入門 PDF](output/pdf/Offload-Deck-Quick-Start-zh-TW.pdf)。

## 匯入素材

插入記憶卡，或用「選擇來源」打開一份已複製到電腦的卡片資料夾。選擇備份硬碟或母資料夾，輸入專案名稱、確認日期與相機名稱，再按「開始匯入」。型號資訊不足時可手動指定。App 一次匯入一張卡，關閉視窗後仍在選單列監聽。

預設建立機身名稱子資料夾。關閉「建立機身名稱子資料夾」後，素材會直接進入 `photo/jpg`、`photo/raw`、`video`。App 會記住這個選擇和備份目的地。

```text
20261226_品牌形象拍攝/
├── photo/
│   ├── jpg/A7M5/DSC0001.JPG
│   └── raw/A7M5/DSC0001.ARW
└── video/
    ├── FX3/C0001.MP4
    ├── FX3/C0001M01.XML
    └── Pocket 3/DJI_0001.MP4
```

原始檔名和支援的影片附屬檔（例如 XML、LRF、SRT）會一併保留。進度區顯示傳輸或驗證速度、預估剩餘時間及剩餘寫入量；右上角選單列顯示百分比。驗證完成後，App 和 macOS 通知都會顯示總耗時。

## 備份與續匯

- 來源卡以唯讀方式開啟。目的地檔案讀回通過 SHA-256 驗證後，才使用正式檔名。
- 續匯時會比對既有檔案，內容相同便略過；同名異檔會放入 `匯入_002` 等批次。
- 按「取消匯入」會保留已完成的檔案。重新接上磁碟後，用同一個專案和目的地續匯即可。
- exFAT 相容路徑會先保留目的檔名，再換入驗證完成的檔案。若在交接時斷電或拔碟，可能留下空白佔位檔或隱藏的 `.partial` 檔。重新匯入會再次比對內容。

素材在本機複製和驗證。相機自動辨識視卡片結構和素材內的型號資訊而定。

## 從原始碼建置

在 Apple Silicon Mac 安裝 Xcode Command Line Tools，將原始碼解壓或複製到本機，開啟終端機並切換到專案目錄後執行：

```sh
./build.sh
```

產物位於 `dist/`，包含 `Offload Deck.app` 和可上傳到 GitHub Release 的版號 ZIP。建置使用 Swift 與 macOS 系統工具，無需下載第三方套件。

| 路徑 | 用途 |
| --- | --- |
| `Sources/` | SwiftUI 視窗、選單列、素材辨識及複製驗證 |
| `Resources/` | App 設定與圖示 |
| `output/pdf/` | 繁體中文快速入門 |
| `build.sh` | 建置、簽章和打包 |

## 授權

本專案採 [MIT 授權](LICENSE)。
