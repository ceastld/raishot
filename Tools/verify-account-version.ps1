#requires -Version 7.0
# 离线验证账号动作同步。真实脚本只接收合成动作源、模拟 HTTP 和仅支持预演的假 CLI。
param([switch]$OfflineChild)
$ErrorActionPreference = 'Stop'

if (!$OfflineChild) {
    $exe = if ($IsWindows) { 'pwsh.exe' } else { 'pwsh' }
    $start = [Diagnostics.ProcessStartInfo]::new((Join-Path $PSHOME $exe))
    $start.UseShellExecute = $false
    foreach ($arg in '-NoProfile', '-NonInteractive', '-File', $PSCommandPath, '-OfflineChild') {
        $start.ArgumentList.Add($arg)
    }
    $start.Environment['QUICKER_ACCOUNT_TOKEN'] = 'offline-fixture'
    $start.Environment['QUICKER_NEXT_SERVER'] = 'http://127.0.0.1:0'
    $child = [Diagnostics.Process]::Start($start)
    try {
        $child.WaitForExit()
        if ($child.ExitCode -ne 0) { throw '账号动作版本离线检查失败。' }
    } finally { $child.Dispose() }
    return
}
if ($env:QUICKER_NEXT_SERVER -cne 'http://127.0.0.1:0' -or $env:QUICKER_ACCOUNT_TOKEN -cne 'offline-fixture') {
    throw '请直接运行此脚本，不要指定内部参数。'
}

$update = Join-Path (Split-Path -Parent $PSScriptRoot) 'quicker/Update-AccountAction.ps1'
$id = '11111111-2222-4333-8444-555555555555'
$temp = [IO.DirectoryInfo]::new([IO.Path]::GetTempPath())
for ($dir = $temp; $dir; $dir = $dir.Parent) {
    if ($dir.Attributes -band 0x441400 -or $dir.Name -match '^(OneDrive|Dropbox|iCloud)') { throw '请选择普通本地临时目录。' }
}
$work = Join-Path $temp.FullName ('raishot-account-' + [guid]::NewGuid().ToString('N'))
$cli = Join-Path $work 'fixture.ps1'
$requests = [Collections.Generic.List[object]]::new()
$calls = [Collections.Generic.List[object]]::new()
$shareId = '22222222-3333-4444-8555-666666666666'
$plan = 'a' * 64
$resumePlan = 'd' * 64
$simulation = @{ fault = ''; unchanged = $false; dependency = $false }

function Invoke-RestMethod {
    param($Method, $Uri, [switch]$NoProxy, $MaximumRedirection, $TimeoutSec, [switch]$SkipHttpErrorCheck,
          $StatusCodeVariable, $Headers, $ContentType, $Body)
    if ($Uri -cne 'http://127.0.0.1:0/api/v1/actions/update' -or $Method -ne 'Post' -or
        $Headers.Authorization -cne 'Bearer offline-fixture' -or !$NoProxy -or $MaximumRedirection -ne 0) {
        throw '意外的 HTTP 请求。'
    }
    $request = $Body | ConvertFrom-Json
    if ($request.mode -cnotin 'preview', 'apply', 'publish' -or $request.actions.Count -ne 1 -or
        $request.actions[0].actionId -cne $id) {
        throw '只允许使用合成动作。'
    }
    $requests.Add($request.actions[0])
    $calls.Add($request)
    if ($simulation.output -and $request.mode -eq 'preview') {
        $simulation.early = Test-Path -LiteralPath $simulation.output
        if ($simulation.fault -eq 'race') {
            # 模拟另一个发布进程在本次预览过程中先认领同一路径。
            [IO.File]::WriteAllText($simulation.output, 'other-attempt')
        }
    }
    if ($simulation.output -and $request.mode -eq 'publish') {
        $stream = [IO.File]::Open($simulation.output, 'Open', 'Read', 'ReadWrite')
        $reader = [IO.StreamReader]::new($stream)
        try { $current = $reader.ReadToEnd() | ConvertFrom-Json }
        finally { $reader.Dispose() }
        $simulation.claimed = $current.schema -ceq 'raishot.share-progress.v1' -and $current.status -ceq 'unconfirmed'
    }
    Set-Variable -Scope 1 -Name $StatusCodeVariable -Value 200
    $action = @{ actionId = $id }
    $item = @{ key = "1:$id"; revision = 7; changes = @('operationPayload') }
    if ($simulation.unchanged) { $item.changes = @() }
    $result = @{
        mode = $request.mode; plan = $plan; account = 'untouched'
        actions = @($action); items = @($item); published = @()
    }
    if ($request.actions[0].sharedActionId) {
        $action.sharedActionId = $shareId
        $action.shareRevision = 11
        $action.metadataVersion = 3
        $action.artifactHash = 'b' * 64
        $action.dependencies = @()
    }
    if ($request.mode -ne 'preview') {
        $result.account = $simulation.unchanged ? 'unchanged' : 'saved'
        $result.revisions = @{ "1:$id" = ($simulation.unchanged ? 7 : 8) }
    }
    if ($request.mode -eq 'publish') {
        # 模拟正式保存时 lastEditTimeUtc 更新，正文摘要随之变化。
        if (!$simulation.unchanged) { $action.artifactHash = 'c' * 64 }
        $result.published = @(@{ id = $shareId; revision = 12 })
    }
    if ($simulation.dependency) {
        $sub = '33333333-4444-4555-8666-777777777777'
        $action.dependencies = @(@{ id = $sub; revision = 2 })
        $result.items += @{ key = "2:$sub"; revision = 2; changes = @() }
        if ($result.revisions) { $result.revisions["2:$sub"] = 2 }
    }
    if ($request.actions[0].PSObject.Properties['expectedArtifactHash']) {
        $bound = $request.actions[0]
        $allowed = 'actionId', 'sharedActionId', 'expectedRevision', 'expectedShareRevision',
            'expectedMetadataVersion', 'expectedArtifactHash', 'requireVariables'
        if (@($bound.PSObject.Properties.Name | Where-Object { $_ -cnotin $allowed }).Count -or
            $bound.requireVariables.package_name -cne 'cea.rustshot' -or $bound.sharedActionId -cne $shareId -or
            $bound.expectedRevision -ne 8 -or $bound.expectedShareRevision -ne 11 -or
            $bound.expectedMetadataVersion -ne 3 -or $bound.expectedArtifactHash -cne ('c' * 64) -or
            $request.mode -ceq 'apply') { throw '续发夹带改动或绑定错误。' }
        $result.plan = $resumePlan
        $item.revision = 8
        $item.changes = @()
        $action.artifactHash = 'c' * 64
        if ($request.mode -eq 'publish') {
            $result.account = 'unchanged'
            $result.revisions["1:$id"] = 8
        }
    }
    if ($request.mode -eq 'publish' -and $simulation.fault -like 'save-*') {
        Set-Variable -Scope 1 -Name $StatusCodeVariable -Value 409
        $recovery = @{
            actionId = $id; sharedActionId = $shareId; expectedRevision = 8
            expectedShareRevision = 11; expectedMetadataVersion = 3; expectedArtifactHash = 'c' * 64
        }
        $state = @{
            account = $result.account; published = @(); revisions = $result.revisions
            recovery = @{ mode = 'preview'; actions = @($recovery) }
        }
        switch ($simulation.fault) {
            'save-pending' { $state.pendingShare = $shareId }
            'save-unchanged' { $state.account = 'unchanged' }
            'save-rewritten' { $state.account = 'saved' }
            'save-other-body' { $recovery.expectedArtifactHash = 'f' * 64 }
            'save-other-metadata' { $recovery.expectedMetadataVersion = 4 }
            'save-other-version' { $recovery.expectedShareRevision = 10 }
            'save-other-sub' { $state.revisions["2:$sub"] = 3 }
            'save-other-revision' { $recovery.expectedRevision = $state.revisions["1:$id"] = 7 }
            'save-wrong' { $state.pendingShare = $id }
            'save-other-action' { $recovery.actionId = $shareId }
            'save-other-share' { $recovery.sharedActionId = $id }
            'save-duplicate' { $state.recovery.actions += $recovery }
            'save-hash' { $recovery.expectedArtifactHash = 'PRIVATE' }
            'save-unknown' { $state.account = 'unconfirmed' }
            'save-revision' { $recovery.expectedRevision = 7 }
            'save-finished' { $state.published = @(@{ id = $shareId; revision = 12 }) }
            'save-edit' { $recovery.steps = @() }
        }
        $result = @{ error = 'PRIVATE'; progress = $state }
    }
    switch ($simulation.fault) {
        'resume-account' { $item.revision = 9 }
        'resume-share' { $action.shareRevision = 12 }
        'resume-metadata' { $action.metadataVersion = 4 }
        'resume-hash' { $action.artifactHash = 'b' * 64 }
        'resume-write' { $item.changes = @('operationPayload') }
        'resume-sub' { $result.items[1].revision = 3; $action.dependencies[0].revision = 3 }
        'missing-plan' { $result.Remove('plan') }
        'bad-plan' { $result.plan = 'not-a-digest' }
        'other-plan' { $result.plan = 'c' * 64 }
        'wrong-mode' { $result.mode = 'preview' }
        'other-action' { $action.actionId = $shareId }
        'extra-action' { $result.actions += $action }
        'object-action' { $result.actions = $action }
        'wrong-share' { $action.sharedActionId = $id }
        'unexpected-share' { $action.sharedActionId = $shareId }
        'missing-share' { $action.Remove('sharedActionId') }
        'other-item' { $item.key = "1:$shareId" }
        'extra-item' { $result.items += $item }
        'bad-changes' { $item.changes = @($null) }
        'other-changes' { $item.changes = @('sharedActionInfo') }
        'bad-preview' { $result.account = 'saved' }
        'bad-account' { $result.account = 'unconfirmed' }
        'extra-revision' { $result.revisions["1:$shareId"] = 9 }
        'old-account' { $result.revisions["1:$id"] = 7 }
        'unreported-write' { $result.revisions["1:$id"] = 8 }
        'changed-dependency' { $result.revisions["2:$sub"] = 3 }
        'wrong-published' { $result.published[0].id = $id }
        'extra-published' { $result.published += @{ id = $shareId; revision = 12 } }
        'missing-published' { $result.published = @() }
        'old-share' { $result.published[0].revision = 10 }
        'replay' { if ($request.mode -eq 'publish') { $result.published[0].revision = 11 } }
        'swapped-base' { if ($request.mode -eq 'publish') { $action.shareRevision = 10 } }
        'swapped-revision' { if ($request.mode -eq 'publish') { $item.revision = 6 } }
        'swapped-changes' { if ($request.mode -eq 'publish') { $item.changes = @('presentation') } }
        'swapped-body' { if ($request.mode -eq 'publish') { $action.artifactHash = 'f' * 64 } }
        'broken-body' { if ($request.mode -eq 'publish') { $action.artifactHash = 'invalid' } }
        'swapped-metadata' { if ($request.mode -eq 'publish') { $action.metadataVersion = 4 } }
        'string-revision' { $result.published[0].revision = '12' }
        'pending' { $result.pendingShare = $shareId }
        'recovery' { $result.recovery = @{ actions = @() } }
        'error' { $result.error = 'PRIVATE' }
        'progress' { $result.progress = @{ account = 'saved' } }
        'stale-plan' {
            Set-Variable -Scope 1 -Name $StatusCodeVariable -Value 409
            $result = @{ error = 'PRIVATE' }
        }
        'interrupted' {
            Set-Variable -Scope 1 -Name $StatusCodeVariable -Value 409
            $result = @{ error = 'PRIVATE'; progress = @{ account = 'saved'; pendingShare = $shareId; published = @() } }
        }
        'lost' { throw 'PRIVATE 收不到回执' }
        'lost-final' { if ($request.mode -eq 'publish') { throw 'PRIVATE 收不到回执' } }
    }
    # 模拟 Invoke-RestMethod 的 JSON 对象和数组类型。
    return ($result | ConvertTo-Json -Depth 10 | ConvertFrom-Json -NoEnumerate)
}

function Test-Receipt([hashtable]$Options, [string]$Sequence, [string]$Fault = '',
                      [switch]$Unchanged, [switch]$Dependency, [string]$Reject = '') {
    $calls.Clear()
    $simulation.fault = $Fault
    $simulation.output = $Options.ProgressOut
    $simulation.unchanged = [bool]$Unchanged
    $simulation.dependency = [bool]$Dependency
    $failure = ''
    try {
        $reply = & $update -Backend Api -ActionId $id -SourceDirectory $work @Options
    } catch { $failure = $_.Exception.Message }
    if (($calls | ForEach-Object mode) -join ',' -cne $Sequence) { throw "请求顺序不符或发生重试：$Sequence $Fault。" }
    if ($Fault -or $Reject) {
        $required = if ($Reject) { $Reject } elseif ($Sequence -ceq 'preview') {
            'V2 预览失败，尚未开始写入账号或发布分享。'
        } else { 'V2 更新未确认' }
        if (!$failure.Contains($required) -or $failure -match 'PRIVATE|offline-fixture') {
            throw "未安全拒绝 $Fault。"
        }
        if ($Fault -eq 'interrupted' -and $failure -notmatch 'saved.*分享提交结果未知') { throw '丢失中断状态。' }
        return
    }
    if ($failure) { throw $failure }
    $response = $reply | ConvertFrom-Json
    if ($response.plan -cne $plan -or $response.mode -cne $calls[-1].mode) { throw '成功回执未保留。' }
    if ($Options.Publish) {
        if ($calls[-1].expectedPlan -cne $plan -or $response.published[0].revision -ne 12) { throw '发布未绑定计划。' }
        foreach ($call in $calls) {
            if ($call.actions[0].sharedActionId -cne $shareId -or $call.changeLog -cne $Options.ChangeLog) {
                throw '预览和发布的目标或日志不一致。'
            }
        }
    }
}

function Test-Resume([hashtable]$Options, [string]$Sequence, [string]$Fault = '', [string]$Failure = '') {
    $calls.Clear()
    $simulation.fault = $Fault
    $simulation.output = $Options.ProgressOut
    $simulation.early = $simulation.claimed = $false
    $simulation.dependency = $true
    $simulation.unchanged = $false
    $message = ''
    try {
        $reply = & $update -Backend Api -ActionId $id @Options -WarningAction SilentlyContinue
    } catch { $message = $_.Exception.Message }
    if (($calls | ForEach-Object mode) -join ',' -cne $Sequence) { throw "中断后执行顺序错误：$Sequence $Fault。" }
    if ($simulation.early -or ($Options.ProgressOut -and $Sequence.EndsWith('publish') -and !$simulation.claimed)) {
        throw "提交前未正确认领处理记录：$Fault。"
    }
    if ($Failure) {
        if (!$message.Contains($Failure) -or $message -match 'PRIVATE|offline-fixture') {
            throw "中断处理未按预期停止：$Fault $message"
        }
        return
    }
    if ($message) { throw $message }
    $result = $reply | ConvertFrom-Json
    if ($result.plan -cne $resumePlan -or $result.mode -cne $calls[-1].mode) { throw '续发预览或回执不符。' }
    if ($Options.Publish -and ($result.account -cne 'unchanged' -or $result.published[0].revision -ne 12 -or
        $calls[0].expectedPlan -cne $resumePlan -or $calls[1].expectedPlan -cne $resumePlan)) {
        throw '续发没有先按新计划复核或发生额外写回。'
    }
}

function Set-FixtureSource([string]$Version, [string]$Package = 'cea.rustshot') {
    $data = @{
        variables = @(
            @{ key = 'package_name'; default = $Package; isLocked = $true },
            @{ key = 'package_version'; default = $Version; isLocked = $true },
            @{ key = 'launch_mode'; default = 'region' }
        )
        steps = @(@{ key = 'sys:assign'; inputs = @{ input = 'offline' } })
    }
    $data | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $work 'data.json')
    $data.variables | ForEach-Object { "  - key: $($_.key)`n    varType: text`n    default: '$($_.default)'" } |
        Set-Content -LiteralPath (Join-Path $work 'program.source.yaml')
}

function Assert-SourceRejected([string]$Key) {
    $before = $requests.Count
    foreach ($backend in 'Api', 'Cli') {
        $outputDir = Join-Path $work ([guid]::NewGuid().ToString('N'))
        try {
            & $update -Backend $backend -QuickerCli $cli -ActionId $id -SourceDirectory $work -OutputDirectory $outputDir | Out-Null
        } catch {
            if (!$_.Exception.Message.Contains($Key) -or $requests.Count -ne $before -or (Test-Path -LiteralPath $outputDir)) {
                throw
            }
            continue
        }
        throw "$backend 接受了错误的动作源 $Key。"
    }
}

function Test-CliVersion($Existing, [string]$Expected, [switch]$Invalid, [switch]$MetadataOnly, [switch]$Auto) {
    $outputDir = Join-Path $work ([guid]::NewGuid().ToString('N'))
    $fixture = @{
        itemId = $id
        itemData = @{
            operationType = 'xAction'; presentation = @{ icon = 'user-icon' }; options = @{ contextMenuData = '' }
            operationPayload = @{
                variables = @(
                    @{ key = 'package_name'; defaultValue = 'cea.rustshot' },
                    @{ key = 'package_version'; defaultValue = $Existing },
                    @{ key = 'launch_mode'; defaultValue = 'tray' }
                )
                steps = @(@{ stepRunnerKey = 'original' })
            }
        }
    } | ConvertTo-Json -Depth 8
    $backend = if ($Auto) { 'Auto' } else { 'Cli' }
    try {
        $result = & $update -Backend $backend -QuickerCli $cli -ActionId $id -SourceDirectory $work -OutputDirectory $outputDir -MetadataOnly:$MetadataOnly
    } catch {
        if (!$Invalid -or $_.Exception.Message -notmatch 'package_version' -or
            (Test-Path -LiteralPath (Join-Path $outputDir 'account-update.json'))) { throw }
        return
    }
    if ($Invalid) { throw 'CLI 接受了畸形版本。' }
    $body = ($result | ConvertFrom-Json).itemData
    $vars = $body.operationPayload.variables
    $step = if ($MetadataOnly) { 'original' } else { 'sys:assign' }
    if (($vars | Where-Object key -eq 'package_version').defaultValue -cne $Expected -or
        ($vars | Where-Object key -eq 'launch_mode').defaultValue -cne 'tray' -or
        $body.presentation.icon -cne 'user-icon' -or $body.presentation.title -cne 'Fixture' -or
        $body.operationPayload.steps[0].stepRunnerKey -cne $step) { throw "CLI 预演错误，预期保留或升级到 $Expected。" }
}

New-Item -ItemType Directory -Path $work | Out-Null
try {
    @'
if ($args.Count -eq 6 -and ($args[0..3] -join ' ') -ceq "action catalog-export --id $id" -and $args[4] -ceq '--out') {
    [IO.File]::WriteAllText($args[5], $fixture)
} elseif ($args.Count -eq 5 -and ($args[0..2] -join ' ') -ceq 'action catalog-apply --file' -and $args[4] -ceq '--dry-run') {
    [IO.File]::ReadAllText($args[3])
} else { throw '仅支持导出和预演。' }
exit 0
'@ | Set-Content -LiteralPath $cli
    "title: 'Fixture'", "description: 'offline'", "icon: 'source-icon'" | Set-Content -LiteralPath (Join-Path $work 'info.yaml')
    Set-FixtureSource '0.4.18'
    & $update -Backend Api -ActionId $id -SourceDirectory $work | Out-Null
    & $update -Backend Api -ActionId $id -SourceDirectory $work -MetadataOnly | Out-Null
    $full, $metadata = $requests
    $kept = @($full.variables | Where-Object { $_.PSObject.Properties['keepHigherVersion'] })
    $preserved = @($full.variables | Where-Object preserveDefault)
    if ($requests.Count -ne 2 -or $full.variables.Count -ne 3 -or !$full.steps -or
        $kept.Count -ne 1 -or $kept[0].key -cne 'package_version' -or $kept[0].defaultValue -cne '0.4.18' -or
        $kept[0].keepHigherVersion -isnot [bool] -or !$kept[0].keepHigherVersion -or $kept[0].preserveDefault -or
        $preserved.Count -ne 1 -or $preserved[0].key -cne 'launch_mode' -or $preserved[0].preserveDefault -isnot [bool] -or
        $metadata.PSObject.Properties['variables'] -or $metadata.PSObject.Properties['steps'] -or
        $full.presentation.PSObject.Properties['icon'] -or $metadata.presentation.PSObject.Properties['icon']) {
        throw 'API 完整更新或仅更新外观的请求不符合约定。'
    }
    foreach ($version in '0.4.18', '0.4.20', '0.10.0', '1.0.0', '2147483647.2147483647.2147483647') {
        Test-CliVersion $version $version
    }
    Test-CliVersion '0.4.9' '0.4.18'
    Test-CliVersion '0.0.0' '0.4.18'
    Test-CliVersion '0.4.20' '0.4.20' -Auto
    Test-CliVersion '0.4.9' '0.4.9' -MetadataOnly
    foreach ($bad in $null, 18, @('0.4.20'), '', '0.4', '0.4.1.0', '0.04.1', '0.4.01', '0.-1.0', '0.4.１',
        ' 0.4.2', "0.4.2`n", '0.4.2147483648', '2147483648.0.0') { Test-CliVersion $bad -Invalid }
    Set-FixtureSource '0.4.018'
    Test-CliVersion '0.4.20' -Invalid
    try {
        & $update -Backend Api -ActionId $id -SourceDirectory $work | Out-Null
        throw 'API 接受了畸形动作源。'
    } catch { if ($_.Exception.Message -notmatch 'package_version' -or $requests.Count -ne 2) { throw } }
    foreach ($wrong in 'rustshot', 'cea.rustshot.arm64', 'CEA.RUSTSHOT', 'cea.rustshot ') {
        Set-FixtureSource '0.4.18' $wrong
        Assert-SourceRejected 'package_name'
    }
    foreach ($key in 'package_name', 'package_version') {
        Set-FixtureSource '0.4.18'
        "  - key: '$key'", "    varType: text", "    default: 'duplicate'" |
            Add-Content -LiteralPath (Join-Path $work 'program.source.yaml')
        Assert-SourceRejected $key
    }
    Set-FixtureSource '0.4.18'
    $jsonPath = Join-Path $work 'data.json'
    $badSource = Get-Content -LiteralPath $jsonPath -Raw | ConvertFrom-Json
    $badSource.variables[0].default = @('cea.rustshot')
    $badSource | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $jsonPath
    Assert-SourceRejected 'package_name'
    Set-FixtureSource '0.4.18'
    $review = @{ SharedActionId = $shareId; ChangeLog = ('第一行' + [char]10 + '第二行') }
    $direct = $review + @{ Apply = $true; Publish = $true }
    $pinned = $direct + @{ ExpectedPlan = $plan }
    Test-Receipt $review 'preview'
    Test-Receipt @{ Apply = $true } 'apply'
    Test-Receipt @{ Apply = $true; ExpectedPlan = $plan } 'apply' -Unchanged
    Test-Receipt $direct 'preview,publish'
    Test-Receipt $direct 'preview,publish' -Unchanged
    Test-Receipt $pinned 'publish' -Unchanged
    Test-Receipt ($pinned + @{ MetadataOnly = $true }) 'publish' -Dependency
    foreach ($badPlan in '', 'bad', ('a' * 63), ('A' * 64)) {
        Test-Receipt ($direct + @{ ExpectedPlan = $badPlan }) '' -Reject '计划摘要'
    }
    foreach ($fault in 'missing-plan', 'bad-plan', 'bad-preview', 'wrong-share', 'extra-action', 'stale-plan', 'lost') {
        Test-Receipt $direct 'preview' $fault
    }
    Test-Receipt $direct 'preview,publish' 'swapped-body' -Unchanged
    foreach ($fault in 'swapped-base', 'swapped-revision', 'broken-body', 'swapped-metadata', 'swapped-changes') {
        Test-Receipt $direct 'preview,publish' $fault
    }
    Test-Receipt @{} 'preview' 'unexpected-share'
    Test-Receipt @{ Apply = $true } 'apply' 'extra-published'
    Test-Receipt @{ Apply = $true } 'apply' 'unreported-write' -Unchanged
    Test-Receipt $pinned 'publish' 'changed-dependency' -Dependency
    foreach ($fault in 'other-plan', 'wrong-mode', 'other-action', 'extra-action', 'object-action', 'wrong-share',
        'missing-share', 'other-item', 'extra-item', 'bad-account', 'extra-revision', 'old-account',
        'wrong-published', 'extra-published', 'missing-published', 'old-share', 'replay', 'string-revision',
        'pending', 'recovery', 'error', 'progress', 'bad-changes', 'other-changes', 'stale-plan', 'interrupted', 'lost') {
        Test-Receipt $pinned 'publish' $fault
    }
    $path = Join-Path $work 'progress.json'
    $first = $pinned + @{ SourceDirectory = $work; ProgressOut = $path }
    $success = Join-Path $work 'success.json'
    Test-Receipt ($pinned + @{ ProgressOut = $success }) 'publish'
    $completed = [IO.File]::ReadAllText($success) | ConvertFrom-Json
    if ($completed.status -cne 'published' -or $completed.revision -ne 12 -or $completed.actionId -cne $id -or
        $completed.sharedActionId -cne $shareId -or @($completed.PSObject.Properties).Count -ne 5) {
        throw '成功发布应保留最小确认记录。'
    }
    Test-Resume ($review + @{ ResumeFrom = $success }) '' '' '未确认或已发布'
    $racePath = Join-Path $work 'race.json'
    Test-Resume ($direct + @{ SourceDirectory = $work; ProgressOut = $racePath }) 'preview' 'race' '记录已存在'
    if ([IO.File]::ReadAllText($racePath) -cne 'other-attempt') { throw '竞争发布覆盖了记录。' }
    foreach ($fault in 'save-unknown', 'save-wrong', 'save-other-action', 'save-other-share', 'save-duplicate',
        'save-hash', 'save-revision', 'save-finished', 'save-edit', 'lost') {
        $attempt = $first.Clone()
        $attempt.ProgressOut = Join-Path $work "$fault.json"
        Test-Resume $attempt 'publish' $fault '更新未确认'
        $marker = [IO.File]::ReadAllText($attempt.ProgressOut) | ConvertFrom-Json
        if ($marker.status -cne 'unconfirmed' -or @($marker.PSObject.Properties).Count -ne 2) { throw "无效进度：$fault。" }
        Test-Resume ($review + @{ ResumeFrom = $attempt.ProgressOut }) '' '' '未确认或已发布'
    }
    Test-Resume ($review + @{ ProgressOut = $path }) '' '' '仅用于 -Apply -Publish'
    Test-Resume ($pinned + @{ ProgressOut = (Join-Path $work 'OneDrive/progress.json') }) '' '' '普通本地文件'
    Test-Resume $first 'publish' 'save-pending' '已保存处理记录'
    $raw = [IO.File]::ReadAllText($path)
    if ($raw -match 'PRIVATE|offline-fixture|第一行|第二行|Fixture|operationPayload|source-icon') { throw '进度含敏感字段。' }
    Test-Resume $first '' '' '记录已存在'
    $reviewOnly = $review + @{ ResumeFrom = $path }
    $finish = $reviewOnly + @{ Apply = $true; Publish = $true; ExpectedPlan = $resumePlan }
    Test-Resume ($reviewOnly + @{ SourceDirectory = $work }) '' '' '不可指定'
    Test-Resume ($reviewOnly + @{ UpdateIcon = $true }) '' '' '不可指定'
    Test-Resume ($reviewOnly + @{ MetadataOnly = $true }) '' '' '不可指定'
    Test-Resume ($reviewOnly + @{ Apply = $true }) '' '' '先用 -ResumeFrom'
    Test-Resume ($direct + @{ ResumeFrom = $path }) '' '' '先用 -ResumeFrom'
    Test-Resume ($pinned + @{ ResumeFrom = $path }) 'preview' '' '预览失败'
    $different = $reviewOnly.Clone()
    $different.ChangeLog += '!'
    Test-Resume $different '' '' '处理记录无效'
    $different = $reviewOnly.Clone()
    $different.SharedActionId = $id
    Test-Resume $different '' '' '处理记录无效'
    $different = $reviewOnly.Clone()
    $different.ResumeFrom = Join-Path $work 'tampered.json'
    foreach ($invalid in $raw.Replace('"expectedRevision":8', '"expectedRevision":8,"steps":[]'),
        $raw.Replace('"expectedRevision":8', '"expectedRevision":7,"expectedRevision":8'), ('x' * 17000)) {
        [IO.File]::WriteAllText($different.ResumeFrom, $invalid)
        Test-Resume $different '' '' '处理记录无效'
    }
    foreach ($fault in 'resume-account', 'resume-share', 'resume-metadata', 'resume-hash', 'resume-write',
        'resume-sub', 'lost', 'stale-plan') {
        Test-Resume $finish 'preview' $fault '预览失败'
    }
    Test-Resume $reviewOnly 'preview'
    Test-Resume $finish 'preview,publish'
    Test-Resume $finish 'preview,publish' 'replay' '更新未确认'
    Test-Resume $finish 'preview' 'resume-share' '预览失败'
    Test-Resume ($finish + @{ ProgressOut = $path }) '' '' '记录已存在'
    $second = Join-Path $work 'second.json'
    Test-Resume ($finish + @{ ProgressOut = $second }) 'preview' 'stale-plan' '预览失败'
    if (Test-Path -LiteralPath $second) { throw '预览失败不应创建记录。' }
    foreach ($fault in 'save-rewritten', 'save-other-body', 'save-other-metadata', 'save-other-version',
        'save-other-sub', 'save-other-revision', 'lost-final', 'replay') {
        $markerPath = Join-Path $work "again-$fault.json"
        Test-Resume ($finish + @{ ProgressOut = $markerPath }) 'preview,publish' $fault '更新未确认'
        $marker = [IO.File]::ReadAllText($markerPath) | ConvertFrom-Json
        if ($marker.status -cne 'unconfirmed') { throw "二次中断放宽了续发条件：$fault。" }
    }
    Test-Resume ($finish + @{ ProgressOut = $second }) 'preview,publish' 'save-before-submit' '已保存处理记录'
    $again = [IO.File]::ReadAllText($second) | ConvertFrom-Json
    if ($again.progress.account -cne 'unchanged' -or $again.progress.pendingShare -cne $shareId) {
        throw '二次中断丢失上次未确认的分享。'
    }
    $retry = $finish.Clone()
    $retry.ResumeFrom = $second
    $retry.ProgressOut = Join-Path $work 'resumed.json'
    Test-Resume $retry 'preview,publish'
    if (([IO.File]::ReadAllText($retry.ProgressOut) | ConvertFrom-Json).status -cne 'published') { throw '续发未记录成功。' }
    if ([IO.File]::ReadAllText($path) -cne $raw) { throw '续发不应改写原处理记录。' }
    $first.ProgressOut = Join-Path $work 'before-submit.json'
    Test-Resume $first 'publish' 'save-before-submit' '已保存处理记录'
    $finish.ResumeFrom = $first.ProgressOut
    Test-Resume $finish 'preview,publish'
    $first.ProgressOut = Join-Path $work 'unchanged.json'
    Test-Resume $first 'publish' 'save-unchanged' '已保存处理记录'
    $finish.ResumeFrom = $first.ProgressOut
    Test-Resume $finish 'preview,publish'
    '提交保护检查通过，抢占同一文件时停止提交，二次中断不得放宽原续发条件。'
    '续发离线检查通过，仅复核并发布已保存内容，重放、额外改动和不匹配的处理记录均会停止。'
    '回执离线检查通过，预览、写回和发布分别核实，旧修订、中断和不明结果不会自动重试。'
    '账号动作离线检查通过，错包和重复声明在访问账号前被拒绝，预演保留更高版本、启动方式和自定义图标。'
} finally {
    $created = Get-Item -LiteralPath $work -Force
    if ($created.Parent.FullName -cne [IO.Path]::TrimEndingDirectorySeparator($temp.FullName) -or
        $created.Name -cnotmatch '^raishot-account-[0-9a-f]{32}$' -or $created.Attributes -band 0x441400) {
        throw '临时目录位置已变化，停止清理。'
    }
    Remove-Item -LiteralPath $created.FullName -Recurse -Force
}
