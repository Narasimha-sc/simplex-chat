param(
  [string]$OldMsiUrl,
  [string]$MsiDir = '',
  [string]$MsiUrl = '',
  [string]$Work = 'C:\msitest'
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
Import-Module (Join-Path $PSScriptRoot 'wingui.psm1')
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes

$Evidence = Join-Path $Work 'evidence'
Initialize-Evidence $Evidence
function Write-Check([string]$Name, $Value) {
  Write-Host "CHECK $Name = $Value"
  Add-Content -Encoding utf8 (Join-Path $Evidence 'checks.txt') "$Name = $Value"
}

$exe = Join-Path $env:ProgramFiles 'SimpleX\SimpleX.exe'
$data = Join-Path $env:APPDATA 'SimpleX'

function Run-App([string]$Tag) {
  $out = Join-Path $Work "$Tag-out.txt"; $err = Join-Path $Work "$Tag-err.txt"
  $p = Start-Process $exe -PassThru -RedirectStandardOutput $out -RedirectStandardError $err
  Start-Sleep -Seconds 75
  Save-Screenshot "$Tag app after 75 s"
  Write-Check "$Tag - app running" (-not $p.HasExited)
  $root = [System.Windows.Automation.AutomationElement]::RootElement
  $cond = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ProcessIdProperty, $p.Id)
  $texts = @($root.FindAll([System.Windows.Automation.TreeScope]::Descendants, $cond) | ForEach-Object { $_.Current.Name } | Where-Object { $_ })
  Write-Check "$Tag - texts in the app windows" (($texts | Select-Object -First 40) -join ' | ')
  Write-Check "$Tag - database files" ((Get-ChildItem $data -Filter 'simplex_v1_*' -ErrorAction SilentlyContinue | ForEach-Object { "$($_.Name) ($($_.Length))" }) -join ', ')
  Write-Check "$Tag - app output" ((@(Get-Content $out, $err -ErrorAction SilentlyContinue) | Select-String -Pattern 'rror|xception|migrat|copyFile' | Select-Object -First 15 | ForEach-Object { $_.Line }) -join ' / ')
  if (-not $p.HasExited) { Stop-Process -Id $p.Id -Force; Start-Sleep -Seconds 5 }
}

try {
  $old = Join-Path $Work 'old.msi'
  Invoke-WebRequest $OldMsiUrl -OutFile $old
  $p = Start-Process msiexec.exe -ArgumentList @('/i', "`"$old`"", '/qn') -Wait -PassThru
  Write-Check 'old install exit code' $p.ExitCode
  Run-App 'old'

  $new = Join-Path $Work 'new.msi'
  if ($MsiDir) { Copy-Item (Get-ChildItem $MsiDir -Recurse -Filter *.msi | Select-Object -First 1).FullName $new } else { Invoke-WebRequest $MsiUrl -OutFile $new }
  $p = Start-Process msiexec.exe -ArgumentList @('/i', "`"$new`"", '/qn') -Wait -PassThru
  Write-Check 'new install exit code' $p.ExitCode
  Run-App 'new'
} finally {
  Get-Process SimpleX -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
}
