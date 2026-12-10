param(
  [string]$MsiUrl = 'https://github.com/simplex-chat/simplex-chat/releases/latest/download/simplex-desktop-windows-x86_64.msi',
  [string]$Work = 'C:\msitest'
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
Import-Module (Join-Path $PSScriptRoot 'wingui.psm1')

$Evidence = Join-Path $Work 'evidence'
$Logs = Join-Path $Evidence 'logs'
Initialize-Evidence $Evidence
New-Item -ItemType Directory -Force $Logs | Out-Null
$Exe = Join-Path $env:ProgramFiles 'SimpleX\SimpleX.exe'

function Write-Check([string]$Name, $Value) {
  Write-Host "CHECK $Name = $Value"
  Add-Content -Encoding utf8 (Join-Path $Evidence 'checks.txt') "$Name = $Value"
}

function Get-WindowTitles {
  $all = [System.Windows.Automation.AutomationElement]::RootElement.FindAll(
    [System.Windows.Automation.TreeScope]::Children, [System.Windows.Automation.Condition]::TrueCondition)
  @($all | ForEach-Object { $_.Current.Name } | Where-Object { $_ }) -join ' | '
}

function Get-Tree([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path)) { return '<absent>' }
  @(Get-ChildItem -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue |
    Select-Object -First 40 | ForEach-Object { $_.FullName.Substring($Path.Length) }) -join ', '
}

function New-TestUser([string]$Name, [bool]$Admin) {
  $password = ConvertTo-SecureString ('Aa1!' + [guid]::NewGuid().ToString('N')) -AsPlainText -Force
  New-LocalUser -Name $Name -Password $password -PasswordNeverExpires -AccountNeverExpires | Out-Null
  Add-LocalGroupMember -Group 'Users' -Member $Name
  if ($Admin) { Add-LocalGroupMember -Group 'Administrators' -Member $Name }
  New-Object System.Management.Automation.PSCredential (".\$Name", $password)
}

function Test-StartAs([string]$Tag, [string]$Name, [bool]$Admin) {
  Write-Host "=== $Tag ($Name, admin: $Admin)"
  $usersBefore = @(Get-ChildItem C:\Users -Directory -Force | ForEach-Object { $_.Name })
  $cred = New-TestUser $Name $Admin
  $app = Start-Process $Exe -Credential $cred -LoadUserProfile -WorkingDirectory (Split-Path $Exe) -PassThru
  Start-Sleep -Seconds 60
  Save-Screenshot "$Tag - 60 s after starting SimpleX"
  Write-Check "$Tag - user name" $Name
  Write-Check "$Tag - administrator" $Admin
  Write-Check "$Tag - SimpleX process running after 60 s" (-not $app.HasExited)
  if ($app.HasExited) { Write-Check "$Tag - exit code" $app.ExitCode }
  Write-Check "$Tag - top-level windows" (Get-WindowTitles)
  $usersAfter = @(Get-ChildItem C:\Users -Directory -Force | ForEach-Object { $_.Name })
  Write-Check "$Tag - new folders in C:\Users" ((@($usersAfter | Where-Object { $_ -notin $usersBefore })) -join ', ')
  $profile = (Get-CimInstance Win32_UserProfile | Where-Object { $_.SID -eq (Get-LocalUser $Name).SID.Value }).LocalPath
  Write-Check "$Tag - profile path" $profile
  if ($profile) {
    Write-Check "$Tag - AppData\Roaming\SimpleX" (Get-Tree (Join-Path $profile 'AppData\Roaming\SimpleX'))
    Write-Check "$Tag - JNA folders in AppData\Local\Temp" ((@(Get-ChildItem -LiteralPath (Join-Path $profile 'AppData\Local\Temp') -Directory -Force -Filter 'jna*' -ErrorAction SilentlyContinue | ForEach-Object { "$($_.Name): $(Get-Tree $_.FullName)" })) -join '; ')
  }
  Get-Process -Name SimpleX -ErrorAction SilentlyContinue | Stop-Process -Force
  Get-Process | Where-Object { $_.MainWindowTitle -match 'SimpleX|Error' } | Stop-Process -Force -ErrorAction SilentlyContinue
  Start-Sleep -Seconds 3
}

Write-Check 'EnableLUA' (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System').EnableLUA
Write-Check 'system ANSI code page' (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Nls\CodePage').ACP
Write-Check 'C:\Users ACL' ((@((Get-Acl C:\Users).Access | ForEach-Object { "$($_.IdentityReference): $($_.FileSystemRights)" })) -join '; ')

$msi = Join-Path $Work 'simplex.msi'
Invoke-WebRequest $MsiUrl -OutFile $msi
Write-Check 'MSI sha256' (Get-FileHash $msi -Algorithm SHA256).Hash
$log = Join-Path $Logs 'install.log'
$install = Start-Process msiexec.exe -ArgumentList @('/i', "`"$msi`"", '/qn', '/l*v', "`"$log`"") -Wait -PassThru
Write-Check 'install exit code' $install.ExitCode
Write-Check 'SimpleX.exe version' (Get-Item $Exe).VersionInfo.ProductVersion

# Cyrillic names built from code points, so the script does not depend on the file encoding
$cyrUser = -join ([char[]](0x0422, 0x0435, 0x0441, 0x0442))
$cyrAdmin = -join ([char[]](0x0410, 0x0434, 0x043C, 0x0438, 0x043D))
Test-StartAs 'ascii-user' 'simplexuser' $false
Test-StartAs 'cyrillic-user' $cyrUser $false
Test-StartAs 'cyrillic-admin' $cyrAdmin $true
