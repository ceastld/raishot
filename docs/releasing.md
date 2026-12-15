# 验包与发布

Windows CI 在向 `main` 推送或提交 PR 时执行全目标编译检查与核心单元测试；仅 Markdown 或 `docs/` 的修改跳过这些编译任务。两项检查都是必过门槛；Clippy 另行输出完整报告，当前的存量告警暂不阻断，失败时会在运行摘要中标明。

Release 工作流优先复用同一提交已经通过的主分支 CI。无法核实或手动验包时，并行执行质量检查和 Release 构建打包。检查和构建都通过才允许发布。发布构建由 GitHub Actions 完成，不需要在本机编译 Release。

工作流定义见 [Release](../.github/workflows/release.yml)，开发时的定向验证见[开发](development.md)。

## 手动验包

在仓库目录中使用已登录的 GitHub CLI：

```powershell
gh workflow run release.yml --ref main
```

也可在 GitHub 的 Actions → Release → Run workflow 中选择 `main`。`package_version` 可以留空，默认读取所选源码的 `Cargo.toml` 产品版本；显式填写时必须与产品版本一致。

手动运行默认只生成 Actions artifact，不创建或更新 GitHub Release，也不创建标签。当前源码中的 Cargo 版本可能与已发布的最新版本不同，验包仍按源码版本命名，不能据此重用已有发布标签。

运行成功后，从该次运行下载 RaiShot 分发 artifact，解压后取得便携 ZIP、安装包及各自的 `.sha256` 文件。核对 ZIP 的 SHA-256，检查包内三个 EXE、VC++ 与 ONNX Runtime 文件、项目和第三方许可材料及 `manifest.json`；实际运行时保持三个 EXE 的名称和相对位置不变。需要验证界面或媒体行为时，在合适的真实 Windows 桌面上使用这份包。

托管 CI 的编译、测试与 CLI 启动检查不等于 GUI／GPU 验收；真实桌面交互、HDR、混合 DPI 和音视频设备等范围仍需按本次改动另行记录。

## 安装包

每次发版同时提供便携 ZIP 和安装包 `RaiShot-X.Y.Z-setup-x64.exe`。安装包由 [installer/raishot.iss](../installer/raishot.iss) 用 Inno Setup 编译。CI 会按固定版本下载 Inno Setup 并校验 SHA256，然后把便携 ZIP 重新展开作为安装文件，因此两种包的程序文件逐件相同。

| 项 | 约定 |
| --- | --- |
| 范围 | 只装给当前用户，不需要管理员权限；默认目录 `%LOCALAPPDATA%\Programs\RaiShot`。安装目录不能与数据目录 `%LOCALAPPDATA%\RaiShot` 重叠 |
| 入口 | 开始菜单快捷方式运行 `raishot.exe --tray`，桌面快捷方式可选；在 HKCU 的 App Paths 登记 `raishot.exe`；可选把安装目录加入用户 PATH，以便直接使用 `raishot-cli` |
| 开机启动 | 只在首次安装时提供，默认勾选。写入格式与 `src/autostart.rs` 相同；升级时不改动，以用户在设置中的选择为准 |
| 升级 | 固定 AppId，覆盖原目录。安装前用新包里的 `raishot.exe --exit` 请本会话托盘（安装版或便携版）正常退出，仍占用文件的进程交给 Restart Manager 处理 |
| 卸载 | 先 `--exit`，再删除程序、快捷方式、App Paths 和 PATH 项。只删除指向本安装目录的启动项。用户数据默认保留，交互卸载时可选择删除；静默卸载一律保留；“图片”中的截图不删 |

`raishot.exe --exit` 等同于托盘菜单“退出”，最多等待 20 秒。退出码 0 表示已退出或没有托盘在运行，1 表示超时，2 表示请求失败。

静默安装使用 `/VERYSILENT /SUPPRESSMSGBOXES /NORESTART`，可用 `/TASKS="autostart,desktopicon,clipath"` 选择附加项，静默安装后不会自动启动托盘。CI 在临时目录完成一次静默安装和卸载，核对 CLI、启动项、App Paths 和 PATH 的写入与清理。

安装包暂未签名，首次运行可能出现 SmartScreen 提示。需要签名时，在“构建安装包”步骤之后对 EXE 签名，再生成校验文件。

## 准备正式版本

选择从未发布过的新版本。下面的 `X.Y.Z` 是占位符，操作前替换为本次版本：

1. 修改根 `Cargo.toml` 的 `[package].version`。
2. 同步 `Cargo.lock` 中 `name = "rustshot"` 对应的根包版本；不要全局替换其它依赖的版本号。
3. 将本次更新整理到 `CHANGELOG.md` 中对应的 `## X.Y.Z` 节，写明实际改动与必要的验证边界。
4. 按贡献要求将以上改动一并推送到 `main`。CI 比较整次推送前后的产品版本，三段数字版本递增且说明完整时登记发布请求。PR 只校验。若本次需要暂缓发布，在最后一条提交信息中加入 `[skip release]`。
5. CI 通过且提交仍是 `main` 最新提交时，[Auto Release](../.github/workflows/auto-release.yml) 会创建 `vX.Y.Z` 并从该标签启动 Release。分别确认 CI、Auto Release 和 Release 的结果，无需再推标签。

Release 核对标签、Cargo 版本与更新记录，检查和打包通过后创建草稿。上传安装包、便携包及各自的校验文件后，核对四个远端资产的名称、状态、大小与 SHA-256，再公开草稿。

## 同步检查更新清单

客户端优先读取 [RaiShot 公开版本清单](https://update.alinko.cc/raishot/version.json)。清单无效、不可用或版本未高于本机时，会查询 [GitHub 最新正式 Release](https://github.com/ceastld/raishot/releases/latest)。客户端按三段数字比较版本，并校验产品身份、正式发行状态与官方附件地址。

用户选择更新后，客户端重新确认选中的版本，对照发布附件的 SHA-256 和清单中的长度、摘要校验便携 ZIP。普通目录通过安装助手替换受管文件，保留用户数据和安装器登记。版本目录另行核对包内文件名、长度和摘要，保留动作包标识。若更改发布包内容，需同步核对两种安装路径允许的文件集合。新版托盘完成初始化后写入版本回执，启动失败或等待超过 45 秒时尝试回退。

可用 `cargo test --locked --lib update_public_package_download_and_verify -- --ignored` 从公开清单下载当前正式包，验证版本目录的解压与校验流程。测试只在临时目录准备文件，不启动下载的程序。正式发版前仍需在真实桌面验证更新前后的托盘、快捷键和开机启动项。

GitHub Release 和四个附件公开后，[版本清单服务](https://github.com/ceastld/app-updates) 校验安装包、便携包及各自的 SHA-256 附件，再生成并部署版本清单。配置 RaiShot 仓库的 `APP_UPDATES_DISPATCH_TOKEN` Secret 后，工作流会立即发送 `release-published` 通知。凭据只需对清单仓库具有 Contents 写权限。

[RaiShot 补同步](https://github.com/ceastld/app-updates/actions/workflows/reconcile-raishot.yml) 计划在每小时第 17 和 47 分钟运行，不依赖跨仓凭据。清单有变化或线上版本落后时，它会调用原部署流程，仅同步 RaiShot。未配置即时通知或通知失败时，可查看补同步和后续部署结果。发布与清单生效之间可能有延迟。

通知可重跑对应的失败任务，也可在清单仓库手动运行部署工作流，选择 `product=raishot` 同步已经公开的最新正式版本。

## 同步发布 Quicker 动作

RaiShot 可独立发布。需要同时更新已有 Quicker V2 分享时，再执行以下步骤。账号写回和分享更新使用令牌 API，无需启动 Quicker.exe。上传依赖包仍需单独配置发布 CLI。

新建 `cea.rustshot` 依赖时，`package-quicker.ps1` 默认使用根 `Cargo.toml` 的产品版本。手动指定的 `-PackageVersion` 也须与之相同。打包不会提高动作源中的最低依赖版本。

正式发布时，先用发布页的 SHA-256 核对便携 ZIP，再将它解压到空目录。将该目录传给 `-SourceDirectory` 并加 `-RequireSourceManifest`。脚本要求来源清单为 `rustshot`、`windows-x64`，包版本和产品版本均须与当前产品一致。三个 EXE、四个 VC++ DLL 和两个 ONNX DLL 在暂存后按清单逐个核对大小和 SHA-256。运行库默认取自解压目录，显式指定的替代文件也必须匹配。清单只能证明文件与清单一致，仍需核对下载的 ZIP。

本地开发目录没有清单时，可以省略 `-RequireSourceManifest`，继续使用显式指定或自动查找的运行库。有清单时始终校验。使用 `pwsh ./Tools/verify-package-version.ps1` 和 `pwsh ./Tools/verify-next-package.ps1` 可离线检查来源和待发布 ZIP 的拒绝条件。

复用 `-PreparedZip` 时，清单的 `package_version` 和 `product_version` 必须都是与 `-PackageVersion` 完全相同的三段版本字符串。旧版包按指定版本核对，允许工作区已经升级。若有差异，请检查来源 Release 和对应产物，勿改写清单或覆盖已发布的包。

1. 运行 `pwsh ./quicker/Publish-Dependency.ps1 -PackageVersion <版本> -SourceDirectory <已核对的便携包解压目录> -RequireSourceManifest`，复用本版程序和运行库，生成同版本的 `cea.rustshot` 依赖。
2. 使用 `quicker/Publish-Dependency.ps1 -PackageVersion <版本> -PreparedZip <Quicker包路径> -Upload -Public` 上传公开依赖，确认匿名完整回下载的大小与 SHA256 一致；结果未知时先查线上状态，不重复上传。
3. 同步 `quicker/action/data.json` 与 `program.source.yaml` 的 `package_version`，补充 `quicker/release-notes/<版本>.md`，运行 `quicker/Test-Action.ps1` 与 `quicker/Test-ActionMetadata.ps1`。
4. 按[令牌更新示例](../quicker/README.md#用令牌更新已有-v2-动作及分享)调用 `Update-AccountAction.ps1 -Backend Api`。分别传入账号动作 ID、对应的分享 ID 和本版说明。预览时确认目标、依赖版本和修改项，再用同一组参数加 `-Apply -Publish -ExpectedPlan $preview.plan`。
5. 确认回执中的分享修订已递增，核对公开页和本版说明。若结果未确认，先核对账号与分享状态，避免重复提交。无需再用 V1 发布同一份分享。
6. 更新[动作版本说明](../quicker/README.md)。在有客户端的测试机上等待同步后，用原动作的 `verify` 参数检查依赖下载和完整校验。该检查不会启动 RaiShot。

## 失败与重跑

暂缓、主分支已前进或检查失败后另推了修复提交时，确认目标提交已通过 CI 且标签不存在，再为该提交手动推送匹配标签。已有标签但未启动发布时，先核对标签提交及现有任务，再运行 `gh workflow run release.yml --ref vX.Y.Z -f publish=true`。自动流程不会移动或重复发布已有标签。

先查看失败步骤的日志，再重跑失败的任务。标签和源码相同的失败运行可以重跑；工作流会校验已有同名资产的大小与 SHA-256，一致时复用，不一致时停止。草稿缺少的资产可以补传；已公开版本缺少资产时停止，不能覆盖或补改已发布内容。上传中断留下的草稿只在材料完整且校验通过后发布。

修复源码或改变包内容后，使用新的版本和标签；不要移动、删除重建或重用旧发布标签，也不要手工替换已发布的同名包来掩盖差异。

工作流使用 GitHub 自动提供的 `GITHUB_TOKEN`，发布任务声明所需的 `contents: write` 权限，无需另建 PAT 或把个人令牌保存为发布 Secret。本地执行 `gh workflow run` 则使用 GitHub CLI 当前登录账号的仓库权限。
