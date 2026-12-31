param(
    [switch]$Headless,
    [switch]$Paused
)

$SimDir    = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$RootDir   = Split-Path -Path $SimDir -Parent
$ModelsDir = Join-Path $SimDir "models"
$WorldFile = Join-Path $SimDir "worlds\campo_voo.sdf"

if ([string]::IsNullOrWhiteSpace($env:GZ_SIM_RESOURCE_PATH)) {
    $env:GZ_SIM_RESOURCE_PATH = $ModelsDir
} elseif ($env:GZ_SIM_RESOURCE_PATH -notlike "*$ModelsDir*") {
    $env:GZ_SIM_RESOURCE_PATH = "$ModelsDir;$($env:GZ_SIM_RESOURCE_PATH)"
}

$gzArgs = @("sim")
if ($Headless) { $gzArgs += "-s" }
if (-not $Paused) { $gzArgs += "-r" }
$gzArgs += $WorldFile

Write-Host "Iniciando Gazebo Sim 10 (campo_voo.sdf)..." -ForegroundColor Cyan
Write-Host "GZ_SIM_RESOURCE_PATH = $($env:GZ_SIM_RESOURCE_PATH)" -ForegroundColor DarkGray

Push-Location $RootDir
try {
    & pixi run gz @gzArgs
} finally {
    Pop-Location
}