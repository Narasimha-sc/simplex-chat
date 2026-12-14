param(
  [string]$MsiDir = '',
  [string]$MsiUrl = '',
  [string]$Work = 'C:\msitest'
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
Import-Module (Join-Path $PSScriptRoot 'wingui.psm1')
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class Input {
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint dx, uint dy, uint data, UIntPtr extra);
  public static void Click(int x, int y) { SetCursorPos(x, y); mouse_event(2, 0, 0, 0, UIntPtr.Zero); mouse_event(4, 0, 0, 0, UIntPtr.Zero); }
}
'@

$Evidence = Join-Path $Work 'evidence'
Initialize-Evidence $Evidence
function Write-Check([string]$Name, $Value) {
  Write-Host "CHECK $Name = $Value"
  Add-Content -Encoding utf8 (Join-Path $Evidence 'checks.txt') "$Name = $Value"
}
function Step([string]$Caption, [scriptblock]$Action, [int]$Wait = 4) {
  & $Action
  Start-Sleep -Seconds $Wait
  Save-Screenshot $Caption
}

# The peer: a CLI client with its own profile and an address, driven over its WebSocket API
$peerDir = Join-Path $Work 'peer'
New-Item -ItemType Directory -Force $peerDir | Out-Null
$cli = Join-Path $Work 'simplex-chat.exe'
Invoke-WebRequest 'https://github.com/simplex-chat/simplex-chat/releases/download/v7.1.5/simplex-chat-windows-x86-64' -OutFile $cli
$peer = Start-Process $cli -ArgumentList @('-d', "$peerDir\bob", '-p', '5225', '--user-display-name', 'bob') -PassThru -RedirectStandardOutput "$peerDir\out.txt" -RedirectStandardError "$peerDir\err.txt"
Start-Sleep -Seconds 15

$script:ws = New-Object System.Net.WebSockets.ClientWebSocket
$script:ws.Options.KeepAliveInterval = [TimeSpan]::FromSeconds(30)
$script:ws.ConnectAsync([Uri]'ws://127.0.0.1:5225', [Threading.CancellationToken]::None).Wait()
$script:events = New-Object System.Collections.ArrayList
$script:corr = 0
function Receive-Pending([int]$Ms = 500) {
  while ($true) {
    $buf = New-Object byte[] 1048576
    $seg = New-Object System.ArraySegment[byte] -ArgumentList @(, $buf)
    $text = ''
    $task = $script:ws.ReceiveAsync($seg, [Threading.CancellationToken]::None)
    if (-not $task.Wait($Ms)) { return }
    $text += [Text.Encoding]::UTF8.GetString($buf, 0, $task.Result.Count)
    while (-not $task.Result.EndOfMessage) {
      $task = $script:ws.ReceiveAsync($seg, [Threading.CancellationToken]::None)
      $task.Wait() | Out-Null
      $text += [Text.Encoding]::UTF8.GetString($buf, 0, $task.Result.Count)
    }
    [void]$script:events.Add($text)
    Add-Content -Encoding utf8 "$peerDir\events.jsonl" $text
  }
}
function Peer([string]$Cmd, [int]$TimeoutSec = 60) {
  $script:corr++
  $id = "c$($script:corr)"
  $msg = [Text.Encoding]::UTF8.GetBytes((@{ corrId = $id; cmd = $Cmd } | ConvertTo-Json -Compress))
  $seg = New-Object System.ArraySegment[byte] -ArgumentList @(, $msg)
  $script:ws.SendAsync($seg, [System.Net.WebSockets.WebSocketMessageType]::Text, $true, [Threading.CancellationToken]::None).Wait()
  $end = (Get-Date).AddSeconds($TimeoutSec)
  while ((Get-Date) -lt $end) {
    Receive-Pending 500
    $hit = $script:events | Where-Object { $_ -match "`"corrId`":`"$id`"" } | Select-Object -First 1
    if ($hit) { return $hit }
  }
  throw "peer: no response to $Cmd"
}
function Wait-PeerEvent([string]$Pattern, [int]$TimeoutSec = 120) {
  $end = (Get-Date).AddSeconds($TimeoutSec)
  while ((Get-Date) -lt $end) {
    Receive-Pending 500
    $hit = $script:events | Where-Object { $_ -match $Pattern } | Select-Object -First 1
    if ($hit) { return $hit }
  }
  return $null
}

$addr = Peer '/ad'
$link = [regex]::Match($addr, '"connFullLink":"([^"]+)"').Groups[1].Value
if (-not $link) { $link = [regex]::Match($addr, '(https://[^"]+/a#[^"]+|simplex:/contact#[^"]+)').Groups[1].Value }
Write-Check 'peer address' $link
Peer '/auto_accept on' | Out-Null

# The app under test
$msi = Join-Path $Work 'simplex.msi'
if ($MsiDir) { Copy-Item (Get-ChildItem $MsiDir -Recurse -Filter *.msi | Select-Object -First 1).FullName $msi } else { Invoke-WebRequest $MsiUrl -OutFile $msi }
$p = Start-Process msiexec.exe -ArgumentList @('/i', "`"$msi`"", '/qn') -Wait -PassThru
Write-Check 'install exit code' $p.ExitCode
$exe = Join-Path $env:ProgramFiles 'SimpleX\SimpleX.exe'
$app = Start-Process $exe -PassThru
Start-Sleep -Seconds 45
Save-Screenshot 'app started'

Step 'create your profile clicked' { [Input]::Click(846, 668) }
Step 'name typed' { [System.Windows.Forms.SendKeys]::SendWait('alice') } 2
Step 'enter pressed' { [System.Windows.Forms.SendKeys]::SendWait('{ENTER}') } 8
Step 'after 10 more seconds' { } 10

Write-Check 'app running' (-not $app.HasExited)
Receive-Pending 1000
Get-Process -Name SimpleX -ErrorAction SilentlyContinue | Stop-Process -Force
Stop-Process -Id $peer.Id -Force -ErrorAction SilentlyContinue
Copy-Item "$peerDir\events.jsonl", "$peerDir\out.txt", "$peerDir\err.txt" $Evidence -ErrorAction SilentlyContinue
