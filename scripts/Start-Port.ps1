#requires -Version 7.0
[CmdletBinding()]
param(
    [ValidateSet('Larp', 'Windows')]
    [string] $Backend = 'Larp',
    [string] $LarpPackage = (Join-Path $env:USERPROFILE 'Downloads/larp'),
    [string] $GameDirectory,
    [string] $CacheDirectory,
    [string] $DataDirectory,
    [string] $LogDirectory,
    [string] $CaptureDirectory,
    [string] $InputScript,
    [string] $StartupMeshPairs,
    [switch] $FocusedPipelineWarmup,
    [switch] $FocusedComputeWarmup,
    [switch] $ScenePipelineResidency,
    [switch] $TracePipelineWaits,
    [switch] $TraceRpf9Requests,
    [string] $PreparedRpf9Directory,
    [ValidateRange(1, 60)]
    [int] $StallReportSeconds,
    [uint64] $StallStacksFromFrame,
    [switch] $TraceTransitionWaits,
    [switch] $LegacyNvidiaSamplerOrder,
    [ValidateSet('auto', 'o3', 'od', 'off')] [string] $NvidiaShadowReplacement,
    [string] $LarpExecutable = 'larp.exe',
    [string] $PipelineSeed,
    [string] $PreparedTextureDirectory,
    [string] $ShaderReplacementDirectory,
    [string] $LegacyWindowsPsoDirectory,
    [ValidateRange(1, 32)]
    [int] $PipelineWorkers,
    [ValidateRange(1, 32)]
    [int] $PipelineHoldWorkers,
    [ValidateRange(5, 8)] [int] $SubrenderWorkers,
    [switch] $Preload,
    [switch] $NoTitleCompile,
    [switch] $CacheOnly,
    [switch] $ReusePreparedShaders,
    [switch] $PrepareMissingPsos,
    [switch] $CopyMemo,
    [switch] $WarmTextureHeaps,
    [switch] $TextureLookupCache,
    [switch] $WarmOwnedBuffers,
    [ValidateRange(1,512)] [int] $OwnedBufferWarmCount,
    [string] $ShadowUavWarmupKiB,
    [ValidateRange(0,512)]
    [int] $KeptMipsMiB,
    [switch] $DlssUltraPerformance,
    [switch] $Render1080p,
    [ValidateSet('1280x720','1664x936','1920x1080','2560x1440','3440x1440','3840x2160','5120x1440')]
    [string] $OutputResolution,
    [ValidateSet('off','dlss','fsr','dittosr')][string] $Upscaler,
    [ValidateSet('1','0.77','0.6666667','0.58','0.5','0.3333333')][string] $UpscalerScale,
    [ValidateSet('off','2x','3x','4x','5x','6x')][string] $FrameGeneration,
    [ValidateSet('dlss','fsr','mvfg','ditto')][string] $FrameGenerator,
    [ValidateSet('full','1 level down','2 levels down')][string] $TextureDetail,
    [ValidateSet('off','on','boost')][string] $Reflex,
    [switch] $Hdr,
    [ValidateSet('auto','mnk','pad')][string] $InputMode,
    [string] $ControlsFile,
    [switch] $WindowsBvh,
    [switch] $GpuTimings,
    [switch] $XmaMmcss,
    [string] $ExperimentalWindowsBink,
    [switch] $ConservePipelineMemory,
    [switch] $SkipHistoricalPrewarm,
    [ValidateSet('series-s', 'series-x')]
    [string] $Console = 'series-s',
    [ValidateSet(30, 40, 60)]
    [int] $FrameRate,
    [ValidateRange(1, 9999999)]
    [int] $StreamBudget,
    [ValidateRange(1, 1048576)]
    [int] $CardBudget,
    [ValidateRange(1, 256)]
    [int] $DirectStorageCacheGB,
    [switch] $SkipIntro,
    [switch] $PreparedShadersOnly,
    [switch] $PreparedPipelinesOnly,
    [switch] $SkipPipelineHistory,
    [switch] $PipelinesOnDemand,
    [switch] $PreparePipelines,
    [switch] $TranslateMissingShaders,
    [switch] $BindOnly
)

$ErrorActionPreference = 'Stop'
if ($PrepareMissingPsos -and (!$Preload -or $CacheOnly)) {
    throw 'PrepareMissingPsos requires Preload with writable PSO cache.'
}
if ($Preload -and ($BindOnly -or $PreparePipelines -or $PreparedPipelinesOnly -or $NoTitleCompile)) {
    throw 'Preload requires running the title with pipeline preparation enabled.'
}
if ($TranslateMissingShaders -and !$PreparePipelines) {
    throw 'TranslateMissingShaders is available only during offline pipeline preparation.'
}
if (($SkipPipelineHistory -or $PipelinesOnDemand) -and (!$PreparedPipelinesOnly -or $BindOnly)) {
    throw 'Pipeline queue options require an executable run with PreparedPipelinesOnly.'
}
if ($Backend -eq 'Windows') {
    if ($BindOnly -or $PreparedShadersOnly -or $PreparedPipelinesOnly -or $PreparePipelines -or $PipelineSeed -or $WindowsBvh) {
        throw 'These cache and binding options are available for the LARP backend.'
    }
    $nativeLauncher = Join-Path $PSScriptRoot '../target-native/barreira-nativa/Abrir-Port-Nativo-Local-x64.exe'
    $nativeStart = @{ FilePath = (Resolve-Path -LiteralPath $nativeLauncher).Path; WindowStyle = 'Hidden' }
    $nativeEnvironment = @{}
    if ($GameDirectory) {
        $gamePath = (Resolve-Path -LiteralPath $GameDirectory).Path
        $null = Get-Item -LiteralPath (Join-Path $gamePath 'game_scarlett_master.exe')
        $nativeEnvironment.PC_TITLE_GAME_DIR = $gamePath
    }
    if ($PreparedTextureDirectory) {
        $textureRoot = (Resolve-Path -LiteralPath $PreparedTextureDirectory).Path
        $null = Get-Item -LiteralPath (Join-Path $textureRoot 'prepared.tsv')
        $nativeEnvironment.PC_TITLE_PREPARED_TEXTURES = $textureRoot
    }
    if ($nativeEnvironment.Count) { $nativeStart.Environment = $nativeEnvironment }
    Start-Process @nativeStart
    return
}

$package = (Resolve-Path -LiteralPath $LarpPackage).Path
$bin = Join-Path $package 'bin'
$exe = (Resolve-Path -LiteralPath (Join-Path $bin $LarpExecutable)).Path
if (!$ShaderReplacementDirectory) { $ShaderReplacementDirectory = Join-Path $bin 'shader-replace' }
$replacements = (Resolve-Path -LiteralPath $ShaderReplacementDirectory).Path
if ($PreparePipelines) {
    if ($BindOnly -or $PreparedPipelinesOnly -or $SkipIntro) {
        throw 'PreparePipelines is a separate step from starting or checking the game.'
    }
} else {
    if (!$GameDirectory) {
        $GameDirectory = (Get-Content -LiteralPath (Join-Path $package 'game-dir.txt') -TotalCount 1).Trim()
    }
    $title = (Resolve-Path -LiteralPath (Join-Path $GameDirectory 'game_scarlett_master.exe')).Path
}
if (!$CacheDirectory) { $CacheDirectory = Join-Path $package 'cache' }
if (!$DataDirectory) { $DataDirectory = Join-Path $package 'data' }
$cachePath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($CacheDirectory)
$dataPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($DataDirectory)
$optionsPath = Join-Path $package 'options.ini'
$options = @{ frame_rate = '60'; stream_budget = 'default' }
if (Test-Path -LiteralPath $optionsPath) {
    foreach ($line in Get-Content -LiteralPath $optionsPath) {
        $entry = ($line -replace '[;#].*$', '').Trim()
        if (!$entry) { continue }
        $key, $value = $entry -split '=', 2 | ForEach-Object { $_.Trim().ToLowerInvariant() }
        if (!$options.ContainsKey($key) -or !$value) { throw "Invalid LARP option: $line" }
        $options[$key] = $value
    }
}
if ($PSBoundParameters.ContainsKey('FrameRate')) { $options['frame_rate'] = [string] $FrameRate }
if ($PSBoundParameters.ContainsKey('StreamBudget')) { $options['stream_budget'] = [string] $StreamBudget }
if ($options['frame_rate'] -notin @('30', '40', '60')) { throw 'LARP frame_rate must be 30, 40 or 60.' }
if ($options['stream_budget'] -notmatch '^(default|[1-9][0-9]{0,6})$') { throw 'Invalid LARP stream_budget.' }

$start = [System.Diagnostics.ProcessStartInfo]::new($exe)
$start.WorkingDirectory = $package
$start.UseShellExecute = $false
foreach ($key in @($start.Environment.Keys | Where-Object { $_ -like 'LARP_*' })) {
    $null = $start.Environment.Remove($key)
}
$start.Environment['LARP_CACHE_DIR'] = $cachePath
$start.Environment['LARP_DATA_DIR'] = $dataPath
$start.Environment['LARP_SHADER_REPLACE'] = $replacements
$start.Environment['LARP_FRAME_RATE'] = $options['frame_rate']
if ($WindowsBvh) {
    $start.Environment['LARP_WINDOWS_BVH'] = '1'
}
if ($XmaMmcss) {
    $start.Environment['LARP_XMA_MMCSS'] = '1'
}
if ($ExperimentalWindowsBink) {
    $binkPath = (Resolve-Path -LiteralPath $ExperimentalWindowsBink).Path
    $auditedBink = '804F05A1CD57CC59E8BF82F266A67FFE2748B78D6C298CE8E000619136E51C2B'
    if ((Get-FileHash -LiteralPath $binkPath -Algorithm SHA256).Hash -ne $auditedBink) {
        throw 'The experimental Windows Bink ABI was verified only against the audited 2023.08 binary.'
    }
    if ($SkipIntro) {
        throw 'Test the experimental Windows Bink with the intro enabled.'
    }
    $start.Environment['LARP_EXPERIMENTAL_WINDOWS_BINK'] = $binkPath
}
if ($PSBoundParameters.ContainsKey('DirectStorageCacheGB')) {
    $start.Environment['LARP_DSTORAGE_CACHE_GB'] = [string] $DirectStorageCacheGB
}
$start.Environment['LARP_DLSS_PATH'] = Join-Path $bin 'dlss'
$start.Environment['LARP_FSR_PATH'] = Join-Path $bin 'fsr'
if ($LegacyWindowsPsoDirectory) {
    $start.Environment['LARP_LEGACY_WINDOWS_PSO_DIR'] = (Resolve-Path -LiteralPath $LegacyWindowsPsoDirectory).Path
}
if ($PSBoundParameters.ContainsKey('PipelineWorkers')) {
    $start.Environment['LARP_PRELOAD_THREADS'] = [string] $PipelineWorkers
}
if ($PSBoundParameters.ContainsKey('PipelineHoldWorkers')) {
    $start.Environment['LARP_PRELOAD_HOLD_THREADS'] = [string] $PipelineHoldWorkers
}
if ($PSBoundParameters.ContainsKey('SubrenderWorkers')) {
    $start.Environment['LARP_SUBRENDER_WORKERS'] = [string] $SubrenderWorkers
}
if ($Preload) {
    $start.Environment['LARP_PRELOAD'] = '1'
}
if ($NoTitleCompile) {
    $start.Environment['LARP_PREPARED_GRAPHICS_ONLY'] = '1'
    $start.Environment['LARP_NO_MODS'] = '1'
}
if ($CacheOnly) {
    $start.Environment['LARP_PREPARED_GRAPHICS_ONLY'] = '1'
    $start.Environment['LARP_PREPARED_SHADERS_ONLY'] = '1'
}
if ($PrepareMissingPsos -or $ReusePreparedShaders) {
    $start.Environment['LARP_PREPARED_SHADERS_ONLY'] = '1'
}
if ($CopyMemo) {
    $start.Environment['LARP_COPY_MEMO'] = '1'
}
if ($WarmTextureHeaps) {
    $start.Environment['LARP_WARM_TEXTURE_HEAPS'] = '1'
}
if ($TextureLookupCache) {
    $start.Environment['LARP_TEXTURE_AT_CACHE'] = '1'
}
if ($WarmOwnedBuffers) {
    $start.Environment['LARP_WARM_OWNED_BUFFERS'] = '1'
    if ($PSBoundParameters.ContainsKey('OwnedBufferWarmCount')) {
        $start.Environment['LARP_WARM_OWNED_BUFFER_COUNT'] = [string] $OwnedBufferWarmCount
    }
}
if ($ShadowUavWarmupKiB) {
    $start.Environment['LARP_SHADOW_UAV_WARM_KIB'] = $ShadowUavWarmupKiB
}
if ($PSBoundParameters.ContainsKey('KeptMipsMiB')) {
    $start.Environment['LARP_KEPT_MIPS_MB'] = [string] $KeptMipsMiB
}
if ($DlssUltraPerformance) {
    $start.Environment['LARP_UPSCALER'] = 'dlss'
    $start.Environment['LARP_UPSCALER_SCALE'] = '0.3333333333'
}
if ($Render1080p) {
    $start.Environment['LARP_NATIVE_OUTPUT'] = '1920x1080'
    $start.Environment['LARP_UPSCALER'] = 'dlss'
    $start.Environment['LARP_UPSCALER_SCALE'] = '1'
}
if ($OutputResolution) { $start.Environment['LARP_NATIVE_OUTPUT'] = $OutputResolution }
if ($Upscaler) { $start.Environment['LARP_UPSCALER'] = $Upscaler }
if ($UpscalerScale) { $start.Environment['LARP_UPSCALER_SCALE'] = $UpscalerScale }
if ($FrameGeneration) { $start.Environment['LARP_FRAME_GENERATION'] = $FrameGeneration }
if ($FrameGenerator) { $start.Environment['LARP_FRAME_GENERATOR'] = $FrameGenerator }
if ($TextureDetail) { $start.Environment['LARP_TEXTURE_DETAIL'] = $TextureDetail }
if ($Reflex) { $start.Environment['LARP_REFLEX'] = $Reflex }
if ($Hdr) { $start.Environment['LARP_HDR'] = '1' }
if ($InputMode) { $start.Environment['LARP_CONTROLS'] = $InputMode }
if ($ControlsFile) { $start.Environment['LARP_CONTROLS_INI'] = (Get-Item -LiteralPath $ControlsFile).FullName }
if ($ConservePipelineMemory) {
    $start.Environment['LARP_KEEP_GRAPHICS_PIPELINES'] = '0'
    $start.Environment['LARP_KEEP_DRAWN_PIPELINES'] = '0'
}
if ($PreparedTextureDirectory) {
    $textureRoot = (Resolve-Path -LiteralPath $PreparedTextureDirectory).Path
    $manifest = Join-Path $textureRoot 'prepared.tsv'
    $header = Get-Content -LiteralPath $manifest -TotalCount 1
    if ($header -cne "PCBC7`t1`t$Console") {
        throw "The prepared DDS catalog at '$manifest' does not match the $Console profile."
    }
    $start.Environment['LARP_PREPARED_TEXTURES'] = $textureRoot
}
if ($CaptureDirectory) {
    $start.Environment['LARP_CAPTURE'] = (New-Item -ItemType Directory -Path $CaptureDirectory -Force).FullName
}
if ($InputScript) {
    $start.Environment['LARP_INPUT_SCRIPT'] = (Get-Item -LiteralPath $InputScript).FullName
}
if ($StartupMeshPairs) {
    $start.Environment['LARP_STARTUP_MESH_PAIRS'] = (Get-Item -LiteralPath $StartupMeshPairs).FullName
}
if ($FocusedPipelineWarmup) {
    $start.Environment['LARP_FOCUSED_PIPELINE_WARMUP'] = '1'
}
if ($FocusedComputeWarmup) {
    $start.Environment['LARP_FOCUSED_COMPUTE_WARMUP'] = '1'
}
if ($ScenePipelineResidency) {
    if (!$StartupMeshPairs) { throw 'ScenePipelineResidency requires StartupMeshPairs.' }
    $start.Environment['LARP_KEEP_DRAWN_PIPELINES'] = '0'
}
if ($TracePipelineWaits) {
    $start.Environment['LARP_TRACE_PIPELINE_WAITS'] = '1'
}
if ($PSBoundParameters.ContainsKey('StallReportSeconds')) {
    $start.Environment['LARP_STALL_S'] = [string] $StallReportSeconds
}
if ($PSBoundParameters.ContainsKey('StallStacksFromFrame')) {
    $start.Environment['LARP_STALL_STACKS_FROM_FRAME'] = [string] $StallStacksFromFrame
}
if ($TraceTransitionWaits) {
    $start.Environment['LARP_TRACE_TRANSITION_WAITS'] = '1'
}
if ($LegacyNvidiaSamplerOrder) {
    $start.Environment['LARP_NVIDIA_LEGACY_SAMPLER_ORDER'] = '1'
}
if ($NvidiaShadowReplacement) {
    $start.Environment['LARP_NVIDIA_SHADOW_REPLACE'] = $NvidiaShadowReplacement
}
if ($GpuTimings) {
    $start.Environment['LARP_CARD_TIMES'] = '1'
    $start.Environment['RUST_LOG'] = 'info'
}
if ($TraceRpf9Requests) {
    $start.Environment['LARP_TRACE_RPF9_REQUESTS'] = '1'
    $start.Environment['RUST_LOG'] = 'info'
} else {
    [void]$start.Environment.Remove('LARP_TRACE_RPF9_REQUESTS')
}
if ($PreparedRpf9Directory) {
    $start.Environment['LARP_PREPARED_RPF9'] = (Resolve-Path -LiteralPath $PreparedRpf9Directory).Path
}
if ($PipelineSeed) {
    $start.Environment['LARP_PIPELINE_SEED'] = (Resolve-Path -LiteralPath $PipelineSeed).Path
}
if ($PreparePipelines) {
    $start.ArgumentList.Add('prepare-pipelines')
    if ($TranslateMissingShaders) { $start.ArgumentList.Add('--translate-missing-shaders') }
} else {
    foreach ($arg in @('run', $title, '--console', $Console)) {
        $start.ArgumentList.Add($arg)
    }
    if (!$BindOnly) { $start.ArgumentList.Add('--execute') }
    if ($PreparedShadersOnly -or $PreparedPipelinesOnly) { $start.ArgumentList.Add('--prepared-shaders-only') }
    if ($PreparedPipelinesOnly) { $start.ArgumentList.Add('--prepared-pipelines-only') }
    if ($SkipPipelineHistory) { $start.ArgumentList.Add('--skip-pipeline-history') }
    if ($PipelinesOnDemand -or $SkipHistoricalPrewarm) { $start.ArgumentList.Add('--pipelines-on-demand') }
    if ($options['stream_budget'] -ne 'default') {
        $start.ArgumentList.Add('--stream-budget')
        $start.ArgumentList.Add($options['stream_budget'])
    }
    if ($PSBoundParameters.ContainsKey('CardBudget')) {
        $start.ArgumentList.Add('--card-budget')
        $start.ArgumentList.Add([string] $CardBudget)
    }
    if ($SkipIntro) {
        $start.ArgumentList.Add('--')
        $start.ArgumentList.Add('-skipToIIS')
    }
}

$stdout = $stderr = $null
$process = $null
try {
    if ($LogDirectory) {
        $logs = New-Item -ItemType Directory -Path $LogDirectory -Force
        $session = 'larp-{0:yyyyMMdd-HHmmss}-{1}' -f (Get-Date), $PID
        $stdout = [IO.FileStream]::new((Join-Path $logs.FullName "$session.stdout.log"),
            [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::Read, 1)
        $stderr = [IO.FileStream]::new((Join-Path $logs.FullName "$session.stderr.log"),
            [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::Read, 1)
        $start.RedirectStandardOutput = $true
        $start.RedirectStandardError = $true
    }
    $process = [System.Diagnostics.Process]::Start($start)
    if ($stdout) {
        $readOut = $process.StandardOutput.BaseStream.CopyToAsync($stdout)
        $readErr = $process.StandardError.BaseStream.CopyToAsync($stderr)
    }
    $process.WaitForExit()
    if ($stdout) {
        $null = [Threading.Tasks.Task]::WhenAll([Threading.Tasks.Task[]] @($readOut, $readErr)).GetAwaiter().GetResult()
    }
    exit $process.ExitCode
} finally {
    if ($process) { $process.Dispose() }
    if ($stdout) { $stdout.Dispose() }
    if ($stderr) { $stderr.Dispose() }
}
