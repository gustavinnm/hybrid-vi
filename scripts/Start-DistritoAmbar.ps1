#requires -Version 7.0
param([string] $Preview, [ValidateRange(0,4)][int] $PreviewTab = 0, [string] $ProfileDirectory)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'DistritoIni.ps1')
. (Join-Path $PSScriptRoot 'DistritoBcpack.ps1')
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms
$root = if ($ProfileDirectory) { [IO.Path]::GetFullPath($ProfileDirectory) } else { Join-Path $env:LOCALAPPDATA 'DistritoAmbar' }
$configPath = Join-Path $root 'perfil.json'
$controlsPath = Join-Path $root 'controls.ini'
$logDir = (New-Item -ItemType Directory -Force -Path (Join-Path $root 'logs')).FullName
$port = Join-Path $env:LOCALAPPDATA 'LarpPort'
$settings = @{
    Game = ''
    Runtime = Join-Path $PSScriptRoot 'runtime'
    Data = Join-Path $root 'dados'
    Cache = Join-Path $port 'cache-samplers-focused-20261207'
    Textures = ''
    LegacyWindowsPsoDirectory = Join-Path $port 'cache/pipelines/blobs'
    PreparedRpf9Directory = Join-Path $port 'bc11-validation/bc18-prepared-rpf9'
    Bink = ''
    Console = 'series-x'; Session = 'intro'; Resolution = '1920x1080'; Fps = '60'
    Upscaler = 'off'; Scale = '1'; Fg = 'off'; Generator = 'dlss'; Detail = 'full'
    Reflex = 'off'; Hdr = $false; Bvh = $true; Input = 'auto'; Prepared = $false
    Picture = @{}; Advanced = @{}
}
if (!(Test-Path -LiteralPath $settings.Cache)) { $settings.Cache = Join-Path $root 'cache' }
if (Test-Path -LiteralPath $configPath) {
    $saved = Get-Content -LiteralPath $configPath -Raw | ConvertFrom-Json -AsHashtable
    foreach ($key in @($settings.Keys)) { if ($saved.ContainsKey($key)) { $settings[$key] = $saved[$key] } }
}

$ui = [Windows.Markup.XamlReader]::Parse((Get-Content -LiteralPath (Join-Path $PSScriptRoot 'DistritoAmbar.xaml') -Raw))
$ui.FindName('Hero').Source = [Windows.Media.Imaging.BitmapImage]::new([uri] (Join-Path $PSScriptRoot 'MareDeNeon.jpg'))
$ui.FindName('Brand').Source = [Windows.Media.Imaging.BitmapImage]::new([uri] (Join-Path $PSScriptRoot 'HybridVI.png'))
$icon = Join-Path $PSScriptRoot 'DistritoAmbar.ico'
if (Test-Path -LiteralPath $icon) { $ui.Icon = [Windows.Media.Imaging.BitmapFrame]::Create([uri] $icon) }
$status = $ui.FindName('Status')
$fields = @{}
$titleFields = @{}
$inputFields = @{}

function Add-Row($Panel, [string] $Label) {
    $row = [Windows.Controls.DockPanel]::new()
    $row.Margin = '0,0,0,9'
    $caption = [Windows.Controls.TextBlock]::new()
    $caption.Text = $Label
    $caption.Width = 174
    $caption.VerticalAlignment = 'Center'
    $null = $row.Children.Add($caption)
    $null = $Panel.Children.Add($row)
    return $row
}

function Add-Path($Panel, [string] $Key, [string] $Label) {
    $row = Add-Row $Panel $Label
    $button = [Windows.Controls.Button]::new()
    $button.Content = 'Procurar'
    [Windows.Controls.DockPanel]::SetDock($button, 'Right')
    $null = $row.Children.Add($button)
    $box = [Windows.Controls.TextBox]::new()
    $box.Text = $settings[$Key]
    $box.Margin = '0,0,8,0'
    $fields[$Key] = $box
    $null = $row.Children.Add($box)
    $button.Tag = $box
    $button.Add_Click({
        param($sender,$eventArgs)
        $picker = [Windows.Forms.FolderBrowserDialog]::new()
        try {
            if (Test-Path -LiteralPath $sender.Tag.Text -PathType Container) { $picker.SelectedPath = $sender.Tag.Text }
            if ($picker.ShowDialog() -eq 'OK') { $sender.Tag.Text = $picker.SelectedPath }
        } finally { $picker.Dispose() }
    })
}

function Add-Section($Panel, [string] $Label) {
    $heading = [Windows.Controls.TextBlock]::new()
    $heading.Text = $Label
    $heading.FontSize = 21
    $heading.FontWeight = 'SemiBold'
    $heading.Margin = '0,9,0,13'
    $null = $Panel.Children.Add($heading)
}

function Add-Options($Panel, [string] $Label, [string[]] $Values, [string[]] $Labels, [string] $Current) {
    if (!$Labels) { $Labels = $Values }
    $row = Add-Row $Panel $Label
    $box = [Windows.Controls.WrapPanel]::new()
    $group = [guid]::NewGuid().ToString()
    $selected = [Math]::Max(0, [array]::IndexOf($Values, $Current))
    for ($i = 0; $i -lt $Values.Length; $i++) {
        $button = [Windows.Controls.RadioButton]::new()
        $button.Content = $Labels[$i]
        $button.Tag = $Values[$i]
        $button.GroupName = $group
        $button.IsChecked = $i -eq $selected
        $null = $box.Children.Add($button)
    }
    $null = $row.Children.Add($box)
    return $box
}

function Add-Choice($Panel, [string] $Key, [string] $Label, [string[]] $Values, [string[]] $Labels) {
    $fields[$Key] = Add-Options $Panel $Label $Values $Labels $settings[$Key]
}

function Add-Range($Panel, [string] $Label, [string[]] $Values, [string[]] $Labels, [string] $Current) {
    if (!$Labels) { $Labels = $Values }
    $row = Add-Row $Panel $Label
    $readout = [Windows.Controls.TextBlock]::new()
    $readout.Width = 83
    $readout.TextAlignment = 'Right'
    $readout.VerticalAlignment = 'Center'
    [Windows.Controls.DockPanel]::SetDock($readout, 'Right')
    $null = $row.Children.Add($readout)
    $slider = [Windows.Controls.Slider]::new()
    [Windows.Automation.AutomationProperties]::SetName($slider, $Label)
    $slider.Maximum = $Values.Count - 1
    $slider.TickFrequency = 1
    $slider.SmallChange = 1
    $slider.LargeChange = 1
    $slider.IsSnapToTickEnabled = $true
    $slider.IsMoveToPointEnabled = $true
    $slider.Margin = '2,0,0,0'
    $slider.Value = [Math]::Max(0, [array]::IndexOf($Values, $Current))
    $slider.Tag = @{ Values = $Values; Labels = $Labels; Readout = $readout }
    $readout.Text = $Labels[[int] $slider.Value]
    $slider.Add_ValueChanged({
        param($sender,$eventArgs)
        $sender.Tag.Readout.Text = $sender.Tag.Labels[[int] $sender.Value]
    })
    $null = $row.Children.Add($slider)
    return $slider
}

function Get-ControlValue($Control) {
    if ($Control -is [Windows.Controls.Slider]) { return $Control.Tag.Values[[int] $Control.Value] }
    if ($Control -is [Windows.Controls.WrapPanel]) {
        return [string] (($Control.Children | Where-Object IsChecked | Select-Object -First 1).Tag)
    }
    if ($Control -is [Windows.Controls.Primitives.ToggleButton]) { return [bool] $Control.IsChecked }
    return $Control.Text.Trim()
}

function Add-TitleRange($Panel, [string] $Group, [string] $Key, [string] $Label, [string[]] $Values, [string[]] $Labels) {
    if (!$Labels) { $Labels = $Values }
    $titleFields[$Key] = @{
        Group = $Group
        Control = Add-Range $Panel $Label (@('default') + $Values) (@('Padrão') + $Labels) $settings[$Group][$Key]
    }
}

$paths = $ui.FindName('Paths')
Add-Path $paths Game 'Pasta do jogo'
Add-Path $paths Runtime 'Motor instalado'
Add-Path $paths Data 'Saves e dados'
Add-Path $paths Cache 'Cache e conversões'
Add-Path $paths Textures 'DDS convertidos'
Add-Choice $paths Console 'Perfil do console' @('series-s','series-x') @('Series S','Series X')
Add-Choice $paths Session 'Sessão' @('intro','map') @('Primeira cutscene','Save de teste')
$hint = [Windows.Controls.TextBlock]::new()
$hint.Text = 'Com DDS em branco, o launcher procura o catálogo existente na pasta do jogo.'
$hint.TextWrapping = 'Wrap'
$null = $paths.Children.Add($hint)
$graphics = $ui.FindName('Graphics')
Add-Section $graphics 'Tela e renderização'
Add-Choice $graphics Resolution 'Resolução de saída' @('1280x720','1664x936','1920x1080','2560x1440','3440x1440','3840x2160','5120x1440')
Add-Choice $graphics Fps 'Limite de FPS' @('30','40','60')
Add-Choice $graphics Upscaler 'Upscaler' @('off','dlss','fsr','dittosr') @('Do jogo','DLSS','FSR','DittoSR')
$fields.Scale = Add-Range $graphics 'Escala interna' @('0.3333333','0.5','0.58','0.6666667','0.77','1') @('33%','50%','58%','67%','77%','100%') $settings.Scale
Add-Choice $graphics Fg 'Geração de quadros' @('off','2x','3x','4x','5x','6x') @('Desligada','2×','3×','4×','5×','6×')
Add-Choice $graphics Generator 'Gerador' @('dlss','fsr','mvfg','ditto') @('DLSS','FSR','MVFG','DittoSR')
Add-Choice $graphics Detail 'Detalhe de texturas' @('full','1 level down','2 levels down') @('Completo','−1 nível','−2 níveis')
Add-Choice $graphics Reflex 'NVIDIA Reflex' @('off','on','boost') @('Desligado','Ligado','Boost')
foreach ($entry in @(@('Hdr','Saída HDR'), @('Bvh','BVH Windows com DXR'))) {
    $check = [Windows.Controls.Primitives.ToggleButton]::new()
    $check.Content = $entry[1]
    $check.IsChecked = [bool] $settings[$entry[0]]
    $check.Margin = '0,3,0,6'
    $check.HorizontalAlignment = 'Left'
    $fields[$entry[0]] = $check
    $null = $graphics.Children.Add($check)
}
$fields.Prepared = $ui.FindName('Prepared')
$fields.Prepared.IsChecked = $settings.Prepared
$advanced = $ui.FindName('AdvancedPanel')
Add-Section $advanced 'Imagem e pós-processamento'
Add-TitleRange $advanced Picture gamma 'Gama' (0..30 | ForEach-Object ToString)
Add-TitleRange $advanced Picture exposure 'Exposição (EV)' @('-2','-1.5','-1','-0.75','-0.5','-0.25','0','0.25','0.5','0.75','1','1.5','2')
Add-TitleRange $advanced Picture upscaler_sharpening 'Nitidez do upscaler' @('off','0.1','0.2','0.3','0.4','0.5','0.6','0.7','0.8','0.9','1')
Add-TitleRange $advanced Picture scaling_mode 'Escala do jogo' @('1/2','2/3','3/4','4/5','5/6','7/8','9/10','11/12','14/15','29/30','1/1')
Add-TitleRange $advanced Picture taa 'TAA do jogo' @('0','1','2') @('Desligado','Modo 1','Modo 2')
Add-TitleRange $advanced Picture motion_blur 'Desfoque de movimento' @('off','on') @('Desligado','Ligado')
Add-TitleRange $advanced Picture motion_blur_scale 'Intensidade do desfoque' @('0.25','0.5','0.75','1','1.5','2')
Add-TitleRange $advanced Picture motion_blur_limit 'Limite do desfoque' @('4','8','12','16','24','32')
Add-Section $advanced 'Qualidade do mundo · experimental'
foreach ($entry in ([ordered] @{
    directional_shadow_quality='Sombras solares'; local_shadow_quality='Sombras locais'; global_illumination_quality='Iluminação global'
    reflection_quality='Reflexos'; mirror_quality='Espelhos'; volumetrics_quality='Névoa e volumetria'
    particle_quality='Partículas'; water_quality='Água'; tree_quality='Árvores'
    texture_streaming_quality='Streaming de texturas'; rt_directional_shadows='Sombras solares por RT'; rt_local_shadows='Sombras locais por RT'
}).GetEnumerator()) {
    Add-TitleRange $advanced Advanced $entry.Key $entry.Value @('low','medium','high','ultra') @('Baixa','Média','Alta','Ultra')
}
Add-TitleRange $advanced Advanced lod_scale 'Distância dos objetos' @('0.25','0.5','0.75','1','1.5','2','4')
Add-TitleRange $advanced Advanced grass_lod 'Distância da vegetação' @('0.25','0.5','0.75','1','1.5','2','4')
Add-TitleRange $advanced Advanced manual_mip_bias 'Detalhe dos mipmaps' @('-2','-1','-0.5','0','0.5','1')
Add-TitleRange $advanced Advanced max_tex_upgrades_per_frame 'Uploads de mip por quadro' @('1','2','5','10','20','40')

$inputs = $ui.FindName('InputPanel')
Add-Section $inputs 'Mouse'
Add-Choice $inputs Input 'Modo de entrada' @('auto','mnk','pad') @('Automático','Mouse e teclado','Controle')
$defaultControls = Join-Path $PSScriptRoot 'controls.example.ini'
$currentInput = @{}
foreach ($line in (Get-Content -LiteralPath $(if (Test-Path -LiteralPath $controlsPath) { $controlsPath } else { $defaultControls }))) {
    if ($line -match '^\s*(?<key>[a-z0-9_]+)\s*=\s*(?<value>[^;#]*)') { $currentInput[$Matches.key] = $Matches.value.Trim() }
}
$numbers = 1..40 | ForEach-Object { ($_ / 10).ToString('0.0', [Globalization.CultureInfo]::InvariantCulture) }
$sens = if ($currentInput.sensitivity) { [string] $currentInput.sensitivity } elseif ($currentInput.mouse_sensitivity) { [string] $currentInput.mouse_sensitivity } else { '1.0' }
if ($sens -notin $numbers) { $numbers = @($numbers + $sens | Sort-Object { [double]::Parse($_,[Globalization.CultureInfo]::InvariantCulture) }) }
$inputFields.sensitivity = Add-Range $inputs 'Sensibilidade' $numbers $null $sens
$ads = if ($currentInput.ads_sensitivity) { [string] $currentInput.ads_sensitivity } else { '1.0' }
$adsNumbers = @($numbers | Where-Object { [double]::Parse($_,[Globalization.CultureInfo]::InvariantCulture) -le 2 })
if ($ads -notin $adsNumbers) { $adsNumbers = @($adsNumbers + $ads | Sort-Object { [double]::Parse($_,[Globalization.CultureInfo]::InvariantCulture) }) }
$inputFields.ads_sensitivity = Add-Range $inputs 'Sensibilidade ao mirar' $adsNumbers $null $ads
foreach ($entry in ([ordered] @{ invert_y='Inverter eixo vertical'; wheel_invert='Inverter rolagem'; keyboard_driving='Dirigir com teclado' }).GetEnumerator()) {
    $current = if ($currentInput[$entry.Key] -in @('1','on','true')) { '1' } else { '0' }
    $inputFields[$entry.Key] = Add-Options $inputs $entry.Value @('0','1') @('Não','Sim') $current
}
Add-Section $inputs 'Atalhos de teclado'
$keyboardNames = @{
    Return='ENTER'; Escape='ESC'; Back='BACKSPACE'; LeftShift='LSHIFT'; RightShift='RSHIFT'
    LeftCtrl='LCTRL'; RightCtrl='RCTRL'; LeftAlt='LALT'; RightAlt='RALT'
    PageUp='PAGEUP'; PageDown='PAGEDOWN'; Add='NUMADD'; Subtract='NUMSUBTRACT'
}
foreach ($entry in ([ordered] @{
    move_up='Avançar'; move_down='Recuar'; move_left='Esquerda'; move_right='Direita'
    sprint='Correr'; jump='Pular'; interact='Interagir'; enter_vehicle='Entrar no veículo'
    cover='Cobertura'; crouch='Agachar'; aim_key='Mirar'; shoot_key='Atirar'; reload='Recarregar'
    weapon_wheel='Roda de armas'; confirm='Confirmar'; cancel='Voltar'; menu='Menu'; pause='Pausa'; map='Mapa'
    dpad_up='Direcional ↑'; dpad_down='Direcional ↓'; dpad_left='Direcional ←'; dpad_right='Direcional →'
}).GetEnumerator()) {
    $row = Add-Row $inputs $entry.Value
    $box = [Windows.Controls.TextBox]::new()
    $box.Text = $currentInput[$entry.Key]
    $box.Name = "Binding_$($entry.Key)"
    $box.Width = 150
    $box.HorizontalAlignment = 'Left'
    $bindingRow = [Windows.Controls.StackPanel]::new()
    $bindingRow.Orientation = 'Horizontal'
    $null = $bindingRow.Children.Add($box)
    $capture = [Windows.Controls.Button]::new()
    $capture.Content = 'Capturar tecla'
    $capture.Tag = $box
    $capture.Margin = '8,0,0,0'
    $capture.Add_Click({
        param($sender,$eventArgs)
        if ($script:armedKey) { $script:armedKey.Content = 'Capturar tecla' }
        $script:armedKey = $sender
        $sender.Content = 'Pressione uma tecla'
        $null = $sender.Focus()
    })
    $null = $bindingRow.Children.Add($capture)
    $null = $row.Children.Add($bindingRow)
    $inputFields[$entry.Key] = $box
}
$ui.Add_PreviewKeyDown({
    param($sender,$eventArgs)
    if (!$script:armedKey) { return }
    $key = [string] $(if ($eventArgs.Key -eq 'System') { $eventArgs.SystemKey } else { $eventArgs.Key })
    $keycap = $script:armedKey
    $script:armedKey = $null
    $keycap.Content = 'Capturar tecla'
    if ($key -in @('None','DeadCharProcessed','ImeProcessed')) { return }
    $keycap.Tag.Text = if ($keyboardNames.ContainsKey($key)) { $keyboardNames[$key] }
                       elseif ($key -match '^D([0-9])$') { $Matches[1] }
                       elseif ($key -match '^NumPad([0-9])$') { "NUM$($Matches[1])" }
                       else { $key.ToUpperInvariant() }
    $eventArgs.Handled = $true
})

function Save-Settings {
    foreach ($key in $fields.Keys) {
        $settings[$key] = Get-ControlValue $fields[$key]
    }
    foreach ($key in $titleFields.Keys) {
        $field = $titleFields[$key]
        $value = Get-ControlValue $field.Control
        if ($value -ne 'default' -or $settings[$field.Group].ContainsKey($key)) {
            $settings[$field.Group][$key] = $value
        }
    }
    foreach ($key in @('Game','Runtime','Data','Cache','Textures')) {
        if ($key -eq 'Textures' -and !$settings[$key]) { continue }
        if (!$settings[$key] -or ![IO.Path]::IsPathFullyQualified($settings[$key])) { throw "Informe um caminho absoluto em $key." }
        $settings[$key] = [IO.Path]::GetFullPath($settings[$key])
    }
    if ($settings.Fg -ne 'off' -and $settings.Upscaler -eq 'off') { throw 'A geração de quadros requer um upscaler.' }
    if ($settings.Generator -in @('fsr','ditto') -and $settings.Fg -notin @('off','2x')) { throw 'O gerador escolhido aceita até 2×.' }
    $settings | ConvertTo-Json | Set-Content -LiteralPath "$configPath.tmp" -Encoding utf8
    Move-Item -LiteralPath "$configPath.tmp" -Destination $configPath -Force
    if (!(Test-Path -LiteralPath $controlsPath)) { Copy-Item -LiteralPath $defaultControls -Destination $controlsPath }
    $inputValues = @{}
    foreach ($key in $inputFields.Keys) {
        $value = Get-ControlValue $inputFields[$key]
        if ($value -match '[;#\r\n]') { throw "Atalho inválido em $key." }
        if ($value -or $currentInput.ContainsKey($key)) { $inputValues[$key] = $value }
    }
    Set-DistritoIniValues $controlsPath $inputValues
}

$script:worker = $null
$ui.FindName('Save').Add_Click({
    try { Save-Settings; $status.Text = 'Configurações salvas.' }
    catch { $status.Text = $_.Exception.Message }
})
$ui.FindName('Logs').Add_Click({ Start-Process explorer.exe -ArgumentList ('"' + $logDir + '"') })
foreach ($action in @('Play','Prepare','Verify','Textures')) {
    $button = $ui.FindName($action)
    if ($action -eq 'Textures' -and !(Test-Path -LiteralPath (Join-Path $PSScriptRoot 'tools/pc_xg.dll') -PathType Leaf)) {
        $button.IsEnabled = $false
        $button.ToolTip = 'A conversão DDS requer as ferramentas opcionais. O motor carrega as texturas normalmente pelo jogo.'
        [Windows.Controls.ToolTipService]::SetShowOnDisabled($button, $true)
    }
    $button.Tag = $action
    $button.Add_Click({
        param($sender,$eventArgs)
        try {
            if ($script:worker -or (Get-Process -Name larp-owned-uav -ErrorAction SilentlyContinue)) { throw 'Já existe uma sessão do motor.' }
            Save-Settings
            if ($sender.Tag -in @('Play','Prepare')) {
                if (!(Test-Path -LiteralPath (Join-Path $settings.Game 'game_scarlett_master.exe') -PathType Leaf)) {
                    throw 'Selecione a pasta que contém game_scarlett_master.exe.'
                }
                if (!(Find-DistritoBcpackTable $settings.Game)) {
                    $picker = [Microsoft.Win32.OpenFileDialog]::new()
                    $picker.Filter = 'Tabela BCPack (bcpack-tables.bin)|bcpack-tables.bin'
                    $picker.InitialDirectory = $settings.Game
                    $picker.Title = 'Selecione uma cópia local de bcpack-tables.bin'
                    if (!$picker.ShowDialog($ui)) {
                        $status.Text = 'Falta bcpack-tables.bin. Clique em Jogar para selecionar uma cópia local.'
                        return
                    }
                    Import-DistritoBcpackTable $picker.FileName $settings.Game
                }
            }
            if ($sender.Tag -eq 'Textures' -and !$settings.Textures) { throw 'Escolha a pasta de destino dos DDS antes de converter.' }
            $start = [Diagnostics.ProcessStartInfo]::new((Get-Process -Id $PID).Path)
            $start.UseShellExecute = $false
            $start.CreateNoWindow = $true
            foreach ($arg in @('-NoProfile','-File',(Join-Path $PSScriptRoot 'Start-DistritoEngine.ps1'),'-Configuration',$configPath,'-Action',$sender.Tag)) {
                $start.ArgumentList.Add($arg)
            }
            $start.RedirectStandardError = $true
            $start.StandardErrorEncoding = [Text.Encoding]::UTF8
            $script:worker = [Diagnostics.Process]::Start($start)
            $script:errors = $script:worker.StandardError.ReadToEndAsync()
            $script:action = $sender.Tag
            $status.Text = switch ($sender.Tag) {
                'Play' { 'Abrindo o jogo…' }
                'Prepare' { 'Preparando shaders e pipelines…' }
                'Verify' { 'Verificando a ligação do motor…' }
                'Textures' { 'Convertendo lote DDS…' }
            }
        } catch { $status.Text = $_.Exception.Message }
    })
}
$timer = [Windows.Threading.DispatcherTimer]::new()
$timer.Interval = [TimeSpan]::FromSeconds(1)
$timer.Add_Tick({
    if (!$script:worker) { return }
    if (!$script:worker.HasExited) {
        if ($script:action -eq 'Play' -and (Get-Process -Name larp-owned-uav -ErrorAction SilentlyContinue | Where-Object MainWindowHandle)) {
            $status.Text = 'Jogo aberto.'
        }
        return
    }
    $code = $script:worker.ExitCode
    $message = $script:errors.GetAwaiter().GetResult()
    $script:worker.Dispose()
    $script:worker = $null
    if ($message) { Set-Content -LiteralPath (Join-Path $logDir 'launcher-error.log') -Value $message }
    $status.Text = if ($code -ne 0) { 'A operação falhou. Confira os logs.' }
                   elseif ($script:action -eq 'Play') { 'Sessão encerrada.' }
                   else { 'Operação concluída. Os detalhes estão nos logs.' }
})

if ($Preview) {
    $ui.FindName('MainTabs').SelectedIndex = $PreviewTab
    $ui.Add_ContentRendered({
        $surface = [Windows.Media.Imaging.RenderTargetBitmap]::new([int] $ui.ActualWidth,[int] $ui.ActualHeight,96,96,[Windows.Media.PixelFormats]::Pbgra32)
        $surface.Render($ui)
        $encoder = [Windows.Media.Imaging.PngBitmapEncoder]::new()
        $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($surface))
        $file = [IO.File]::Create($Preview)
        try { $encoder.Save($file) } finally { $file.Dispose() }
        $ui.Close()
    })
} else { $timer.Start() }
[void] $ui.ShowDialog()
$timer.Stop()
