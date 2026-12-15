#requires -Version 5.1
<#
.SYNOPSIS
调用 Tools/package.ps1，按当前产品版本生成可下载的便携依赖。
.DESCRIPTION
省略 PackageVersion 时由 Tools/package.ps1 读取 Cargo.toml 产品版本。
正式发布使用 -RequireSourceManifest，默认从解压的便携包复用经清单核对的运行库。
打包不会修改动作源中的最低依赖版本。
.EXAMPLE
.\package-quicker.ps1
.EXAMPLE
.\package-quicker.ps1 -SourceDirectory target/iteration-next/release -IncludeProjectNotices
#>
[CmdletBinding()]
param(
    [ValidateNotNullOrEmpty()][string]$SourceDirectory = 'target/release',
    [ValidateNotNullOrEmpty()][string]$OutputDirectory = 'dist/quicker',
    [ValidatePattern('^[a-z0-9][a-z0-9._-]*$')][string]$PackageName = 'cea.rustshot',
    [ValidatePattern('^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$')]
    [string]$PackageVersion = '',
    [string]$RuntimeDirectory = '',
    [string]$OcrRuntimeDirectory = '',
    [ValidateNotNullOrEmpty()][string]$ReadmePath = 'quicker/PORTABLE-README.txt',
    [switch]$IncludeProjectNotices,
    [switch]$RequireSourceManifest
)

$ErrorActionPreference = 'Stop'
$taskArguments = @{
    SourceDirectory = $SourceDirectory
    OutputDirectory = $OutputDirectory
    PackageName = $PackageName
    PackageVersion = $PackageVersion
    RuntimeDirectory = $RuntimeDirectory
    OcrRuntimeDirectory = $OcrRuntimeDirectory
    ReadmePath = $ReadmePath
    StagingDirectory = 'target/qa/quicker-package'
    IncludeProjectNotices = $IncludeProjectNotices
    RequireSourceManifest = $RequireSourceManifest
}
& (Join-Path $PSScriptRoot 'Tools/package.ps1') @taskArguments
