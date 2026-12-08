#requires -Version 7.0
[CmdletBinding()]
param(
    [string] $Destination = (Join-Path $env:LOCALAPPDATA 'Programs/DistritoAmbar'),
    [string] $RuntimeSource,
    [switch] $ChooseFolder,
    [switch] $NoLaunch,
    [switch] $VerifyOnly
)

$ErrorActionPreference = 'Stop'
if ($ChooseFolder) {
    Add-Type -AssemblyName System.Windows.Forms
    $dialog = [Windows.Forms.FolderBrowserDialog]::new()
    try {
        $dialog.Description = 'Escolha a pasta que receberá o Distrito Âmbar'
        $dialog.SelectedPath = Split-Path -Parent $Destination
        if ($dialog.ShowDialog() -ne 'OK') { return }
        $Destination = Join-Path $dialog.SelectedPath 'DistritoAmbar'
    } finally { $dialog.Dispose() }
}
if (!$VerifyOnly -and (Get-Process -Name larp-owned-uav -ErrorAction SilentlyContinue)) { throw 'Encerre a sessão do motor antes de atualizar a instalação.' }
$port = Join-Path $env:LOCALAPPDATA 'LarpPort'
if (!$VerifyOnly -and !$RuntimeSource) {
    $localRuntime = Join-Path $port 'windows-v1.2.1/Larp'
    $RuntimeSource = Join-Path $PSScriptRoot 'runtime'
    if (!(Test-Path -LiteralPath $RuntimeSource)) { $RuntimeSource = $localRuntime }
}
if ($RuntimeSource -and !(Test-Path -LiteralPath (Join-Path $RuntimeSource 'bin/larp-owned-uav.exe') -PathType Leaf)) {
    if ($PSBoundParameters.ContainsKey('RuntimeSource')) { throw 'O pacote informado não contém bin/larp-owned-uav.exe.' }
    $RuntimeSource = $null
}
$dest = (New-Item -ItemType Directory -Path $Destination -Force).FullName
$runtime = (New-Item -ItemType Directory -Path (Join-Path $dest 'runtime/bin') -Force).Parent.FullName
$bin = Join-Path $runtime 'bin'
foreach ($name in @('Start-DistritoAmbar.ps1','Start-DistritoEngine.ps1','Start-Port.ps1','DistritoIni.ps1','DistritoBcpack.ps1','DistritoAmbar.xaml','DistritoAmbar.ico','HybridVI.png','MareDeNeon.jpg','ttdb-texturas-pc.py')) {
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination $dest -Force
}
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'controls.example.ini') -Destination $dest -Force
$controlsLicense = Join-Path $PSScriptRoot '../LICENSE-controls.txt'
if (Test-Path -LiteralPath $controlsLicense -PathType Leaf) { Copy-Item -LiteralPath $controlsLicense -Destination $dest -Force }
if ($RuntimeSource) {
foreach ($name in @('D3D12','dlss','fsr','dittosr','shader-replace','larp-owned-uav.exe','msvcp140.dll','vcruntime140_1.dll','vcruntime140.dll','SDL3.dll')) {
    $source = Join-Path $RuntimeSource "bin/$name"
    if (Test-Path -LiteralPath $source) { Copy-Item -LiteralPath $source -Destination $bin -Recurse -Force }
}
}
$tools = (New-Item -ItemType Directory -Path (Join-Path $dest 'tools') -Force).FullName
foreach ($name in @('pc_xg.dll','pc_stream.dll','pc_system.dll','python','dxc')) {
    $source = Join-Path $PSScriptRoot "tools/$name"
    if (!(Test-Path -LiteralPath $source)) { $source = Join-Path $PSScriptRoot "../target-native/barreira-nativa/$name" }
    if (Test-Path -LiteralPath $source) { Copy-Item -LiteralPath $source -Destination $tools -Recurse -Force }
}
$portableShell = Join-Path $PSScriptRoot '../portable/pwsh'
$installedShell = Join-Path $dest 'portable/pwsh/pwsh.exe'
if (Test-Path -LiteralPath (Join-Path $portableShell 'pwsh.exe') -PathType Leaf) {
    $portableDestination = (New-Item -ItemType Directory -Path (Join-Path $dest 'portable') -Force).FullName
    Copy-Item -LiteralPath $portableShell -Destination $portableDestination -Recurse -Force
}
$launcherShell = if (Test-Path -LiteralPath $installedShell -PathType Leaf) { $installedShell } else { (Get-Process -Id $PID).Path }
if ($RuntimeSource) {
foreach ($name in @('LICENSE','LICENSE.txt','LICENSE-Direct3D12.txt','README.txt','BUILD.txt','options.ini')) {
    $source = Join-Path $RuntimeSource $name
    if (!(Test-Path -LiteralPath $source) -and $name -eq 'LICENSE') { $source = Join-Path $PSScriptRoot '../larp-1.2.1/LICENSE' }
    if (Test-Path -LiteralPath $source) { Copy-Item -LiteralPath $source -Destination $runtime -Force }
}

}
if ($VerifyOnly) { return }
$user = (New-Item -ItemType Directory -Path (Join-Path $env:LOCALAPPDATA 'DistritoAmbar') -Force).FullName
$profile = Join-Path $user 'perfil.json'
$state = if (Test-Path -LiteralPath $profile) { Get-Content -LiteralPath $profile -Raw | ConvertFrom-Json -AsHashtable } else { @{} }
$state.Runtime = $runtime
if (!$state.Data) { $state.Data = Join-Path $user 'dados' }
foreach ($mode in @('intro','map')) {
    $target = Join-Path $state.Data "$mode/7952987A"
    if (Test-Path -LiteralPath $target) { continue }
    $null = New-Item -ItemType Directory -Path $target -Force
    $seed = if ($mode -eq 'intro') { 'bc32-series-x-intro-data' } else { 'bc21-map-data' }
    foreach ($name in @('saves','settings.ini')) {
        $source = Join-Path $port "$seed/7952987A/$name"
        if (Test-Path -LiteralPath $source) { Copy-Item -LiteralPath $source -Destination $target -Recurse }
    }
}
$state | ConvertTo-Json | Set-Content -LiteralPath "$profile.tmp" -Encoding utf8
Move-Item -LiteralPath "$profile.tmp" -Destination $profile -Force
$shell = New-Object -ComObject WScript.Shell
foreach ($folder in @([Environment]::GetFolderPath('DesktopDirectory'), [Environment]::GetFolderPath('Programs'))) {
    $link = $shell.CreateShortcut((Join-Path $folder 'Hybrid VI.lnk'))
    $link.TargetPath = $launcherShell
    $link.Arguments = '-NoProfile -ExecutionPolicy RemoteSigned -STA -WindowStyle Hidden -File "' + (Join-Path $dest 'Start-DistritoAmbar.ps1') + '"'
    $link.IconLocation = (Join-Path $dest 'DistritoAmbar.ico') + ',0'
    $link.WorkingDirectory = $dest
    $link.Description = 'Hybrid VI'
    $link.Save()
}
Write-Output "Hybrid VI instalado em $dest"
if (!$NoLaunch) { Invoke-Item -LiteralPath (Join-Path ([Environment]::GetFolderPath('DesktopDirectory')) 'Hybrid VI.lnk') }
