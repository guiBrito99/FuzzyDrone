param(
    [ValidateSet("Interactive", "Simulation", "Verify")]
    [string]$Action = "Interactive"
)

$RootDir = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$LogDir  = Join-Path $RootDir "logs"
$script:SimState = "STOPPED" # STOPPED | PAUSED | RUNNING
$script:SimProcs = New-Object System.Collections.Generic.List[object]

Add-Type -AssemblyName System.Windows.Forms
if (-not ("FuzzyDrone.WindowTiler" -as [type])) {
    Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

namespace FuzzyDrone {
    public class WindowInfo { public IntPtr Handle; public string Title; public uint Pid; }
    public static class WindowTiler {
        public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
        [DllImport("user32.dll")] private static extern bool EnumWindows(EnumWindowsProc lpEnumFunc, IntPtr lParam);
        [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr hWnd);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetWindowText(IntPtr hWnd, StringBuilder lpString, int nMaxCount);
        [DllImport("user32.dll")] private static extern int GetWindowTextLength(IntPtr hWnd);
        [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);
        [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
        [DllImport("user32.dll")] public static extern bool MoveWindow(IntPtr hWnd, int X, int Y, int nWidth, int nHeight, bool bRepaint);
        [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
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
                uint pid = 0; GetWindowThreadProcessId(hWnd, out pid);
                list.Add(new WindowInfo { Handle = hWnd, Title = title, Pid = pid });
                return true;
            }, IntPtr.Zero);
            return list;
        }
        public static bool PlaceWindow(IntPtr hWnd, int x, int y, int width, int height) {
            if (hWnd == IntPtr.Zero) return false;
            ShowWindow(hWnd, 9);
            return MoveWindow(hWnd, x, y, width, height, true);
        }
    }
}
"@
}
try { [void][FuzzyDrone.WindowTiler]::SetProcessDPIAware() } catch {}

function Refresh-EnvPath {
    $parts = @(
        [System.Environment]::GetEnvironmentVariable("Path", "Machine"),
        [System.Environment]::GetEnvironmentVariable("Path", "User"),
        (Join-Path $env:USERPROFILE ".pixi\bin"),
        (Join-Path $env:LOCALAPPDATA "pixi\bin")
    ) | Where-Object { $_ -and $_.Trim() -ne "" }
    $env:Path = $parts -join ";"
}

function Run-CmdClean([string]$Command) {
    $out = ((cmd /c "$Command 2>&1") | Out-String).Trim()
    return @{ ExitCode = $LASTEXITCODE; Output = $out }
}

function Find-WindowByTitle([string[]]$Patterns) {
    $wins = [FuzzyDrone.WindowTiler]::ListVisibleWindows()
    foreach ($pat in $Patterns) {
        $m = $wins | Where-Object { $_.Title -like $pat } | Select-Object -First 1
        if ($m) { return $m }
    }
    return $null
}

function Find-BrowserExecutable {
    $cands = @(
        "${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe",
        "$env:ProgramFiles\Microsoft\Edge\Application\msedge.exe",
        "$env:ProgramFiles\Google\Chrome\Application\chrome.exe",
        "${env:ProgramFiles(x86)}\Google\Chrome\Application\chrome.exe"
    )
    foreach ($c in $cands) { if ($c -and (Test-Path $c)) { return $c } }
    return $null
}

function Test-StackAlive {
    $alive = 0
    foreach ($e in $script:SimProcs) {
        $p = Get-Process -Id $e.Pid -ErrorAction SilentlyContinue
        if ($p -and -not $p.HasExited) { $alive++ }
    }
    if (Get-Process -Name "gz-sim-gui-client" -ErrorAction SilentlyContinue) { $alive++ }
    return ($alive -gt 0)
}

function Arrange-SimulationWindows {
    $a = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    $topH  = [int][math]::Floor($a.Height * 0.74)
    $botH  = $a.Height - $topH
    $halfW = [int][math]::Floor($a.Width / 2)

    $slots = @(
        @{ Patterns = @("*Gazebo GUI*", "*Gazebo*");               X = $a.X;          Y = $a.Y;         W = $halfW;           H = $topH },
        @{ Patterns = @("*FuzzyDrone - IHM*", "*127.0.0.1:8080*"); X = $a.X + $halfW; Y = $a.Y;         W = $a.Width - $halfW; H = $topH },
        @{ Patterns = @("*[FuzzyDrone] Menu*");                    X = $a.X;          Y = $a.Y + $topH; W = $a.Width;         H = $botH }
    )
    $placed = 0
    foreach ($s in $slots) {
        $w = Find-WindowByTitle $s.Patterns
        if ($w) { [void][FuzzyDrone.WindowTiler]::PlaceWindow($w.Handle, $s.X, $s.Y, $s.W, $s.H); $placed++ }
    }
    Write-Host "Screen tiled ($($a.Width)x$($a.Height)): $placed/3 visible windows arranged." -ForegroundColor Green
}

function Invoke-SimControl([string]$SimAction) {
    Push-Location $RootDir
    try {
        $res = Run-CmdClean "pixi run python `"$RootDir\drone_simulacao\sim_control.py`" --action $SimAction"
        Write-Host $res.Output -ForegroundColor $(if ($res.ExitCode -eq 0) { "Green" } else { "Yellow" })
        return ($res.ExitCode -eq 0)
    } finally { Pop-Location }
}

function Start-BgModule([string]$Name, [string]$Cmd, [string]$LogFile) {
    $fullCmd = "Set-Location '$RootDir'; $Cmd *> '$LogFile'"
    $p = Start-Process powershell -WindowStyle Hidden -ArgumentList @("-NoProfile", "-ExecutionPolicy", "Bypass", "-Command", $fullCmd) -PassThru
    $script:SimProcs.Add(@{ Name = $Name; Pid = $p.Id })
}

function Start-SimulationStack {
    if (Test-StackAlive) {
        Write-Host "Resuming Gazebo simulation physics..." -ForegroundColor Cyan
        if (Invoke-SimControl "play") { $script:SimState = "RUNNING" }
        Arrange-SimulationWindows
        return
    }

    Refresh-EnvPath
    if (-not (Test-Path $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force | Out-Null }

    $required = @("banco_de_dados\start_db.ps1","drone_simulacao\start_sim.ps1","gateway\main.py","controlador\main.py","mapa\start_mapa.ps1")
    foreach ($req in $required) {
        if (-not (Test-Path (Join-Path $RootDir $req))) {
            Write-Host "[ERROR] Missing module entrypoint: $req" -ForegroundColor Red
            return
        }
    }

    $script:SimProcs.Clear()
    try { $Host.UI.RawUI.WindowTitle = "[FuzzyDrone] Menu" } catch {}

    Write-Host "================ STARTING FUZZYDRONE SIMULATION ================" -ForegroundColor Cyan
    Write-Host "[1/5] Starting Database (:8081) in background..." -ForegroundColor Cyan
    Start-BgModule "Database" ".\banco_de_dados\start_db.ps1" "$LogDir\db.log"
    Start-Sleep -Seconds 2

    Write-Host "[2/5] Starting Gazebo Sim 10 (GUI - Paused)..." -ForegroundColor Cyan
    Start-BgModule "GazeboLauncher" ".\drone_simulacao\start_sim.ps1" "$LogDir\gazebo.log"
    Start-Sleep -Seconds 2

    Write-Host "[3/5] Starting Gateway in background..." -ForegroundColor Cyan
    Start-BgModule "Gateway" "pixi run python gateway\main.py" "$LogDir\gateway.log"
    Start-Sleep -Seconds 1

    Write-Host "[4/5] Starting Controller V1 (:8082) in background..." -ForegroundColor Cyan
    Start-BgModule "Controller" "pixi run python controlador\main.py" "$LogDir\controller.log"
    Start-Sleep -Seconds 1

    Write-Host "[5/5] Starting Map Web IHM (:8080)..." -ForegroundColor Cyan
    Start-BgModule "MapServer" ".\mapa\start_mapa.ps1" "$LogDir\map_server.log"
    Start-Sleep -Seconds 1

    $mapUrl = "http://127.0.0.1:8080"
    $browser = Find-BrowserExecutable
    if ($browser) {
        $prof = Join-Path $env:TEMP "fuzzydrone_map_browser"
        if (-not (Test-Path $prof)) { New-Item -ItemType Directory -Path $prof -Force | Out-Null }
        $pb = Start-Process -FilePath $browser -ArgumentList @("--app=$mapUrl", "--new-window", "--user-data-dir=$prof") -PassThru
        $script:SimProcs.Add(@{ Name = "MapBrowser"; Pid = $pb.Id })
    } else {
        Start-Process $mapUrl
    }

    Write-Host "Waiting for Gazebo GUI and Map windows..." -ForegroundColor Gray
    for ($i = 0; $i -lt 24; $i++) {
        Start-Sleep -Milliseconds 500
        if ((Find-WindowByTitle @("*Gazebo GUI*","*Gazebo*")) -and (Find-WindowByTitle @("*FuzzyDrone - IHM*","*127.0.0.1:8080*"))) { break }
    }
    Start-Sleep -Milliseconds 600
    Arrange-SimulationWindows

    Write-Host "Locking third-person camera behind the drone..." -ForegroundColor Cyan
    [void](Invoke-SimControl "follow")

    $script:SimState = "PAUSED"
    Write-Host "Simulation ready in PAUSED mode (background logs in logs\*.log)." -ForegroundColor Green
    Write-Host "Select '1. Start' again to resume physics." -ForegroundColor Cyan
}

function Pause-SimulationStack {
    if (-not (Test-StackAlive)) {
        Write-Host "Simulation is not running. Select '1. Start' first." -ForegroundColor Yellow
        $script:SimState = "STOPPED"
        return
    }
    Write-Host "Pausing Gazebo simulation..." -ForegroundColor Cyan
    if (Invoke-SimControl "pause") { $script:SimState = "PAUSED" }
}

function Stop-SimulationStack {
    Write-Host "Stopping all simulation processes and background services..." -ForegroundColor Yellow
    foreach ($e in $script:SimProcs) {
        try { taskkill /F /T /PID $e.Pid 2>$null | Out-Null } catch {}
    }
    $script:SimProcs.Clear()

    foreach ($pn in @("gz-sim-gui-client", "gz-sim-server", "ruby")) {
        foreach ($p in (Get-Process -Name $pn -ErrorAction SilentlyContinue)) {
            if ($pn -ne "ruby" -or $p.Path -like "*\.pixi\*") {
                try { taskkill /F /T /PID $p.Id 2>$null | Out-Null } catch {}
            }
        }
    }
    $script:SimState = "STOPPED"
    Write-Host "All simulation processes stopped." -ForegroundColor Green
}

function Show-SimulationSubmenu {
    try { $Host.UI.RawUI.WindowTitle = "[FuzzyDrone] Menu" } catch {}
    while ($true) {
        if ($script:SimState -ne "STOPPED" -and -not (Test-StackAlive)) { $script:SimState = "STOPPED" }
        $col = switch ($script:SimState) { "RUNNING" { "Green" } "PAUSED" { "Yellow" } default { "DarkGray" } }

        Write-Host ""
        Write-Host "=========================================" -ForegroundColor Cyan
        Write-Host "        FUZZYDRONE - SIMULATION          " -ForegroundColor White
        Write-Host "=========================================" -ForegroundColor Cyan
        Write-Host -NoNewline "  Status: "
        Write-Host $script:SimState -ForegroundColor $col
        Write-Host "-----------------------------------------" -ForegroundColor DarkCyan
        Write-Host $(if ($script:SimState -eq "PAUSED") { "  1. Start (Resume physics)" } else { "  1. Start" })
        Write-Host "  2. Pause"
        Write-Host "  3. Stop"
        Write-Host "  0. Back"
        Write-Host "=========================================" -ForegroundColor Cyan

        $sub = (Read-Host "Choose an option [0-3]").Trim()
        Clear-Host
        switch ($sub) {
            "1" { Start-SimulationStack }
            "2" { Pause-SimulationStack }
            "3" { Stop-SimulationStack }
            "0" { return }
            default { Write-Host "Invalid option '$sub'. Enter 1, 2, 3, or 0." -ForegroundColor Red }
        }
    }
}

function Invoke-VerifyDependencies {
    Refresh-EnvPath
    Push-Location $RootDir
    $rep = New-Object System.Collections.Generic.List[string]
    $passed = 0; $failed = 0

    function Add-Check([string]$Name, [bool]$Ok, [string]$Detail) {
        if ($Ok) { $script:passed++; $line = "[OK]   $Name : $Detail"; Write-Host $line -ForegroundColor Green }
        else     { $script:failed++; $line = "[FAIL] $Name : $Detail"; Write-Host $line -ForegroundColor Red }
        $rep.Add($line)
    }

    $hdr = "================ FUZZYDRONE - VERIFY DEPENDENCIES ================"
    Write-Host $hdr -ForegroundColor Cyan
    Write-Host "Project Dir: $RootDir" -ForegroundColor DarkGray
    $rep.Add($hdr); $rep.Add("Project Dir: $RootDir")

    $r = Run-CmdClean "git --version";   Add-Check "Git" ($r.ExitCode -eq 0) (($r.Output -split "`r?`n")[0])
    $r = Run-CmdClean "java -version";   Add-Check "Java Runtime" ($r.ExitCode -eq 0) (($r.Output -split "`r?`n")[0])
    $r = Run-CmdClean "javac -version";  Add-Check "Java Compiler" ($r.ExitCode -eq 0) (($r.Output -split "`r?`n")[0])
    $r = Run-CmdClean "pixi --version";  Add-Check "Pixi" ($r.ExitCode -eq 0) (($r.Output -split "`r?`n")[0])

    $hT = Test-Path "$RootDir\pixi.toml"; $hE = Test-Path "$RootDir\.pixi"
    Add-Check "Pixi Workspace" ($hT -and $hE) "pixi.toml=$hT, .pixi=$hE"

    $r = Run-CmdClean "pixi run python --version";    Add-Check "Python (Pixi)" ($r.ExitCode -eq 0) (($r.Output -split "`r?`n")[-1])
    $r = Run-CmdClean "pixi run gz sim --versions";   Add-Check "Gazebo Sim" ($r.ExitCode -eq 0) (($r.Output -split "`r?`n")[-1])

    $tmp = Join-Path $env:TEMP ("fd_dep_" + [System.Guid]::NewGuid().ToString("N").Substring(0,8))
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    try {
        $pyChk = "$tmp\chk.py"
        $code = "import sys`nmods=['numpy','scipy','skfuzzy','serial','matplotlib','networkx','gz.transport','gz.msgs']`nmiss=[m for m in mods if __import__('importlib').util.find_spec(m) is None]`nif miss: print('MISSING: '+', '.join(miss)); sys.exit(1)`nimport gz.transport as t; t.Node(); print('All Python libs + gz.transport.Node() OK')"
        [System.IO.File]::WriteAllText($pyChk, $code, (New-Object System.Text.UTF8Encoding($false)))
        $r = Run-CmdClean "pixi run python `"$pyChk`""
        Add-Check "Python Libs & GZ" ($r.ExitCode -eq 0) (($r.Output -split "`r?`n")[-1])

        $jar = "$RootDir\banco_de_dados\lib\sqlite-manager-complete.jar"
        if (Test-Path $jar) {
            $jr = "$tmp\jr"; New-Item -ItemType Directory -Path $jr -Force | Out-Null
            Push-Location $jr; $r = Run-CmdClean "java -jar `"$jar`" print"; Pop-Location
            Add-Check "SQLite Manager JAR" ($r.ExitCode -eq 0) (($r.Output -split "`r?`n")[0])
        } else {
            Add-Check "SQLite Manager JAR" $false "File not found at banco_de_dados\lib\sqlite-manager-complete.jar"
        }
    } finally { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }

    $dirs = @("Documentos","banco_de_dados","banco_de_dados\java-sqlite-manager","controlador","gateway","mapa","drone_simulacao","firmware_drone","firmware_controle","conexoes\mapa_para_controlador","conexoes\banco_para_controlador","conexoes\controlador_para_gateway","conexoes\gateway_para_drone","conexoes\drone_para_gateway","conexoes\gateway_para_banco","conexoes\controle_para_gateway")
    $missD = @($dirs | Where-Object { -not (Test-Path (Join-Path $RootDir $_)) })
    Add-Check "Monorepo Folders" ($missD.Count -eq 0) $(if ($missD.Count -eq 0) { "$($dirs.Count)/$($dirs.Count) folders present" } else { "Missing: $($missD -join ', ')" })

    $sum = "Summary: $passed passed, $failed failed"
    $ftr = "=================================================================="
    $rep.Add($sum); $rep.Add($ftr)
    Write-Host $sum -ForegroundColor $(if ($failed -eq 0) { "Green" } else { "Yellow" })
    Write-Host $ftr -ForegroundColor Cyan

    try { ($rep -join "`r`n") | Set-Clipboard; Write-Host "[DIR-03] Report copied to clipboard (Ctrl+V to paste in chat)." -ForegroundColor DarkCyan } catch {}
    Pop-Location
    return ($failed -eq 0)
}

function Show-Menu {
    try { $Host.UI.RawUI.WindowTitle = "[FuzzyDrone] Menu" } catch {}
    Clear-Host
    while ($true) {
        Write-Host "=========================================" -ForegroundColor Cyan
        Write-Host "         FUZZYDRONE - TCC MENU           " -ForegroundColor White
        Write-Host "=========================================" -ForegroundColor Cyan
        Write-Host "  1. Simulation"
        Write-Host "  2. Verify dependencies"
        Write-Host "  3. Quit"
        Write-Host "=========================================" -ForegroundColor Cyan

        $choice = (Read-Host "Choose an option [1-3]").Trim()
        Clear-Host
        switch ($choice) {
            "1" { Show-SimulationSubmenu }
            "2" {
                $null = Invoke-VerifyDependencies
                $null = Read-Host "`nPress Enter to return to menu"
                Clear-Host
            }
            "3" {
                if (Test-StackAlive) {
                    $ans = (Read-Host "Simulation is still running. Stop all modules before exiting? [Y/n]").Trim()
                    if ($ans -eq "" -or $ans -match '^[yYsS]') { Stop-SimulationStack }
                }
                Write-Host "Exiting FuzzyDrone menu. Bye!" -ForegroundColor Green
                return
            }
            default { Write-Host "Invalid option '$choice'. Please enter 1, 2, or 3.`n" -ForegroundColor Red }
        }
    }
}

switch ($Action) {
    "Simulation"  { Clear-Host; Show-SimulationSubmenu }
    "Verify"      { Clear-Host; $null = Invoke-VerifyDependencies }
    "Interactive" { Show-Menu }
}