param(
  [string]$Msi,
  [string]$Cli,
  [string]$Tone,
  [string]$Out,
  [switch]$Shutdown
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
New-Item -ItemType Directory -Force $Out | Out-Null
Start-Transcript (Join-Path $Out 'transcript.txt') | Out-Null

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class Input {
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint dx, uint dy, uint data, UIntPtr extra);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
  public static void Move(int x, int y) {
    SetCursorPos(x - 5, y - 5); System.Threading.Thread.Sleep(150);
    SetCursorPos(x, y); System.Threading.Thread.Sleep(250);
  }
  public static void Down(int x, int y) { Move(x, y); mouse_event(2, 0, 0, 0, UIntPtr.Zero); }
  public static void Up() { mouse_event(4, 0, 0, 0, UIntPtr.Zero); }
  public static void Click(int x, int y) { Down(x, y); System.Threading.Thread.Sleep(120); Up(); }
}
'@

$script:shot = 0
Set-Content -Encoding UTF8 (Join-Path $Out 'captions.tsv') "file`tcaption"
function Check([string]$Name, $Value) {
  Write-Host "CHECK $Name = $Value"
  Add-Content -Encoding UTF8 (Join-Path $Out 'checks.txt') "$Name = $Value"
}
function Shot([string]$Caption) {
  $script:shot++
  $file = '{0:D2}-{1}.png' -f $script:shot, (($Caption -replace '[^A-Za-z0-9]+', '-').Trim('-').ToLower())
  try {
    $b = [System.Windows.Forms.SystemInformation]::VirtualScreen
    $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($b.Left, $b.Top, 0, 0, $bmp.Size)
    $bmp.Save((Join-Path $Out $file), [System.Drawing.Imaging.ImageFormat]::Png)
    $g.Dispose(); $bmp.Dispose()
    Add-Content -Encoding UTF8 (Join-Path $Out 'captions.tsv') "$file`t$Caption"
    Write-Host "SHOT $file : $Caption"
  } catch { Write-Host "SHOT FAILED $file : $($_.Exception.Message)" }
}
function Step([string]$Caption, [scriptblock]$Action, [int]$Wait = 4) {
  & $Action
  Start-Sleep -Seconds $Wait
  Shot $Caption
}
function Now { (Get-Date).ToUniversalTime().ToString('HH:mm:ss') + ' UTC' }
function Find-Blue([int]$X0, [int]$Y0, [int]$X1, [int]$Y1) {
  $w = $X1 - $X0; $h = $Y1 - $Y0
  $bmp = New-Object System.Drawing.Bitmap $w, $h
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen($X0, $Y0, 0, 0, $bmp.Size)
  $sx = 0; $sy = 0; $n = 0
  for ($i = 0; $i -lt $w; $i += 2) {
    for ($j = 0; $j -lt $h; $j += 2) {
      $c = $bmp.GetPixel($i, $j)
      if ($c.B -gt 200 -and $c.R -lt 80 -and $c.G -gt 90 -and $c.G -lt 190) { $sx += $i; $sy += $j; $n++ }
    }
  }
  $g.Dispose(); $bmp.Dispose()
  if ($n -lt 20) { return $null }
  New-Object PSObject -Property @{ X = $X0 + [int]($sx / $n); Y = $Y0 + [int]($sy / $n); Count = $n }
}
function Wait-Blue([int]$X0, [int]$Y0, [int]$X1, [int]$Y1, [int]$TimeoutSec = 60) {
  $end = (Get-Date).AddSeconds($TimeoutSec)
  while ((Get-Date) -lt $end) {
    $p = Find-Blue $X0 $Y0 $X1 $Y1
    if ($p) { return $p }
    Start-Sleep -Seconds 2
  }
  return $null
}
function Listing([string]$Path) {
  (@(Get-ChildItem -LiteralPath $Path -File -Force -ErrorAction SilentlyContinue | ForEach-Object { "$($_.Name) ($($_.Length) bytes)" })) -join ', '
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
      Add-Content -Encoding UTF8 (Join-Path $Out 'peer-events.jsonl') $text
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

$work = 'C:\voicetest'
$peerDir = Join-Path $work 'peer'
$appOut = Join-Path $work 'app-out.txt'
$appData = Join-Path $env:APPDATA 'SimpleX'
try {
  New-Item -ItemType Directory -Force $peerDir | Out-Null
  $os = Get-WmiObject Win32_OperatingSystem
  Check 'Windows' "$($os.Caption) $($os.Version)"
  Check 'PowerShell' $PSVersionTable.PSVersion
  Check 'integrity level of the test' ((@(whoami /groups | Select-String 'Mandatory Label')) -join ' ').Trim()
  Check 'sound devices' ((@(Get-WmiObject Win32_SoundDevice | ForEach-Object { "$($_.Name) [$($_.Status)]" })) -join ' | ')
  Check 'audio endpoints' ((@(Get-PnpDevice -Class AudioEndpoint -PresentOnly -ErrorAction SilentlyContinue | ForEach-Object { "$($_.FriendlyName) [$($_.Status)]" })) -join ' | ')
  Check 'Windows Audio service' (Get-Service Audiosrv -ErrorAction SilentlyContinue).Status
  foreach ($key in 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone',
                   'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone',
                   'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone\NonPackaged') {
    Check "microphone access: $key" (Get-ItemProperty $key -ErrorAction SilentlyContinue).Value
  }
  netsh advfirewall set allprofiles settings inboundusernotification disable | Out-Null
  try { Stop-Service wuauserv -Force; Set-Service wuauserv -StartupType Disabled } catch { Write-Host "wuauserv: $($_.Exception.Message)" }
  [Input]::Click(300, 300)
  [System.Windows.Forms.SendKeys]::SendWait('{ESC}')
  Shot 'desktop at start'

  $net = $false
  for ($i = 0; $i -lt 36 -and -not $net; $i++) {
    try { $c = New-Object Net.Sockets.TcpClient; $c.Connect('smp6.simplex.im', 5223); $net = $c.Connected; $c.Close() } catch { Start-Sleep -Seconds 5 }
  }
  Check 'network: smp6.simplex.im:5223 reachable' $net

  $p = Start-Process msiexec.exe -ArgumentList @('/i', "`"$Msi`"", '/qn', '/l*v', "`"$(Join-Path $Out 'install.log')`"") -Wait -PassThru
  Check 'install exit code' $p.ExitCode
  $exe = Join-Path $env:ProgramFiles 'SimpleX\SimpleX.exe'
  Check 'installed SimpleX.exe version' (Get-Item $exe).VersionInfo.ProductVersion

  $peerExe = Join-Path $peerDir 'simplex-chat.exe'
  Copy-Item $Cli $peerExe
  Copy-Item (Join-Path $env:ProgramFiles 'SimpleX\app\resources\libcrypto-3-x64.dll') $peerDir
  $script:peer = Start-Process $peerExe -WorkingDirectory $peerDir -ArgumentList @('-d', "$peerDir\bob", '-p', '5225', '--user-display-name', 'bob') -PassThru -RedirectStandardOutput "$peerDir\out.txt" -RedirectStandardError "$peerDir\err.txt"
  $deadline = (Get-Date).AddSeconds(120)
  while ((Get-Date) -lt $deadline -and -not (Get-NetTCPConnection -LocalPort 5225 -State Listen -ErrorAction SilentlyContinue)) { Start-Sleep -Seconds 2 }
  Check 'peer listening on 5225' ([bool](Get-NetTCPConnection -LocalPort 5225 -State Listen -ErrorAction SilentlyContinue))
  $script:ws.ConnectAsync([Uri]'ws://127.0.0.1:5225', [Threading.CancellationToken]::None).Wait()
  $addr = Peer '/ad' 120
  $link = [regex]::Match($addr, '"connFullLink":"([^"]+)"').Groups[1].Value
  Check 'peer address created' ([bool]$link)
  Peer '/auto_accept on' | Out-Null

  Start-Process cmd.exe -WindowStyle Minimized -ArgumentList "/c `"`"$exe`" > `"$appOut`" 2>&1`""
  $deadline = (Get-Date).AddSeconds(240)
  $win = $null
  while ((Get-Date) -lt $deadline -and -not $win) {
    $win = Get-Process -Name SimpleX -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1
    if (-not $win) { Start-Sleep -Seconds 3 }
  }
  Check 'app window appeared' ([bool]$win)
  Start-Sleep -Seconds 30
  if ($win) {
    [Input]::keybd_event(0x12, 0, 0, [UIntPtr]::Zero)
    [Input]::ShowWindow($win.MainWindowHandle, 9) | Out-Null
    [Input]::SetForegroundWindow($win.MainWindowHandle) | Out-Null
    [Input]::keybd_event(0x12, 0, 2, [UIntPtr]::Zero)
    Start-Sleep -Seconds 2
  }
  Shot 'app started'
  Step 'create your profile clicked' { [Input]::Click(846, 668) }
  Step 'name typed' { [System.Windows.Forms.SendKeys]::SendWait('alice') } 2
  Step 'create profile clicked' { [Input]::Click(718, 668) } 10
  Step 'passphrase typed' { [Input]::Click(700, 329); Start-Sleep 1; [System.Windows.Forms.SendKeys]::SendWait('Test-passphrase-2026'); [Input]::Click(700, 385); Start-Sleep 1; [System.Windows.Forms.SendKeys]::SendWait('Test-passphrase-2026') } 2
  Step 'set database passphrase clicked' { [Input]::Click(718, 668) } 5
  Step 'encrypt clicked' { [Input]::Click(754, 472) } 40
  Step 'database encrypted OK clicked' { [Input]::Click(522, 428) } 6
  $settings = Join-Path $appData 'settings.properties'
  for ($i = 1; $i -le 6; $i++) {
    $stage = (Select-String -Path $settings -Pattern '^OnboardingStage=(.*)$' -ErrorAction SilentlyContinue | ForEach-Object { $_.Matches[0].Groups[1].Value })
    if ($stage -eq 'OnboardingComplete') { break }
    Step "main button clicked ($i), stage before: $stage" { [Input]::Click(718, 668) } 8
  }
  Check 'onboarding stage' (Select-String -Path $settings -Pattern '^OnboardingStage=(.*)$' | ForEach-Object { $_.Matches[0].Groups[1].Value })
  Step 'peer address opened as a link' { Start-Process $exe -ArgumentList "`"$link`"" } 12
  Step 'use current profile clicked' { [Input]::Click(522, 422) } 5
  $connected = Wait-PeerEvent '"type":"contactConnected"' 180
  Check 'peer: contact connected' ([bool]$connected)
  $cid = [regex]::Match([string]$connected, '"contactId":(\d+)').Groups[1].Value
  Shot 'after the connection'

  $filesDir = Join-Path $appData 'simplex_v1_files'
  $tmpDir = Join-Path $env:TEMP 'simplex'
  $peerTone = Join-Path $peerDir 'tone880.m4a'
  Copy-Item $Tone $peerTone
  $composed = '[{"filePath":' + (ConvertTo-Json $peerTone) + ',"msgContent":{"type":"voice","text":"","duration":6}}]'
  $sent = Peer "/_send @$cid json $composed" 60
  Check 'peer: voice message (880 Hz, 6 s) sent' ($sent -match '"type":"newChatItems"')
  Check 'peer: voice file upload complete' ([bool](Wait-PeerEvent '"type":"sndFileCompleteXFTP"' 180))
  $deadline = (Get-Date).AddSeconds(120)
  while ((Get-Date) -lt $deadline -and -not (Get-ChildItem -LiteralPath $filesDir -File -ErrorAction SilentlyContinue)) { Start-Sleep -Seconds 3 }
  Check 'app: received files' (Listing $filesDir)
  Start-Sleep -Seconds 5
  Step 'chat with bob opened' { [Input]::Click(114, 379); Start-Sleep 2; [Input]::Click(114, 379) } 8

  $rcvPlay = Wait-Blue 400 60 520 640 60
  Check 'app: play button of the received voice message (x, y, blue pixels)' $(if ($rcvPlay) { "$($rcvPlay.X), $($rcvPlay.Y), $($rcvPlay.Count)" } else { 'not found' })

  $micButton = Find-Blue 940 655 986 700
  Check 'app: record button (x, y, blue pixels)' $(if ($micButton) { "$($micButton.X), $($micButton.Y), $($micButton.Count)" } else { 'not found, 962, 676 used' })
  $mx = if ($micButton) { $micButton.X } else { 962 }
  $my = if ($micButton) { $micButton.Y } else { 676 }
  Check 'app: temporary files before recording' (Listing $tmpDir)
  Check 'app: record button pressed at' (Now)
  [Input]::Down($mx, $my)
  Start-Sleep -Seconds 4
  Shot 'record button held for 4 s'
  Check 'app: temporary files after 4 s of recording' (Listing $tmpDir)
  Start-Sleep -Seconds 6
  Check 'app: temporary files after 10 s of recording' (Listing $tmpDir)
  Shot 'record button held for 10 s'
  [Input]::Up()
  Check 'app: record button released at' (Now)
  Start-Sleep -Seconds 5
  Shot 'after the record button was released'
  Check 'app: temporary files after recording' (Listing $tmpDir)

  $send = Find-Blue 900 650 1022 702
  Check 'app: send button (x, y, blue pixels)' $(if ($send) { "$($send.X), $($send.Y), $($send.Count)" } else { 'not found, 1010, 676 used' })
  $sx = if ($send) { $send.X } else { 1010 }
  $sy = if ($send) { $send.Y } else { 676 }
  Step 'send button clicked' { [Input]::Click($sx, $sy) } 6
  $voice = Wait-PeerEvent '"directRcv".*"type":"voice"|"type":"voice".*"directRcv"' 180
  Check 'peer: voice message from the app received' ([bool]$voice)
  if ($voice) {
    Check 'peer: duration in the received voice message, s' ([regex]::Match($voice, '"duration":(\d+)').Groups[1].Value)
    $fid = [regex]::Match($voice, '"fileId":(\d+)').Groups[1].Value
    Check 'peer: file size in the received voice message, bytes' ([regex]::Match($voice, '"fileSize":(\d+)').Groups[1].Value)
    $rcvPath = Join-Path $peerDir 'voice-from-app.m4a'
    Peer "/fr $fid $rcvPath" 60 | Out-Null
    $done = Wait-PeerEvent '"type":"rcvFileComplete"' 180
    Check 'peer: voice file from the app downloaded' ([bool]$done)
    if (Test-Path -LiteralPath $rcvPath) {
      Copy-Item -LiteralPath $rcvPath (Join-Path $Out 'voice-from-app.m4a')
      Check 'peer: downloaded voice file size, bytes' (Get-Item -LiteralPath $rcvPath).Length
    }
  }
  Shot 'chat after the voice message was sent'

  $rcvPlay = Find-Blue 400 60 520 640
  if ($rcvPlay) {
    Check 'app: play of the received voice message clicked at' (Now)
    [Input]::Click($rcvPlay.X, $rcvPlay.Y)
    Start-Sleep -Seconds 3
    Shot 'received voice message, 3 s after play was clicked'
    Start-Sleep -Seconds 8
    Shot 'received voice message, 11 s after play was clicked'
  }
  $sndPlay = Find-Blue 880 60 1012 640
  Check 'app: play button of the sent voice message (x, y, blue pixels)' $(if ($sndPlay) { "$($sndPlay.X), $($sndPlay.Y), $($sndPlay.Count)" } else { 'not found' })
  if ($sndPlay) {
    Check 'app: play of the sent voice message clicked at' (Now)
    [Input]::Click($sndPlay.X, $sndPlay.Y)
    Start-Sleep -Seconds 3
    Shot 'sent voice message, 3 s after play was clicked'
    Start-Sleep -Seconds 12
    Shot 'sent voice message, 15 s after play was clicked'
  }

  Check 'app: files' (Listing $filesDir)
  Check 'app: SimpleX processes running' @(Get-Process -Name SimpleX -ErrorAction SilentlyContinue).Count
  $crashes = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = 'Application Error' } -MaxEvents 5 -ErrorAction SilentlyContinue |
    ForEach-Object { ($_.Message -split "`n" | Select-Object -First 4) -join ' / ' })
  Check 'Application Error events' $(if ($crashes) { $crashes -join ' || ' } else { 'none' })
  Check 'done' (Now)
} catch {
  Check 'SCRIPT ERROR' "$($_.Exception.Message) at line $($_.InvocationInfo.ScriptLineNumber)"
  Shot 'state at the script error'
} finally {
  Get-Process -Name SimpleX -ErrorAction SilentlyContinue | Stop-Process -Force
  if ($script:peer) { Stop-Process -Id $script:peer.Id -Force -ErrorAction SilentlyContinue }
  Start-Sleep -Seconds 2
  Copy-Item $appOut (Join-Path $Out 'app-out.txt') -ErrorAction SilentlyContinue
  Copy-Item "$peerDir\out.txt" (Join-Path $Out 'peer-out.txt') -ErrorAction SilentlyContinue
  Copy-Item "$peerDir\err.txt" (Join-Path $Out 'peer-err.txt') -ErrorAction SilentlyContinue
  Stop-Transcript | Out-Null
  if ($Shutdown) { shutdown.exe /s /t 5 /f }
}
