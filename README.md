# AgentMux

AgentMux（`am`）讓你在同一個專案裡設定多個 API 閘道（Gateway），
每次啟動 Claude Code、Codex CLI 或 Antigravity CLI 時再選這次要用哪一個。

```sh
<claude|codex|agy>      # 直接啟動，使用原有設定
am <claude|codex|agy>   # 先選閘道，再進入對應 CLI
```

`am` 用 Swift 開發，支援 macOS 13（Ventura）以上版本，沒有第三方套件依賴。
要使用哪個 Agent，就先裝好對應的 CLI，確認在終端機能直接執行 `claude`、`codex` 或 `agy`。

## 安裝正式版（Homebrew）

```sh
brew install tom19830924/tap/am
am --version
```

更新正式版時，先取得最新的 tap 內容。

```sh
brew update
brew upgrade tom19830924/tap/am
```

## 第一次使用

在想使用 AgentMux 的專案根目錄執行 `am init`，跟著選單設定第一個閘道。之後可以用 `am add` 新增閘道或 Agent。

1. 選擇 `Add a new gateway` 並輸入閘道名稱。
2. 輸入服務商提供的 Base URL。
3. 選擇要用的 API 金鑰。新增閘道時預選 `Enter a new key`，按 Enter 後輸入金鑰名稱及內容。也可以沿用已有金鑰，或選 `No key needed`。
4. 選擇 Claude Code、Codex CLI 或 Antigravity CLI。

如果閘道已經存在，執行 `am add` 選擇它，再選擇尚未加入的 Agent 即可。原有的 Base URL 和金鑰會自動沿用。

如果要使用 CLI 自己的官方帳號，在第一步選擇 `Use official login`，接著直接選擇 Agent 即可。已設定的官方登入會從新增選單隱藏，所有官方登入都設定完成後，就不會再顯示 `Use official login`。

Base URL 請照服務商文件填寫。CLI 會自行接上請求路徑，第三方閘道必須支援對應的 API。

- Claude Code 使用 Anthropic Messages API（`/v1/messages`）。
- Codex CLI 使用 OpenAI Responses API（`/v1/responses`）。
- Antigravity CLI 使用 Gemini API（`/v1beta/models`）。

設定完成後，先用 `am ls` 檢查閘道和金鑰狀態。假設剛才選的是 Codex，可以這樣預覽啟動參數。

```sh
am ls
am --dry-run codex
```

`--dry-run` 只在本機預覽設定，不會啟動 Agent 或送出 API 請求。確認後執行 `am codex` 就能開始使用。

## 常用指令

```sh
am add                    # 新增閘道，或讓既有閘道支援另一個 Agent
am edit                   # 修改既有第三方閘道的 Base URL 或金鑰設定
am delete                 # 刪除閘道或個別 Agent 設定，保留 API 金鑰
am key set                # 從選單選擇要更新的金鑰
am key set my-gateway_key # 直接指定要更新的金鑰名稱
am ls                     # 列出這個專案的閘道、支援的 Agent 和金鑰狀態
am <claude|codex|agy>     # 從選單選擇閘道並啟動對應 Agent
am -g my-gateway claude   # 指定閘道 ID，跳過選單
am --dry-run claude       # 預覽啟動設定
am extension              # 設定 VS Code 的 Claude Code 擴充套件
am --help                 # 查看完整用法
```

執行 `am edit`，選擇第三方閘道後輸入新的 Base URL，直接按 Enter 可沿用現有網址。
接著選擇原有金鑰、其他金鑰、新金鑰或免金鑰，確認後儲存。
共用閘道設定的 Agent 都會套用修改，個別 Agent 的覆寫及進階設定則會保留。
官方登入和沒有共用設定的進階閘道不會出現在選單。

執行 `am delete`，先選擇閘道，再選擇要移除的 Agent。選擇 `All agents` 或最後一個 Agent 時，確認後會刪除整個閘道。
`secrets.json` 中的金鑰會全部保留，下次執行 `am add` 時仍可沿用。

執行 `am key set` 選擇金鑰後，會列出使用這把金鑰的閘道和 Agent，接著遮蔽輸入新的金鑰值，確認後儲存。
已儲存但尚未使用的金鑰，以及閘道已引用但缺少金鑰值的項目，也可以選擇。
這個指令只更新 `secrets.json` 中指定的金鑰，所有引用它的閘道下次啟動時都會使用新值。

在互動選單和遮蔽金鑰輸入時，可按 Esc、Ctrl+C 或 Ctrl+D 取消操作。

**`am` 的選項放在 Agent 名稱前面**，後面的參數會交給該 Agent。
例如要接回先前的對話，各 CLI 各自沿用原本的寫法。

```sh
am <claude|agy> --resume <id>
am codex resume <id>
```

## 專案設定

`am init` 會在目前的資料夾建立 `.agentmux/`。之後從子目錄執行 `am`，
它會往上找到最近的 `.agentmux/gateways.json`，搜尋到 Git 專案根目錄或家目錄就會停下來。

```text
.agentmux/
├── gateways.json   # 閘道、各 Agent 的設定和金鑰名稱
├── secrets.json    # 實際的 API 金鑰，檔案權限為 0600
└── state.json      # 各 Agent 上次選擇的閘道，啟動時自動記錄
```

同一個閘道可以同時支援 Claude Code、Codex CLI 和 Antigravity CLI，它們會共用閘道的 Base URL 和金鑰。

### `am` 怎麼知道要連到哪裡？

`am init` 和 `am add` 會把你在選單裡填的閘道設定寫進 `.agentmux/gateways.json`。
**跟著選單設定好就能用，不需要自己寫 JSON。**

假設你替 Claude Code 和 Codex 新增了一個叫 `my-gateway` 的閘道。下次執行 `am claude` 選它，
或直接執行 `am -g my-gateway claude`，`am` 就會從這個檔案找到對應的網址和金鑰名稱。

<details>
<summary>查看這個例子的 gateways.json 和欄位說明</summary>

```json
{
  "version": 2,
  "gateways": [
    {
      "id": "my-gateway",
      "baseURL": "https://api.example.com",
      "secretName": "my-gateway_key",
      "agents": ["claude", "codex"]
    }
  ]
}
```

- `id` 是選單裡的閘道名稱，也是 `-g` 後面要填的值。
- `baseURL` 是服務商提供的網址。
- `secretName` 是 `.agentmux/secrets.json` 裡的金鑰名稱。
- `agents` 列出這個閘道支援的 Agent。`am` 會自動產生對應的啟動參數。

如果不同 Agent 需要各自的 URL 或金鑰，可使用 `agentOverrides`。每個覆寫項目有自己的 `baseURL` 與 `secretName`，省略 `secretName` 表示免金鑰。

官方登入的閘道只需要 `id` 和 `agents`，格式如下。

```json
[
  { "id": "anthropic", "agents": ["claude"] },
  { "id": "openai", "agents": ["codex"] },
  { "id": "google", "agents": ["agy"] }
]
```

`anthropic`、`openai` 和 `google` 是官方登入專用的名稱，各自只支援自家的 Agent。
第三方閘道如需直接設定進階參數，可在 `agentConfigs` 中提供個別 Agent 的 `settings`、`args` 或 `env`。

</details>

新版僅支援 `gateways.json` 的 `version: 2` 格式。遇到舊版本時，`am` 會顯示版本錯誤，原本檔案仍會保留。

### 哪些檔案可以放進版控？

可以把只含金鑰名稱的 `gateways.json` 複製到其他專案或放進版控。
`am` 不會自動修改 `.gitignore`。如果要共用閘道設定，請自行把以下本機檔案加入 `.gitignore`。

```gitignore
.agentmux/secrets.json
.agentmux/state.json
.claude/settings.local.json
```

## 啟動時怎麼套用設定

執行 `am claude`、`am codex` 或 `am agy` 時，選單只會列出支援該 Agent 的閘道，並預選上次使用的那一個。
選好後，`am` 會把這次要用的設定交給 CLI。

| Agent | 閘道設定 | API 金鑰 |
| --- | --- | --- |
| Claude Code | 用 `--settings` 傳入 JSON，優先於 `.claude/settings.json` | 需要金鑰時透過 `apiKeyHelper` 讀取 |
| Codex CLI | 用 `-c` 指定 provider，優先於 `~/.codex/config.toml` | 透過 `env_key` 指定的環境變數讀取 |
| Antigravity CLI | 透過 `AGY_LLM_GATEWAY_URL` 指定閘道，搭配 `--settings` 與 `--no-server` 隔離當次啟動 | 透過 `AGY_LLM_GATEWAY_API_KEY` 環境變數讀取 |

使用 `am claude` 切回官方登入時，會在當次啟動停用原有的金鑰讀取指令。
切到免金鑰的第三方閘道時，會停用先前由 `am extension` 設定的金鑰指令，保留使用者自行設定的指令。

使用 `am agy` 時會自動向閘道探勘可用模型（可用 `/model` 查看），並隔離背景共用 server，避免與直接執行 `agy` 互相干擾。

如果以前替 Codex 閘道選過 `chat` 格式，請確認服務商支援 `/v1/responses`，
再用 `am add` 選擇原有閘道並確認覆寫設定。

命令列參數可透過 `ps` 查看。如果 `am` 偵測到解析出的金鑰出現在參數裡，就會停止啟動。
`am ls` 只列出金鑰名稱和狀態，`--dry-run` 會遮蔽環境變數中的金鑰值。
預覽的命令會保留實際啟動時的參數順序，必要時加上 Shell 引號以顯示參數界線。AgentMux 產生的 `--settings` 內嵌 JSON 會單獨格式化顯示。

`am` 透過 `execvp` 把目前的程序交給 Agent，終端機、Ctrl+C 和結束狀態都由 Agent 接手。
這些啟動參數只對當次執行生效。模型等其他設定仍由各 CLI 管理。

## 查看 Codex 目前使用的閘道

**Codex CLI** 可以輸入 `/status`，在 **Model provider** 查看目前的閘道。
`am add` 會用第三方閘道的名稱作為 provider ID。

## VS Code 的 Claude Code 擴充套件

VS Code 擴充套件會自行啟動 Claude Code。要替它指定閘道，請在專案裡執行以下指令。

```sh
am extension
```

選好閘道後，只有當 `ANTHROPIC_AUTH_TOKEN` 完整引用一把金鑰（例如 `${secret:my-gateway_key}`）時，
`am` 才會顯示金鑰選單並預選該金鑰。你可以直接按 Enter，也可以改選其他金鑰。

`am` 會更新專案的 `.claude/settings.local.json`，下次啟動擴充套件時生效。
這個指令只會修改兩個欄位。

- `env.ANTHROPIC_BASE_URL` 指定閘道網址。
- `apiKeyHelper` 記錄取得金鑰的指令和金鑰名稱，必要時會加上 Shell 引號。實際金鑰仍放在 `.agentmux/secrets.json`。

切回 Claude Code 自己的帳號登入時，`am` 會將 `apiKeyHelper` 設為空字串。
切到免金鑰的第三方閘道時，只會清空之前由 `am extension` 設定的金鑰指令。
如果清空了原有的指令，`am` 會印出舊值。
寫入時會保留原有的權限規則、其他環境變數和縮排。如果檔案格式有誤，`am` 會停止並提示你修正。

## 本機安裝（Homebrew）

開發期間可以用本機的 `tom/local` tap，讓 Homebrew 直接編譯 AgentMux 工作目錄中已儲存的程式碼。
包含尚未 commit 的修改和新加入的 Swift 原始碼，不需要 push。編譯環境需要 Xcode 16 以上版本。

### 第一次設定

1. 建立本機 tap。已經有 `tom/local` 的話，直接跳到下一步。

   ```sh
   brew tap-new tom/local --no-git
   ```

2. 在 tap 的 `Formula/` 目錄新增 `am.rb`。

   ```sh
   nano "$(brew --repository tom/local)/Formula/am.rb"
   ```

   把 `WORKTREE` 換成你本機的專案絕對路徑。若已有舊版 Formula，可直接用以下內容更新。

   ```ruby
   class Am < Formula
     WORKTREE = "/Users/tom/workspace/AgentMux".freeze

     desc "AgentMux (Swift, local working tree)"
     homepage "file://#{WORKTREE}"
     head "file://#{WORKTREE}", using: :git, branch: "main"

     depends_on macos: :ventura

     def install
       # HEAD supplies Homebrew metadata. Compile the saved working tree, including untracked sources.
       scratch = buildpath/"swift-build"
       system "swift", "build", "--disable-sandbox", "--package-path", WORKTREE,
              "--scratch-path", scratch, "-c", "release", "--product", "am"
       bin.install scratch/"release/am"
     end
   end
   ```

3. 正式版和本機版都叫 `am`。如果已經裝了正式版，先移除它。

   ```sh
   brew uninstall tom19830924/tap/am
   ```

4. 安裝本機版並確認版本。

   ```sh
   brew install --HEAD tom/local/am
   am --version
   ```

   Swift 會從 `WORKTREE` 指定的目錄編譯 release 版本，建置產物放在 Homebrew 的暫存目錄。
   本機版的 `am --version` 會顯示 `dev`。

### 更新

儲存程式碼或在該目錄切換分支後，在任意目錄執行一次：

```sh
brew reinstall tom/local/am
```

Homebrew 仍會用本機 `main` 的 commit 編號標示 `HEAD-…`。即使這個編號沒變，
`reinstall` 也會重新編譯工作目錄目前的內容。只改了未提交的檔案時，`brew upgrade --fetch-HEAD` 無法偵測這些變更。

### 移除或切回正式版

```sh
brew uninstall tom/local/am
```

要切回正式版，再執行 `brew install tom19830924/tap/am`。
如果 `tom/local` 還有其他工具，保留這個 tap 即可。

更多編譯、測試和發布流程請參考 [CONTRIBUTING.md](CONTRIBUTING.md)。

## 授權條款

[MIT](LICENSE)
