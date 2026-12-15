#requires -Version 7.0
<#
.SYNOPSIS
预览或更新已有 V2 账号动作。仅 -Apply -Publish 一起使用时更新已有分享。
完整同步以源码声明的依赖版本为下限，保留账号中已单独升级的更高版本。
.PARAMETER MetadataOnly
仅更新外观和右键菜单，保留现有依赖版本、变量和执行步骤。
.PARAMETER UpdateIcon
显式采用动作源图标；默认保留账号动作的现有图标。
.PARAMETER ProgressOut
发布或续发前独占创建新记录。只有确认账号修订且收到完整待发布条件的记录才可续发。
.PARAMETER ResumeFrom
只复核已保存的动作，不加载动作源。确认续发时另传 -Apply -Publish 和本次复核的新计划。
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][guid]$ActionId,
    [string]$SourceDirectory = (Join-Path $PSScriptRoot 'action'),
    [string]$OutputDirectory = (Join-Path (Split-Path $PSScriptRoot -Parent) 'target/quicker-action'),
    [string]$QuickerCli = '',
    [switch]$MetadataOnly,
    [switch]$UpdateIcon,
    [switch]$Apply,
    [ValidateSet('Auto', 'Api', 'Cli')][string]$Backend = 'Auto',
    [guid]$SharedActionId,
    [string]$ChangeLog,
    [switch]$Publish,
    [string]$ExpectedPlan,
    [ValidateNotNullOrEmpty()][string]$ProgressOut,
    [ValidateNotNullOrEmpty()][string]$ResumeFrom
)
$ErrorActionPreference = 'Stop'
function Get-RaiShotVersionFloor([object]$Value) {
    if ($Value -isnot [string] -or $Value -cnotmatch '\A(?:0|[1-9][0-9]{0,9})(?:\.(?:0|[1-9][0-9]{0,9})){2}\z' -or
        ![version]::TryParse($Value, [ref]$null)) {
        throw '无法核对 package_version，请检查动作中的三段依赖版本号。'
    }
    return [version]$Value
}

function Test-RaiShotRevision([object]$Value) {
    # 与服务端的 Number.isSafeInteger 对齐，字符串、布尔值和数组不能参与隐式比较。
    return ($Value -is [int] -or $Value -is [long]) -and $Value -ge 0 -and $Value -le 9007199254740991
}

function Resolve-RaiShotProgressPath([string]$Path, [switch]$New) {
    if ([string]::IsNullOrWhiteSpace($Path) -or $Path -match '^[\\/]{2}|^[a-z]:[^\\/]|(^|[\\/])\.\.([\\/]|$)') {
        throw '处理记录请使用普通本地文件。'
    }
    $full = [IO.Path]::GetFullPath($Path, (Split-Path -Parent $PSScriptRoot))
    $root = [IO.Path]::GetPathRoot($full)
    if ($full -match '[\\/](?:OneDrive|Dropbox|iCloud|Google Drive)[^\\/]*(?:[\\/]|$)|[. ](?:[\\/]|$)' -or
        ($IsWindows -and ($full -notmatch '\A[a-z]:\\[^:]+\z' -or [IO.DriveInfo]::new($root).DriveType -ne 'Fixed'))) {
        throw '处理记录请使用普通本地文件。'
    }
    $part = $root
    foreach ($name in $full.Substring($root.Length).Split([IO.Path]::DirectorySeparatorChar)) {
        if (!$name -or $name -match '\A(?:con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\.|\z)') {
            throw '处理记录文件名无效。'
        }
        $part = [IO.Path]::Combine($part, $name)
        if ($New -and $part -ceq $full) {
            if (Test-Path -LiteralPath $part) { throw '处理记录已存在，请指定新文件。' }
            break
        }
        $attributes = [IO.File]::GetAttributes($part)
        if (($attributes -band 0x441400) -or [bool]($attributes -band [IO.FileAttributes]::Directory) -ne ($part -cne $full)) {
            throw '处理记录路径不能包含链接、占位文件或无效目录。'
        }
    }
    return $full
}

function ConvertTo-RaiShotProgress([object]$State) {
    if ($State -isnot [pscustomobject] -or $State.recovery -isnot [pscustomobject] -or
        $State.recovery.actions -isnot [array] -or $State.recovery.actions.Count -ne 1) {
        throw '缺少单条待发布记录。'
    }
    $row = $State.recovery.actions[0]
    $key = '1:' + $ActionId.ToString()
    if ($State.account -isnot [string] -or $State.account -cnotin 'saved', 'unchanged' -or
        $State.published -isnot [array] -or $State.published.Count -ne 0 -or
        $State.revisions -isnot [pscustomobject] -or !'preview'.Equals($State.recovery.mode) -or
        $row -isnot [pscustomobject] -or $row.actionId -isnot [string] -or $row.sharedActionId -isnot [string] -or
        @($row.PSObject.Properties).Count -ne 6 -or !$ActionId.ToString().Equals($row.actionId) -or
        !$SharedActionId.ToString().Equals($row.sharedActionId) -or
        !(Test-RaiShotRevision $row.expectedRevision) -or !(Test-RaiShotRevision $row.expectedShareRevision) -or
        $row.expectedShareRevision -lt 1 -or !(Test-RaiShotRevision $row.expectedMetadataVersion) -or
        $row.expectedArtifactHash -isnot [string] -or $row.expectedArtifactHash -cnotmatch '\A[a-f0-9]{64}\z') {
        throw '账号或分享进度未确认。'
    }
    $revisions = [ordered]@{}
    foreach ($field in $State.revisions.PSObject.Properties) {
        if (($field.Name -cne $key -and $field.Name -cnotmatch '\A2:[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}\z') -or
            !(Test-RaiShotRevision $field.Value) -or $revisions.Count -ge 100) { throw '进度中的账号修订无效。' }
        $revisions.Add($field.Name, $field.Value)
    }
    if ($revisions[$key] -ne $row.expectedRevision) { throw '进度中的动作修订不一致。' }
    # 只投影已验证的条件。服务端错误、发布日志和动作正文均不得进入文件或续发请求。
    $action = [ordered]@{
        actionId = $row.actionId; sharedActionId = $row.sharedActionId; expectedRevision = $row.expectedRevision
        expectedShareRevision = $row.expectedShareRevision; expectedMetadataVersion = $row.expectedMetadataVersion
        expectedArtifactHash = $row.expectedArtifactHash
    }
    $progress = [ordered]@{
        account = $State.account; published = @(); revisions = $revisions
        recovery = [ordered]@{ mode = 'preview'; actions = @($action) }
    }
    if ($State.PSObject.Properties['pendingShare']) {
        if ($State.pendingShare -isnot [string] -or !$SharedActionId.ToString().Equals($State.pendingShare)) {
            throw '提交中的分享 ID 不符。'
        }
        $progress.pendingShare = $State.pendingShare
    }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $hash = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($ChangeLog))).Replace('-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
    return [ordered]@{ schema = 'raishot.share-progress.v1'; changeLogSha256 = $hash; progress = $progress }
}

function Write-RaiShotProgress([IO.FileStream]$Stream, [System.Collections.IDictionary]$Record) {
    $bytes = [Text.Encoding]::UTF8.GetBytes(($Record | ConvertTo-Json -Depth 6 -Compress))
    $Stream.Position = 0
    $Stream.Write($bytes)
    $Stream.SetLength($bytes.Length)
    $Stream.Flush($true)
}

function Read-RaiShotProgress {
    $path = Resolve-RaiShotProgressPath $ResumeFrom
    try {
        $stream = [IO.File]::Open($path, 'Open', 'Read', 'Read')
        try {
            if ($stream.Length -lt 2 -or $stream.Length -gt 16KB) { throw '记录长度无效。' }
            $reader = [IO.StreamReader]::new($stream, [Text.UTF8Encoding]::new($false, $true), $false)
            try { $raw = $reader.ReadToEnd() } finally { $reader.Dispose() }
        } finally { $stream.Dispose() }
        # 仅接受脚本生成的格式。重新投影、核对摘要，拒绝重复键、额外字段或修改指令。
        $record = ConvertTo-RaiShotProgress ($raw | ConvertFrom-Json -NoEnumerate -Depth 8).progress
        if (!$raw.Equals(($record | ConvertTo-Json -Depth 6 -Compress))) { throw '记录不匹配。' }
        return $record.progress
    } catch { throw '处理记录无效，请核对原账号动作、分享 ID 和完整更新日志。未确认或已发布的记录不能续发。' }
}

function Assert-RaiShotReceipt([object]$Receipt, [hashtable]$Request, [object]$Prior) {
    $target = $Request.actions[0]
    if ($Receipt -isnot [pscustomobject] -or !$Request.mode.Equals($Receipt.mode) -or
        $Receipt.plan -isnot [string] -or $Receipt.plan -cnotmatch '\A[a-f0-9]{64}\z' -or
        ($Request.expectedPlan -and !$Request.expectedPlan.Equals($Receipt.plan)) -or
        $Receipt.actions -isnot [array] -or $Receipt.actions.Count -ne 1 -or
        $Receipt.items -isnot [array] -or $Receipt.published -isnot [array] -or
        $Receipt.published.Count -ne [int]($Request.mode -ceq 'publish') -or
        $Receipt.account -isnot [string]) { throw '操作模式、计划或回执条数不符。' }
    foreach ($key in 'error', 'progress', 'pendingShare', 'recovery', 'checkpoint') {
        if ($Receipt.PSObject.Properties[$key]) { throw '回执仍有错误或待处理的进度。' }
    }
    $action = $Receipt.actions[0]
    if ($action -isnot [pscustomobject] -or !$target.actionId.Equals($action.actionId)) {
        throw '账号动作 ID 不符。'
    }
    $rootKey = '1:' + $target.actionId
    $expected = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $expected[$rootKey] = $null
    if ($target.sharedActionId) {
        if (!$target.sharedActionId.Equals($action.sharedActionId) -or
            !(Test-RaiShotRevision $action.shareRevision) -or $action.shareRevision -lt 1 -or
            !(Test-RaiShotRevision $action.metadataVersion) -or $action.dependencies -isnot [array] -or
            $action.artifactHash -isnot [string] -or $action.artifactHash -cnotmatch '\A[a-f0-9]{64}\z') {
            throw '分享绑定、原修订或发布正文摘要无效。'
        }
        # 有改动时，服务端会为发布正文写入本次编辑时间。只有账号未变更时，
        # 才能直接比较两次正文的字节摘要。计划、来源版本和改动项仍需逐项匹配。
        if ($Prior -and ($action.shareRevision -ne $Prior.actions[0].shareRevision -or
            $action.metadataVersion -ne $Prior.actions[0].metadataVersion -or
            ($Receipt.account -ceq 'unchanged' -and $action.artifactHash -cne $Prior.actions[0].artifactHash))) {
            throw '发布基准与刚才的预览不符。'
        }
        if ($ResumeFrom -and ($action.shareRevision -ne $target.expectedShareRevision -or
            $action.metadataVersion -ne $target.expectedMetadataVersion -or
            !$target.expectedArtifactHash.Equals($action.artifactHash) -or
            $Receipt.items.Count -ne $taskProgress.revisions.Count)) {
            throw '分享修订、正文或依赖与中断时不符，已停止续发。'
        }
        # 仅改外观时原动作可能引用公共子程序。它们只参与分享预览，不可同时被修改。
        foreach ($dep in $action.dependencies) {
            if ($dep -isnot [pscustomobject] -or $dep.id -isnot [string] -or
                $dep.id -cnotmatch '\A[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}\z' -or $dep.id -eq [guid]::Empty.ToString() -or
                !(Test-RaiShotRevision $dep.revision) -or $expected.ContainsKey('2:' + $dep.id)) {
                throw '公共子程序绑定或修订无效。'
            }
            $expected['2:' + $dep.id] = $dep.revision
        }
    } elseif ($action.PSObject.Properties['sharedActionId'] -or $action.PSObject.Properties['shareRevision']) {
        throw '回执包含未请求的分享。'
    }
    $preview = $Request.mode -ceq 'preview'
    if ($Receipt.items.Count -ne $expected.Count -or ($Prior -and $Prior.items.Count -ne $Receipt.items.Count) -or
        ($preview -and ($Receipt.account -cne 'untouched' -or $Receipt.PSObject.Properties['revisions'])) -or
        (!$preview -and ($Receipt.revisions -isnot [pscustomobject] -or
            @($Receipt.revisions.PSObject.Properties).Count -ne $expected.Count))) {
        throw '账号处理状态或条目数量不符。'
    }
    foreach ($item in $Receipt.items) {
        if ($item -isnot [pscustomobject] -or $item.key -isnot [string] -or !$expected.ContainsKey($item.key) -or
            !(Test-RaiShotRevision $item.revision) -or $item.changes -isnot [array]) {
            throw '回执条目有遗漏、重复或版本错误。'
        }
        foreach ($change in $item.changes) {
            if ($change -isnot [string] -or $change -notin 'presentation', 'options', 'operationPayload') {
                throw '回执含未请求的动作改动。'
            }
        }
        if ($Prior) {
            $before = $Prior.items | Where-Object key -CEQ $item.key
            if (!$before -or $item.revision -ne $before.revision -or
                ($item.changes -join ',') -cne ($before.changes -join ',')) {
                throw '账号条目与预览基准不符。'
            }
        }
        $changed = $item.changes.Count -gt 0
        if ($ResumeFrom -and ($changed -or $taskProgress.revisions[$item.key] -ne $item.revision)) {
            throw '续发不得修改账号，当前条目与已保存修订不符。'
        }
        if ($item.key -ceq $rootKey) {
            if (!$preview -and $Receipt.account -cne ($changed ? 'saved' : 'unchanged')) {
                throw '账号写回状态与动作改动不符。'
            }
        } elseif ($changed -or $item.revision -ne $expected[$item.key]) {
            throw '公共子程序发生非预期变化。'
        }
        if (!$preview) {
            $saved = $Receipt.revisions.PSObject.Properties[$item.key]
            if (!$saved -or $saved.Name -cne $item.key -or !(Test-RaiShotRevision $saved.Value) -or
                ($changed ? ($saved.Value -le $item.revision) : ($saved.Value -ne $item.revision))) {
                throw '未确认账号条目修订。'
            }
        }
        [void]$expected.Remove($item.key)
    }
    if ($Request.mode -ceq 'publish') {
        $published = $Receipt.published[0]
        if ($published -isnot [pscustomobject] -or !$target.sharedActionId.Equals($published.id) -or
            !(Test-RaiShotRevision $published.revision) -or $published.revision -le $action.shareRevision) {
            throw '未确认新的分享修订，可能是旧回执。'
        }
    }
}

function Invoke-RaiShotUpdate([hashtable]$Request, [object]$Prior = $null) {
    $body = $Request | ConvertTo-Json -Depth 70 -Compress
    if (!$ProgressOut -or $Request.mode -cne 'publish') {
        return Send-RaiShotRequest $Request $Prior $body $null
    }
    # 只在真正提交前认领路径。保持写句柄直至确认，避免两个调用都发出发布请求。
    $path = Resolve-RaiShotProgressPath $ProgressOut -New
    try { $file = [IO.File]::Open($path, 'CreateNew', 'Write', 'Read') }
    catch { throw '无法独占创建新处理记录，尚未提交发布。' }
    try {
        $attempt = [ordered]@{ schema = 'raishot.share-progress.v1'; status = 'unconfirmed' }
        try { Write-RaiShotProgress $file $attempt }
        catch { throw '无法写入处理记录，尚未提交发布。' }
        $reply = Send-RaiShotRequest $Request $Prior $body $file
        $attempt.status = 'published'
        $attempt.actionId = $ActionId.ToString()
        $attempt.sharedActionId = $SharedActionId.ToString()
        $attempt.revision = $reply.published[0].revision
        try { Write-RaiShotProgress $file $attempt }
        catch { throw '分享已确认发布，但本机记录写入失败，请核对远端，不要重发。' }
        return $reply
    } finally { $file.Dispose() }
}

function Send-RaiShotRequest([hashtable]$Request, [object]$Prior, [string]$Body, [IO.FileStream]$ProgressFile) {
    $failure = if ($Request.mode -ceq 'preview') {
        'V2 预览失败，尚未开始写入账号或发布分享。'
    } else {
        'V2 更新未确认，请核对账号与分享的实际修订，不要直接重试。'
    }
    $status = 0
    try {
        $receipt = Invoke-RestMethod -Method Post -Uri "$taskServer/api/v1/actions/update" -NoProxy -MaximumRedirection 0 -TimeoutSec 120 -SkipHttpErrorCheck -StatusCodeVariable status -Headers @{ Authorization = "Bearer $env:QUICKER_ACCOUNT_TOKEN" } -ContentType 'application/json; charset=utf-8' -Body $body
    } catch { throw "$failure 未收到完整回执。" }
    if ($status -ne 200) {
        # 只显示已知的进度状态，不将服务端返回的任意正文写入发布日志。
        $hint = ''
        $state = $receipt.progress.account
        if ($state -is [string] -and $state -cin 'saved', 'unchanged', 'unconfirmed') {
            $hint = " 账号处理状态 $state。"
        }
        if ($receipt.progress.pendingShare) { $hint += ' 分享提交结果未知。' }
        if ($ProgressFile -and $receipt.progress) {
            try {
                $record = ConvertTo-RaiShotProgress $receipt.progress
                if ($ResumeFrom) {
                    $next = $record.progress
                    if ($next.account -cne 'unchanged' -or $next.revisions.Count -ne $taskProgress.revisions.Count) {
                        throw '续发中发生账号变更。'
                    }
                    foreach ($key in $next.revisions.Keys) {
                        if ($next.revisions[$key] -ne $taskProgress.revisions[$key]) { throw '账号修订发生变化。' }
                    }
                    $target = $next.recovery.actions[0]
                    foreach ($key in $target.Keys) {
                        if ($target[$key] -cne $Request.actions[0][$key]) { throw '续发条件发生变化。' }
                    }
                    if ($taskProgress.pendingShare) { $next.pendingShare = $taskProgress.pendingShare }
                }
                Write-RaiShotProgress $ProgressFile $record
                $hint += ' 已保存处理记录，核对远端后可用 -ResumeFrom 重新预览。'
            } catch {
                $hint += ' 无法确认或写入续发条件，请先核对远端，不要直接重发。'
            }
        }
        throw "$failure HTTP $status。$hint"
    }
    try { Assert-RaiShotReceipt $receipt $Request $Prior }
    catch { throw "$failure $($_.Exception.Message)" }
    return $receipt
}

if ($ProgressOut) {
    if (!$Apply -or !$Publish) { throw '-ProgressOut 仅用于 -Apply -Publish。' }
    [void](Resolve-RaiShotProgressPath $ProgressOut -New)
}
if ($ResumeFrom) {
    foreach ($option in 'SourceDirectory', 'OutputDirectory', 'QuickerCli', 'MetadataOnly', 'UpdateIcon') {
        if ($PSBoundParameters.ContainsKey($option)) { throw "只续发分享时不可指定 -$option。" }
    }
    if (!$SharedActionId -or [string]::IsNullOrWhiteSpace($ChangeLog)) {
        throw '续发需提供原 -SharedActionId 和 -ChangeLog。'
    }
    if (($Apply -or $Publish) -and (!$Apply -or !$Publish -or !$ExpectedPlan)) {
        throw '请先用 -ResumeFrom 只读复核，再同时提供 -Apply -Publish 和新的 -ExpectedPlan。'
    }
} else {
    . (Join-Path $PSScriptRoot 'ActionSource.ps1')
    if (-not [IO.Path]::IsPathRooted($SourceDirectory)) { $SourceDirectory = Join-Path (Split-Path $PSScriptRoot -Parent) $SourceDirectory }
    $taskSource = Get-RustShotActionSource -SourceDirectory $SourceDirectory
}
$taskApiOptions = $ResumeFrom -or $Publish -or $SharedActionId -or $ChangeLog -or $PSBoundParameters.ContainsKey('ExpectedPlan')
if ($Backend -eq 'Cli' -and $taskApiOptions) { throw '分享和计划校验只支持 Api。' }
if ($Backend -eq 'Api' -or ($Backend -eq 'Auto' -and ($taskApiOptions -or ($env:QUICKER_ACCOUNT_TOKEN -and !$QuickerCli)))) {
    if (!$env:QUICKER_ACCOUNT_TOKEN -or $env:QUICKER_ACCOUNT_TOKEN -match '[\s,]') { throw '请设置 QUICKER_ACCOUNT_TOKEN 账号访问令牌。' }
    if ($Publish -and (!$Apply -or !$SharedActionId -or [string]::IsNullOrWhiteSpace($ChangeLog))) {
        throw '更新已有分享需要 -Apply -Publish -SharedActionId 和 -ChangeLog。'
    }
    if ($ActionId -eq [guid]::Empty -or ($SharedActionId -and $SharedActionId -eq [guid]::Empty)) {
        throw '动作和分享不能使用空 ID。'
    }
    if ($PSBoundParameters.ContainsKey('ExpectedPlan') -and $ExpectedPlan -cnotmatch '\A[a-f0-9]{64}\z') {
        throw '请使用同一预览返回的完整计划摘要。'
    }
    $taskServer = $env:QUICKER_NEXT_SERVER ?? 'http://127.0.0.1:5088'
    if ($taskServer -notmatch '^http://127\.0\.0\.1:[0-9]{1,5}$') { throw '请使用本机 Quicker Next 服务地址 http://127.0.0.1:端口。' }
    if ($ResumeFrom) {
        $taskProgress = Read-RaiShotProgress
        if ($taskProgress.pendingShare -and $WarningPreference -notin 'SilentlyContinue', 'Ignore') {
            # 保持外部 pwsh 调用的标准输出为单份 JSON。
            [Console]::Error.WriteLine('上次分享提交结果未知，请先核对远端分享修订和本版说明。')
        }
        $taskAction = $taskProgress.recovery.actions[0]
        $taskAction.requireVariables = @{ package_name = 'cea.rustshot' }
        $taskRequest = @{ mode = 'preview'; actions = @($taskAction); changeLog = $ChangeLog }
        if ($ExpectedPlan) { $taskRequest.expectedPlan = $ExpectedPlan }
        $taskPreview = Invoke-RaiShotUpdate $taskRequest
        if (!$Publish) {
            $taskPreview | ConvertTo-Json -Depth 10
            return
        }
        $taskRequest.mode = 'publish'
        Invoke-RaiShotUpdate $taskRequest $taskPreview | ConvertTo-Json -Depth 10
        return
    }
    $taskAction = @{
        actionId = $ActionId.ToString()
        requireVariables = @{ package_name = 'cea.rustshot' }
        presentation = @{ title = $taskSource.Info.title; description = $taskSource.Info.description }
        contextMenuData = $taskSource.Info.contextMenuData
    }
    if ($UpdateIcon) { $taskAction.presentation.icon = $taskSource.Info.icon }
    if ($SharedActionId) { $taskAction.sharedActionId = $SharedActionId.ToString() }
    if (!$MetadataOnly) {
        $taskAction.variables = @(foreach ($taskVariable in $taskSource.Data.variables) {
            $taskDefinition = @{
                key = $taskVariable.key
                defaultValue = [string]$taskVariable.default
                isLocked = [bool]$taskVariable.isLocked
                preserveDefault = $taskVariable.key -eq 'launch_mode'
            }
            if ($taskVariable.key -eq 'package_version') {
                [void](Get-RaiShotVersionFloor $taskVariable.default)
                $taskDefinition.keepHigherVersion = $true
            }
            if ($taskVariable.desc) { $taskDefinition.desc = $taskVariable.desc }
            $taskDefinition
        })
        $taskAction.steps = @(ConvertTo-RustShotNativeSteps -Steps $taskSource.Data.steps -SourceRoot $taskSource.Root)
    }
    $taskMode = if ($Publish) { 'publish' } elseif ($Apply) { 'apply' } else { 'preview' }
    $taskRequest = @{ mode = $taskMode; actions = @($taskAction) }
    $taskPreview = $null
    if ($ChangeLog) { $taskRequest.changeLog = $ChangeLog }
    if ($ExpectedPlan) { $taskRequest.expectedPlan = $ExpectedPlan }
    elseif ($Publish) {
        # 兼容直接发布调用。只读核对失败时不会发送任何写入请求。
        $check = $taskRequest.Clone()
        $check.mode = 'preview'
        $taskPreview = Invoke-RaiShotUpdate $check
        $taskRequest.expectedPlan = $taskPreview.plan
    }
    Invoke-RaiShotUpdate $taskRequest $taskPreview | ConvertTo-Json -Depth 10
    return
}
$taskCli = Resolve-RustShotQuickerCli -QuickerCli $QuickerCli
$taskOutput = [IO.Path]::GetFullPath($OutputDirectory)
[void][IO.Directory]::CreateDirectory($taskOutput)
$taskOriginal = Join-Path $taskOutput 'account-original.json'
$taskEdited = Join-Path $taskOutput 'account-update.json'
if ((Test-Path -LiteralPath $taskOriginal) -or (Test-Path -LiteralPath $taskEdited)) { throw '输出目录已有账号导出；请指定新目录，避免覆盖待审阅或已应用的版本。' }
& $taskCli action catalog-export --id $ActionId.ToString() --out $taskOriginal
if ($LASTEXITCODE -ne 0) { throw '导出账号动作失败。' }
$taskExport = [IO.File]::ReadAllText($taskOriginal) | ConvertFrom-Json
$taskBody = $taskExport.itemData
$taskPayload = $taskBody.operationPayload
if ($taskExport.itemId -ne $ActionId.ToString() -or $taskBody.operationType -ne 'xAction' -or
    @($taskPayload.variables | Where-Object { $_.key -eq 'package_name' -and $_.defaultValue -eq 'cea.rustshot' }).Count -ne 1) {
    throw '目标不是已有 RaiShot 复合动作，停止写入。'
}
# 新依赖尚未发布时可先同步外观；执行正文留到依赖可下载后整体应用。
if (-not $MetadataOnly) {
    # 只接管动作声明的变量和步骤，保留身份、同步修订、保护标记及其它用户设置。
    foreach ($taskVariable in $taskSource.Data.variables) {
        $taskExisting = @($taskPayload.variables | Where-Object key -eq $taskVariable.key)
        if ($taskExisting.Count -gt 1) { throw "账号动作变量重复：$($taskVariable.key)" }
        if ($taskExisting.Count -eq 0) {
            $taskTarget = [pscustomobject]@{ key = $taskVariable.key; type = 0; saveState = $false; isInput = $false; isOutput = $false }
            $taskPayload.variables += $taskTarget
        } else { $taskTarget = $taskExisting[0] }
        $taskKeep = $taskExisting.Count -gt 0 -and $taskVariable.key -eq 'launch_mode'
        if ($taskVariable.key -eq 'package_version') {
            $taskFloor = Get-RaiShotVersionFloor $taskVariable.default
            $taskKeep = $taskExisting.Count -gt 0 -and (Get-RaiShotVersionFloor $taskTarget.defaultValue) -ge $taskFloor
        }
        if (!$taskKeep) {
            $taskTarget | Add-Member -NotePropertyName defaultValue -NotePropertyValue $taskVariable.default -Force
        }
        $taskTarget | Add-Member -NotePropertyName isLocked -NotePropertyValue ([bool]$taskVariable.isLocked) -Force
        if ($taskVariable.desc) { $taskTarget | Add-Member -NotePropertyName desc -NotePropertyValue $taskVariable.desc -Force }
    }
    $taskPayload.steps = @(ConvertTo-RustShotNativeSteps -Steps $taskSource.Data.steps -SourceRoot $taskSource.Root)
}
Set-RustShotActionPresentation -Target $taskBody.presentation -SourceInfo $taskSource.Info -UpdateIcon:$UpdateIcon
$taskBody.options.contextMenuData = $taskSource.Info.contextMenuData
[IO.File]::WriteAllText($taskEdited, ($taskExport | ConvertTo-Json -Depth 70), [Text.UTF8Encoding]::new($false))
& $taskCli action catalog-apply --file $taskEdited --dry-run
if ($LASTEXITCODE -ne 0) { throw '账号动作预检失败，未应用。' }
if ($Apply) {
    & $taskCli action catalog-apply --file $taskEdited
    if ($LASTEXITCODE -ne 0) { throw '账号动作应用失败或结果未知；保留导出文件，先重新读取账号状态，不自动重试。' }
}
