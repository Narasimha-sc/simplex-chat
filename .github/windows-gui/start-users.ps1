param(
  [string]$MsiUrl = 'https://github.com/simplex-chat/simplex-chat/releases/latest/download/simplex-desktop-windows-x86_64.msi',
  [string]$MsiDir = '',
  [switch]$CyrillicInstallDir,
  [switch]$Utf8Manifest,
  [switch]$DenyJnaTemp,
  [string]$Work = 'C:\msitest'
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
Import-Module (Join-Path $PSScriptRoot 'wingui.psm1')
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class Win {
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
}
'@

$Evidence = Join-Path $Work 'evidence'
$Logs = Join-Path $Evidence 'logs'
Initialize-Evidence $Evidence
New-Item -ItemType Directory -Force $Logs | Out-Null
# "C:\Программы\SimpleX", built from code points, so the script does not depend on the file encoding
$InstallDir = if ($CyrillicInstallDir) { 'C:\' + (-join ([char[]](0x041F, 0x0440, 0x043E, 0x0433, 0x0440, 0x0430, 0x043C, 0x043C, 0x044B))) + '\SimpleX' } else { Join-Path $env:ProgramFiles 'SimpleX' }
$Exe = Join-Path $InstallDir 'SimpleX.exe'

function Write-Check([string]$Name, $Value) {
  Write-Host "CHECK $Name = $Value"
  Add-Content -Encoding utf8 (Join-Path $Evidence 'checks.txt') "$Name = $Value"
}

function Get-TopWindows {
  $all = [System.Windows.Automation.AutomationElement]::RootElement.FindAll(
    [System.Windows.Automation.TreeScope]::Children, [System.Windows.Automation.Condition]::TrueCondition)
  @($all | ForEach-Object {
    $p = Get-Process -Id $_.Current.ProcessId -ErrorAction SilentlyContinue
    [pscustomobject]@{ Name = $_.Current.Name; Process = $(if ($p) { $p.ProcessName } else { '?' }); Handle = $_.Current.NativeWindowHandle; Element = $_ }
  })
}

function Get-Tree([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path)) { return '<absent>' }
  @(Get-ChildItem -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue |
    Select-Object -First 40 | ForEach-Object { $_.FullName.Substring($Path.Length) }) -join ', '
}

function Find-SimplexData {
  @(Get-ChildItem C:\Users -Directory -Force -ErrorAction SilentlyContinue | ForEach-Object {
    $d = Join-Path $_.FullName 'AppData\Roaming\SimpleX'
    if (Test-Path -LiteralPath $d) { "$d [$(@(Get-ChildItem -LiteralPath $d -Force).Count) entries]" }
  }) -join '; '
}

function New-TestUser([string]$Name, [bool]$Admin) {
  $plain = 'Aa1!' + [guid]::NewGuid().ToString('N')
  $password = ConvertTo-SecureString $plain -AsPlainText -Force
  New-LocalUser -Name $Name -Password $password -PasswordNeverExpires -AccountNeverExpires | Out-Null
  Add-LocalGroupMember -Group 'Users' -Member $Name
  if ($Admin) { Add-LocalGroupMember -Group 'Administrators' -Member $Name }
  $password
}

# Starts a process as the user with the user's own profile folders in its environment,
# as Explorer would; Start-Process -Credential would pass the runner account's APPDATA and TEMP.
function Start-AsUser([string]$Name, $Password, [string]$File, [string]$Arguments, [string]$UserHome) {
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = $File
  $psi.Arguments = $Arguments
  $psi.UserName = $Name
  $psi.Domain = $env:COMPUTERNAME
  $psi.Password = $Password
  $psi.LoadUserProfile = $true
  $psi.UseShellExecute = $false
  $psi.WorkingDirectory = $(if ($UserHome) { $UserHome } else { 'C:\' })
  if ($UserHome) {
    $psi.Environment['USERPROFILE'] = $UserHome
    $psi.Environment['HOMEPATH'] = $UserHome.Substring(2)
    $psi.Environment['USERNAME'] = $Name
    $psi.Environment['APPDATA'] = Join-Path $UserHome 'AppData\Roaming'
    $psi.Environment['LOCALAPPDATA'] = Join-Path $UserHome 'AppData\Local'
    $psi.Environment['TEMP'] = Join-Path $UserHome 'AppData\Local\Temp'
    $psi.Environment['TMP'] = Join-Path $UserHome 'AppData\Local\Temp'
  }
  [System.Diagnostics.Process]::Start($psi)
}

function Invoke-AsUser([string]$Name, $Password, [string]$UserHome, [string]$Command) {
  $p = Start-AsUser $Name $Password 'cmd.exe' "/c $Command" $UserHome
  $p.WaitForExit()
}

function Set-UserDarkMode([string]$Name, $Password, [string]$UserHome, [bool]$Dark) {
  $value = if ($Dark) { 0 } else { 1 }
  Invoke-AsUser $Name $Password $UserHome "reg add HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize /v AppsUseLightTheme /t REG_DWORD /d $value /f"
}

function Get-UserRegistry([string]$Name, $Password, [string]$UserHome, [string]$Key) {
  $file = Join-Path $UserHome 'AppData\Local\Temp\reg.txt'
  Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
  Invoke-AsUser $Name $Password $UserHome "reg export `"HKCU\$Key`" `"$file`" /y > nul 2>&1"
  $line = @(Get-Content -LiteralPath $file -Encoding Unicode -ErrorAction SilentlyContinue | Where-Object { $_ -like '@=*' })
  if (-not $line) { return 'not registered' }
  $value = $line[0].Substring(2).Trim('"').Replace('\\', '\').Replace('\"', '"')
  $exe = if ($value -match '^"([^"]+)"') { $Matches[1] } else { $value }
  "$value | program exists = $(Test-Path -LiteralPath $exe)"
}

# average luminance 0-255 of the window below its title bar
function Get-WindowBrightness([IntPtr]$Handle) {
  $el = [System.Windows.Automation.AutomationElement]::FromHandle($Handle)
  $r = $el.Current.BoundingRectangle
  $x = [int]$r.Left + 10; $y = [int]$r.Top + 50; $w = [int]$r.Width - 20; $h = [int]$r.Height - 60
  if ($w -le 0 -or $h -le 0) { return -1 }
  $bmp = New-Object System.Drawing.Bitmap $w, $h
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen($x, $y, 0, 0, $bmp.Size)
  $sum = 0.0; $n = 0
  for ($i = 0; $i -lt $w; $i += 8) { for ($j = 0; $j -lt $h; $j += 8) {
    $c = $bmp.GetPixel($i, $j); $sum += 0.299 * $c.R + 0.587 * $c.G + 0.114 * $c.B; $n++ } }
  $g.Dispose(); $bmp.Dispose()
  [math]::Round($sum / $n)
}

# java.lang.String.hashCode of the user name, as JNA names its folder jna-<hash>
function Get-JavaHash([string]$s) {
  [int64]$h = 0
  foreach ($ch in $s.ToCharArray()) { $h = (31 * $h + [int64][int]$ch) % [int64]4294967296 }
  if ($h -ge [int64]2147483648) { $h -= [int64]4294967296 }
  $h
}

function Test-StartAs([string]$Tag, [string]$Name, [bool]$Admin) {
  Write-Host "=== $Tag ($Name, admin: $Admin)"
  Write-Check "$Tag - user name" $Name
  Write-Check "$Tag - administrator" $Admin
  $password = New-TestUser $Name $Admin
  $init = Start-AsUser $Name $password 'cmd.exe' '/c exit 0' $null
  $init.WaitForExit()
  $userHome = (Get-CimInstance Win32_UserProfile | Where-Object { $_.SID -eq (Get-LocalUser $Name).SID.Value }).LocalPath
  Write-Check "$Tag - profile path" $userHome
  $temp = Join-Path $userHome 'AppData\Local\Temp'
  New-Item -ItemType Directory -Force $temp | Out-Null
  $envFile = Join-Path $temp 'env.txt'
  $envDump = Start-AsUser $Name $password 'cmd.exe' "/u /c set > `"$envFile`"" $userHome
  $envDump.WaitForExit()
  $envText = Get-Content -LiteralPath $envFile -Encoding Unicode -ErrorAction SilentlyContinue
  Write-Check "$Tag - environment of the user's processes" ((@($envText | Where-Object { $_ -match '^(USERNAME|USERPROFILE|APPDATA|LOCALAPPDATA|TEMP|TMP)=' })) -join '; ')

  Set-UserDarkMode $Name $password $userHome $true
  if ($DenyJnaTemp) {
    $jnaDir = Join-Path $temp ('jna-' + (Get-JavaHash $Name))
    New-Item -ItemType Directory -Force $jnaDir | Out-Null
    icacls $jnaDir /deny "${env:COMPUTERNAME}\${Name}:(OI)(CI)(W)" | Out-Null
    Write-Check "$Tag - JNA temp folder made unwritable" ((icacls $jnaDir | Select-Object -First 3) -join ' / ')
  }
  $out = Join-Path $temp 'simplex-out.txt'
  $app = Start-AsUser $Name $password 'cmd.exe' "/c `"`"$Exe`" > `"$out`" 2>&1`"" $userHome
  Start-Sleep -Seconds 90
  $windows = Get-TopWindows
  Write-Check "$Tag - top-level windows (title [process])" ((@($windows | ForEach-Object { "$($_.Name) [$($_.Process)]" })) -join ' | ')
  $simplexWindows = @($windows | Where-Object { $_.Process -eq 'SimpleX' })
  foreach ($w in $simplexWindows) {
    $h = [IntPtr]$w.Handle
    [Win]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero)
    [Win]::ShowWindow($h, 9) | Out-Null
    [Win]::SetForegroundWindow($h) | Out-Null
    [Win]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero)
    Start-Sleep -Seconds 2
    Save-Screenshot "$Tag - SimpleX window '$($w.Name)' in front"
  }
  if (-not $simplexWindows) { Save-Screenshot "$Tag - 90 s after starting SimpleX, no SimpleX window" }
  $main = $simplexWindows | Where-Object { $_.Name -eq 'SimpleX' } | Select-Object -First 1
  if ($main) {
    Write-Check "$Tag - window brightness with Windows dark mode" (Get-WindowBrightness ([IntPtr]$main.Handle))
    Set-UserDarkMode $Name $password $userHome $false
    Start-Sleep -Seconds 15
    Write-Check "$Tag - window brightness after switching Windows to light mode" (Get-WindowBrightness ([IntPtr]$main.Handle))
    Save-Screenshot "$Tag - after switching Windows to light mode"
    Set-UserDarkMode $Name $password $userHome $true
    Start-Sleep -Seconds 15
    Write-Check "$Tag - window brightness after switching Windows back to dark mode" (Get-WindowBrightness ([IntPtr]$main.Handle))
  }
  foreach ($scheme in 'simplex', 'simplexchat') {
    Write-Check "$Tag - registered $scheme`: link command" (Get-UserRegistry $Name $password $userHome "Software\Classes\$scheme\shell\open\command")
  }
  $procs = @(Get-CimInstance Win32_Process -Filter "Name='SimpleX.exe'")
  Write-Check "$Tag - SimpleX processes running after 90 s" $procs.Count
  foreach ($p in $procs) {
    $owner = Invoke-CimMethod -InputObject $p -MethodName GetOwner
    Write-Check "$Tag - SimpleX process $($p.ProcessId) owner" "$($owner.Domain)\$($owner.User)"
  }
  Write-Check "$Tag - AppData\Roaming\SimpleX of this user" (Get-Tree (Join-Path $userHome 'AppData\Roaming\SimpleX'))
  Write-Check "$Tag - SimpleX data folders of all users" (Find-SimplexData)
  Write-Check "$Tag - JNA folders in the user's Temp" ((@(Get-ChildItem -LiteralPath $temp -Directory -Force -Filter 'jna*' -ErrorAction SilentlyContinue | ForEach-Object { "$($_.Name): $(Get-Tree $_.FullName)" })) -join '; ')
  Write-Check "$Tag - SimpleX output" ((@(Get-Content -LiteralPath $out -ErrorAction SilentlyContinue | Select-Object -First 60)) -join ' / ')
  Copy-Item -LiteralPath $out (Join-Path $Logs "$Tag-simplex-out.txt") -ErrorAction SilentlyContinue
  Get-Process -Name SimpleX -ErrorAction SilentlyContinue | Stop-Process -Force
  Start-Sleep -Seconds 3
}

Write-Check 'EnableLUA' (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System').EnableLUA
Write-Check 'system ANSI code page' (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Nls\CodePage').ACP
Write-Check 'C:\Users ACL' ((@((Get-Acl C:\Users).Access | ForEach-Object { "$($_.IdentityReference): $($_.FileSystemRights)" })) -join '; ')

$msi = Join-Path $Work 'simplex.msi'
if ($MsiDir) {
  Copy-Item (Get-ChildItem $MsiDir -Recurse -Filter *.msi | Select-Object -First 1).FullName $msi
} else {
  Invoke-WebRequest $MsiUrl -OutFile $msi
}
Write-Check 'MSI sha256' (Get-FileHash $msi -Algorithm SHA256).Hash
$log = Join-Path $Logs 'install.log'
$msiArgs = @('/i', "`"$msi`"", '/qn', '/l*v', "`"$log`"")
if ($CyrillicInstallDir) { $msiArgs += "INSTALLDIR=`"$InstallDir\`"" }
$install = Start-Process msiexec.exe -ArgumentList $msiArgs -Wait -PassThru
Write-Check 'install folder' $InstallDir
Write-Check 'SimpleX.exe installed there' (Test-Path -LiteralPath $Exe)
Write-Check 'install exit code' $install.ExitCode
Write-Check 'SimpleX.exe version' (Get-Item -LiteralPath $Exe).VersionInfo.ProductVersion
$mtTool = Get-ChildItem 'C:\Program Files (x86)\Windows Kits\10\bin' -Recurse -Filter mt.exe | Where-Object { $_.FullName -match '\\x64\\' } | Select-Object -Last 1
$installedManifest = Join-Path $Work 'installed.manifest.xml'
& $mtTool.FullName -nologo "-inputresource:$Exe;#1" "-out:$installedManifest"
Write-Check 'installed launcher activeCodePage' ((Select-String -Path $installedManifest -Pattern 'activeCodePage[^>]*>([^<]*)' | ForEach-Object { $_.Matches[0].Groups[1].Value }) -join ', ')
if ($Utf8Manifest) {
  $mt = Get-ChildItem 'C:\Program Files (x86)\Windows Kits\10\bin' -Recurse -Filter mt.exe | Where-Object { $_.FullName -match '\\x64\\' } | Select-Object -Last 1
  Write-Check 'mt.exe' $mt.FullName
  $manifest = Join-Path $Work 'SimpleX.manifest.xml'
  & $mt.FullName -nologo "-inputresource:$Exe;#1" "-out:$manifest"
  Write-Check 'launcher manifest before' ((Get-Content $manifest) -join ' ')
  [xml]$doc = Get-Content $manifest
  $asmV3 = 'urn:schemas-microsoft-com:asm.v3'
  $app = $doc.assembly.GetElementsByTagName('application', $asmV3) | Select-Object -First 1
  if (-not $app) { $app = $doc.assembly.AppendChild($doc.CreateElement('application', $asmV3)) }
  $settings = $app.GetElementsByTagName('windowsSettings', $asmV3) | Select-Object -First 1
  if (-not $settings) { $settings = $app.AppendChild($doc.CreateElement('windowsSettings', $asmV3)) }
  $cp = $doc.CreateElement('activeCodePage', 'http://schemas.microsoft.com/SMI/2019/WindowsSettings')
  $cp.InnerText = 'UTF-8'
  $settings.AppendChild($cp) | Out-Null
  $doc.Save($manifest)
  & $mt.FullName -nologo -manifest $manifest "-outputresource:$Exe;#1"
  Write-Check 'mt.exe exit code' $LASTEXITCODE
  & $mt.FullName -nologo "-inputresource:$Exe;#1" "-out:$manifest.after"
  Write-Check 'launcher manifest after' ((Get-Content "$manifest.after") -join ' ')
}
Write-Check 'jnidispatch.dll in app\resources' (Test-Path -LiteralPath (Join-Path $InstallDir 'app\resources\jnidispatch.dll'))
Write-Check 'launcher JNA option' ((@(Get-Content -LiteralPath (Join-Path $InstallDir 'app\SimpleX.cfg') | Where-Object { $_ -match 'jna' })) -join ' | ')
Write-Check 'SimpleX data folders before the users' (Find-SimplexData)

# Cyrillic names built from code points, so the script does not depend on the file encoding
$cyrUser = -join ([char[]](0x0422, 0x0435, 0x0441, 0x0442))
$cyrAdmin = -join ([char[]](0x0410, 0x0434, 0x043C, 0x0438, 0x043D))
Test-StartAs 'ascii-user' 'simplexuser' $false
# letters that the runner's code page 1252 can represent, as Cyrillic in code page 1251
$latinUser = -join ([char[]](0x004A, 0x00E9, 0x0072, 0x00F4, 0x006D, 0x0065))
Test-StartAs 'code-page-user' $latinUser $false
Test-StartAs 'cyrillic-user' $cyrUser $false
Test-StartAs 'cyrillic-admin' $cyrAdmin $true
