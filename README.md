# 个人 Scoop Bucket

一个支持**类 Obtainium 一键添加 GitHub 应用**、**每天自动更新**与**手动强制更新**的 Scoop 软件源仓库。

## 1. 添加本仓库到 Scoop

将本仓库推送到你的 GitHub 账号后，在本地执行：

```powershell
scoop bucket add my-bucket https://github.com/<你的用户名>/<仓库名>
scoop install my-bucket/<应用名>
```

## 2. 添加应用（支持本地脚本 & GitHub 网页两种方式）

### 方式 A：本地命令行一键添加

需要 PowerShell 7（`pwsh`）：

```powershell
# 直接传入 GitHub 仓库链接、Release 链接或 owner/repo
pwsh ./bin/add-app.ps1 https://github.com/jqlang/jq

# 可选参数：自定义应用名 / 正则筛选资产 / 指定可执行文件 / 持久化目录或文件 / 自定义或跳过开始菜单快捷方式 / 覆盖已有配置
pwsh ./bin/add-app.ps1 https://github.com/owner/repo -Name myapp -AssetPattern "win64.*\.zip$" -Bin "myapp.exe" -Persist "data,config.json" -ShortcutName "My App" -Force
# 如无需创建开始菜单快捷方式，可传 -NoShortcut
```

> 提示：默认会为检测到的可执行文件自动生成 Scoop `shortcuts`（开始菜单快捷方式）；`-Persist` 也支持在 GitHub Actions 网页端表单中以逗号分隔填写（如 `data,config.json`）。若遇到 GitHub API 匿名限流（60 次/小时），可在运行前设置环境变量 `$env:GITHUB_TOKEN = "<your_token>"`。

### 方式 B：GitHub 网页端一键添加

1. 打开仓库的 **Actions** 页面，选择 **Add App from GitHub**。
2. 点击 **Run workflow**，粘贴 GitHub 链接（其他字段按需选填）。
3. 工作流会自动生成 `bucket/<app>.json` 并直接提交到 `main` 分支。

### 删除不需要的应用

1. 打开仓库的 **Actions** 页面，选择 **Remove App from Bucket**。
2. 点击 **Run workflow**，填入要删除的应用名（支持单个或逗号分隔批量删除，带或不带 `.json` 后缀均可，如 `anich,tai`）。
3. 工作流会校验名称与文件存在性后执行 `git rm` 并提交推送到 `main` 分支。

## 3. 自动更新与手动强制更新

- **每日自动更新**：`.github/workflows/excavator.yml` 每天 UTC 02:17 与 14:17（北京时间 10:17 与 22:17，避开整点高峰双保险执行）自动检测 `bucket/` 下所有应用的最新版本并提交到 `main` 分支。
- **手动强制更新**：进入仓库 **Actions -> Excavator -> Run workflow**：
  - 勾选 `force_update`（默认开启）时，会通过 `SPECIAL_SNOWFLAKES` 触发 `checkver -ForceUpdate` 强制重新检测并刷新 manifest。
  - `app` 留空表示强制更新全部应用（`*`），填写单个应用名（如 `anich`）表示仅强制更新该应用。

## 4. 首次推送到 GitHub 后的必做配置

在 GitHub 仓库页面打开 **Settings -> Actions -> General -> Workflow permissions**，确认勾选 **Read and write permissions**，以便自动更新与网页添加工作流可以向 `main` 分支推送提交。

## 5. 本地校验脚本（需本机已安装 Scoop）

```powershell
pwsh ./bin/checkver.ps1 *        # 检查版本更新
pwsh ./bin/checkhashes.ps1 *     # 校验下载哈希
pwsh ./bin/formatjson.ps1 *      # 按 Scoop 规范格式化 JSON
```
