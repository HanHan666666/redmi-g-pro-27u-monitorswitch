#Requires -Version 7.0
param([Parameter(Mandatory)] [string]$Executable)

$ErrorActionPreference = 'Stop'
$exe = (Get-Item -LiteralPath $Executable).FullName

if (Get-Process -Name MonitorSwitch -ErrorAction SilentlyContinue) {
    throw 'Close the running copy before starting this lifecycle test.'
}
$settings = Get-ItemProperty -LiteralPath 'HKCU:\Software\Wuhan\MonitorSwitch' -ErrorAction SilentlyContinue
if ($settings.ConnectionMode -notin @('adb', 'bluetooth') -and -not $settings.DeviceAddress) {
    throw 'This test requires an existing connection setup so first-run settings do not open.'
}

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Text;

namespace MonitorSwitch.Tests
{
    public static class Windows
    {
        private delegate bool EnumWindowsProc(IntPtr hwnd, IntPtr param);
        [DllImport("user32.dll")] private static extern bool EnumWindows(EnumWindowsProc callback, IntPtr param);
        [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
        [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hwnd);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern int GetWindowText(IntPtr hwnd, StringBuilder text, int capacity);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern IntPtr FindWindow(string className, string title);
        [DllImport("user32.dll", SetLastError = true)]
        private static extern bool PostMessageW(IntPtr hwnd, uint message, IntPtr wparam, IntPtr lparam);

        public static IntPtr FindVisible(uint pid, string title)
        {
            var result = IntPtr.Zero;
            var buffer = new StringBuilder(256);
            EnumWindows((hwnd, param) => {
                GetWindowThreadProcessId(hwnd, out uint owner);
                if (owner != pid || !IsWindowVisible(hwnd)) return true;
                if (GetWindowText(hwnd, buffer, buffer.Capacity) == 0 || buffer.ToString() != title) return true;
                result = hwnd;
                return false;
            }, IntPtr.Zero);
            return result;
        }

        public static bool CloseWindow(IntPtr hwnd) => PostMessageW(hwnd, 0x0010, IntPtr.Zero, IntPtr.Zero);

        public static bool CloseTray(uint pid)
        {
            var hwnd = FindWindow("MonitorSwitchTrayWindow", null);
            return hwnd != IntPtr.Zero && GetWindowThreadProcessId(hwnd, out uint owner) != 0 &&
                owner == pid && CloseWindow(hwnd);
        }
    }
}
'@

function Get-AppProcesses {
    Get-Process -Name MonitorSwitch -ErrorAction SilentlyContinue | Where-Object Path -eq $exe
}

function Wait-Until([scriptblock]$Check, [string]$Failure) {
    $clock = [Diagnostics.Stopwatch]::StartNew()
    do {
        $value = & $Check
        if ($value) { return $value }
        Start-Sleep -Milliseconds 50
    } while ($clock.Elapsed.TotalSeconds -lt 15)
    throw $Failure
}

function Start-App([string]$HudPreview = '', [switch]$SettingsPreview) {
    $start = [Diagnostics.ProcessStartInfo]::new($exe)
    $start.UseShellExecute = $false
    $null = $start.Environment.Remove('MONITORSWITCH_NO_AUTO_HIDE')
    $null = $start.Environment.Remove('MONITORSWITCH_PREVIEW_HUD')
    $null = $start.Environment.Remove('MONITORSWITCH_PREVIEW_SETTINGS')
    if ($HudPreview) { $start.Environment['MONITORSWITCH_PREVIEW_HUD'] = $HudPreview }
    if ($SettingsPreview) { $start.Environment['MONITORSWITCH_PREVIEW_SETTINGS'] = '1' }
    [Diagnostics.Process]::Start($start)
}

function Invoke-PanelToggle {
    # A second launch signals the tray and exits, just like clicking the tray icon.
    $trigger = Start-App
    try {
        if (-not $trigger.WaitForExit(5000) -or $trigger.ExitCode -ne 0) { throw 'Panel toggle failed.' }
    }
    finally { $trigger.Dispose() }
}

function Wait-ForUi([Diagnostics.Process]$Tray) {
    $ui = Wait-Until { Get-AppProcesses | Where-Object Id -ne $Tray.Id | Select-Object -First 1 } 'The WinUI process did not launch.'
    # Keep a process handle so ExitCode remains available after the process exits.
    $null = $ui.SafeHandle
    return $ui
}

function Wait-ForWindow([Diagnostics.Process]$Ui, [string]$Title) {
    Wait-Until {
        $handle = [MonitorSwitch.Tests.Windows]::FindVisible($Ui.Id, $Title)
        if ($handle -ne [IntPtr]::Zero) { $handle }
    } "The '$Title' window did not become visible."
}

function Assert-Idle([Diagnostics.Process]$Tray, [string]$Phase) {
    if ($Tray.HasExited -or @(Get-AppProcesses).Count -ne 1) { throw "$Phase did not leave a single resident process." }
    $Tray.Refresh()
    $loaded = $Tray.Modules.ModuleName
    foreach ($module in @('Microsoft.UI.Xaml.dll', 'Microsoft.WindowsAppRuntime.dll', 'd3d11.dll')) {
        if ($module -in $loaded) { throw "$module was loaded in the resident tray." }
    }
    $sample = Wait-Until {
        $perf = Get-CimInstance Win32_PerfFormattedData_PerfProc_Process -Filter "IDProcess = $($Tray.Id)"
        if ($perf.WorkingSetPrivate) { $perf }
    } "Missing private working set sample for $Phase."
    Write-Host ('{0}: private working set {1:N2} MiB, total working set {2:N2} MiB, private commit {3:N2} MiB' -f
        $Phase, ($sample.WorkingSetPrivate / 1MB), ($sample.WorkingSet / 1MB), ($sample.PrivateBytes / 1MB))
    if ($sample.WorkingSetPrivate -ge 10MB) { throw "$Phase exceeded the 10 MiB private working set budget." }
}

function Assert-Retired([Diagnostics.Process]$Tray, [Diagnostics.Process]$Ui, [string]$Phase) {
    if (-not $Ui.WaitForExit(7000)) { throw "$Phase retained the WinUI process after the windows closed." }
    if ($Ui.ExitCode -ne 0) { throw "$Phase exited with unexpected code $($Ui.ExitCode)." }
    Assert-Idle $Tray $Phase
}

function Stop-TestTray([Diagnostics.Process]$Tray) {
    try {
        if (-not $Tray.HasExited) {
            if (-not [MonitorSwitch.Tests.Windows]::CloseTray($Tray.Id) -or -not $Tray.WaitForExit(4000)) {
                $Tray.Kill($true)
                $Tray.WaitForExit()
            }
        }
        # Keep the next phase isolated even if a regression left an orphaned UI.
        foreach ($orphan in @(Get-AppProcesses)) {
            if (-not $orphan.HasExited) { $orphan.Kill($true); $orphan.WaitForExit() }
            $orphan.Dispose()
        }
    }
    finally { $Tray.Dispose() }
}

$tray = Start-App
try {
    Start-Sleep -Seconds 2
    Assert-Idle $tray 'Cold start'
    foreach ($cycle in 1..3) {
        Invoke-PanelToggle
        $ui = Wait-ForUi $tray
        try {
            $window = Wait-ForWindow $ui 'MonitorSwitch'
            if ($cycle -eq 1) { Invoke-PanelToggle }
            elseif (-not [MonitorSwitch.Tests.Windows]::CloseWindow($window)) { throw 'Could not close the panel.' }
            Assert-Retired $tray $ui "Panel cycle $cycle"
        }
        finally { $ui.Dispose() }
    }
}
finally { Stop-TestTray $tray }

foreach ($withSettings in @($false, $true)) {
    $tray = Start-App -HudPreview '2' -SettingsPreview:$withSettings
    try {
        $ui = Wait-ForUi $tray
        try {
            $hud = Wait-ForWindow $ui '显示器音量 · MonitorSwitch'
            $phase = 'Timed volume HUD'
            if ($withSettings) {
                $settings = Wait-ForWindow $ui '设置 · MonitorSwitch'
                $null = Wait-Until { -not [MonitorSwitch.Tests.Windows]::IsWindowVisible($hud) } 'The volume HUD did not hide.'
                Start-Sleep -Milliseconds 2500
                if ($ui.HasExited -or -not [MonitorSwitch.Tests.Windows]::IsWindowVisible($settings)) {
                    throw 'Closing the HUD must leave visible settings running.'
                }
                if (-not [MonitorSwitch.Tests.Windows]::CloseWindow($settings)) { throw 'Could not close settings.' }
                $phase = 'Settings closed after volume HUD'
            }
            Assert-Retired $tray $ui $phase
        }
        finally { $ui.Dispose() }
    }
    finally { Stop-TestTray $tray }
}

$tray = Start-App -SettingsPreview
try {
    $ui = Wait-ForUi $tray
    try {
        $null = Wait-ForWindow $ui '设置 · MonitorSwitch'
        $tray.Kill()
        if (-not $ui.WaitForExit(5000) -or $ui.ExitCode -ne 0) {
            throw 'An unexpected tray exit left its renderer running or failed to stop it cleanly.'
        }
        Write-Host 'Renderer exited after unexpected tray exit.'
    }
    finally { $ui.Dispose() }
}
finally { Stop-TestTray $tray }
