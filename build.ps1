param(
    [ValidatePattern('^0\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,4})$')]
    [string]$Version = '0.2.1',
    [ValidateSet('ssh','rdp','vnc')]
    [string[]]$Product = @('ssh','rdp','vnc'),
    [string]$Output = 'out',
    [string]$RdpStage = $env:ENDLESSNET_RDP_STAGE,
    [switch]$Offline
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
if (([version]$Version).Minor -gt 255 -or ([version]$Version).Build -gt 65535) {
    throw 'Версия не помещается в поля Windows Installer.'
}
# Keep each installed file in its own stable MSI component.
function Get-PackageTree([string]$Folder, [string]$Relative = '') {
    foreach ($entry in Get-ChildItem -LiteralPath $Folder | Sort-Object Name) {
        $leaf = [Security.SecurityElement]::Escape($entry.Name)
        $path = $Relative + $entry.Name
        if ($entry.PSIsContainer) {
            "<Directory Name=""$leaf"">"
            Get-PackageTree $entry.FullName "$path\"
            '</Directory>'
        } else {
            $escaped = [Security.SecurityElement]::Escape($path)
            $key = 'F' + [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($path))).Substring(0,32)
            $components.Add("<ComponentRef Id=""$key""/>")
            "<Component Id=""$key"" Guid=""*"" Bitness=""always64"">"
            if ($path -eq 'app.exe') {
                '<File Id="Exe" Source="app.exe" KeyPath="yes">'
                "<Shortcut Id=""Menu"" Directory=""ProgramMenuFolder"" Name=""EndlessNet $name"" Advertise=""yes""/>"
                '</File>'
            } else {
                "<File Source=""$escaped"" KeyPath=""yes""/>"
            }
            '</Component>'
        }
    }
}

$previous = $env:ENDLESSNET_APP
Push-Location $PSScriptRoot
try {
    $source = Join-Path $Output 'catalog\endlessnet'
    New-Item -ItemType Directory -Force $source | Out-Null
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    $vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    $runtime = Get-ChildItem "$vs/VC/Redist/MSVC/*/x64/Microsoft.VC*.CRT" -Directory |
        Sort-Object { [version]$_.Parent.Parent.Name } -Descending | Select-Object -First 1
    if (!$runtime) { throw 'Не найден Visual C++ Runtime для x64.' }
    if ($Offline) { flutter pub get --offline --enforce-lockfile }
    else { flutter pub get --enforce-lockfile }
    foreach ($item in @(
        @('ssh','SSH','Терминал SSH с входом по ключу','FF04C960-7DCB-4071-93AE-908A79D38F9D'),
        @('rdp','RDP','Удалённый рабочий стол с проверкой сертификата','74E65571-1B22-4F85-A4D3-A9FC6649D143'),
        @('vnc','VNC','Просмотр экрана и управление по приглашению','7509DE98-083D-4D47-880B-4A60D42BD84B')
    )) {
        $id,$name,$description,$guid = $item
        if ($id -notin $Product) {continue}
        $env:ENDLESSNET_APP = $id
        $dir = Join-Path $Output "$id-$Version"
        $bundle = Join-Path $dir ('payload-' + [guid]::NewGuid())
        New-Item -ItemType Directory -Force $bundle | Out-Null
        flutter build windows --release --no-pub --build-name=$Version -t "lib/$id/main.dart"
        $release = 'build/windows/x64/runner/Release'
        foreach ($file in 'app.exe','flutter_windows.dll','file_selector_windows_plugin.dll','data') {
            Copy-Item -LiteralPath "$release/$file" -Destination $bundle -Recurse
        }
        if ($id -eq 'rdp') {
            if (!$RdpStage) {
                $RdpStage = Join-Path $PSScriptRoot 'out/rdp-sdk/stage'
                if (!(Test-Path "$RdpStage/lib/freerdp3.lib")) {
                    & ./native/rdp/build-freerdp.ps1 -BuildRoot "$PSScriptRoot/out/rdp-sdk" -Generator 'Visual Studio 17 2022'
                }
            }
            $stage = (Resolve-Path $RdpStage).Path
            cmake -S native/rdp -B out/bridge -G 'Visual Studio 17 2022' -A x64 "-DRDP_STAGE:PATH=$stage"
            cmake --build out/bridge --config Release --parallel 4
            ctest --test-dir out/bridge -C Release --output-on-failure
            Copy-Item -LiteralPath out/bridge/Release/endlessnet_rdp.dll -Destination $bundle
            Get-ChildItem "$stage/bin" -Filter '*.dll' | Copy-Item -Destination $bundle
            Copy-Item -LiteralPath "$stage/licenses" -Destination $bundle -Recurse
        }
        if ($id -eq 'vnc') {
            $helper = Join-Path (Resolve-Path $bundle).Path 'assist.exe'
            Push-Location native/vnc
            try {
                go build -trimpath -buildvcs=false -o $helper .
            } finally { Pop-Location }
        }
        # Ship the redistributable DLLs next to each runner, including on clean PCs.
        Get-ChildItem -LiteralPath $runtime.FullName -Filter '*.dll' | Copy-Item -Destination $bundle -Force
        $record = [ordered]@{
            format=1; publisher='endlessnet'; id="endlessnet.$id"; name=$name; description=$description
            version=$Version; platform='windows-x64'; sha256=(Get-FileHash "$bundle/app.exe").Hash.ToLowerInvariant()
            actions=@(@{id='connect'; title='Подключиться'; condition='address'})
            widgets=@(@{id='quick'; title='Быстрый доступ'; preview=$description; sizes=@('1x1','2x1'); action='connect'; source='package'})
        }
        $record | ConvertTo-Json -Depth 6 | Set-Content -Encoding utf8NoBOM "$bundle/app.json"
        $components = [Collections.Generic.List[string]]::new()
        $tree = Get-PackageTree $bundle
        @"
<Installer>
  <Package Name="EndlessNet $name" Manufacturer="EndlessNet" Version="$Version" UpgradeCode="$guid" Scope="perMachine">
    <MajorUpgrade DowngradeErrorMessage="Установлена более новая версия."/>
    <MediaTemplate EmbedCab="yes"/>
    <StandardDirectory Id="ProgramFiles64Folder">
      <Directory Id="Root" Name="EndlessNet"><Directory Id="Apps" Name="Apps">
        <Directory Id="Publisher" Name="endlessnet"><Directory Id="INSTALLDIR" Name="endlessnet.$id">
          $tree
        </Directory></Directory>
      </Directory></Directory>
    </StandardDirectory>
    <StandardDirectory Id="ProgramMenuFolder"/>
    <Feature Id="Main">$components</Feature>
  </Package>
</Installer>
"@ | Set-Content -Encoding utf8NoBOM "$dir/package.xml"
        $base = "$source/endlessnet.$id-$Version"
        & go -C scripts/installer run . build (Resolve-Path "$dir/package.xml").Path (Resolve-Path $bundle).Path ([IO.Path]::GetFullPath("$base.msi", $PSScriptRoot))
        if ($LASTEXITCODE) { throw "Ошибка сборки MSI $id" }
        $record.sha256 = (Get-FileHash "$base.msi").Hash.ToLowerInvariant()
        $record | ConvertTo-Json -Depth 6 | Set-Content -Encoding utf8NoBOM "$base.json"
    }
} finally {
    $env:ENDLESSNET_APP = $previous
    Pop-Location
}
