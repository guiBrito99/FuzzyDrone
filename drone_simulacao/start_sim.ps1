param(
    [switch]$Headless,
    [switch]$Run,
    [ValidateSet("default", "ogre2", "ogre")]
    [string]$RenderEngine = "default",
    [switch]$SplitGui,
    [int]$Verbosity = 2
)

$SimDir    = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$RootDir   = Split-Path -Path $SimDir -Parent
$ModelsDir = Join-Path $SimDir "models"
$WorldFile = Join-Path $SimDir "worlds\campo_voo.sdf"
$GuiConfig = Join-Path $SimDir "gui.config"

if ([string]::IsNullOrWhiteSpace($env:GZ_SIM_RESOURCE_PATH)) {
    $env:GZ_SIM_RESOURCE_PATH = $ModelsDir
} elseif ($env:GZ_SIM_RESOURCE_PATH -notlike "*$ModelsDir*") {
    $env:GZ_SIM_RESOURCE_PATH = "$ModelsDir;$($env:GZ_SIM_RESOURCE_PATH)"
}

$modeLabel = if ($Run) { "RODANDO (-r)" } else { "PAUSADO (clique em Play no Gazebo)" }
Write-Host "Iniciando Gazebo Sim 10 [$modeLabel]..." -ForegroundColor Cyan
Write-Host "World: $WorldFile" -ForegroundColor DarkGray
Write-Host "GZ_SIM_RESOURCE_PATH = $($env:GZ_SIM_RESOURCE_PATH)" -ForegroundColor DarkGray

Push-Location $RootDir
try {
    if ($SplitGui -and -not $Headless) {
        $srvArgs = @("run", "gz", "sim", "-s", "-v", "$Verbosity")
        if ($Run) { $srvArgs += "-r" }
        $srvArgs += $WorldFile

        $guiArgs = @("run", "gz", "sim", "-g", "-v", "$Verbosity")
        if (Test-Path $GuiConfig) { $guiArgs += @("--gui-config", $GuiConfig) }
        if ($RenderEngine -ne "default") { $guiArgs += @("--render-engine", $RenderEngine) }

        Write-Host "Modo SplitGui: iniciando servidor (-s) e janela GUI (-g)..." -ForegroundColor Yellow
        $srvProc = Start-Process -FilePath "pixi" -ArgumentList $srvArgs -WorkingDirectory $RootDir -PassThru
        Start-Sleep -Seconds 2
        try {
            & pixi @guiArgs
        } finally {
            if ($srvProc -and -not $srvProc.HasExited) {
                taskkill /F /T /PID $srvProc.Id 2>$null | Out-Null
            }
        }
    } else {
        $gzArgs = @("sim", "-v", "$Verbosity")
        if ($Headless) { $gzArgs += "-s" }
        if ($Run) { $gzArgs += "-r" }
        if (-not $Headless -and (Test-Path $GuiConfig)) {
            $gzArgs += @("--gui-config", $GuiConfig)
        }
        if (-not $Headless -and $RenderEngine -ne "default") {
            $gzArgs += @("--render-engine", $RenderEngine)
        }
        $gzArgs += $WorldFile

        & pixi run gz @gzArgs
    }
} finally {
    Pop-Location
}