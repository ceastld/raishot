#requires -Version 5.1
# 便携包来源、复用 ZIP 和依赖发布必须对同一份清单作出一致判断。流由调用方关闭。
function Read-PackageManifest([IO.Stream]$Stream, [long]$Length) {
    if ($Length -lt 2 -or $Length -gt 1MB) { throw 'manifest.json 大小无效。' }
    $bytes = [byte[]]::new($Length)
    $offset = 0
    while ($offset -lt $Length) {
        $read = $Stream.Read($bytes, $offset, $Length - $offset)
        if (!$read) { throw 'manifest.json 实际长度小于声明长度。' }
        $offset += $read
    }
    if ($Stream.ReadByte() -ne -1) { throw 'manifest.json 实际长度超过声明长度。' }
    $raw = [Text.UTF8Encoding]::new($false, $true).GetString($bytes)
    if ($raw[0] -eq [char]0xfeff) { $raw = $raw.Substring(1) }
    if ($raw -cnotmatch '\A\s*\{') { throw 'manifest.json 必须是单个对象。' }

    # PS 5.1 的 ConvertFrom-Json 也会折叠重复键。去掉字符串内容后，比较解析前后
    # 的成员数量，兼容转义键名和字段值里的冒号，拒绝注释和未用双引号包裹的键。
    function Get-ManifestMemberCount([string]$Text) {
        $shape = [regex]::Replace($Text, '"(?:[^"\\]|\\.)*"', '""')
        $count = [regex]::Matches($shape, ':').Count
        if ($shape -match '[''/]|,\s*[\]}]' -or [regex]::Matches($shape, '""\s*:').Count -ne $count) {
            throw 'manifest.json 不是标准 JSON 对象。'
        }
        return $count
    }
    $count = Get-ManifestMemberCount $raw
    $manifest = $raw | ConvertFrom-Json -ErrorAction Stop
    $json = ConvertTo-Json -InputObject $manifest -Compress -Depth 12
    if ($count -ne (Get-ManifestMemberCount $json)) { throw 'manifest.json 有重复字段或不支持的嵌套。' }
    return $manifest
}

# 精确核对字段名、标量类型和大小写。返回值只含允许导出的五个字段。
function Get-VerifiedPackageIdentity($Manifest, [string]$Name, [string]$Version) {
    $identity = [ordered]@{
        schema_version = 1; package_name = $Name; package_version = $Version
        product_version = $Version; architecture = 'windows-x64'
    }
    foreach ($key in $identity.Keys) {
        $field = $Manifest.PSObject.Properties[$key]
        if ($key -ceq 'schema_version') {
            if ($null -eq $field -or $field.Name -cne $key -or
                ($field.Value -isnot [int] -and $field.Value -isnot [long]) -or $field.Value -ne 1) {
                throw '清单的 schema_version 必须为整数 1。'
            }
        } elseif ($null -eq $field -or $field.Name -cne $key -or $field.Value -isnot [string] -or
            !$identity[$key].Equals($field.Value)) {
            throw "$Name 清单中的 $key 必须为字符串且等于 $($identity[$key])。请核对来源版本。"
        }
    }
    return $identity
}
