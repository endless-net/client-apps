param(
    [Parameter(Mandatory)][ValidatePattern('^v0\.\d+\.\d+$')][string]$Tag,
    [Parameter(Mandatory)][ValidatePattern('^[0-9a-f]{40}$')][string]$Commit
)
$ErrorActionPreference = 'Stop'
$root = Join-Path $PSScriptRoot '..'
if ((git -C $root rev-parse HEAD) -cne $Commit) { throw 'Не совпадает commit сборки' }
if (git -C $root status --porcelain --untracked-files=no) { throw 'Сборка изменила исходники' }
$profile = Get-Content -Raw -LiteralPath "$root/.ci/profile.json" | ConvertFrom-Json
$dest = Join-Path $root 'out/release'
New-Item -ItemType Directory -Path $dest | Out-Null
$version = $Tag.Substring(1)
foreach ($id in $profile.products) {
    $base = "endlessnet.$id-$version"
    $files = @("$root/out/catalog/endlessnet/$base.msi", "$root/out/catalog/endlessnet/$base.json")
    $record = Get-Content -Raw -LiteralPath $files[1] | ConvertFrom-Json
    if ($record.sha256 -ne (Get-FileHash -LiteralPath $files[0]).Hash -or
        $record.id -cne "endlessnet.$id" -or $record.platform -cne $profile.platform -or
        $record.version -cne $version) { throw "Некорректный пакет $id" }
    Copy-Item -LiteralPath $files -Destination $dest
    Compress-Archive -LiteralPath $files -DestinationPath "$dest/$base-windows-amd64.zip" -CompressionLevel NoCompression
}
@{component=$profile.component; commit=$Commit; tag=$Tag; products=$profile.products; platform=$profile.platform} |
    ConvertTo-Json | Set-Content -LiteralPath "$dest/source.json" -Encoding utf8NoBOM
$manifest = Get-ChildItem -LiteralPath $dest -File | Sort-Object Name | ForEach-Object {
    "$((Get-FileHash -LiteralPath $_.FullName).Hash.ToLowerInvariant())  $($_.Name)"
}
if ($manifest.Count -ne 10) { throw 'Неполный комплект артефактов' }
[IO.File]::WriteAllText("$dest/checksums.txt", ($manifest -join [char]10) + [char]10, [Text.UTF8Encoding]::new($false))
