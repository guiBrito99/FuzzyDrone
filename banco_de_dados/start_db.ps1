param(
    [int]$Port = 8081,
    [switch]$Rebuild
)

$DbDir    = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$SrcFile  = Join-Path $DbDir "src\fuzzydrone\db\FuzzyDroneDbServer.java"
$BuildDir = Join-Path $DbDir "build"
$DataDir  = Join-Path $DbDir "data"
$JarPath  = Join-Path $DbDir "lib\sqlite-manager-complete.jar"
$ClassOut = Join-Path $BuildDir "fuzzydrone\db\FuzzyDroneDbServer.class"

if (-not (Test-Path $BuildDir)) { New-Item -ItemType Directory -Path $BuildDir -Force | Out-Null }
if (-not (Test-Path $DataDir))  { New-Item -ItemType Directory -Path $DataDir -Force | Out-Null }

$needsCompile = $Rebuild -or (-not (Test-Path $ClassOut))
if (-not $needsCompile) {
    if ((Get-Item $SrcFile).LastWriteTime -gt (Get-Item $ClassOut).LastWriteTime) {
        $needsCompile = $true
    }
}

if ($needsCompile) {
    Write-Host "Compilando FuzzyDroneDbServer.java (Java 21 + sqlite-manager-complete.jar)..." -ForegroundColor Cyan
    & javac --release 21 -encoding UTF-8 -cp $JarPath -d $BuildDir $SrcFile
    if ($LASTEXITCODE -ne 0) {
        Write-Host "Falha na compilacao de FuzzyDroneDbServer.java (exit $LASTEXITCODE)." -ForegroundColor Red
        exit $LASTEXITCODE
    }
}

Write-Host "Iniciando FuzzyDroneDbServer na porta $Port (banco em banco_de_dados\data\database.sqlite)..." -ForegroundColor Green
Push-Location $DataDir
try {
    & java -cp "$BuildDir;$JarPath" fuzzydrone.db.FuzzyDroneDbServer $Port
} finally {
    Pop-Location
}