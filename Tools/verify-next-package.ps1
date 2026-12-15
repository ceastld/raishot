#requires -Version 7.0
# 默认只验证合成清单。可选传入已准备好的依赖 ZIP 和对应三段版本，在临时副本上验证完整导出。
[CmdletBinding()]
param([string]$PreparedZip, [string]$PackageVersion)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if ([bool]$PreparedZip -ne [bool]$PackageVersion) { throw '请同时指定 -PreparedZip 和 -PackageVersion。' }
$publishRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'Read-PackageManifest.ps1')
$publisher = Join-Path $publishRoot 'quicker/Publish-Dependency.ps1'
$ast = [Management.Automation.Language.Parser]::ParseFile($publisher, [ref]$null, [ref]$null)
$functions = $ast.FindAll({
    param($node)
    $node -is [Management.Automation.Language.FunctionDefinitionAst] -and
        $node.Name -in 'Resolve-PublishPath', 'Assert-PublishLocalPath', 'Resolve-NextLocalPath', 'Write-NextPackage', 'Get-PublishStreamHash'
}, $false)
foreach ($fn in $functions) { . ([scriptblock]::Create($fn.Extent.Text)) }

function Assert-Rejected([string]$Expected, [scriptblock]$Check) {
    try { & $Check | Out-Null }
    catch { if ($_.Exception.Message.Contains($Expected)) { return }; throw }
    throw "未按预期拒绝：$Expected"
}

function Assert-NextFile([string]$Path, [string]$Version) {
    $bytes = [IO.File]::ReadAllBytes($Path)
    $json = [Text.UTF8Encoding]::new($false, $true).GetString($bytes)
    $expected = '{"rai":{"schema_version":1,"package_name":"cea.rustshot","package_version":"V","product_version":"V","architecture":"windows-x64"}}'
    if ($bytes[0] -ne 123 -or ($json | ConvertFrom-Json -NoEnumerate | ConvertTo-Json -Compress) -cne $expected.Replace('"V"', '"' + $Version + '"')) {
        throw '导出应为无 BOM 的 UTF-8 JSON，且只含 rai 的五个字段。'
    }
}

function Test-PreparedFixture([string]$Empty = '', [string]$Fault = '', [switch]$PrepareOnly) {
    $vc = @('vcruntime140.dll', 'vcruntime140_1.dll', 'msvcp140.dll', 'msvcp140_1.dll')
    $ort = @('onnxruntime.dll', 'onnxruntime_providers_shared.dll', 'LICENSE-ONNXRuntime.txt', 'THIRD-PARTY-ONNXRuntime.txt')
    $names = @('raishot.exe', 'raishot-gpui.exe', 'raishot-cli.exe', 'LICENSE', 'THIRD_PARTY_NOTICES.md') + $vc + $ort
    $manifest = @{
        schema_version = 1; package_name = 'cea.rustshot'; architecture = 'windows-x64'
        product_version = '1.2.3'; package_version = '1.2.3'; files = @()
        runtime = @{ files = $vc }; ocr_runtime = @{ files = $ort }
    }
    # 此函数作用域内仅替换固定的 ONNX 文件清单。模拟每个文件的长度为 1，字节值为 0。
    function Get-Content([string]$LiteralPath, [switch]$Raw) {
        if (!$Raw -or $LiteralPath -cne (Join-Path $publishRoot 'dependencies/ppocr-cpu.json')) { throw '意外文件读取。' }
        $files = foreach ($name in $ort) { @{ name = $name; bytes = 1; sha256 = $oneByteHash } }
        @{ runtime = @{ files = @($files) } } | ConvertTo-Json -Depth 5
    }
    $sha = [Security.Cryptography.SHA256]::Create()
    $oneByteHash = [BitConverter]::ToString($sha.ComputeHash([byte[]]::new(1))).Replace('-', '')
    $archive = [IO.Compression.ZipFile]::Open($zip, [IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($name in $names) {
            $data = [byte[]]::new([int]($name -ne $Empty))
            $entry = $archive.CreateEntry($name).Open()
            try { $entry.Write($data) } finally { $entry.Dispose() }
            $manifest.files += @{
                path = $name; bytes = $data.Length
                sha256 = [BitConverter]::ToString($sha.ComputeHash($data)).Replace('-', '')
            }
        }
        switch ($Fault) {
            'schema-string' { $manifest.schema_version = '1' }
            'schema-boolean' { $manifest.schema_version = $true }
            'schema-array' { $manifest.schema_version = @(1) }
            'schema-float' { $manifest.schema_version = 1.0 }
            'package-array' { $manifest.package_name = @('cea.rustshot') }
            'architecture-array' { $manifest.architecture = @() }
            'runtime-array' { $manifest.runtime = @($manifest.runtime) }
            'size' { $manifest.files[0].bytes++ }
            'repeat-record' { $manifest.files += $manifest.files[0] }
            'repeat-entry' { [void]$archive.CreateEntry('RAISHOT.EXE') }
            'trailing-lf' { [void]$archive.CreateEntry("readme.txt`n") }
            'device' { [void]$archive.CreateEntry('nul.txt') }
            'traversal' { [void]$archive.CreateEntry('../other') }
            'link' { $archive.CreateEntry('link.txt').ExternalAttributes = 0xa1ff0000 }
            'reparse' { $archive.CreateEntry('link.txt').ExternalAttributes = 0x400 }
            'directory' { $archive.CreateEntry('folder').ExternalAttributes = 0x10 }
            'repeat-runtime' { $manifest.runtime.files += 'MSVCP140.DLL' }
            'hash' { $manifest.files[0].sha256 = '0' * 64 }
        }
        $entry = $archive.CreateEntry('manifest.json').Open()
        $json = $manifest | ConvertTo-Json -Depth 6
        if ($Fault -eq 'repeat-key') { $json = '{"package_\u006eame":"other",' + $json.Substring(1) }
        try { $entry.Write([Text.Encoding]::UTF8.GetBytes($json)) }
        finally { $entry.Dispose() }
    } finally { $archive.Dispose(); $sha.Dispose() }
    try {
        if ($PrepareOnly) {
            $result = & $publisher -PackageVersion 1.2.3 -PreparedZip $zip
            if ($result.status -cne 'prepared' -or $result.sha256 -ine (Get-FileHash -LiteralPath $zip).Hash) {
                throw '依赖包整体摘要不符。'
            }
            [IO.File]::Delete("$zip.sha256")
            return
        }
        & $publisher -PackageVersion 1.2.3 -PreparedZip $zip -NextPackageOut $output
        Assert-NextFile $output '1.2.3'
        [IO.File]::Delete($output)
    } finally { [IO.File]::Delete($zip) }
}

$dir = Resolve-NextLocalPath ('target/verify-next-' + [guid]::NewGuid().ToString('N'))
$zip = Join-Path $dir 'sample.zip'
$output = Join-Path $dir 'next.json'
if (Test-Path -LiteralPath $dir) { throw '测试目录已被占用。' }
[void][IO.Directory]::CreateDirectory($dir)
try {
    $fixture = [pscustomobject]@{
        schema_version = 1; package_name = 'cea.rustshot'; package_version = '1.2.3'
        product_version = '1.2.3'; architecture = 'windows-x64'
        files = @(@{ path = 'local-only' }); extra = 'ignored'
    }
    Write-NextPackage $output $fixture '1.2.3'
    Assert-NextFile $output '1.2.3'
    Assert-Rejected '已存在' { & $publisher -PackageVersion 1.2.3 -PreparedZip $zip -NextPackageOut $output }
    Assert-NextFile $output '1.2.3'
    [IO.File]::Delete($output)
    $fixture.package_name = @('cea.rustshot')
    Assert-Rejected 'package_name' { Write-NextPackage $output $fixture '1.2.3' }
    Assert-Rejected '仅支持离线' { & $publisher -PackageVersion 1.2.3 -NextPackageOut $output }
    Assert-Rejected '-RequireSourceManifest' { & $publisher -PackageVersion 1.2.3 -RequireSourceManifest -PreparedZip $zip }
    Assert-Rejected '-RequireSourceManifest' { & $publisher -PackageVersion 1.2.3 -RequireSourceManifest -NextPackageOut $output }
    # 输入 ZIP 尚不存在，即使保护失效也无法进入上传。
    Assert-Rejected '仅支持离线' { & $publisher -PackageVersion 1.2.3 -PreparedZip $zip -NextPackageOut $output -Upload }
    Assert-Rejected '普通本地路径' { Resolve-NextLocalPath 'OneDrive/sample.json' }
    if ([IO.File]::Exists($output)) { throw '拒绝后不应留下输出。' }

    $stream = [IO.MemoryStream]::new([byte[]]::new(1))
    try {
        Assert-Rejected '实际大小超过' { Get-PublishStreamHash $stream 0 }
        $stream.Position = 0
        Assert-Rejected '实际大小小于' { Get-PublishStreamHash $stream 2 }
    } finally { $stream.Dispose() }
    Test-PreparedFixture
    Test-PreparedFixture -PrepareOnly
    foreach ($fault in 'schema-string', 'schema-boolean', 'schema-array', 'schema-float') {
        Assert-Rejected 'schema_version 必须' { Test-PreparedFixture -PrepareOnly -Fault $fault }
    }
    Assert-Rejected 'package_name 必须' { Test-PreparedFixture -PrepareOnly -Fault 'package-array' }
    Assert-Rejected 'architecture 必须' { Test-PreparedFixture -PrepareOnly -Fault 'architecture-array' }
    Assert-Rejected '运行库清单必须' { Test-PreparedFixture -PrepareOnly -Fault 'runtime-array' }
    Assert-Rejected '重复字段' { Test-PreparedFixture -PrepareOnly -Fault 'repeat-key' }
    Assert-Rejected '重复字段' { Test-PreparedFixture -Fault 'repeat-key' }
    Assert-Rejected '程序或运行库不能为空' { Test-PreparedFixture -PrepareOnly -Empty 'raishot-cli.exe' }
    Test-PreparedFixture -Empty 'LICENSE'
    foreach ($binary in 'raishot.exe', 'raishot-gpui.exe', 'raishot-cli.exe', 'vcruntime140.dll',
        'vcruntime140_1.dll', 'msvcp140.dll', 'msvcp140_1.dll', 'onnxruntime.dll', 'onnxruntime_providers_shared.dll') {
        Assert-Rejected '程序或运行库不能为空' { Test-PreparedFixture -Empty $binary }
    }
    foreach ($fault in 'repeat-entry', 'trailing-lf', 'device', 'traversal', 'link', 'reparse', 'directory') {
        Assert-Rejected '条目重复或路径无效' { Test-PreparedFixture -Fault $fault }
    }
    foreach ($fault in 'size', 'hash') {
        Assert-Rejected '文件大小或 SHA-256 不符' { Test-PreparedFixture -Fault $fault }
    }
    Assert-Rejected '文件清单存在' { Test-PreparedFixture -Fault 'repeat-record' }
    Assert-Rejected '运行库文件引用缺失或重复' { Test-PreparedFixture -Fault 'repeat-runtime' }
    if ([IO.File]::Exists($output) -or [IO.File]::Exists("$zip.sha256")) { throw '合成核验残留输出。' }

    if ($PreparedZip) {
        $source = Resolve-NextLocalPath $PreparedZip
        [IO.File]::Copy($source, $zip, $false)
        $params = @{ PackageVersion = $PackageVersion; PreparedZip = $zip }
        $result = & $publisher @params -NextPackageOut $output
        Assert-NextFile $output $PackageVersion
        if ($null -ne $result -or [IO.File]::Exists("$zip.sha256")) { throw '导出不应带有路径回执或新校验文件。' }
        [IO.File]::Delete($output)
        $normal = & $publisher @params
        if ($normal.status -cne 'prepared' -or ![IO.File]::Exists("$zip.sha256")) { throw '默认准备行为发生变化。' }
        & $publisher @params -NextPackageOut $output
        Assert-NextFile $output $PackageVersion
        [IO.File]::Delete($output)
        [IO.File]::WriteAllText("$zip.sha256", 'bad-checksum')
        Assert-Rejected '.sha256 内容不同' { & $publisher @params -NextPackageOut $output }
        if ([IO.File]::Exists($output)) { throw '校验失败后不应导出清单。' }
        '已有依赖 ZIP 副本核验通过。'
    }
    'Next 清单导出检查通过。'
} finally {
    foreach ($owned in $output, "$zip.sha256", $zip) { [IO.File]::Delete($owned) }
    [IO.Directory]::Delete($dir)
}
