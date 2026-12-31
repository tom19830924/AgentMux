# AgentMux

AgentMux（`am`）讓你在同一個專案裡管理多個 API 閘道（Gateway），每次啟動 Claude Code、Codex CLI 或 Antigravity CLI 時再選這次要連哪一個。

```sh
<claude|codex|agy>      # 直接啟動，使用原有設定
am <claude|codex|agy>   # 先選閘道，再進入對應 CLI
```

以 Swift 開發、零第三方依賴，支援 Apple Silicon 的 macOS 15（Sequoia）以上版本。使用前請先確認終端機能直接執行 `claude`、`codex` 或 `agy`。

## 安裝（Homebrew）

```sh
brew install tom19830924/tap/am
am --version

# 更新正式版
brew update && brew upgrade tom19830924/tap/am
```

## 快速開始

在專案根目錄執行 `am init`，跟著互動選單設定第一個閘道（新增第三方閘道、填 Base URL、設定或沿用金鑰、選擇 Agent），或選擇 `Use official login` 加入各 CLI 官方帳號。之後可用 `am add` 新增閘道或替既有閘道補上其他 Agent。

```sh
am init                  # 初始化專案並設定第一個閘道
am ls                    # 檢查閘道、支援的 Agent 與金鑰狀態
am --dry-run codex       # 僅在本機預覽啟動參數，不送出請求
am codex                 # 選擇閘道並啟動
```

第三方閘道 Base URL 請照服務商文件填寫，各 CLI 會自行接上對應路徑：
- **Claude Code**：Anthropic Messages API（`/v1/messages`）
- **Codex CLI**：OpenAI Responses API（`/v1/responses`）
- **Antigravity CLI**：Gemini API（`/v1beta/models`）

## 常用指令

```sh
am add                     # 新增閘道，或替既有閘道加入另一個 Agent
am edit                    # 修改既有第三方閘道的 Base URL 或金鑰
am delete                  # 刪除閘道或個別 Agent（保留 secrets.json 內金鑰）
am key ls                  # 列出所有已儲存與被引用的金鑰及使用閘道
am key set [key-name]      # 遮蔽輸入並更新指定金鑰，所有引用閘道立即生效
am key rm [key-name]       # 移除未被引用的已儲存金鑰
am ls                      # 列出閘道、支援的 Agent 與金鑰狀態
am doctor                  # 檢查本機 CLI、專案設定、金鑰權限與附掛檔狀態
am statusline <agent>      # 寫出內建狀態列腳本到 .agentmux/<agent>/statusline.sh（claude|codex|agy）
am global-rules <agent>    # 建立家目錄全域規範檔（若不存在）並建立 symlink 到 .agentmux/<agent>/（claude|codex|agy）
am <claude|codex|agy>      # 從選單選擇閘道並啟動（預選上次使用的閘道）
am -g <id> <agent>         # 指定閘道 ID，跳過選單
am --dry-run <agent>       # 預覽實際啟動命令與格式化後的設定
am --help                  # 查看完整用法
```

- 互動選單與遮蔽輸入皆可按 `Esc`、`Ctrl+C` 或 `Ctrl+D` 取消。
- **`am` 的選項放 Agent 名稱前面**，後面的參數會原樣轉交給該 CLI：
  ```sh
  am <claude|agy> --resume <id>
  am codex resume <id>
  ```
- **zsh 自動補完**：透過 Homebrew 安裝時會自動裝入補完腳本（支援子指令、選項、Agent 名稱，以及 `-g` / `--gateway` 動態讀取目前專案 `.agentmux/gateways.json` 的 Gateway ID 補完）。

## 專案設定

`am init` 會在目前目錄建立 `.agentmux/`。從子目錄執行時會往上尋找最近的 `.agentmux/gateways.json`（至 Git 根目錄或家目錄止）。新版僅支援 `version: 2`。

```text
.agentmux/
├── gateways.json          # 閘道、Agent 設定與金鑰名稱（可進版控）
├── secrets.json           # 實際 API 金鑰，權限 0600（勿進版控）
├── state.json             # 各 Agent 上次選擇的閘道（勿進版控）
├── agy/
│   ├── GEMINI.md          # 選用：由 am global-rules agy 建立的 symlink（-> ~/.gemini/GEMINI.md）
│   └── statusline.sh      # 選用：由 am statusline agy 產生的狀態列腳本
├── claude/
│   ├── CLAUDE.md          # 選用：由 am global-rules claude 建立的 symlink（-> ~/.claude/CLAUDE.md）
│   └── statusline.sh      # 選用：由 am statusline claude 產生的狀態列腳本
└── codex/
    ├── AGENTS.md          # 選用：由 am global-rules codex 建立的 symlink（-> ~/.codex/AGENTS.md）
    └── statusline.sh      # 選用：由 am statusline codex 產生的狀態列腳本
```

若要將 `gateways.json` 放進版控，請自行把 `.agentmux/secrets.json` 與 `.agentmux/state.json` 加入 `.gitignore`。

<details>
<summary>查看 gateways.json 格式與進階欄位</summary>

```json
{
  "version": 2,
  "gateways": [
    {
      "id": "my-gateway",
      "baseURL": "https://api.example.com",
      "secretName": "my-gateway_key",
      "agents": ["claude", "codex"]
    },
    { "id": "anthropic", "agents": ["claude"] }
  ]
}
```

- 官方登入專用 ID 為 `anthropic`、`openai`、`google`，各自僅支援自家 Agent。
- 需依 Agent 覆寫網址或金鑰可使用 `agentOverrides`（省略 `secretName` 表示免金鑰）；需自訂進階 `settings`、`args`、`env` 可使用 `agentConfigs`。

</details>

## 啟動機制與狀態列

| Agent | 閘道設定 | API 金鑰 |
| --- | --- | --- |
| Claude Code | `--settings` 傳入 JSON（優先於 `.claude/settings.json`） | 需要時透過 `apiKeyHelper` 讀取 |
| Codex CLI | `-c` 指定 provider（優先於 `~/.codex/config.toml`） | 透過 `env_key` 環境變數讀取 |
| Antigravity CLI | `AGY_LLM_GATEWAY_URL` 搭配 `--settings` 與 `--no-server` 隔離 | `AGY_LLM_GATEWAY_API_KEY` 環境變數 |

- **個別 CLI 行為**：`am claude` 切回官方登入會停用金鑰讀取指令；`am agy` 會自動探勘可用模型（`/model`）並隔離背景 server；Codex CLI 可用 `/status` 的 **Model provider** 查看目前閘道（若曾選過舊 `chat` 格式請改用 `/v1/responses` 並以 `am add` 覆寫）。
- **狀態列腳本**：
  - 執行 `am statusline <claude|codex|agy>` 會將隨附的預設腳本寫入 `.agentmux/<agent>/statusline.sh`（若已存在則保留不覆蓋；想還原可刪檔後重跑）。`am` 只檢查 `.agentmux/<agent>/statusline.sh`，不存在則不注入（不會讀取 `.agents/`、`.claude/`、`.codex/`）。
  - 存在 `.agentmux/claude/statusline.sh` 或 `.agentmux/agy/statusline.sh` 時，分別由 `am claude` / `am agy` 透過 `--settings` 動態載入（修改腳本存檔免重啟即更新）。
  - 存在 `.agentmux/codex/statusline.sh` 時，`am codex` 會以 `--no-daemon` 註冊並選用 `agentmux_footer` MCP provider（腳本須支援 `/bin/bash <script> --mcp` 並提供 `statusline` tool，需 Codex CLI 0.171.0+）。內建腳本顯示快取狀態、Cache miss 次數、冷重寫 Token 估算，以及官方帳號 5 小時／一週剩餘額度（如 `5h 82% · 7d 91%`）。
- **全域開發規範連結**：
  - 執行 `am global-rules <claude|codex|agy>` 會先檢查該 Agent 官方的家目錄全域規範檔（`~/.claude/CLAUDE.md`、`~/.codex/AGENTS.md`、`~/.gemini/GEMINI.md`）：若不存在就將內建的通用規範模板複製過去；若已存在則保留不動。
  - 接著於目前專案的 `.agentmux/<agent>/` 下建立同名 symlink 指向該家目錄規範檔（修改專案內的連結檔即直接同步到該 Agent 的家目錄全域規範，不影響其他 Agent；遇既有檔案或指向不同目標的連結不會覆蓋）。
- **安全性與程序交接**：若解析出的金鑰出現在命令列參數中會立即停止啟動；`--dry-run` 會遮蔽環境變數金鑰。`am` 透過 `execvp` 將程序交給 Agent，設定僅對當次執行生效。

## 開發與授權

更多編譯、測試與發布流程請見 [CONTRIBUTING.md](CONTRIBUTING.md)。授權條款：[MIT](LICENSE)。

<details>
<summary>開發用：本機 Homebrew 安裝（tom/local/am-dev，可與正式版並存，需要 Xcode 16+）</summary>

1. 建立本機 tap（已有可略過）並新增 `Formula/am-dev.rb`（將 `WORKTREE` 換成本機路徑）：
   ```sh
   brew tap-new tom/local --no-git
   mkdir -p "$(brew --repository tom/local)/Formula"
   nano "$(brew --repository tom/local)/Formula/am-dev.rb"
   ```
   ```ruby
   class AmDev < Formula
     WORKTREE = "/Users/tom/workspace/AgentMux".freeze

     desc "AgentMux (Swift, local working tree)"
     homepage "file://#{WORKTREE}"
     head "file://#{WORKTREE}", using: :git, branch: "main"

     depends_on macos: :sequoia
     depends_on arch: :arm64

     def install
       scratch = buildpath/"swift-build"
       system "swift", "build", "--disable-sandbox", "--package-path", WORKTREE,
              "--scratch-path", scratch, "-c", "release", "--product", "am"
       bin.install scratch/"release/am" => "am-dev"
       generate_completions_from_executable(bin/"am-dev", "completion", shells: [:zsh], base_name: "am-dev")
     end
   end
   ```
2. 安裝、更新或移除（與正式版 `am` 並存，不需先移除正式版）：
   ```sh
   brew install --HEAD tom/local/am-dev     # 安裝本機版（am-dev --version 顯示 dev）
   brew reinstall tom/local/am-dev          # 改完程式碼或切分支後重新編譯工作目錄
   brew uninstall tom/local/am-dev          # 移除本機版（不影響正式版 am）
   ```

</details>
