# RaiShot Quicker 集成

动作只负责命令路由、下载与校验、启动独立 RaiShot。V1/V2 共用 `cea.rustshot` 原生 EXE 包；目标电脑不需要维护工具或额外的 .NET 桥接包。

动作源名称为“**raishot**”。默认点击直接框选，右键提供“区域截图”“启动托盘”“检查程序文件”。支持参数 `region`、`tray`、`verify`，显式参数优先；`verify` 只下载和校验，不启动程序。线上当前为 RaiShot **0.4.18**，见[本版更新](release-notes/0.4.18.md)与[动作分享链接](https://getquicker.net/Sharedaction?code=8cb3e0ee-148d-4879-51f3-08df2d739eae)。

程序包、OCR 与表格模型的来源、下载量、缓存和下载保护见[下载说明](DOWNLOADS.md)。

动作使用 `raishot.exe`／`raishot-gpui.exe`／`raishot-cli.exe`，导入文件为 `RaiShot.v1.json`／`RaiShot.qka`。升级前请正常退出旧托盘，再点击动作启动新版；V2 账号动作更新后由客户端同步拉取。开发验证可显式使用 `-DevDirectory`。

维护已有 V2 账号动作使用 `Update-AccountAction.ps1`。默认预览，显式 `-Apply` 才写回账号，之后由 Quicker 同步拉取。`-MetadataOnly` 仅同步外观和右键菜单，适合新包发布前改名。新草稿仍使用原生 MCP，V1 保留 `install-quicker-action.ps1 -Backend V1 -WorkspaceRoot <工作区>` 适配。

## 用令牌更新已有 V2 动作及分享

在本机启动 Quicker Next 的 `npm start`，用凭据管理器注入 `QUICKER_ACCOUNT_TOKEN` 账号访问令牌。默认服务为 `http://127.0.0.1:5088`。也可用 `node cli.mjs serve --api-only` 启动独立接口，调用端设置 `$env:QUICKER_NEXT_SERVER = 'http://127.0.0.1:5089'`。此方式无需 Quicker.exe，也不导出账号正文。

下例在 RaiShot 项目根执行，`$actionId` 为账号里的动作 ID，`$shareId` 为已有分享 ID，`$notes` 为本次更新日志。

```powershell
$params = @{ Backend = 'Api'; ActionId = $actionId; SharedActionId = $shareId; ChangeLog = $notes }
$preview = ./quicker/Update-AccountAction.ps1 @params | ConvertFrom-Json
$preview.items
$preview.actions
# 确认依赖已可下载且预览正确后，写回账号并更新已有分享
./quicker/Update-AccountAction.ps1 @params -Apply -Publish -ExpectedPlan $preview.plan
```

建议用 `-ExpectedPlan` 固定已审阅的计划。直接传 `-Apply -Publish` 且未指定计划时，脚本先做一次只读预览，再按返回的计划提交。预览失败时尚未开始写入。若提示更新未确认，账号可能已写回，请先核对账号和分享修订。脚本不会把旧修订当作发布成功，也不会自动重试。可运行 `pwsh -NoProfile -File ./Tools/verify-account-version.ps1` 离线检查版本规则与回执校验。

**账号已确认，分享中断时只续发**

首次发布可在上例的发布命令末尾加 `-ProgressOut $record`。`$record` 指向仓库外普通本地目录下的新文件，例如 `D:\发布记录\raishot-本次发布.json`，目录须已存在。脚本在发出写请求之前独占创建记录，多个进程使用同一路径时只有一个能提交。只读预览不会创建文件。记录不含令牌、动作正文和更新说明。请保管好原文件，勿编辑或使用来历不明的记录。

- `unconfirmed` 表示没有收到可信的完成或中断回执。脚本会在提交前先写入此状态，不能用它续发。
- `published` 表示已确认新的分享修订，记录含动作 ID、分享 ID 和新修订号，无需再发。
- 含 `progress` 的记录表示服务端已确认账号修订，并给出了待发布条件。只有这种记录可用于续发复核。若含 `pendingShare`，分享请求可能已经到达远端。

发生中断后先查看远端分享及本版说明。若已经发布、仍无法确认上次提交结果，或未生成有效记录，请停止提交。需要复核时用原来的 `$params`（同一账号动作 ID、分享 ID 及逐字相同的更新说明，含换行）运行以下只读命令。

```powershell
$fresh = ./quicker/Update-AccountAction.ps1 @params -ResumeFrom $record | ConvertFrom-Json
$fresh.actions
$fresh.items
```

确认分享尚未更新、目标正确且所有条目的 `changes` 都为空，才执行续发。下例中 `$nextRecord` 必须指向另一个新文件。也可省略 `-ProgressOut $nextRecord`，此时不会记录本次提交结果。

```powershell
./quicker/Update-AccountAction.ps1 @params -ResumeFrom $record -Apply -Publish -ExpectedPlan $fresh.plan -ProgressOut $nextRecord
```

续发会再次只读核对新计划、账号和子程序修订、分享修订、元数据版本与发布正文摘要。任一不符即停止。续发不读取本地动作源，不提供修改指令，不能混用 `-MetadataOnly`、`-UpdateIcon`、本地源或输出目录和旧 CLI。不要复用首次发布的计划。

再次中断后，先核对远端结果。新记录只有在账号未变且全部续发条件仍与原记录一致时才能继续复核。旧文件不会更新，不能用它推断后续提交的结果。没有新记录、记录损坏或结果仍不明时，切勿直接重发。

**仅更新账号及其他选项**

仅改账号可省略分享 ID 和更新日志，使用 `-Apply`。脚本核对 `package_name`、合并变量、保留已有 `launch_mode` 和用户图标。显式 `-UpdateIcon` 才采用源图标。分享页原有文案与可见范围保持不变。无令牌时普通账号操作仍可使用旧 CLI，`-Backend Cli` 可显式选择它。API 调用失败后不会切换后端。

读取动作源时，`data.json` 与 `program.source.yaml` 必须各自只声明一次 `package_name` 和 `package_version`，两边的文本默认值须一致。包名必须是 `cea.rustshot`。即使两份源同时误填便携包名 `rustshot`，脚本也会在请求账号或导出动作前停止。

更新已有动作默认保留用户当前图标；显式传入 `-UpdateIcon` 才替换为动作源的图标。新建动作直接使用动作源图标。

Release 默认由 [GitHub Actions](../.github/workflows/release.yml) 构建：手动运行填写 `package_version` 后生成可下载的便携包产物；推送对应版本标签才创建 GitHub Release。CI 要求标签／输入版本与根 Cargo 版本一致，新建 Release 优先采用 `CHANGELOG.md` 对应版本的小节。日常开发使用 Dev 增量构建，构建与验证约定见[开发文档](../docs/development.md)。

正式更新前，先按[依赖发布步骤](../docs/releasing.md#同步发布-quicker-动作)核对便携包并上传依赖。上传使用已登录的发布 CLI，和上面的账号令牌分开配置。同版本内容不同会停止，不覆盖远程文件。

离线验证：`pwsh ./quicker/Test-Action.ps1`。项目开发入口见[文档索引](../docs/README.md)，功能差距和后续工作见[开发路线](../docs/roadmap.md)。

版本变化见[更新记录](../CHANGELOG.md)，动作页面内容见[动作说明源](SHARE.md)。发布后分别验证账号同步、程序下载、长时间闲置后的触发和跨账号完整安装。

## 动作流程

动作先查找隐藏托盘：已运行时，`region` 先向该窗口所属 PID 授予前台权限，再 PostMessage；`tray` 直接结束，不访问依赖目录、不查询进程路径、不创建启动进程。未运行或手动 `verify` 时，才使用 V1/V2 共有的 `sys:dependencycheck` 下载并复用 `cea.rustshot` 缓存；未运行时启动 `raishot.exe`，完整清单及 SHA256 校验仅在 `verify` 时执行。动作没有 C# 编译步骤。默认直接框选，首次启动也会截图；可用 `launch_mode` 或显式 `tray` 参数改为仅启动托盘。

窗口消息本身不会传递前台权限。授权表达式通过宿主已加载的 `Quicker.3rd` 公开互操作入口调用 `AllowSetForegroundWindow`，仅授权找到的托盘 PID，托盘再授权本次截图工作进程；不向所有进程授权，不模拟输入，不加载额外 DLL。宿主没有该入口或 Windows 拒绝授权时，继续原消息路径，由截图窗口核验实际焦点。此入口已在 V1 1.45.5 实测；V2 源声明同步，但其运行时授权能力仍需单独验证。

RaiShot 使用同一个原生 EXE 包，动作只使用 V1/V2 共有内置步骤；目标电脑只需 Quicker 和包内文件，运行不需要 MCP、RPC 插件或额外 .NET 宿主。`raishot-gpui.exe --region` 保留为手动直接启动入口。动作复用现有托盘，与程序自身的单实例行为一致；升级程序需先正常退出旧托盘，再启动动作。

测试目标为 Windows 10/11 x64 和可用 D3D11；HDR 截图转换为 sRGB。VC++ 运行库在应用同目录部署；截图不需要在目标电脑安装 Rust、编译工具或独立 .NET 运行时。Quicker 动作本身运行于 Quicker。录屏使用系统 Media Foundation，Windows N 需安装媒体功能包；OCR 模型与字典按需下载。打包入口读取已构建的三个 EXE，不会自行修改或重新编译程序。

## 可选的本机开发与安装

只有在本机新建草稿或测试旧版兼容时才需要安装入口。更新已有 V2 分享可跳过本节。

```powershell
# 在项目根目录执行，默认优先本机已启用的 V2 原生 MCP
.\install-quicker-action.ps1
# V1 开发机的次要入口：
.\install-quicker-action.ps1 -Backend V1 -WorkspaceRoot <工作区>
```

`package-quicker.ps1` 默认使用根 `Cargo.toml` 的产品版本，输出 `dist/quicker/RaiShot.<版本>.0.zip`。新建 `cea.rustshot` 包时，显式指定的三段版本也须与产品版本相同，打包不会修改动作源中的最低依赖版本。依赖包自动包含项目许可、第三方声明及随附许可证，无需另传 `-IncludeProjectNotices`。三个 EXE、运行库、`manifest.json` 与说明均在 ZIP 根目录。脚本禁止覆盖同版本的不同内容。

`-Backend Auto` 为默认：本机原生 MCP 配置已启用时选择 V2，未配置/禁用时选择 V1；也可显式指定 `V2` 或 `V1`。选择 V2 后遇到错误不会在写入一半时切换另一个实例。V2 通过原生 MCP 打开/创建暂存动作、编辑 Source YAML 与文件后保存，更新已有文件先读取再作最小文本修改。MCP 凭据只在本机读取，不随包或动作分发。新动作保存在暂存区；未指定场景时由用户在 Quicker 选择“保留到…”。

V1 使用已安装的 qkrpc CLI；临时编辑副本在 Workspace 的 `.tmp/rustshot-action/`。传入 `-ActionId` 更新本脚本此前创建的动作时，必须选择对应实例的 `-Backend`。V1 先导出并绑定 `editVersion`；V2 使用原生暂存区版本/冲突流程。

V1 入口同时导出 `dist/quicker/RaiShot.v1.json`（完整兼容动作）和 `RaiShot.qka`（V1 设计器正文）。另一台电脑在 Quicker 空白位置右键选择“导入动作”，选择 `.v1.json`；V1 直接使用，V2 官方入口将其转成结构化动作。文件中的校验已内嵌，不需要复制本机开发脚本。V2 原生入口另外保存 `dist/quicker/RaiShot.source/` 源副本和 `RaiShot.v2-local.json` 本机收据；收据不是动作导入文件，也不是 V2 原生 JSON 导出。

V2 主维护源为 `quicker/action/program.source.yaml`、`info.yaml`；V1 适配源为 `data.json`。两者共用手动检查使用的 `files/validate-package.value.txt`。改包名/版本、变量或步骤时必须同步两份声明，更新兼容导入文件并核对共有流程；不要把临时单版改动误称为两版兼容。`.value.txt` 是含 `$=` 的完整参数值，不能改回 `.eval.cs` 后缀（后者的原生资源 lint 只接受无前缀 C#）。

### 本机 Dev 动作

日常调试先将 Debug 三个 EXE 及所需运行库复制到独立运行目录，再更新本机 V1 动作：

```powershell
pwsh ./install-quicker-action.ps1 -Backend V1 -WorkspaceRoot <工作区> -ActionId <本机动作GUID> -DevDirectory <开发运行副本目录>
```

开发动作跳过远程依赖下载，热托盘通知与冷启动流程保持一致；`verify` 只检查本地三个 EXE 是否存在，不要求发布清单，也不启动程序。可加 `-VerifyOnly` 在安装后执行该检查。导出默认放在 `target/quicker-action/dev/`，自定义输出也须位于本项目 `target/`；这些文件含本机路径，仅供本机使用。该参数必须显式指定 `-Backend V1`，不应用到 V2 或账号动作；不能直接指向 `target/debug/` 或 `target/release/`，以免锁住编译产物。正式 Release 与依赖包后续走 CI。

## 分发依赖

按[发布说明](../docs/releasing.md#同步发布-quicker-动作)核对便携 ZIP 后解压到空目录。用 `-RequireSourceManifest` 创建依赖，防止误用旧版或混入其他构建的程序和运行库。复用已准备的依赖时只传 `-PreparedZip` 和对应版本，不再读取来源目录。

```powershell
# 只准备并核验新包
pwsh ./quicker/Publish-Dependency.ps1 -PackageVersion <新版本> -SourceDirectory <已核对的便携包解压目录> -RequireSourceManifest
# 手动核对结果后，上传同一份依赖 ZIP
pwsh ./quicker/Publish-Dependency.ps1 -PackageVersion <新版本> -PreparedZip <依赖包路径> -Upload -Public
```

省略 `-Public` 时上传私有依赖；依赖文件的下载地址仍不应作为保密存储使用。动作账号更新、公开分享和 GitHub Release 分别执行、分别验证，不把打包成功当作全部发布成功。

`Publish-Dependency.ps1` 新建包默认输出到 `dist/quicker/releases/<版本>/RaiShot.<版本>.0.zip`。复用 `-PreparedZip` 时按[发布说明](../docs/releasing.md#同步发布-quicker-动作)核对包内版本。依赖可下载并核验后，再同步 V1/V2 动作源中的 `package_version`，保持包名 `cea.rustshot` 不变。

### 从已准备的依赖包导出 Next 清单

在 RaiShot 仓库根目录运行以下命令。示例使用 `cea.rustshot` 依赖 ZIP，请将版本与文件名换成实际值。GitHub 上同名的 `rustshot` 便携包不适用。

```powershell
pwsh ./quicker/Publish-Dependency.ps1 -PackageVersion 0.4.18 -PreparedZip ./RaiShot.0.4.18.0.zip -NextPackageOut ./raishot.next.json
```

`-NextPackageOut` 只用于离线核验已有包，不能与 `-Upload` 或 `-Public` 合用。脚本会核对包内清单、文件、运行库和已有的 `.sha256`，输出目录需已存在。它只创建指定的新文件，不覆盖旧文件、不生成校验文件，也不修改账号或动作。省略此选项时仍按原流程准备或上传依赖。

导出的 UTF-8 JSON 仅在 `rai` 下包含 `schema_version`、`package_name`、`package_version`、`product_version` 和 `architecture`。可将文件传给 Quicker Next 的 `update-manifest --package` 或在网页清单预览中选择。预览将所选版本作为动作最低依赖版本，保存前还需独立确认该包的来源和可下载状态。

Quicker 缓存位于系统“文档”目录的 `Quicker/_packages/cea.rustshot/<三段版本>/`。依赖步骤使用最低版本，并优先选择已有的较新版本；动作检查清单的包名、架构、版本与每个必需文件的大小及 SHA256，避免缺件或文件混用。这是完整性检查，不是发布者数字签名。不要覆盖同版远程包来期待所有电脑刷新缓存。

维护用 `verify` 参数只下载和检查依赖，不启动截图。V1/V2 的 `-VerifyOnly` 应将输出指向项目内的 `target/qa/`，检查实际执行日志，并确认正常动作源保持原有启动条件。已有缓存验证、联网首次下载、异机运行和截图界面是不同验证范围，应分别记录。
