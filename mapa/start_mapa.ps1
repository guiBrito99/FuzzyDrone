param(
    [int]$Port = 8080,
    [switch]$OpenBrowser
)

$MapaDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$RootDir = Split-Path -Path $MapaDir -Parent
$ServerPy = Join-Path $MapaDir "server.py"

$pyArgs = @("run", "python", $ServerPy, "--port", "$Port")
if ($OpenBrowser) { $pyArgs += "--open-browser" }

Push-Location $RootDir
try {
    & pixi @pyArgs
} finally {
    Pop-Location
}