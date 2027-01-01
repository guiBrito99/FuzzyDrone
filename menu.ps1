param(
    [ValidateSet("Interactive", "Simulation", "Verify")]
    [string]$Action = "Interactive"
)

$RootDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$script:SimState = "PARADA"   # PARADA | PAUSADA | RODANDO
$script:SimProcs = New-Object System.Collections.Generic.List[object]

# ------------------------------------------------------------------------------
# Helper Win32 para dividir a tela entre as janelas abertas (DPI-aware)
# ------------------------------------------------------------------------------
Add-Type -AssemblyName System.Windows.Forms
if (-not ("FuzzyDrone.WindowTiler" -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

namespace FuzzyDrone {
    public class WindowInfo {
        public IntPtr Handle;
        public string Title;
        public uint Pid;
    }

    public static class WindowTiler {
        public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

        [DllImport("user32.dll")]
        private static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);

        [DllImport("user32.dll")]
        private static extern bool IsWindowVisible(IntPtr hWnd);

        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);

        [DllImport("user32.dll")]
        private static extern int GetWindowTextLength(IntPtr hWnd);

        [DllImport("user32.dll")]
        private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);

        [DllImport("user32.dll")]
        public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

        [DllImport("user32.dll")]
        public static extern bool MoveWindow(IntPtr hWnd, int X, int Y, int nWidth, int nHeight, bool bRepaint);

        [DllImport("user32.dll")]
        public static extern bool SetProcessDPIAware();

        public const int SW_RESTORE = 9;

        public static List<WindowInfo> ListVisibleWindows() {
            var list = new List<WindowInfo>();
            EnumWindows((hWnd, lParam) => {
                if (!IsWindowVisible(hWnd)) return true;
                int len = GetWindowTextLength(hWnd);
                if (len <= 0) return true;
                var sb = new StringBuilder(len + 1);
                GetWindowText(hWnd, sb, sb.Capacity);
                string title = sb.ToString().Trim();
                if (string.IsNullOrEmpty(title)) return true;
                uint pid = 0;
                GetWindowThreadProcessId(hWnd, out pid);
                list.Add(new WindowInfo { Handle = hWnd, Title = title, Pid = pid });
                return true;
            }, IntPtr.Zero);
            return list;
        }

        public static bool PlaceWindow(IntPtr hWnd, int x, int y, int width, int height) {
            if (hWnd == IntPtr.Zero) return false;
            ShowWindow(hWnd, SW_RESTORE);
            return MoveWindow(hWnd, x, y, width, height, true);
        }
    }
}
"@
}

try {
    [void][FuzzyDrone.WindowTiler]::SetProcessDPIAware()
} catch {}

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

function Find-WindowByTitle {
    param([string[]]$Patterns)
    $wins = [FuzzyDrone.WindowTiler]::ListVisibleWindows()
    foreach ($pat in $Patterns) {
        $match = $wins | Where-Object { $_.Title -like $pat } | Select-Object -First 1
        if ($match) { return $match }
    }
    return $null
}

function Find-BrowserExecutable {
    $candidates = @(
        "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe",
        "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe",
        "$env:ProgramFiles\Google\Chrome\Application\chrome.exe",
        "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe"
    )
    foreach ($c in $candidates) {
        if ($c -and (Test-Path $c)) { return $c }
    }
    return $null
}

function Test-StackAlive {
    $alive = 0
    foreach ($entry in $script:SimProcs) {
        try {
            $p = Get-Process -Id $entry.Pid -ErrorAction SilentlyContinue
            if ($p -and -not $p.HasExited) { $alive++ }
        } catch {}
    }
    $gzGui = Get-Process -Name "gz-sim-gui-client" -ErrorAction SilentlyContinue
    if ($gzGui) { $alive++ }
    return ($alive -gt 0)
}

function Arrange-SimulationWindows {
    $area = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    $ax = $area.X
    $ay = $area.Y
    $aw = $area.Width
    $ah = $area.Height

    $topH = [int][math]::Floor($ah * 0.58)
    $botH = $ah - $topH
    $halfW = [int][math]::Floor($aw / 2)
    $colW  = [int][math]::Floor($aw / 4)

    $slots = @(
        @{ Name = "Gazebo GUI";     Patterns = @("*Gazebo GUI*", "*Gazebo*");                       X = $ax;                Y = $ay;          W = $halfW;         H = $topH },
        @{ Name = "Mapa IHM";       Patterns = @("*FuzzyDrone - IHM*", "*127.0.0.1:8080*");         X = $ax + $halfW;     Y = $ay;          W = ($aw - $halfW); H = $topH },
        @{ Name = "Menu";           Patterns = @("*[FuzzyDrone] Menu*");                            X = $ax;                Y = $ay + $topH;  W = $colW;          H = $botH },
        @{ Name = "Banco de Dados"; Patterns = @("*[FuzzyDrone] Banco de Dados*");                  X = $ax + $colW;      Y = $ay + $topH;  W = $colW;          H = $botH },
        @{ Name = "Gateway";        Patterns = @("*[FuzzyDrone] Gateway*");                         X = $ax + (2*$colW);  Y = $ay + $topH;  W = $colW;          H = $botH },
        @{ Name = "Controlador";    Patterns = @("*[FuzzyDrone] Controlador*");                     X = $ax + (3*$colW);  Y = $ay + $topH;  W = ($aw - 3*$colW); H = $botH }
    )

    $placed = 0
    foreach ($s in $slots) {
        $w = Find-WindowByTitle -Patterns $s.Patterns
        if ($w) {
            [void][FuzzyDrone.WindowTiler]::PlaceWindow($w.Handle, $s.X, $s.Y, $s.W, $s.H)
            $placed++
        }
    }
    Write-Host "Tela dividida (${aw}x${ah}): $placed/$($slots.Count) janelas posicionadas." -ForegroundColor Green
}

function Invoke-GazeboControl {
    param([ValidateSet("play", "pause")][string]$Mode)
    Push-Location $RootDir
    try {
        $res = Run-CmdClean "pixi run python `"$RootDir\drone_simulacao\sim_control.py`" --action $Mode"
        if ($res.ExitCode -eq 0) {
            Write-Host $res.Output -ForegroundColor Green
            return $true
        } else {
            Write-Host $res.Output -ForegroundColor Red
            return $false
        }
    } finally {
        Pop-Location
    }
}

function Invoke-GazeboFollow {
    Push-Location $RootDir
    try {
        $res = Run-CmdClean "pixi run python `"$RootDir\drone_simulacao\sim_control.py`" --action follow"
        if ($res.ExitCode -eq 0) {
            Write-Host $res.Output -ForegroundColor Green
            return $true
        } else {
            Write-Host $res.Output -ForegroundColor Yellow
            return $false
        }
    } finally {
        Pop-Location
    }
}

function Start-SimulationStack {
    # Caso a stack ja esteja aberta: Iniciar despausa a fisica do Gazebo
    if (Test-StackAlive) {
        if ($script:SimState -eq "PAUSADA") {
            Write-Host "`nDespausando a simulacao no Gazebo..." -ForegroundColor Cyan
            if (Invoke-GazeboControl -Mode "play") {
                $script:SimState = "RODANDO"
            }
        } else {
            Write-Host "`nA simulacao ja esta em execucao. Reorganizando janelas na tela..." -ForegroundColor Yellow
            [void](Invoke-GazeboControl -Mode "play")
            $script:SimState = "RODANDO"
        }
        Arrange-SimulationWindows
    Write-Host "Ativando camera em terceira pessoa atras da Asa Delta..." -ForegroundColor Cyan
    [void](Invoke-GazeboFollow)
        return
    }

    Write-Host "`n================ INICIANDO SIMULACAO FUZZYDRONE ================" -ForegroundColor Cyan
    $requiredEntries = @(
        "banco_de_dados\start_db.ps1",
        "drone_simulacao\start_sim.ps1",
        "gateway\main.py",
        "controlador\main.py",
        "mapa\start_mapa.ps1"
    )
    foreach ($entry in $requiredEntries) {
        if (-not (Test-Path (Join-Path $RootDir $entry))) {
            Write-Host "[ERRO] Modulo ausente: $entry" -ForegroundColor Red
            return
        }
    }

    $script:SimProcs.Clear()
    try { $Host.UI.RawUI.WindowTitle = "[FuzzyDrone] Menu" } catch {}

    # 1. Banco de Dados (:8081)
    Write-Host "[1/5] Iniciando Banco de Dados (:8081)..." -ForegroundColor Cyan
    $pDb = Start-Process powershell -ArgumentList @(
        "-NoExit", "-ExecutionPolicy", "Bypass", "-Command",
        "`$Host.UI.RawUI.WindowTitle = '[FuzzyDrone] Banco de Dados'; Set-Location '$RootDir'; .\banco_de_dados\start_db.ps1"
    ) -PassThru
    $script:SimProcs.Add(@{ Name = "Banco"; Pid = $pDb.Id })
    Start-Sleep -Seconds 2

    # 2. Gazebo Sim 10 (GUI pausada; launcher PowerShell minimizado)
    Write-Host "[2/5] Iniciando Gazebo Sim 10 (GUI - Pausado)..." -ForegroundColor Cyan
    $pGz = Start-Process powershell -WindowStyle Minimized -ArgumentList @(
        "-NoExit", "-ExecutionPolicy", "Bypass", "-Command",
        "`$Host.UI.RawUI.WindowTitle = '[FuzzyDrone] Gazebo Launcher'; Set-Location '$RootDir'; .\drone_simulacao\start_sim.ps1"
    ) -PassThru
    $script:SimProcs.Add(@{ Name = "GazeboLauncher"; Pid = $pGz.Id })
    Start-Sleep -Seconds 2

    # 3. Gateway
    Write-Host "[3/5] Iniciando Gateway..." -ForegroundColor Cyan
    $pGw = Start-Process powershell -ArgumentList @(
        "-NoExit", "-ExecutionPolicy", "Bypass", "-Command",
        "`$Host.UI.RawUI.WindowTitle = '[FuzzyDrone] Gateway'; Set-Location '$RootDir'; pixi run python gateway\main.py"
    ) -PassThru
    $script:SimProcs.Add(@{ Name = "Gateway"; Pid = $pGw.Id })
    Start-Sleep -Seconds 1

    # 4. Controlador (:8082)
    Write-Host "[4/5] Iniciando Controlador V1 (:8082)..." -ForegroundColor Cyan
    $pCtrl = Start-Process powershell -ArgumentList @(
        "-NoExit", "-ExecutionPolicy", "Bypass", "-Command",
        "`$Host.UI.RawUI.WindowTitle = '[FuzzyDrone] Controlador'; Set-Location '$RootDir'; pixi run python controlador\main.py"
    ) -PassThru
    $script:SimProcs.Add(@{ Name = "Controlador"; Pid = $pCtrl.Id })
    Start-Sleep -Seconds 1

    # 5. Mapa IHM Web (:8080) - servidor minimizado + janela dedicada app-mode para tiling limpo
    Write-Host "[5/5] Iniciando Mapa IHM Web (:8080)..." -ForegroundColor Cyan
    $pMapSrv = Start-Process powershell -WindowStyle Minimized -ArgumentList @(
        "-NoExit", "-ExecutionPolicy", "Bypass", "-Command",
        "`$Host.UI.RawUI.WindowTitle = '[FuzzyDrone] Mapa Server'; Set-Location '$RootDir'; .\mapa\start_mapa.ps1"
    ) -PassThru
    $script:SimProcs.Add(@{ Name = "MapaServer"; Pid = $pMapSrv.Id })
    Start-Sleep -Seconds 1

    $mapUrl = "http://127.0.0.1:8080"
    $browserExe = Find-BrowserExecutable
    if ($browserExe) {
        $profileDir = Join-Path $env:TEMP "fuzzydrone_map_browser"
        if (-not (Test-Path $profileDir)) { New-Item -ItemType Directory -Path $profileDir -Force | Out-Null }
        $pBrowser = Start-Process -FilePath $browserExe -ArgumentList @(
            "--app=$mapUrl",
            "--new-window",
            "--user-data-dir=$profileDir"
        ) -PassThru
        $script:SimProcs.Add(@{ Name = "MapaBrowser"; Pid = $pBrowser.Id })
    } else {
        Start-Process $mapUrl
    }

    # Aguardar janelas do Gazebo GUI e Mapa abrirem antes de dividir a tela
    Write-Host "Aguardando janelas do Gazebo GUI e do Mapa para dividir a tela..." -ForegroundColor Gray
    for ($i = 0; $i -lt 24; $i++) {
        Start-Sleep -Milliseconds 500
        $wGz  = Find-WindowByTitle -Patterns @("*Gazebo GUI*", "*Gazebo*")
        $wMap = Find-WindowByTitle -Patterns @("*FuzzyDrone - IHM*", "*127.0.0.1:8080*")
        if ($wGz -and $wMap) { break }
    }
    Start-Sleep -Milliseconds 600
    Arrange-SimulationWindows
    Write-Host "Ativando camera em terceira pessoa atras da Asa Delta..." -ForegroundColor Cyan
    [void](Invoke-GazeboFollow)

    $script:SimState = "PAUSADA"
    Write-Host "`nStack aberta em modo PAUSADO!" -ForegroundColor Green
    Write-Host "Dica: escolha '1. Iniciar' novamente para soltar a fisica no Gazebo (ou clique em Play na UI)." -ForegroundColor Cyan
    Write-Host "================================================================" -ForegroundColor Cyan
}

function Pause-SimulationStack {
    if (-not (Test-StackAlive)) {
        Write-Host "`nA simulacao nao esta aberta. Use '1. Iniciar' primeiro." -ForegroundColor Yellow
        $script:SimState = "PARADA"
        return
    }
    Write-Host "`nPausando a simulacao no Gazebo..." -ForegroundColor Cyan
    if (Invoke-GazeboControl -Mode "pause") {
        $script:SimState = "PAUSADA"
    }
}

function Stop-SimulationStack {
    Write-Host "`nEncerrando todos os modulos da simulacao..." -ForegroundColor Yellow

    foreach ($entry in $script:SimProcs) {
        try {
            taskkill /F /T /PID $entry.Pid 2>$null | Out-Null
        } catch {}
    }
    $script:SimProcs.Clear()

    # Garantia extra para processos filhos do Gazebo (GUI e server)
    foreach ($procName in @("gz-sim-gui-client", "gz-sim-server", "ruby")) {
        $procs = Get-Process -Name $procName -ErrorAction SilentlyContinue
        foreach ($p in $procs) {
            if ($procName -ne "ruby" -or $p.Path -like "*\.pixi\*") {
                try { taskkill /F /T /PID $p.Id 2>$null | Out-Null } catch {}
            }
        }
    }

    $script:SimState = "PARADA"
    Write-Host "Simulacao encerrada e janelas fechadas." -ForegroundColor Green
}

function Show-SimulationSubmenu {
    try { $Host.UI.RawUI.WindowTitle = "[FuzzyDrone] Menu" } catch {}
    while ($true) {
        if ($script:SimState -ne "PARADA" -and -not (Test-StackAlive)) {
            $script:SimState = "PARADA"
        }

        $stateColor = switch ($script:SimState) {
            "RODANDO" { "Green" }
            "PAUSADA" { "Yellow" }
            default   { "DarkGray" }
        }

        Write-Host ""
        Write-Host "=========================================" -ForegroundColor Cyan
        Write-Host "        FUZZYDRONE - SIMULATION          " -ForegroundColor White
        Write-Host "=========================================" -ForegroundColor Cyan
        Write-Host -NoNewline "  Status atual: "
        Write-Host $script:SimState -ForegroundColor $stateColor
        Write-Host "-----------------------------------------" -ForegroundColor DarkCyan
        if ($script:SimState -eq "PAUSADA") {
            Write-Host "  1. Iniciar (Despausar fisica)"
        } else {
            Write-Host "  1. Iniciar"
        }
        Write-Host "  2. Pausar"
        Write-Host "  3. Parar"
        Write-Host "  0. Voltar"
        Write-Host "=========================================" -ForegroundColor Cyan

        $subChoice = (Read-Host "Choose an option [0-3]").Trim()
        switch ($subChoice) {
            "1" { Start-SimulationStack }
            "2" { Pause-SimulationStack }
            "3" { Stop-SimulationStack }
            "0" { return }
            default {
                Write-Host "Invalid option '$subChoice'. Please enter 1, 2, 3, or 0." -ForegroundColor Red
            }
        }
    }
}

function Invoke-VerifyDependencies {
    Refresh-EnvPath
    Push-Location $RootDir

    $report = New-Object System.Collections.Generic.List[string]
    $passed = 0
    $failed = 0

    function Add-Check {
        param([string]$Name, [bool]$Ok, [string]$Detail)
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
        if (-not (Test-Path (Join-Path $RootDir $d))) { $missingDirs += $d }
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

function Show-Menu {
    try { $Host.UI.RawUI.WindowTitle = "[FuzzyDrone] Menu" } catch {}
    while ($true) {
        Write-Host ""
        Write-Host "=========================================" -ForegroundColor Cyan
        Write-Host "         FUZZYDRONE - TCC MENU           " -ForegroundColor White
        Write-Host "=========================================" -ForegroundColor Cyan
        Write-Host "  1. Simulation"
        Write-Host "  2. Verify dependencies"
        Write-Host "  3. Quit"
        Write-Host "=========================================" -ForegroundColor Cyan

        $choice = (Read-Host "Choose an option [1-3]").Trim()
        switch ($choice) {
            "1" {
                Show-SimulationSubmenu
            }
            "2" {
                $null = Invoke-VerifyDependencies
                $null = Read-Host "`nPress Enter to return to menu"
            }
            "3" {
                if (Test-StackAlive) {
                    $stopNow = (Read-Host "A simulacao ainda esta aberta. Deseja parar todos os modulos antes de sair? [S/n]").Trim()
                    if ($stopNow -eq "" -or $stopNow -match '^[sSyY]') {
                        Stop-SimulationStack
                    }
                }
                Write-Host "Exiting FuzzyDrone menu. Bye!" -ForegroundColor Green
                return
            }
            default {
                Write-Host "Invalid option '$choice'. Please enter 1, 2, or 3." -ForegroundColor Red
            }
        }
    }
}

switch ($Action) {
    "Simulation"  { Show-SimulationSubmenu }
    "Verify"      { $null = Invoke-VerifyDependencies }
    "Interactive" { Show-Menu }
}