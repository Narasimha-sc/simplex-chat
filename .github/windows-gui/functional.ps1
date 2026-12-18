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
  public static void Click(int x, int y) {
    SetCursorPos(x - 5, y - 5); System.Threading.Thread.Sleep(150);
    SetCursorPos(x, y); System.Threading.Thread.Sleep(250);
    mouse_event(2, 0, 0, 0, UIntPtr.Zero); System.Threading.Thread.Sleep(120);
    mouse_event(4, 0, 0, 0, UIntPtr.Zero);
  }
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

$script:ws = New-Object System.Net.WebSockets.ClientWebSocket
$script:ws.Options.KeepAliveInterval = [TimeSpan]::FromSeconds(30)
$script:events = New-Object System.Collections.ArrayList
$script:corr = 0
$script:buf = New-Object byte[] 4194304
$script:seg = New-Object System.ArraySegment[byte] -ArgumentList @(, $script:buf)
$script:pending = $null
$script:partial = New-Object System.IO.MemoryStream
function Receive-Pending([int]$Ms = 500) {
  while ($true) {
    if (-not $script:pending) { $script:pending = $script:ws.ReceiveAsync($script:seg, [Threading.CancellationToken]::None) }
    if (-not $script:pending.Wait($Ms)) { return }
    $r = $script:pending.Result
    $script:pending = $null
    $script:partial.Write($script:buf, 0, $r.Count)
    if ($r.EndOfMessage) {
      $text = [Text.Encoding]::UTF8.GetString($script:partial.ToArray())
      $script:partial.SetLength(0)
      [void]$script:events.Add($text)
      Add-Content -Encoding utf8 "$peerDir\events.jsonl" $text
    }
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

try {
  $msi = Join-Path $Work 'simplex.msi'
  if ($MsiDir) { Copy-Item (Get-ChildItem $MsiDir -Recurse -Filter *.msi | Select-Object -First 1).FullName $msi } else { Invoke-WebRequest $MsiUrl -OutFile $msi }
  $p = Start-Process msiexec.exe -ArgumentList @('/i', "`"$msi`"", '/qn') -Wait -PassThru
  Write-Check 'install exit code' $p.ExitCode
  $exe = Join-Path $env:ProgramFiles 'SimpleX\SimpleX.exe'

  $peerDir = Join-Path $Work 'peer'
  New-Item -ItemType Directory -Force $peerDir | Out-Null
  $cli = Join-Path $peerDir 'simplex-chat.exe'
  Invoke-WebRequest 'https://github.com/simplex-chat/simplex-chat/releases/download/v7.1.5/simplex-chat-windows-x86-64' -OutFile $cli
  Copy-Item (Join-Path $env:ProgramFiles 'SimpleX\app\resources\libcrypto-3-x64.dll') $peerDir
  $script:peer = Start-Process $cli -WorkingDirectory $peerDir -ArgumentList @('-d', "$peerDir\bob", '-p', '5225', '--user-display-name', 'bob') -PassThru -RedirectStandardOutput "$peerDir\out.txt" -RedirectStandardError "$peerDir\err.txt"
  $deadline = (Get-Date).AddSeconds(90)
  while ((Get-Date) -lt $deadline -and -not (Get-NetTCPConnection -LocalPort 5225 -State Listen -ErrorAction SilentlyContinue)) { Start-Sleep -Seconds 2 }
  Write-Check 'peer listening on 5225' ([bool](Get-NetTCPConnection -LocalPort 5225 -State Listen -ErrorAction SilentlyContinue))
  Write-Check 'peer process running' (-not $script:peer.HasExited)
  $script:ws.ConnectAsync([Uri]'ws://127.0.0.1:5225', [Threading.CancellationToken]::None).Wait()

  $addr = Peer '/ad' 120
  $link = [regex]::Match($addr, '"connFullLink":"([^"]+)"').Groups[1].Value
  Write-Check 'peer address' $link
  Peer '/auto_accept on' | Out-Null

  $app = Start-Process $exe -PassThru
  Start-Sleep -Seconds 45
  Save-Screenshot 'app started'
  Step 'create your profile clicked' { [Input]::Click(846, 668) }
  Step 'name typed' { [System.Windows.Forms.SendKeys]::SendWait('alice') } 2
  Step 'create profile clicked' { [Input]::Click(718, 668) } 8
  Step 'passphrase typed' { [Input]::Click(700, 329); Start-Sleep 1; [System.Windows.Forms.SendKeys]::SendWait('Test-passphrase-2026'); [Input]::Click(700, 385); Start-Sleep 1; [System.Windows.Forms.SendKeys]::SendWait('Test-passphrase-2026') } 2
  Step 'set database passphrase clicked' { [Input]::Click(718, 668) } 4
  Step 'encrypt clicked' { [Input]::Click(754, 472) } 30
  Step 'database encrypted OK clicked' { [Input]::Click(522, 428) } 5
  $settings = Join-Path $env:APPDATA 'SimpleX\settings.properties'
  for ($i = 1; $i -le 6; $i++) {
    $stage = (Select-String -Path $settings -Pattern '^OnboardingStage=(.*)$' -ErrorAction SilentlyContinue | ForEach-Object { $_.Matches[0].Groups[1].Value })
    Write-Check "onboarding stage before click $i" $stage
    if ($stage -eq 'OnboardingComplete') { break }
    Step "main button clicked ($i)" { [Input]::Click(718, 668) } 8
  }
  Write-Check 'onboarding stage' (Select-String -Path $settings -Pattern '^OnboardingStage=(.*)$' | ForEach-Object { $_.Matches[0].Groups[1].Value })
  Step 'peer address opened as a link' { Start-Process $exe -ArgumentList "`"$link`"" } 10
  Step 'use current profile clicked' { [Input]::Click(522, 422) } 5
  $connected = Wait-PeerEvent '"type":"contactConnected"' 120
  Write-Check 'peer: contact connected' ([bool]$connected)
  Save-Screenshot 'after the connection'

  $sent = Peer '@alice hello from bob'
  Write-Check 'peer: text message sent' ($sent -match '"type":"newChatItems"')
  $png = Join-Path $peerDir 'picture.png'
  $bmp = New-Object System.Drawing.Bitmap 320, 200
  $g = [System.Drawing.Graphics]::FromImage($bmp); $g.Clear([System.Drawing.Color]::DarkOrange); $g.Dispose()
  $bmp.Save($png, [System.Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
  $fileSent = Peer "/img @alice $png" 60
  Write-Check 'peer: picture sent' ($fileSent -match '"type":"newChatItems"')
  $uploaded = Wait-PeerEvent '"type":"sndFileCompleteXFTP"' 120
  Write-Check 'peer: picture upload complete' ([bool]$uploaded)
  Start-Sleep -Seconds 20
  Save-Screenshot 'app after the peer sent a message and a picture'
  Step 'chat with bob opened' { [Input]::Click(114, 379); Start-Sleep 2; [Input]::Click(114, 379) } 8
  Step 'reply typed' { [Input]::Click(700, 690); Start-Sleep 1; [System.Windows.Forms.SendKeys]::SendWait('hello from alice') } 2
  Step 'enter pressed' { [System.Windows.Forms.SendKeys]::SendWait('{ENTER}') } 5
  $reply = Wait-PeerEvent '"text":"hello from alice"' 90
  Write-Check 'peer: reply from the app received' ([bool]$reply)
  Save-Screenshot 'chat after the reply'
  $files = Join-Path $env:APPDATA 'SimpleX\simplex_v1_files'
  Write-Check 'app: received files' ((@(Get-ChildItem $files -File -ErrorAction SilentlyContinue | ForEach-Object { "$($_.Name) ($($_.Length) bytes)" })) -join ', ')
  Write-Check 'app running' (-not $app.HasExited)
  Receive-Pending 1000
  Step 'export: top bar chosen' { [Input]::Click(275, 583) } 4
  Step 'export: user picture clicked' { [Input]::Click(36, 56) } 4
} finally {
  Get-Process -Name SimpleX -ErrorAction SilentlyContinue | Stop-Process -Force
  if ($script:peer) { Stop-Process -Id $script:peer.Id -Force -ErrorAction SilentlyContinue }
  Copy-Item "$Work\peer\events.jsonl", "$Work\peer\out.txt", "$Work\peer\err.txt" $Evidence -ErrorAction SilentlyContinue
}
