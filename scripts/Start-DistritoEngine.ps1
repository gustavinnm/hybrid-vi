#requires -Version 7.0
param(
    [Parameter(Mandatory)][string] $Configuration,
    [ValidateSet('Play','Prepare','Verify','Textures')][string] $Action = 'Play'
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
$PSStyle.OutputRendering = 'PlainText'
$ErrorView = 'ConciseView'
. (Join-Path $PSScriptRoot 'DistritoBcpack.ps1')
$p = Get-Content -LiteralPath $Configuration -Raw | ConvertFrom-Json -AsHashtable
$root = Split-Path -Parent $Configuration
$logDir = Join-Path $root 'logs'
$null = New-Item -ItemType Directory -Path $logDir -Force
$exe = Get-Item -LiteralPath (Join-Path $p.Game 'game_scarlett_master.exe')
$runtime = Get-Item -LiteralPath (Join-Path $p.Runtime 'bin/larp-owned-uav.exe')
$data = Join-Path $p.Data $p.Session
if ($Action -in @('Play','Prepare')) {
    if (!(Find-DistritoBcpackTable $exe.Directory.FullName)) {
        throw 'A pasta selecionada precisa conter bcpack-tables.bin na raiz ou dentro de data. O motor já está instalado.'
    }
    . (Join-Path $PSScriptRoot 'DistritoIni.ps1')
    $settingsFile = Join-Path $data '7952987A/settings.ini'
    if ($p.Picture) { Set-DistritoIniValues $settingsFile $p.Picture 'picture' }
    if ($p.Advanced) { Set-DistritoIniValues $settingsFile $p.Advanced 'untested' }
}
$catalog = if ($p.Textures) {
    Join-Path $p.Textures $p.Console
} else {
    $bank = if ($p.Console -eq 'series-x') { 'bancos-series-x' } else { 'bancos' }
    Join-Path $p.Game "acontese/primeira-abertura-x64/texturas-staging-pc/texturas-pc/$bank"
}
$ddsIndex = Join-Path $catalog 'prepared.tsv'

if ($Action -eq 'Textures') {
    $python = Join-Path $PSScriptRoot 'tools/python/python.exe'
    if (!(Test-Path -LiteralPath $python -PathType Leaf)) { $python = (Get-Command python.exe -ErrorAction Stop).Source }
    foreach ($name in @('pc_xg.dll','pc_stream.dll','pc_system.dll')) {
        $null = Get-Item -LiteralPath (Join-Path $PSScriptRoot "tools/$name")
    }
    $source = Join-Path $p.Game 'data/ttdb'
    $pack = Join-Path $p.Game 'pack'
    $argsList = @($source, $catalog, '--dll', (Join-Path $PSScriptRoot 'tools/pc_xg.dll'),
        '--stream-dll', (Join-Path $PSScriptRoot 'tools/pc_stream.dll'), '--console', $p.Console)
    if (Test-Path -LiteralPath $pack -PathType Container) { $argsList += @('--pack-root', $pack) }
    $report = Join-Path $logDir ('dds-{0:yyyyMMdd-HHmmss}.log' -f (Get-Date))
    & $python (Join-Path $PSScriptRoot 'ttdb-texturas-pc.py') export-banks-bc7 @argsList --resume --max-new-mib 128 --keep-free-gib 3 *> $report
    if ($LASTEXITCODE) { throw "A conversão DDS falhou. Consulte $report" }
    & $python (Join-Path $PSScriptRoot 'ttdb-texturas-pc.py') index-runtime @argsList *>> $report
    exit $LASTEXITCODE
}

$options = @{
    GameDirectory = $exe.Directory.FullName
    LarpPackage = $p.Runtime
    LarpExecutable = $runtime.Name
    CacheDirectory = $p.Cache
    DataDirectory = $data
    LogDirectory = $logDir
    Console = $p.Console
    OutputResolution = $p.Resolution
    FrameRate = [int] $p.Fps
    Upscaler = $p.Upscaler
    UpscalerScale = $p.Scale
    FrameGeneration = $p.Fg
    FrameGenerator = $p.Generator
    TextureDetail = $p.Detail
    Reflex = $p.Reflex
    Hdr = [bool] $p.Hdr
    InputMode = $p.Input
    ControlsFile = Join-Path $root 'controls.ini'
    WindowsBvh = [bool] $p.Bvh
    Preload = $Action -eq 'Prepare'
    ReusePreparedShaders = $Action -eq 'Play' -and [bool] $p.Prepared
    BindOnly = $Action -eq 'Verify'
    FocusedPipelineWarmup = $true
    FocusedComputeWarmup = $true
    WarmOwnedBuffers = $true
    OwnedBufferWarmCount = 512
    XmaMmcss = $true
    StreamBudget = 2500
    PipelineHoldWorkers = 6
    KeptMipsMiB = 320
    DirectStorageCacheGB = 1
    NvidiaShadowReplacement = 'auto'
}
if (Test-Path -LiteralPath $ddsIndex -PathType Leaf) { $options.PreparedTextureDirectory = $catalog }
foreach ($key in @('LegacyWindowsPsoDirectory','PreparedRpf9Directory')) {
    if ($p[$key] -and (Test-Path -LiteralPath $p[$key] -PathType Container)) { $options[$key] = $p[$key] }
}
if ($p.Bink -and (Test-Path -LiteralPath $p.Bink -PathType Leaf)) { $options.ExperimentalWindowsBink = $p.Bink }
$env:RUST_LOG = 'info'
$started = Get-Date
& (Join-Path $PSScriptRoot 'Start-Port.ps1') @options
if ($LASTEXITCODE) { exit $LASTEXITCODE }
if ($Action -eq 'Verify') {
    $files = Get-ChildItem -LiteralPath $logDir -Filter "*-$PID.stdout.log" |
        Where-Object CreationTime -ge $started.AddSeconds(-1)
    if (!$files -or !(Select-String -LiteralPath $files.FullName -Pattern '^bound\s+game_scarlett_master\.exe: .+, 0 missing$' -Quiet)) {
        throw 'A verificação não confirmou a ligação de todas as importações. Consulte os logs.'
    }
}
if ($Action -eq 'Prepare') {
    $files = Get-ChildItem -LiteralPath $logDir -Filter "*-$PID.stderr.log" |
        Where-Object CreationTime -ge $started.AddSeconds(-1)
    if (!$files -or !(Select-String -LiteralPath $files.FullName -Pattern 'preload done, leaving .*blobs_not_written=0\b' -Quiet)) {
        throw 'A preparação terminou sem confirmar a gravação dos pipelines. Consulte os logs.'
    }
}
