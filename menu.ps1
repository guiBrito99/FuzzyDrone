param(
    [ValidateSet("Interactive", "Start", "Verify")]
    [string]$Action = "Interactive"
)

$RootDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }

function Refresh-EnvPath {
    $machinePath = [System.Environment]::GetEnvironmentVariable("Path", "Machine")
    $userPath    = [System.Environment]::GetEnvironmentVariable("Path", "User")
    $pixiBin1    = Join-Path $env:USERPROFILE ".pixi\bin"
    $pixiBin2    = Join-Path $env:LOCALAPPDATA "pixi\bin"
    $paths       = @($machinePath, $userPath, $pixiBin1, $pixiBin2) | Where-Object { $_ -and $_.Trim() -ne "" }
    $env:Path    = ($paths -join ";")
}

function Run-CmdClean {
    param([Parameter(Mandatory=$true)][string]$Command)
    $out = ((cmd /c "$Command 2>&1") | Out-String).Trim()
    return @{ ExitCode = $LASTEXITCODE; Output = $out }
}

function Invoke-VerifyDependencies {
    Refresh-EnvPath
    Push-Location $RootDir

    $report = New-Object System.Collections.Generic.List[string]
    $passed = 0
    $failed = 0

    function Add-Check {
        param(
            [string]$Name,
            [bool]$Ok,
            [string]$Detail
        )
        if ($Ok) {
            $script:passed++
            $line = "[OK]   $Name : $Detail"
            Write-Host $line -ForegroundColor Green
        } else {
            $script:failed++
            $line = "[FAIL] $Name : $Detail"
            Write-Host $line -ForegroundColor Red
        }
        $report.Add($line)
    }

    $header = "================ FUZZYDRONE - VERIFY DEPENDENCIES ================"
    Write-Host "`n$header" -ForegroundColor Cyan
    $report.Add($header)
    $report.Add("Project Dir: $RootDir")
    Write-Host "Project Dir: $RootDir" -ForegroundColor DarkGray

    $rGit = Run-CmdClean "git --version"
    Add-Check -Name "Git" -Ok ($rGit.ExitCode -eq 0) -Detail (($rGit.Output -split "`r?`n" | Select-Object -First 1))

    $rJava = Run-CmdClean "java -version"
    Add-Check -Name "Java Runtime" -Ok ($rJava.ExitCode -eq 0) -Detail (($rJava.Output -split "`r?`n" | Select-Object -First 1))

    $rJavac = Run-CmdClean "javac -version"
    Add-Check -Name "Java Compiler" -Ok ($rJavac.ExitCode -eq 0) -Detail (($rJavac.Output -split "`r?`n" | Select-Object -First 1))

    $rPixi = Run-CmdClean "pixi --version"
    Add-Check -Name "Pixi" -Ok ($rPixi.ExitCode -eq 0) -Detail (($rPixi.Output -split "`r?`n" | Select-Object -First 1))

    $hasToml = Test-Path (Join-Path $RootDir "pixi.toml")
    $hasEnv  = Test-Path (Join-Path $RootDir ".pixi")
    Add-Check -Name "Pixi Workspace" -Ok ($hasToml -and $hasEnv) -Detail "pixi.toml=$hasToml, .pixi=$hasEnv"

    $rPy = Run-CmdClean "pixi run python --version"
    Add-Check -Name "Python (Pixi)" -Ok ($rPy.ExitCode -eq 0) -Detail (($rPy.Output -split "`r?`n" | Select-Object -Last 1))

    $rGz = Run-CmdClean "pixi run gz sim --versions"
    Add-Check -Name "Gazebo Sim" -Ok ($rGz.ExitCode -eq 0) -Detail (($rGz.Output -split "`r?`n" | Select-Object -Last 1))

    $tmpDir = Join-Path $env:TEMP ("fuzzydrone_depcheck_" + [System.Guid]::NewGuid().ToString("N").Substring(0, 8))
    New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null
    try {
        $tmpPy = Join-Path $tmpDir "check_libs.py"
        $pyLines = @(
            "import sys",
            "mods = ['numpy', 'scipy', 'skfuzzy', 'serial', 'matplotlib', 'networkx', 'gz.transport', 'gz.msgs']",
            "missing = []",
            "for m in mods:",
            "    try:",
            "        __import__(m)",
            "    except Exception as e:",
            "        missing.append(f'{m} ({e})')",
            "if missing:",
            "    print('MISSING: ' + ', '.join(missing))",
            "    sys.exit(1)",
            "import gz.transport as t",
            "node = t.Node()",
            "print('All Python libs + gz.transport.Node() OK')"
        )
        $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
        [System.IO.File]::WriteAllText($tmpPy, ($pyLines -join "`r`n"), $utf8NoBom)

        $rLibs = Run-CmdClean "pixi run python `"$tmpPy`""
        Add-Check -Name "Python Libs & GZ" -Ok ($rLibs.ExitCode -eq 0) -Detail (($rLibs.Output -split "`r?`n" | Select-Object -Last 1))

        $jarPath = Join-Path $RootDir "banco_de_dados\lib\sqlite-manager-complete.jar"
        if (Test-Path $jarPath) {
            $jarTmpRun = Join-Path $tmpDir "jar_run"
            New-Item -ItemType Directory -Path $jarTmpRun -Force | Out-Null
            Push-Location $jarTmpRun
            $rJar = Run-CmdClean "java -jar `"$jarPath`" print"
            Pop-Location
            Add-Check -Name "SQLite Manager JAR" -Ok ($rJar.ExitCode -eq 0) -Detail (($rJar.Output -split "`r?`n" | Select-Object -First 1))
        } else {
            Add-Check -Name "SQLite Manager JAR" -Ok $false -Detail "Arquivo nao encontrado em banco_de_dados\lib\sqlite-manager-complete.jar"
        }
    } finally {
        Remove-Item -Path $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
    }

    $requiredDirs = @(
        "Documentos",
        "banco_de_dados",
        "banco_de_dados\java-sqlite-manager",
        "controlador",
        "gateway",
        "mapa",
        "drone_simulacao",
        "firmware_drone",
        "firmware_controle",
        "conexoes\mapa_para_controlador",
        "conexoes\banco_para_controlador",
        "conexoes\controlador_para_gateway",
        "conexoes\gateway_para_drone",
        "conexoes\drone_para_gateway",
        "conexoes\gateway_para_banco",
        "conexoes\controle_para_gateway"
    )
    $missingDirs = @()
    foreach ($d in $requiredDirs) {
        if (-not (Test-Path (Join-Path $RootDir $d))) {
            $missingDirs += $d
        }
    }
    if ($missingDirs.Count -eq 0) {
        Add-Check -Name "Monorepo Folders" -Ok $true -Detail "$($requiredDirs.Count)/$($requiredDirs.Count) folders present"
    } else {
        Add-Check -Name "Monorepo Folders" -Ok $false -Detail ("Missing: " + ($missingDirs -join ", "))
    }

    $summary = "Summary: $passed passed, $failed failed"
    $footer  = "=================================================================="
    $report.Add($summary)
    $report.Add($footer)

    Write-Host $summary -ForegroundColor $(if ($failed -eq 0) { "Green" } else { "Yellow" })
    Write-Host $footer -ForegroundColor Cyan

    $reportText = $report -join "`r`n"
    try {
        $reportText | Set-Clipboard
        Write-Host "[DIR-03] Relatorio copiado para o clipboard (Ctrl+V para colar no chat)." -ForegroundColor DarkCyan
    } catch {
        Write-Host "Aviso: nao foi possivel copiar para o clipboard." -ForegroundColor Yellow
    }

    Pop-Location
    return ($failed -eq 0)
}

function Invoke-StartSystem {
    Write-Host "`n================ FUZZYDRONE - START SYSTEM ================" -ForegroundColor Cyan
    Write-Host "Verificando pontos de entrada dos modulos do monorepo:`n" -ForegroundColor Gray

    $modules = @(
        @{ Name = "1. banco_de_dados (Java SQLite)";      Entry = "banco_de_dados\start_db.ps1" },
        @{ Name = "2. drone_simulacao (Gazebo Sim)";      Entry = "drone_simulacao\start_sim.ps1" },
        @{ Name = "3. gateway (Ponte Gazebo/Serial)";     Entry = "gateway\main.py" },
        @{ Name = "4. controlador (Dual Fuzzy + Manual)"; Entry = "controlador\main.py" },
        @{ Name = "5. mapa (IHM Web)";                    Entry = "mapa\index.html" }
    )

    $readyCount = 0
    foreach ($m in $modules) {
        $fullPath = Join-Path $RootDir $m.Entry
        if (Test-Path $fullPath) {
            $readyCount++
            Write-Host ("  [READY]   {0,-40} -> {1}" -f $m.Name, $m.Entry) -ForegroundColor Green
        } else {
            Write-Host ("  [PENDING] {0,-40} -> {1} (ainda nao criado)" -f $m.Name, $m.Entry) -ForegroundColor Yellow
        }
    }

    Write-Host ""
    if ($readyCount -lt $modules.Count) {
        Write-Host "$readyCount de $($modules.Count) modulos prontos. Complete os pendentes para iniciar a stack inteira." -ForegroundColor Yellow
        Write-Host "===========================================================" -ForegroundColor Cyan
        return
    }

    $confirm = (Read-Host "Iniciar todos os 5 modulos agora em janelas separadas e abrir o Mapa? [S/n]").Trim()
    if ($confirm -ne "" -and $confirm -notmatch '^[sSyY]') {
        Write-Host "Inicializacao cancelada pelo usuario." -ForegroundColor Yellow
        Write-Host "===========================================================" -ForegroundColor Cyan
        return
    }

    Write-Host "`n[1/5] Iniciando Banco de Dados (:8081)..." -ForegroundColor Cyan
    Start-Process powershell -ArgumentList @("-NoExit", "-ExecutionPolicy", "Bypass", "-Command", "Set-Location '$RootDir'; .\banco_de_dados\start_db.ps1")
    Start-Sleep -Seconds 2

    Write-Host "[2/5] Iniciando Gazebo Sim 10 (GUI - Pausado; clique em Play no Gazebo para soltar)..." -ForegroundColor Cyan
    Start-Process powershell -ArgumentList @("-NoExit", "-ExecutionPolicy", "Bypass", "-Command", "Set-Location '$RootDir'; .\drone_simulacao\start_sim.ps1")
    Start-Sleep -Seconds 3

    Write-Host "[3/5] Iniciando Gateway..." -ForegroundColor Cyan
    Start-Process powershell -ArgumentList @("-NoExit", "-ExecutionPolicy", "Bypass", "-Command", "Set-Location '$RootDir'; pixi run python gateway\main.py")
    Start-Sleep -Seconds 1

    Write-Host "[4/5] Iniciando Controlador V1 (:8082)..." -ForegroundColor Cyan
    Start-Process powershell -ArgumentList @("-NoExit", "-ExecutionPolicy", "Bypass", "-Command", "Set-Location '$RootDir'; pixi run python controlador\main.py")
    Start-Sleep -Seconds 1

    Write-Host "[5/5] Iniciando Mapa IHM Web (:8080) e abrindo navegador..." -ForegroundColor Cyan
    Start-Process powershell -ArgumentList @("-NoExit", "-ExecutionPolicy", "Bypass", "-Command", "Set-Location '$RootDir'; .\mapa\start_mapa.ps1 -OpenBrowser")

    Write-Host "`nStack FuzzyDrone iniciada! Acesse o Mapa em http://127.0.0.1:8080" -ForegroundColor Green
    Write-Host "===========================================================" -ForegroundColor Cyan
}

function Show-Menu {
    while ($true) {
        Write-Host ""
        Write-Host "=========================================" -ForegroundColor Cyan
        Write-Host "         FUZZYDRONE - TCC MENU           " -ForegroundColor White
        Write-Host "=========================================" -ForegroundColor Cyan
        Write-Host "  1. Start"
        Write-Host "  2. Verify dependencies"
        Write-Host "  3. Quit"
        Write-Host "=========================================" -ForegroundColor Cyan

        $choice = (Read-Host "Choose an option [1-3]").Trim()
        switch ($choice) {
            "1" {
                Invoke-StartSystem
                $null = Read-Host "`nPress Enter to return to menu"
            }
            "2" {
                $null = Invoke-VerifyDependencies
                $null = Read-Host "`nPress Enter to return to menu"
            }
            "3" {
                Write-Host "Exiting FuzzyDrone menu. Bye!" -ForegroundColor Green
                break
            }
            default {
                Write-Host "Invalid option '$choice'. Please enter 1, 2, or 3." -ForegroundColor Red
            }
        }
        if ($choice -eq "3") { break }
    }
}

switch ($Action) {
    "Start"       { Invoke-StartSystem }
    "Verify"      { $null = Invoke-VerifyDependencies }
    "Interactive" { Show-Menu }
}