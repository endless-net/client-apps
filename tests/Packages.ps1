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
    wix msi decompile "$base.msi" -x "$dir\files" -o "$dir\package.wxs" | Out-Host
    if ($LASTEXITCODE) {throw "Ошибка распаковки $name"}
    [xml]$xml = Get-Content -LiteralPath "$dir\package.wxs" -Raw
    $package = $xml.Wix.Package
    $folder = $package.StandardDirectory | Where-Object Id -eq 'ProgramFiles64Folder'
    $target = $folder.Directory.Directory.Directory.Directory
    $exeComponent = $target.SelectSingleNode(".//*[local-name()='Component'][*[local-name()='File' and @Id='Exe']]")
    if ($folder.Directory.Name -cne 'EndlessNet' -or
        $folder.Directory.Directory.Name -cne 'Apps' -or
        $folder.Directory.Directory.Directory.Name -cne 'endlessnet' -or
        $target.Name -cne $name -or $package.Version -cne $Version -or
        $exeComponent.Bitness -ne 'always64' -or
        $exeComponent.Shortcut.Directory -ne 'ProgramMenuFolder') {
        throw "Неверное назначение пакета $name"
    }
    $manifest = $target.SelectSingleNode(".//*[local-name()='File' and @Name='app.json']")
    $binary = $exeComponent.File
    $app = Get-Content -LiteralPath "$dir\files\File\$($manifest.Id)" -Raw | ConvertFrom-Json
    if ($app.id -cne $name -or $app.publisher -cne 'endlessnet' -or
        $app.version -cne $Version -or $app.actions[0].id -cne 'connect' -or
        $app.widgets[0].action -cne 'connect' -or
        $app.sha256 -ne (Get-FileHash -LiteralPath "$dir\files\File\$($binary.Id)").Hash) {
        throw "Неверное содержимое $name"
    }
    $expected = @('app.so','flutter_windows.dll','icudtl.dat','msvcp140.dll','vcruntime140.dll','vcruntime140_1.dll')
    if ($Id -eq 'rdp') { $expected += @('endlessnet_rdp.dll','freerdp3.dll','winpr3.dll') }
    if ($Id -eq 'vnc') { $expected += 'assist.exe' }
    foreach ($file in $expected) {
        if (!$target.SelectSingleNode(".//*[local-name()='File' and @Name='$file']")) { throw "Нет $file в $Id" }
    }
    return $package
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
