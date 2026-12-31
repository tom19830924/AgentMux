# AgentMux 開發規範

AgentMux（`am`）是以 Swift 開發的 macOS CLI，為 Claude Code（`claude`）、Codex CLI（`codex`）與 Antigravity CLI（`agy`）管理專案級 API 閘道。這份規範適用於整個專案，供各 AI Coding Agent 共用（`CLAUDE.md` 亦引用本檔）。建置環境和發布流程見 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 開始工作前

- 先讀相關實作與測試，檢查 `git status` 和相關差異，保留使用者尚未提交的變更。
- 一次處理一個可驗證的行為。發現範圍外的問題時，另列建議，避免混入本次變更。
- 只有在使用者明確要求時才執行 commit、push 或發布。

## Git 分支與合併流程

- 新功能、Bug 修復與重構都在開發分支進行。開始新工作時，以最新的 `main` 為基準建立分支，適合的既有開發分支可繼續使用。
- GitHub 的 `Protect main` Ruleset 保護 `main`，禁止直接 push、強制 push 及刪除分支。所有修改必須透過 Pull Request（PR）合併。
- 推送開發分支後，建立以 `main` 為目標的 PR。由 `tom19830924` 建立且由該帳號觸發測試的同一 Repository 非 Draft PR，會在 GitHub Actions 的 `test` 通過後自動合併。其他 PR 仍須經使用者授權合併。合併後同步本機 `main`。
- 若本機 `main` 已有尚未推送的提交，先建立開發分支保留這些提交，再依 PR 流程處理。

## 測試驅動開發（TDD）

新增功能與修復 Bug 時，每個行為都依序完成 **Red → Green → Refactor**。

1. **Red｜先寫測試**。修改正式程式碼前，先用測試描述預期行為。修復 Bug 時，先寫能重現問題的回歸測試。執行目標測試，確認失敗原因符合預期。若測試已通過、沒有選到測試，或因編譯與環境問題失敗，先查明原因。
2. **Green｜最小實作**。只寫足以讓目標測試通過的程式碼，再跑同一個測試確認結果。
3. **Refactor｜整理設計**。在測試通過的前提下改善命名、消除重複、調整職責。每次小改與收尾後重跑本次相關的目標測試；完整測試交由 CI 驗證。

例如，修復 `am init` 清空金鑰的問題時，先在暫存專案只放一份已有金鑰的 `secrets.json`，模擬選擇沿用金鑰，再驗證檔案內容保持不變，且新 Gateway 引用正確的金鑰名稱。只檢查指令成功結束會漏掉資料遺失。

**純重構**先跑受影響範圍的相關測試，確認基準全數通過。若缺少覆蓋，先補上記錄現有行為的特性測試（characterization tests），確認它在原始實作上通過。重構期間維持外部行為，無須刻意製造失敗。若要改變行為，另開一輪 TDD。

## 測試方式

本專案測試皆在暫存目錄搭配 `fake-agent.sh` 執行、無外部副作用，**明確授權代理人依 TDD 流程使用 `--quiet --filter` 執行本次功能相關的目標測試**（完整測試與整合回歸交由 CI 負責，代理人不主動跑全套測試）；輸出套用安靜模式或最小化過濾，通過時僅保留結果總結，失敗時保留完整錯誤與斷言細節。

使用 Swift Testing，驗證使用者能觀察到的結果，涵蓋正常、錯誤與邊界情境。不要刪除、跳過或弱化測試來取得通過結果。

| 測試情境 | 優先使用 |
| --- | --- |
| Wizard 問答、選項與取消流程 | `ScriptedPrompter` |
| CLI 參數、標準輸出、錯誤輸出與結束碼 | `runAm` 搭配暫存專案 |
| 按鍵、遮蔽輸入、訊號與終端機還原 | `TerminalSession`，並在 Suite 標記 `.serialized`，避免虛擬終端機資源耗盡 |

從專案根目錄執行以下指令。篩選時使用實際的 Suite 型別或測試函式名稱，確認輸出包含目標測試。

```sh
swift test --quiet --filter AbortTests  # 範例：只跑取消 Wizard 的測試
swift test --quiet                      # 完整測試（交由 CI 或使用者手動執行）
swift build -c release                  # 需要驗證正式版建置時使用
```

## 架構與程式碼設計

### 1. 檔案與型別一對一

- **一檔一主要型別**：每個 `.swift` 檔只定義一個與檔名完全對應的公開／內部型別（`struct`、`enum`、`protocol` 或 `class`）。
- **私有輔助型別例外**：僅在該檔案內部使用的輔助型別可放在同一檔案，但必須標記為 `private` 或 `fileprivate`（或收斂為主要型別的巢狀型別）。
- **禁止同名檔案**：SwiftPM 同一 Target 內不允許不同目錄出現相同檔名，命名型別與檔案時須具備明確語意，避免跨目錄撞名。

### 2. 目錄分層與 SOLID 原則

遵守 SOLID 原則，嚴格劃分各層職責（單一職責 SRP、開放封閉 OCP、依賴反轉 DIP）：

| 目錄 | 職責 | 規範與限制 |
| --- | --- | --- |
| `Sources/am/Model/` | 純資料結構 | 只放純值型別（Value Types、`Codable`、`Equatable`），**禁止**包含檔案 I/O、環境變數讀取、網路請求或帶狀態的服務物件 |
| `Sources/am/Config/` | 設定與金鑰存取 | 專案路徑探索（`ProjectPaths`）、檔案原子讀寫與權限控管（`*Store`、`ProjectFile`）、金鑰解析與遮蔽（`SecretResolver`） |
| `Sources/am/Agents/` | Agent 抽象與組裝 | 定義抽象 Agent 契約與共通啟動流程（`LaunchPlan`、`StatusLineStore`、`GlobalRulesStore`、`Exec`）；`Agy/`、`Claude/`、`Codex/` 子目錄各自實作該 CLI 專屬轉換 |
| `Sources/am/UI/` | 終端機互動介面 | 原始終端機控制、選單、遮蔽輸入，並透過 `Prompter` protocol 抽象化，讓業務流程不依賴真實終端機 |
| `Sources/am/Commands/` | CLI 指令協調 | 解析子指令並串接 `UI`、`Config` 與 `Agents`，本身不承載底層資料轉換或格式細節 |
| `Templates/` & `Plugins/` | 內建模板與嵌入 | `Templates/<agent>/statusline.sh` 與 `Templates/AGENTS.md` 於編譯期由 `EmbedTemplates` Build Plugin 以 Base64 嵌入；只改模板檔，勿手改產物 |

### 3. 合成優於繼承（Composition over Inheritance）

- **以合成取代繼承**：優先使用 `struct`、`enum`、`protocol` 與小型元件組合，避免使用類別繼承（Class Inheritance）。
- **抽出共通組裝、隔離個別差異**：例如「Agent」是抽象概念，`agy`、`claude`、`codex` 才是具體實作。共通的閘道連線驗證、金鑰展開與命令列防洩檢查、專案狀態列腳本偵測、預覽遮蔽與 `execvp` 程序交接，一律在共用層組裝完成後注入；各具體 Agent 只負責將共通設定映射為自己的 CLI 旗標、`--settings` JSON 或環境變數。新增 Agent 時應透過符合契約的組裝擴充，而非在各層複製流程。

### 4. Swift 實作與演進方針

- **零第三方依賴**：優先使用 Swift 原生標準庫與 Foundation。程式碼命名、註解和 CLI 訊息沿用英文。
- **型別安全**：用型別表達有效狀態，避免強制解包（`!`）與強制轉型（`as!`）。
- **不保留歷史相容包袱**：專案演進以當前設計的清晰度為準，不保留舊設定格式、舊路徑 fallback 或 `V2` 等版本後綴；變更格式或行為時直接移除舊包袱，並同步更新測試與 `README.md`。
- **CLI 參數轉交契約**：變更參數解析時，必須確保「Agent 名稱之後的所有參數」原樣轉交（passthrough）給目標 Agent CLI，不被 `am` 攔截或改寫。

## 資料與金鑰安全

- 使用暫存目錄、假金鑰和 `Tests/Fixtures/fake-agent.sh`。測試不得啟動真實 Agent，或修改使用者的專案設定與憑證。
- API 金鑰值不得出現在命令列參數、日誌、錯誤訊息、預覽或測試報告中（包含狀態列腳本路徑與使用者傳入的 passthrough 參數皆須經 `SecretResolver` 防洩檢查）。`secrets.json` 與 `state.json` 的檔案權限維持 `0600`。
- 區分檔案不存在、無法讀取與格式錯誤。只有確認檔案不存在時才套用新檔預設值（如 `am init`、`am statusline <agent>` 或 `am global-rules <agent>` 遇既有檔案或衝突連結皆不得覆蓋）。讀取或解析失敗時，不得覆蓋原檔。
- 優先使用原子寫入。跨檔案更新須設計並測試部分寫入失敗時的復原流程。

## 程式碼變更完成前

- [ ] 新功能或 Bug 修復已驗證目標測試先因預期原因失敗，再通過。純重構已確認前後行為一致。
- [ ] 本次變更相關的目標測試均通過（完整測試交由 CI 驗證）。
- [ ] 已檢查變更範圍、相容性與敏感資訊，並同步更新受影響的文件。
- [ ] 向使用者說明修改內容、實際執行的測試與結果。若有未執行的檢查、失敗或未解決的問題，列出原因與影響。
