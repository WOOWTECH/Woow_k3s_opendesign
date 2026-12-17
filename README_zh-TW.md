# Woow OpenDesign（PaaS 版鏡像）

[English](README.md) · [來源與同步方式](MIRROR.md)

這個 repo 是 **WOOW PaaS 平台上 OpenDesign 雲端服務的唯讀鏡像**。
[`scripts/sync-from-gitea.sh`](scripts/sync-from-gitea.sh) 從內部 Gitea
（`git-prod.woowtech.io`）同步已審查的原始碼。

> ⚠ 請不要直接改這裡的 `image/`、`console/`、`chart/`，下次同步會被覆蓋。

## 內容

| 目錄 | 內容 | 來源 |
|---|---|---|
| [`image/`](image/) | OpenDesign 主程式 image | Gitea `woow-paas/paas-odoo-ci` 的 `open-design/` |
| [`console/`](console/) | Console image（ttyd 網頁終端＋Flask 管理頁） | Gitea `woow-paas/paas-odoo-ci` 的 `open-design-console/` |
| [`chart/`](chart/) | 每個租戶一套的 Helm chart | Gitea `woow-paas/woow-paas-charts` 的 `charts/open-design/` |

目前版本與對應的來源 commit 見 [MIRROR.md](MIRROR.md)。

## 版本

| 元件 | 版本 |
|---|---|
| OpenDesign | **0.24.1**（從 Woow fork `woow-od-v0.24.1-w2.13` 建出的 `open-design-core`，PaaS 外殼疊在上面；digest 釘死） |
| Claude Code | **2.1.296** |
| Codex | **0.162.1** |
| Pi | **1.1.0** |
| OpenCode | **1.18.33** |
| Agent Connect | **0.3.2**（內建官方 Paseo **0.17.5** runtime，可連官方 Paseo、Woowtech Smart、Apporo Smart） |
| Chart | **0.5.14** |

Terminal、MCP Server、Agent Connect 和 Omnigent 共用桌面側邊欄及手機選單。從 Terminal 切換外掛時會開啟新分頁，保留原本的終端連線。

Terminal 顯示連線狀態，並提供複製、清除畫面和全螢幕操作。Agent Connect 分別標示工具是否可用與帳號是否已授權。Omnigent 的卡片和側邊欄間距與其他外掛一致。

Agent Connect 0.3.2 支援 Claude Code 授權及 Codex 裝置登入。裝置碼請在 ChatGPT 官方頁面輸入。已設定的帳號須確認後才能重新登入。手機橫向也能使用收合選單。

核心（`image/Dockerfile.core`）最後一步是 build 時的檢查：Claude Code、Codex、Pi 與 OpenCode 版本必須完全相符、
所有工具都要在 PATH 上，任何一項不符 build 就會失敗，不會產出有問題的 image。

## 在 PaaS 上怎麼運作

- 使用者在平台 `/woow` 建立 open-design 服務後，operator 會在該工作區的 namespace 裝一套 chart。
- 每個服務有兩顆磁碟：資料（`/app/.od`）與 home（`/home/opendesign`，存 Claude 登入狀態與 OpenCode 設定）。
- 對外網址是平台配發的子網域，經 Cloudflare Tunnel 連進來。

### 登入與帳密管理

- OpenDesign 主程式只聽 `127.0.0.1`，外部只能經過同一個 pod 裡的 **nginx 驗證代理**（HTTP basic auth）進入。
- **ttyd 網頁終端與 console 管理頁使用同一組帳號密碼。**
- 帳號與密碼都可以在平台的服務頁 **「Admin Credentials」** 自行修改：
  - 帳號：1–64 字元（英數字與 `. _ @ -`）
  - 密碼：可選「平台隨機產生」（只顯示一次）或「自行設定」（12–128 字元、不含空白）
  - 存檔後主程式與 console 會重啟，約一分鐘後生效
- 選填的 API Key（Anthropic、OpenRouter）在服務的「設定」頁填寫，存在 Kubernetes Secret。

## CI

[`.github/workflows/ci.yml`](.github/workflows/ci.yml) 只做驗證、**不發佈**：

- `helm lint` 和 chart 內建測試，其中三項依賴原始 repo 的目錄或歷史，只在 Gitea 執行
- 建置兩個映像。主程式外殼使用 `OD_CORE` 指定的公開核心與 digest，建置後執行下方的離線測試。

Gitea 在人工核可後發佈正式映像，chart 則從 main 分支發佈。

### Pi 上線與 OpenCode 相容性

當使用者在網頁填寫自己的 API 金鑰，預設由 Pi 執行對話。API 代理代號仍是
`byok-opencode`。首次送出若尚未收到代理紀錄，網頁會補查一次，取消後就停止送出。
管理員可依 [MIRROR.md](MIRROR.md) 核對版本來源，以及 PaaS 外殼和共用核心各自核可的 digest。

- `python3 scripts/test-byok.py` 用 Helm 與 yq 驗證預設值和設定變更後的重新部署。
- `python3 scripts/test-byok.py --image woow-open-design-daemon:ci` 以兩個獨立容器測試 Pi 預設對話和 OpenCode 離線回退。

若要切回 OpenCode，將 `config.extraConfig.OD_BYOK_RUNTIME` 設為 `"opencode"` 再重新部署。
若只切換 BYOK，保留受管理代理的 `agentDefaults.defaultAgent` 原值（通常為 `auto`）。
離線回退另會停用 OpenCode 外掛和工具事件，完整設定請見 [映像指南](image/README.md)。

## 重新同步

```bash
scripts/sync-from-gitea.sh                # 兩個來源都取 main
scripts/sync-from-gitea.sh <ci-ref> <charts-ref>
```

需要能讀取 Gitea 上的兩個 repo。

## 舊版（單機 k3s chart）

之前在 `pi-agent-woow` namespace、透過 Nginx Proxy Manager 對外的單機版（OpenDesign 0.21.1，
`od-woow-k3s.woowtech.io`）保存在 [`legacy/k3s-single-instance`](../../tree/legacy/k3s-single-instance)
分支與 `v2.0.1` tag。該部署已於 2026-09-29 搬進 PaaS 平台。

## 授權

[MIT](LICENSE)
