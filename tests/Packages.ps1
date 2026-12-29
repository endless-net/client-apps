param([string]$BuiltOutput, [string]$Version = '0.2.1')
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$work = Join-Path ([IO.Path]::GetTempPath()) ("endlessnet-packages-" + [guid]::NewGuid())
$build = Join-Path $PSScriptRoot '..\build.ps1'
$catalog = Join-Path $work 'catalog\endlessnet'
if ($BuiltOutput) { $catalog = Join-Path (Resolve-Path $BuiltOutput).Path 'catalog\endlessnet' }

function Test-ApplicationPackage([string]$Id, [string]$Version) {
    $name = "endlessnet.$Id"
    $base = Join-Path $catalog "$name-$Version"
    $entry = Get-Content -LiteralPath "$base.json" -Raw | ConvertFrom-Json
    if ($entry.id -cne $name -or $entry.version -cne $Version -or
        $entry.sha256 -ne (Get-FileHash -LiteralPath "$base.msi").Hash) {
        throw "Неверная запись каталога $name $Version"
    }
    $dir = Join-Path $work "extract-$Id-$Version"
    $tables = go -C "$PSScriptRoot/../scripts/installer" run . inspect "$base.msi" $dir | ConvertFrom-Json
    if ($LASTEXITCODE) { throw "Ошибка чтения $name" }
    $package = @{}
    foreach ($row in $tables.Property) { $package[$row.Property] = $row.Value }
    $directories = @{}
    foreach ($row in $tables.Directory) { $directories[$row.Directory] = $row }
    $current = 'INSTALLDIR'
    foreach ($leaf in $name,'endlessnet','Apps','EndlessNet') {
        $row = $directories[$current]
        if ($row.DefaultDir.Split('|')[-1] -cne $leaf) { throw "Неверный каталог $leaf" }
        $current = $row.Directory_Parent
    }
    $exeComponent = $tables.Component | Where-Object KeyPath -eq 'Exe'
    $shortcut = $tables.Shortcut | Where-Object Component_ -eq $exeComponent.Component
    if ($current -cne 'ProgramFiles64Folder' -or $package.ProductVersion -cne $Version -or
        $exeComponent.Directory_ -cne 'INSTALLDIR' -or $exeComponent.Attributes -ne 256 -or
        $shortcut.Directory_ -cne 'ProgramMenuFolder' -or $shortcut.Target -cne 'Main' -or
        $tables.Media[0].Cabinet -cne '#payload.cab' -or
        $tables.Media[0].LastSequence -ne $tables.File.Count -or
        @($tables.Upgrade | Where-Object UpgradeCode -eq $package.UpgradeCode).Count -ne 2) {
        throw "Неверное назначение пакета $name"
    }
    $files = Join-Path $dir 'files'
    New-Item -ItemType Directory -Force $files | Out-Null
    & "$env:SystemRoot\System32\expand.exe" "$dir\payload.cab" '-F:*' $files | Out-Null
    if ($LASTEXITCODE) { throw "Ошибка распаковки $name" }
    $names = @{}
    foreach ($row in $tables.File) {
        $names[$row.FileName.Split('|')[-1]] = $row.File
        if ((Get-Item -LiteralPath "$files/$($row.File)").Length -ne $row.FileSize) {
            throw "Неверный размер $($row.File)"
        }
    }
    if ($names['app.exe'] -cne 'Exe') { throw "Нет app.exe в $name" }
    $app = Get-Content -LiteralPath "$files/$($names['app.json'])" -Raw | ConvertFrom-Json
    if ($app.id -cne $name -or $app.publisher -cne 'endlessnet' -or
        $app.version -cne $Version -or $app.actions[0].id -cne 'connect' -or
        $app.widgets[0].action -cne 'connect' -or
        $app.sha256 -ne (Get-FileHash -LiteralPath "$files/Exe").Hash) {
        throw "Неверное содержимое $name"
    }
    $expected = @('app.so','flutter_windows.dll','icudtl.dat','msvcp140.dll','vcruntime140.dll','vcruntime140_1.dll')
    if ($Id -eq 'rdp') { $expected += @('endlessnet_rdp.dll','freerdp3.dll','winpr3.dll') }
    if ($Id -eq 'vnc') { $expected += 'assist.exe' }
    foreach ($file in $expected) {
        if (!$names.ContainsKey($file)) { throw "Нет $file в $Id" }
    }
    return [pscustomobject]$package
}

if (!$BuiltOutput) { & $build -Output $work -Version $Version }
$initial = @{}
foreach ($id in 'ssh','rdp','vnc') {
    $initial[$id] = Test-ApplicationPackage $id $Version
}
if (($initial.Values.UpgradeCode | Sort-Object -Unique).Count -ne 3) {
    throw 'Пакеты не должны заменять друг друга'
}
if ($BuiltOutput) {
    Write-Output "Проверено содержимое трёх собранных MSI без установки."
    return
}
$next = [version]$Version
$newVersion = "0.$($next.Minor).$($next.Build + 1)"
& $build -Output $work -Product ssh -Version $newVersion
$upgrade = Test-ApplicationPackage 'ssh' $newVersion
if ($upgrade.UpgradeCode -ne $initial.ssh.UpgradeCode -or
    $upgrade.ProductCode -eq $initial.ssh.ProductCode -or
    @(Get-ChildItem -LiteralPath $catalog -Filter '*.msi').Count -ne 4) {
    throw 'Обновление нарушает независимость продуктов'
}
foreach ($id in 'ssh','rdp','vnc') {
    if ((Test-ApplicationPackage $id $Version).ProductCode -ne $initial[$id].ProductCode) {
        throw "Перезаписан предыдущий пакет $id"
    }
}
Write-Output "Проверено 4 MSI без установки. Временный каталог: $work"
