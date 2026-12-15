#requires -Version 7.0
# 使用合成清单和无执行内容的字节样例，不需要程序、运行库、发布凭据或已有分发包。
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'Read-PackageManifest.ps1')
$current = (Select-String -LiteralPath (Join-Path $root 'Cargo.toml') -Pattern '^version = "([0-9.]+)"' |
    Select-Object -First 1).Matches[0].Groups[1].Value
$previous = if ($current -ceq '0.4.18') { '0.4.17' } else { '0.4.18' }

function Assert-Stop([string]$Name, [string]$Expected, [scriptblock]$Check) {
    try { & $Check | Out-Null }
    catch {
        if ($_.Exception.Message.Contains($Expected)) { return }
        throw "$Name 未按预期停止。$($_.Exception.Message)"
    }
    throw "$Name 意外通过。"
}

# 版本通过后立即在路径解析处停止，避免查找运行库或创建暂存目录。
$package = Join-Path $PSScriptRoot 'package.ps1'
$wrapper = Join-Path $root 'package-quicker.ps1'
$source = 'C:version-probe'
$pathError = '驱动器相对路径'
Assert-Stop '依赖默认版本' $pathError { & $wrapper -SourceDirectory $source }
Assert-Stop '包名大小写' '小写 cea.rustshot' { & $wrapper -SourceDirectory $source -PackageName CEA.RUSTSHOT }
Assert-Stop '依赖显式同版' $pathError { & $wrapper -SourceDirectory $source -PackageVersion $current }
Assert-Stop '依赖错版' "包版本 $previous 与 Cargo.toml 产品版本 $current 不一致" {
    & $wrapper -SourceDirectory $source -PackageVersion $previous
}
Assert-Stop '普通便携包可自定版本' $pathError { & $package -SourceDirectory $source -PackageVersion $previous }

# 读取包装器的真实默认包名，直接测试打包器选择的文件，不进入暂存和签名检查。
$wrapperAst = [Management.Automation.Language.Parser]::ParseFile($wrapper, [ref]$null, [ref]$null)
$nameParam = $wrapperAst.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -ceq 'PackageName' }
$defaultName = $nameParam.DefaultValue.SafeGetValue()
if ($defaultName -cne 'cea.rustshot') { throw '包装器默认包名错误。' }
$packageAst = [Management.Automation.Language.Parser]::ParseFile($package, [ref]$null, [ref]$null)
$noticeFunction = $packageAst.Find({
    param($node)
    $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq 'Get-TaskProjectNotices'
}, $false)
. ([scriptblock]::Create($noticeFunction.Extent.Text))
$taskRoot = $root
$required = 'LICENSE', 'THIRD_PARTY_NOTICES.md', 'LICENSE-GPUI-APACHE.txt', 'LICENSE-OmniTrigger.txt'
foreach ($case in @(@($defaultName, $false), @($defaultName, $true), @('rustshot', $true))) {
    $notices = @(Get-TaskProjectNotices $case[0] $case[1])
    if (($notices.name -join ',') -cne ($required -join ',')) { throw '项目许可声明缺失或重复。' }
    foreach ($notice in $notices) {
        if (!(Test-Path -LiteralPath $notice.path -PathType Leaf)) { throw "许可源文件缺失：$($notice.name)" }
    }
}
if (@(Get-TaskProjectNotices 'rustshot' $false).Count) { throw '普通便携包的默认内容发生变化。' }

foreach ($functionName in 'Assert-NoReparseAncestor', 'Get-TaskStreamHash', 'Get-TaskFileRecord',
    'Get-TaskSourceRecords', 'Assert-TaskSourceRecord', 'Test-TaskJsonEquivalent', 'Test-TaskZipContent') {
    $functionAst = $packageAst.Find({
        param($node)
        $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq $functionName
    }, $false)
    . ([scriptblock]::Create($functionAst.Extent.Text))
}
$tmp = [IO.Path]::GetTempPath()
Assert-NoReparseAncestor $tmp
$work = Join-Path $tmp ('raishot-package-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $work
$sourceFile = Join-Path $work 'manifest.json'
$sample = Join-Path $work 'payload.sample'
$reuse = Join-Path $work 'reuse.zip'
$staged = Join-Path $work 'license.sample'
$utf8 = [Text.UTF8Encoding]::new($false)
try {
    # 开关逐级透传。无清单的本地构建仍按原有逻辑处理。
    Assert-Stop '未提供便携清单' '来源目录缺少' {
        & $wrapper -SourceDirectory $work -RequireSourceManifest -RuntimeDirectory $source
    }
    Assert-Stop '发布入口未提供便携清单' '来源目录缺少' {
        & (Join-Path $root 'quicker/Publish-Dependency.ps1') -SourceDirectory $work -PackageVersion $current -RequireSourceManifest -RuntimeDirectory $source -OutputDirectory $work
    }
    Assert-Stop '本地构建没有清单' $pathError {
        & $wrapper -SourceDirectory $work -RuntimeDirectory $source
    }
    $names = 'raishot.exe', 'raishot-gpui.exe', 'raishot-cli.exe', 'vcruntime140.dll',
        'vcruntime140_1.dll', 'msvcp140.dll', 'msvcp140_1.dll', 'onnxruntime.dll', 'onnxruntime_providers_shared.dll'
    [IO.File]::WriteAllBytes($sample, [byte[]](1, 2, 3, 4))
    $files = @($names | ForEach-Object { Get-TaskFileRecord $sample $_ })
    $portable = [ordered]@{
        schema_version = 1; package_name = 'rustshot'; architecture = 'windows-x64'
        product_version = $current; package_version = $current; files = $files
    }
    function Save-TestSource($Value) {
        [IO.File]::WriteAllText($sourceFile, (ConvertTo-Json -InputObject $Value -Depth 8 -Compress), $utf8)
    }
    Save-TestSource $portable
    $records = Get-TaskSourceRecords $work $current $true
    if ($records.Count -ne $names.Count) { throw '来源记录不完整。' }
    foreach ($file in $files) { Assert-TaskSourceRecord $records $file }
    # 走实际复制循环，固定清单应核对暂存后的字节，包括无需 PE 检查的许可文本。
    $copy = $packageAst.Find({
        param($node)
        $node -is [Management.Automation.Language.ForEachStatementAst] -and
            $node.Variable.VariablePath.UserPath -ceq 'taskInput' -and $node.Extent.Text.Contains('[System.IO.File]::Copy')
    }, $false)
    $copyLoop = [scriptblock]::Create($copy.Extent.Text)
    $taskStage = $work
    $taskInputs = @(@{ name='license.sample'; path=$sample; pe=$false; pin=$files[0] })
    $taskSourceRecords = $null
    $taskOwnedFiles = [Collections.Generic.List[string]]::new()
    $taskRecords = @()
    $taskExpected = @{}
    & $copyLoop
    [IO.File]::Delete($staged)
    Assert-Stop '便携包默认使用解压目录中的运行库' "缺少 ONNX Runtime 文件：$work" {
        & $wrapper -SourceDirectory $work -OutputDirectory $work -RequireSourceManifest
    }
    # 清单通过后替换待打包的字节，验证同大小错包和截断包都不会被重新标记成当前版本。
    [IO.File]::WriteAllBytes($sample, [byte[]](4, 3, 2, 1))
    $taskExpected = @{}
    Assert-Stop '固定清单中的文件被替换' 'ONNX Runtime 文件与固定清单不符' { & $copyLoop }
    foreach ($name in $names) {
        Assert-Stop "混入其他构建的 $name" '来源便携包清单不一致' {
            Assert-TaskSourceRecord $records (Get-TaskFileRecord $sample $name)
        }
    }
    [IO.File]::WriteAllBytes($sample, [byte[]](1, 2))
    Assert-Stop '截断的程序' '来源便携包清单不一致' {
        Assert-TaskSourceRecord $records (Get-TaskFileRecord $sample $names[0])
    }
    foreach ($change in @(
        @{ package_name='cea.rustshot' }, @{ architecture='windows-arm64' }, @{ schema_version='1' },
        @{ product_version=$previous }, @{ package_version=$previous }, @{ product_version=@($current) }
    )) {
        $bad = @{} + $portable
        foreach ($k in $change.Keys) { $bad[$k] = $change[$k] }
        Save-TestSource $bad
        Assert-Stop '来源包身份错误' '来源便携包必须' {
            & $wrapper -SourceDirectory $work -RuntimeDirectory $source
        }
    }
    $portable.files = $files[1..($files.Count-1)]
    Save-TestSource $portable
    $missing = Get-TaskSourceRecords $work $current $true
    Assert-Stop '清单漏项' '来源便携包清单不一致' { Assert-TaskSourceRecord $missing $files[0] }
    $portable.files = $files + @(@{ path='RAISHOT.EXE'; bytes=4; sha256=$files[0].sha256 })
    Save-TestSource $portable
    Assert-Stop '清单重复项' '文件记录无效或重复' { Get-TaskSourceRecords $work $current $true }
    $portable.files = $files
    $raw = ConvertTo-Json -InputObject $portable -Depth 8 -Compress
    [IO.File]::WriteAllText($sourceFile, '{"package_\u006eame":"old",' + $raw.Substring(1), $utf8)
    Assert-Stop '清单重复字段' '重复字段' { Get-TaskSourceRecords $work $current $true }
    if (Get-ChildItem -LiteralPath $work -Filter '*.zip') { throw '拒绝路径意外创建了 ZIP。' }

    # 复用时允许排版和属性顺序不同，需拒绝同名链接以及会被 JSON 转换折叠的歧义清单。
    $expected = [Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $expected.Add('manifest.json', @{})
    $reference = '{"schema_version":1,"note":"a:b/\"c\"","files":[{"bytes":4}]}'
    $expectedManifest = $reference | ConvertFrom-Json
    function Test-Reuse([string]$Text, [switch]$Link) {
        $zip = [IO.Compression.ZipFile]::Open($reuse, [IO.Compression.ZipArchiveMode]::Create)
        try {
            $entry = $zip.CreateEntry('manifest.json')
            if ($Link) { $entry.ExternalAttributes = 0xa1ff0000 }
            $output = $entry.Open()
            try { $output.Write($utf8.GetBytes($Text)) } finally { $output.Dispose() }
        } finally { $zip.Dispose() }
        try { Test-TaskZipContent $reuse $expected $expectedManifest }
        finally { [IO.File]::Delete($reuse) }
    }
    if (!(Test-Reuse ($expectedManifest | ConvertTo-Json -Depth 6))) { throw '合法清单不能复用。' }
    if (Test-Reuse $reference -Link) { throw '不应复用链接。' }
    foreach ($bad in @("[$reference]", ('{"schema_\u0076ersion":2,' + $reference.Substring(1)),
        ("{'schema_version':2," + $reference.Substring(1)), ('{schema_version:2,' + $reference.Substring(1)),
        $reference.Replace(':1,', ':1.0,'), $reference.Replace(':4}', ':4.0}'),
        $reference.Replace('"bytes"', '"bytes":5,"bytes"'))) {
        if (Test-Reuse $bad) { throw "不应复用异常清单 $bad" }
    }
} finally {
    Assert-NoReparseAncestor $work
    foreach ($path in $sourceFile, $sample, $staged, $reuse) {
        if ([IO.File]::Exists($path)) { [IO.File]::Delete($path) }
    }
    [IO.Directory]::Delete($work, $false)
}
'便携包来源检查通过，错版、混装和未列出的程序或运行库会在打包前停止。'

# 仅载入校验函数，使用内存 ZIP。版本通过后故意以清单自引用触发下一项文件检查。
$publisher = Join-Path $root 'quicker/Publish-Dependency.ps1'
$ast = [Management.Automation.Language.Parser]::ParseFile($publisher, [ref]$null, [ref]$null)
$definition = $ast.Find({
    param($node)
    $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq 'Test-PreparedPackage'
}, $false)
. ([scriptblock]::Create($definition.Extent.Text))

function Test-InMemoryManifest($Manifest, [string]$PackageVersion) {
    $stream = [IO.MemoryStream]::new()
    try {
        $archive = [IO.Compression.ZipArchive]::new($stream, [IO.Compression.ZipArchiveMode]::Create, $true)
        try {
            $entry = $archive.CreateEntry('manifest.json').Open()
            try { $entry.Write([Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $Manifest -Depth 5))) }
            finally { $entry.Dispose() }
        } finally { $archive.Dispose() }
        $stream.Position = 0
        Test-PreparedPackage $stream
    } finally { $stream.Dispose() }
}

$manifest = @{
    schema_version = 1; package_name = 'cea.rustshot'; architecture = 'windows-x64'
    package_version = $previous; product_version = $previous; files = @(@{ path = 'manifest.json' })
}
Assert-Stop '复用同版旧包' '文件清单存在' { Test-InMemoryManifest $manifest $previous }
Assert-Stop '指定版本与旧包不符' 'package_version 必须' { Test-InMemoryManifest $manifest $current }
foreach ($field in 'product_version', 'package_version') {
    foreach ($value in @($current, $null, 1, @($previous))) {
        $manifest[$field] = $value
        Assert-Stop "无效的 $field" "$field 必须" { Test-InMemoryManifest $manifest $previous }
    }
    $manifest.Remove($field)
    Assert-Stop "缺少 $field" "$field 必须" { Test-InMemoryManifest $manifest $previous }
    $manifest[$field] = $previous
}
'依赖包版本和项目声明检查通过。'
