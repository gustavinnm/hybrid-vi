#requires -Version 7.0
param(
    [Parameter(Mandatory)][string] $PortablePowerShell,
    [Parameter(Mandatory)][string] $Engine,
    [Parameter(Mandatory)][string] $EngineSource,
    [Parameter(Mandatory)][string] $ReplacementShaders,
    [Parameter(Mandatory)][string] $AgilitySdk,
    [string] $LocalRuntime,
    [Parameter(Mandatory)][string] $Output
)

$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$portable = (Resolve-Path -LiteralPath $PortablePowerShell).Path
$shaderRoot = (Resolve-Path -LiteralPath $ReplacementShaders).Path
$engineSourceRoot = (Resolve-Path -LiteralPath $EngineSource).Path
$sdk = (Resolve-Path -LiteralPath $AgilitySdk).Path
$engineFile = Get-Item -LiteralPath $Engine
if (!$engineFile.Exists -or $engineFile.PSIsContainer) { throw 'Informe o binário Windows x64 do motor.' }
foreach ($name in 'pwsh.exe','LICENSE.txt','ThirdPartyNotices.txt') {
    $null = Get-Item -LiteralPath (Join-Path $portable $name)
}
$build = Join-Path $env:TEMP ('HybridVI-Build-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $build
$payload = Join-Path $build 'payload.zip'
Add-Type -AssemblyName System.IO.Compression
try {
    $stream = [IO.File]::Open($payload, [IO.FileMode]::CreateNew)
    try {
        $zip = [IO.Compression.ZipArchive]::new($stream, [IO.Compression.ZipArchiveMode]::Create, $true)
        try {
            $scripts = Join-Path $repo 'scripts'
            foreach ($name in @('Start-DistritoAmbar.ps1','Start-DistritoEngine.ps1','Start-Port.ps1','DistritoIni.ps1','DistritoBcpack.ps1',
                    'Install-DistritoAmbar.ps1','DistritoAmbar.xaml','DistritoAmbar.ico','HybridVI.png',
                    'MareDeNeon.jpg','ttdb-texturas-pc.py','controls.example.ini')) {
                $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, (Join-Path $scripts $name), "scripts/$name")
            }
            $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, (Join-Path $repo 'LICENSE-controls.txt'), 'LICENSE-controls.txt')
            $runtimeFiles = @{
                'bin/larp-owned-uav.exe' = $engineFile.FullName
                'LICENSE' = Join-Path $engineSourceRoot 'LICENSE'
                'LICENSE-Direct3D12.txt' = Join-Path $sdk 'LICENSE.txt'
                'bin/D3D12/D3D12Core.dll' = Join-Path $sdk 'build/native/bin/x64/D3D12Core.dll'
            }
            foreach ($entry in $runtimeFiles.GetEnumerator()) {
                $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $entry.Value, "scripts/runtime/$($entry.Key)")
            }
            if ($LocalRuntime) {
                $localBin = Join-Path (Resolve-Path -LiteralPath $LocalRuntime).Path 'bin'
                foreach ($name in 'msvcp140.dll','vcruntime140_1.dll','vcruntime140.dll',
                    'dlss/nvngx_dlss.dll','dlss/nvngx_dlssd.dll','dlss/nvngx_dlssg.dll',
                    'fsr/amd_fidelityfx_framegeneration_dx12.dll','fsr/amd_fidelityfx_loader_dx12.dll','fsr/amd_fidelityfx_upscaler_dx12.dll') {
                    $dependency = Join-Path $localBin $name
                    if (Test-Path -LiteralPath $dependency -PathType Leaf) {
                        $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $dependency, "scripts/runtime/bin/$name")
                    }
                }
            }
            $shaders = @(Get-ChildItem -LiteralPath $shaderRoot -File -Recurse | Where-Object {
                $_.Name -cmatch '^[a-f0-9]{16}\.(compute|vertex|pixel|mesh)\.(dxil|interface|views)$' -and
                !($_.Attributes -band [IO.FileAttributes]::ReparsePoint)
            })
            $compiledShaders = 0
            foreach ($file in $shaders) {
                $relative = [IO.Path]::GetRelativePath($shaderRoot, $file.FullName).Replace('\','/')
                $source = Join-Path $engineSourceRoot ('shaders/replace/' + ($file.Name -replace '\.(dxil|interface|views)$', '.hlsl'))
                if (!(Test-Path -LiteralPath $source -PathType Leaf)) { continue }
                $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $file.FullName, "scripts/runtime/bin/shader-replace/$relative")
                if ($file.Extension -eq '.dxil') { $compiledShaders++ }
            }
            if (!$compiledShaders) { throw 'Nenhum shader substituto com código-fonte encontrado.' }
            foreach ($file in Get-ChildItem -LiteralPath $portable -File -Recurse) {
                if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
                if ($file.Extension -eq '.pdb' -or $file.Name -eq 'powershell.config.json') { continue }
                $relative = [IO.Path]::GetRelativePath($portable, $file.FullName).Replace('\','/')
                $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $file.FullName,
                    "portable/pwsh/$relative", [IO.Compression.CompressionLevel]::Fastest)
            }
        } finally { $zip.Dispose() }
    } finally { $stream.Dispose() }
    $csc = Join-Path $env:WINDIR 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
    $destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Output)
    $source = (Get-Item -LiteralPath (Join-Path $PSScriptRoot 'Setup.cs')).FullName
    $icon = (Get-Item -LiteralPath (Join-Path $repo 'scripts/DistritoAmbar.ico')).FullName
    & $csc /nologo /optimize+ /target:winexe /platform:x64 /r:System.IO.Compression.dll /r:System.IO.Compression.FileSystem.dll `
        "/win32icon:$icon" "/resource:$payload,HybridVI.Payload.zip" `
        "/out:$destination" $source
    if ($LASTEXITCODE) { throw "csc retornou $LASTEXITCODE" }
} finally {
    if (Test-Path -LiteralPath $payload -PathType Leaf) { Remove-Item -LiteralPath $payload }
    if (Test-Path -LiteralPath $build -PathType Container) { Remove-Item -LiteralPath $build }
}
