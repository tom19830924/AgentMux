# Roadmap

後續待評估與規劃的新功能候選。

## 設計邊界

`am` 只負責管理 Agent **啟動前**的設定與組裝，透過 `execvp` 交給目標 CLI 後即退場：
- 不做本機 HTTP Proxy 或流量攔截
- 不介入啟動後的對話或會話管理
- 維持專案級 `.agentmux/` 隔離，不 fallback 到家目錄 gateway 設定

## 候選功能

### 1. 金鑰生命週期管理（`am key ls` / `am key rm`）
- `am key ls`：列出金鑰名稱、遮罩摘要與目前引用該金鑰的 gateway。
- `am key rm`：安全刪除未被引用的孤兒金鑰（仍被引用的金鑰拒絕刪除）。

### 2. 專案狀態總覽與預設啟動參數
- `am ls` 順手顯示各 Agent 目前是否已配置 `statusline.sh` 與 `global-rules` symlink。
- 專案級預設啟動參數：跨 gateway 共用的專案預設 `args`／`env`（不綁定單一 gateway），於啟動組裝時一併套用。

## 已完成

### 強化 zsh 補完：`am -g <Tab>` 動態補完 Gateway ID
讓補完腳本透過隱藏輔助指令 `am completion gateways` 讀取目前專案 `.agentmux/gateways.json`（不觸碰 `secrets.json`），支援 `-g`、`--gateway` 與 `--gateway=` 的動態 Gateway ID 補完，並相容 `am-dev` 與非專案目錄靜默退回。

### `am doctor`（啟動前健檢）
檢查專案與本機環境是否處於可安全啟動的狀態（最低系統需求同步調整為 macOS 15 Sequoia）：
- CLI：`claude`、`codex`、`agy` 是否可執行、版本是否符合功能需求（如 Codex 0.171+ 支援 statusline MCP）；僅要求專案實際綁定的 CLI。
- 設定與安全：`gateways.json` 格式與金鑰引用完整性、啟動組裝防洩檢查、`secrets.json`／`state.json` 是否維持 `0600` 權限、Git 追蹤與 `.gitignore` 狀態。
- 專案附掛檔：各 Agent 的 `statusline.sh` 執行權限與 `global-rules` symlink 是否有效。
