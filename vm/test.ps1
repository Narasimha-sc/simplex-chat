# Runs in the guest at the first logon of Administrator (PowerShell 4 or later).
# Reads config.json from the volume labelled SXDATA, writes results to SXDATA\results, then shuts down.
$ErrorActionPreference = 'Continue'
$data = (Get-WmiObject Win32_Volume | Where-Object { $_.Label -eq 'SXDATA' } | Select-Object -First 1).DriveLetter
$out = Join-Path $data 'results'
New-Item -ItemType Directory -Force $out | Out-Null
Start-Transcript (Join-Path $out 'transcript.txt') | Out-Null

Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms, System.Drawing
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class Win {
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
  [DllImport("kernel32.dll")] public static extern ulong GetEnabledXStateFeatures();
}
'@

$script:shot = 0
function Check([string]$name, $value) {
  Write-Host "CHECK $name = $value"
  Add-Content -Encoding UTF8 (Join-Path $out 'checks.txt') "$name = $value"
}
function Shot([string]$caption) {
  $script:shot++
  $file = '{0:D2}-{1}.png' -f $script:shot, (($caption -replace '[^A-Za-z0-9]+', '-').Trim('-').ToLower())
  try {
    $b = [System.Windows.Forms.SystemInformation]::VirtualScreen
    $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($b.Left, $b.Top, 0, 0, $bmp.Size)
    $bmp.Save((Join-Path $out $file), [System.Drawing.Imaging.ImageFormat]::Png)
    $g.Dispose(); $bmp.Dispose()
    Add-Content -Encoding UTF8 (Join-Path $out 'captions.tsv') "$file`t$caption"
  } catch { Check "screenshot $file" "failed: $($_.Exception.Message)" }
}
function TopWindows {
  $all = [System.Windows.Automation.AutomationElement]::RootElement.FindAll(
    [System.Windows.Automation.TreeScope]::Children, [System.Windows.Automation.Condition]::TrueCondition)
  @($all | ForEach-Object {
    $p = Get-Process -Id $_.Current.ProcessId -ErrorAction SilentlyContinue
    New-Object PSObject -Property @{ Name = $_.Current.Name; Process = $(if ($p) { $p.ProcessName } else { '?' }); Handle = $_.Current.NativeWindowHandle }
  })
}
function Tree([string]$path) {
  if (-not (Test-Path -LiteralPath $path)) { return '<absent>' }
  @(Get-ChildItem -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue | Select-Object -First 30 |
    ForEach-Object { $_.FullName.Substring($path.Length) }) -join ', '
}
function StartAs([string]$name, $password, [string]$file, [string]$arguments, [string]$userDir) {
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = $file
  $psi.Arguments = $arguments
  $psi.UserName = $name
  $psi.Domain = $env:COMPUTERNAME
  $psi.Password = $password
  $psi.LoadUserProfile = $true
  $psi.UseShellExecute = $false
  $psi.WorkingDirectory = $(if ($userDir) { $userDir } else { 'C:\' })
  if ($userDir) {
    $psi.EnvironmentVariables['USERPROFILE'] = $userDir
    $psi.EnvironmentVariables['USERNAME'] = $name
    $psi.EnvironmentVariables['APPDATA'] = Join-Path $userDir 'AppData\Roaming'
    $psi.EnvironmentVariables['LOCALAPPDATA'] = Join-Path $userDir 'AppData\Local'
    $psi.EnvironmentVariables['TEMP'] = Join-Path $userDir 'AppData\Local\Temp'
    $psi.EnvironmentVariables['TMP'] = Join-Path $userDir 'AppData\Local\Temp'
  }
  [System.Diagnostics.Process]::Start($psi)
}

function RunAs([string]$name, $password, [string]$userDir, [string]$command) {
  $p = StartAs $name $password 'cmd.exe' "/c $command" $userDir
  $p.WaitForExit()
}
function SetDark([string]$name, $password, [string]$userDir, [bool]$dark) {
  $v = if ($dark) { 0 } else { 1 }
  RunAs $name $password $userDir "reg add HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize /v AppsUseLightTheme /t REG_DWORD /d $v /f"
}
function UserRegistry([string]$name, $password, [string]$userDir, [string]$key) {
  $file = Join-Path $userDir 'AppData\Local\Temp\reg.txt'
  RunAs $name $password $userDir "reg query `"HKCU\$key`" > `"$file`" 2>&1"
  ((@(Get-Content -LiteralPath $file -ErrorAction SilentlyContinue | Where-Object { $_.Trim() })) -join ' / ')
}
function Brightness([IntPtr]$handle) {
  $r = [System.Windows.Automation.AutomationElement]::FromHandle($handle).Current.BoundingRectangle
  $x = [int]$r.Left + 10; $y = [int]$r.Top + 50; $w = [int]$r.Width - 20; $h = [int]$r.Height - 60
  if ($w -le 0 -or $h -le 0) { return -1 }
  $bmp = New-Object System.Drawing.Bitmap $w, $h
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen($x, $y, 0, 0, $bmp.Size)
  $sum = 0.0; $n = 0
  for ($i = 0; $i -lt $w; $i += 8) { for ($j = 0; $j -lt $h; $j += 8) { $c = $bmp.GetPixel($i, $j); $sum += 0.299 * $c.R + 0.587 * $c.G + 0.114 * $c.B; $n++ } }
  $g.Dispose(); $bmp.Dispose()
  [math]::Round($sum / $n)
}

# A crash ends the process at once and is logged as Application Error, without a dialog
New-Item -Force 'HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting' | Out-Null
Set-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting' -Name DontShowUI -Value 1 -Type DWord

$cfg = Get-Content -Encoding UTF8 -Raw (Join-Path $data 'config.json') | ConvertFrom-Json
$os = Get-WmiObject Win32_OperatingSystem
Check 'target' $cfg.target
Check 'Windows' "$($os.Caption) $($os.Version)"
Check 'system ANSI code page' (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Nls\CodePage').ACP
Check 'CPU' (Get-WmiObject Win32_Processor | Select-Object -First 1).Name
$xstate = [Win]::GetEnabledXStateFeatures()
Check 'XState features enabled by Windows (hex)' ('{0:X}' -f $xstate)
Check 'AVX-512 state enabled by Windows (XState bits 5-7)' (($xstate -band 0xE0) -eq 0xE0)
Shot 'desktop at start'

$users = @()
foreach ($u in $cfg.users) {
  # 14 characters: net user asks for confirmation of longer passwords
  $plain = 'Aa1!' + [guid]::NewGuid().ToString('N').Substring(0, 10)
  net user $u.name $plain /add | Out-Null
  if ($u.admin) { net localgroup Administrators $u.name /add | Out-Null }
  $pw = ConvertTo-SecureString $plain -AsPlainText -Force
  $init = StartAs $u.name $pw 'cmd.exe' '/c exit 0' $null
  $init.WaitForExit()
  $sid = (New-Object System.Security.Principal.NTAccount($u.name)).Translate([System.Security.Principal.SecurityIdentifier]).Value
  $userDir = (Get-WmiObject Win32_UserProfile | Where-Object { $_.SID -eq $sid }).LocalPath
  Check "user $($u.tag)" "$($u.name), administrator: $($u.admin), profile: $userDir"
  $users += New-Object PSObject -Property @{ Tag = $u.tag; Name = $u.name; Password = $pw; Home = $userDir }
}

foreach ($case in $cfg.cases) {
  $tag = $case.tag
  Write-Host "=== CASE $tag"
  $installDir = if ($case.installDir) { $case.installDir } else { Join-Path $env:ProgramFiles 'SimpleX' }
  $msi = Join-Path $data "msi\$($case.msi)"
  $log = Join-Path $out "$tag-install.log"
  $msiArgs = @('/i', "`"$msi`"", '/qn', '/l*v', "`"$log`"")
  if ($case.installDir) { $msiArgs += "INSTALLDIR=`"$installDir\`"" }
  $p = Start-Process msiexec.exe -ArgumentList $msiArgs -Wait -PassThru
  Check "$tag - MSI" $case.msi
  Check "$tag - install folder" $installDir
  Check "$tag - install exit code" $p.ExitCode
  $exe = Join-Path $installDir 'SimpleX.exe'
  Check "$tag - SimpleX.exe installed" (Test-Path -LiteralPath $exe)
  foreach ($u in $users) {
    $t = "$tag / $($u.Tag)"
    $temp = Join-Path $u.Home 'AppData\Local\Temp'
    New-Item -ItemType Directory -Force $temp | Out-Null
    $appOut = Join-Path $temp 'simplex-out.txt'
    if ($cfg.theme) { SetDark $u.Name $u.Password $u.Home $true }
    $since = Get-Date
    StartAs $u.Name $u.Password 'cmd.exe' "/c `"`"$exe`" > `"$appOut`" 2>&1`"" $u.Home | Out-Null
    Start-Sleep -Seconds 120
    $windows = TopWindows
    Check "$t - top-level windows (title [process])" ((@($windows | ForEach-Object { "$($_.Name) [$($_.Process)]" })) -join ' | ')
    $sx = @($windows | Where-Object { $_.Process -eq 'SimpleX' })
    foreach ($w in $sx) {
      $h = [IntPtr]$w.Handle
      [Win]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero)
      [Win]::ShowWindow($h, 9) | Out-Null
      [Win]::SetForegroundWindow($h) | Out-Null
      [Win]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero)
      Start-Sleep -Seconds 2
      Shot "$tag $($u.Tag) SimpleX window $($w.Name)"
    }
    if (-not $sx) { Shot "$tag $($u.Tag) no SimpleX window" }
    $main = $sx | Where-Object { $_.Name -eq 'SimpleX' } | Select-Object -First 1
    if ($cfg.theme -and $main) {
      Check "$t - window brightness with Windows dark mode" (Brightness ([IntPtr]$main.Handle))
      SetDark $u.Name $u.Password $u.Home $false
      Start-Sleep -Seconds 15
      Check "$t - window brightness after switching Windows to light mode" (Brightness ([IntPtr]$main.Handle))
      Shot "$tag $($u.Tag) after switching Windows to light mode"
      SetDark $u.Name $u.Password $u.Home $true
      Start-Sleep -Seconds 15
      Check "$t - window brightness after switching Windows back to dark mode" (Brightness ([IntPtr]$main.Handle))
      Shot "$tag $($u.Tag) after switching Windows back to dark mode"
    }
    if ($cfg.theme) {
      foreach ($scheme in 'simplex', 'simplexchat') {
        Check "$t - registered $scheme`: link command" (UserRegistry $u.Name $u.Password $u.Home "Software\Classes\$scheme\shell\open\command")
      }
    }
    Check "$t - SimpleX processes running after 120 s" @(Get-Process -Name SimpleX -ErrorAction SilentlyContinue).Count
    $crashes = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = 'Application Error'; StartTime = $since } -ErrorAction SilentlyContinue |
      ForEach-Object { ($_.Message -split "`n" | Select-Object -First 8) -join ' / ' })
    Check "$t - Application Error events" $(if ($crashes) { $crashes -join ' || ' } else { 'none' })
    Check "$t - AppData\Roaming\SimpleX" (Tree (Join-Path $u.Home 'AppData\Roaming\SimpleX'))
    Check "$t - JNA folders in Temp" ((@(Get-ChildItem -LiteralPath $temp -Directory -Force -Filter 'jna*' -ErrorAction SilentlyContinue | ForEach-Object { "$($_.Name): $(Tree $_.FullName)" })) -join '; ')
    Check "$t - SimpleX output" ((@(Get-Content -LiteralPath $appOut -ErrorAction SilentlyContinue | Select-Object -First 40)) -join ' / ')
    Get-Process -Name SimpleX -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep -Seconds 3
    Remove-Item -LiteralPath (Join-Path $u.Home 'AppData\Roaming\SimpleX') -Recurse -Force -ErrorAction SilentlyContinue
    Get-ChildItem -LiteralPath $temp -Directory -Force -Filter 'jna*' -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
  }
  $p = Start-Process msiexec.exe -ArgumentList @('/x', "`"$msi`"", '/qn') -Wait -PassThru
  Check "$tag - uninstall exit code" $p.ExitCode
}

Check 'done' (Get-Date -Format o)
Stop-Transcript | Out-Null
shutdown.exe /s /t 5 /f
