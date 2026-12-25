# Discord通知スタック : Windowsに届いたDiscordの通知を、閉じるまで画面右下に積む
# 再起動しても残せるように、カードの内容だけを暗号化してこのPCに保存します（cards.dat）。消したカードは保存分も消えます。送信はしません。
# 自動リンクを設定した場合だけ、認証のために discord.com と通信します。
# 保存するのは自動リンクの認証情報(暗号化)・位置・固定・登録したリンク先・通知ごとの状態(番号と日時)だけです（%LOCALAPPDATA%\DiscordNotifyStack\settings.json）。
param([switch]$Check)
if ($Check) { exit 0 }   # 起動できるかの確認用
$ErrorActionPreference = 'Stop'
$MaxCards = 200     # これを超えたら、古い「確認済み」から消す（未確認は消さない）

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms, System.Drawing, System.Security
Add-Type -AssemblyName System.Runtime.WindowsRuntime

function Show-Problem([string]$where, $err) {
    [void][System.Windows.MessageBox]::Show("$where`n`n$($err.Exception.Message)`n行: $($err.InvocationInfo.ScriptLineNumber)", 'Discord通知スタック')
}
trap { Show-Problem 'エラーで止まりました。' $_; exit 1 }
$created = $false
$mutex = New-Object System.Threading.Mutex($true, 'Local\DiscordNotifyStack', [ref]$created)
if (-not $created) { [void][System.Windows.MessageBox]::Show('すでに起動しています。', 'Discord通知スタック'); exit }

[void][Windows.UI.Notifications.Management.UserNotificationListener, Windows.UI.Notifications.Management, ContentType = WindowsRuntime]
[void][Windows.UI.Notifications.Management.UserNotificationListenerAccessStatus, Windows.UI.Notifications.Management, ContentType = WindowsRuntime]
[void][Windows.UI.Notifications.UserNotification, Windows.UI.Notifications, ContentType = WindowsRuntime]
[void][Windows.UI.Notifications.NotificationKinds, Windows.UI.Notifications, ContentType = WindowsRuntime]
[void][Windows.UI.Notifications.KnownNotificationBindings, Windows.UI.Notifications, ContentType = WindowsRuntime]

$asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and
    $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' } | Select-Object -First 1
function ConvertTo-Task($op, [Type]$type) { $asTask.MakeGenericMethod($type).Invoke($null, @($op)) }

[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$listType = [System.Collections.Generic.IReadOnlyList[Windows.UI.Notifications.UserNotification]]
$listener = [Windows.UI.Notifications.Management.UserNotificationListener]::Current
$access = ConvertTo-Task $listener.RequestAccessAsync() ([Windows.UI.Notifications.Management.UserNotificationListenerAccessStatus])
[void]$access.Wait(30000)
if (-not $access.IsCompleted -or "$($access.Result)" -ne 'Allowed') {
    [void][System.Windows.MessageBox]::Show("通知を読む許可がありません。`nWindowsの設定 > プライバシーとセキュリティ > 通知 で、アプリによる通知へのアクセスを許可してから起動し直してください。", 'Discord通知スタック')
    exit
}

[xml]$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Discord通知スタック" Width="430" SizeToContent="Height" WindowStyle="None"
        AllowsTransparency="True" Background="Transparent" Topmost="True" ShowInTaskbar="False"
        ShowActivated="False" ResizeMode="NoResize" FontFamily="Yu Gothic UI, Meiryo UI">
  <StackPanel>
    <Border x:Name="Header" Background="#5865F2" CornerRadius="8" Padding="12,6" Margin="6,0,6,6">
      <DockPanel>
        <Button x:Name="ClearAll" DockPanel.Dock="Right" Content="確認済みを消す" Padding="8,3" Cursor="Hand"/>
        <Button x:Name="Bell" DockPanel.Dock="Right" Padding="8,3" Margin="0,0,4,0" Cursor="Hand"/>
        <Button x:Name="Fold" DockPanel.Dock="Right" Content="たたむ" Padding="8,3" Margin="0,0,4,0" Cursor="Hand"/>
        <Button x:Name="Pin" DockPanel.Dock="Right" Padding="8,3" Margin="0,0,4,0" Cursor="Hand"/>
        <TextBlock x:Name="Count" Foreground="White" FontSize="14" FontWeight="Bold" VerticalAlignment="Center"/>
      </DockPanel>
    </Border>
    <ScrollViewer x:Name="Scroll" VerticalScrollBarVisibility="Auto"><StackPanel x:Name="Cards"/></ScrollViewer>
  </StackPanel>
</Window>
'@
$window = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $xaml))
$cards = $window.FindName('Cards'); $count = $window.FindName('Count'); $scroll = $window.FindName('Scroll')
$brush = New-Object System.Windows.Media.BrushConverter

$header = $window.FindName('Header'); $pin = $window.FindName('Pin'); $fold = $window.FindName('Fold'); $bell = $window.FindName('Bell')

# 設定の読み書き
$cfgDir = Join-Path $env:LOCALAPPDATA 'DiscordNotifyStack'
$cfgPath = Join-Path $cfgDir 'settings.json'
$cfg = @{ Left = $null; Edge = $null; FromTop = $false; Locked = $true; Links = @{}; State = @{}; Rpc = @{}; Sound = 'トトン'; SoundOn = $true; W = 430 }
if (Test-Path -LiteralPath $cfgPath) {
    try {
        $j = Get-Content -LiteralPath $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $cfg.Left = if ($null -ne $j.Left -and -not $j.W) { $j.Left - 50 } else { $j.Left }   # 幅を広げた分だけ左へ
        $cfg.Edge = $j.Edge
        $cfg.FromTop = [bool]$j.FromTop; $cfg.Locked = [bool]$j.Locked
        if ($j.Sound) { $cfg.Sound = [string]$j.Sound }
        if ($null -ne $j.SoundOn) { $cfg.SoundOn = [bool]$j.SoundOn }
        if ($j.Rpc) { foreach ($x in $j.Rpc.PSObject.Properties) { $cfg.Rpc[$x.Name] = [string]$x.Value } }
        if ($j.State) { foreach ($x in $j.State.PSObject.Properties) { $cfg.State[$x.Name] = [string]$x.Value } }
        foreach ($x in $j.Links.PSObject.Properties) { $cfg.Links[$x.Name] = [string]$x.Value }
    } catch { }
}
function Save-Config {
    try {
        [void](New-Item -ItemType Directory -Force -Path $cfgDir)
        $cfg | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $cfgPath -Encoding UTF8
    } catch { }
}
# 通知ごとの状態: read=確認済み / gone=消した。通知センターから無くなったものは忘れる
$script:current = $null
function Save-State([string]$id, [string]$state) {
    if (-not $id) { return }
    foreach ($one in $id -split '\|') { if ($state) { $cfg.State[$one] = $state } else { $cfg.State.Remove($one) } }
    if ($null -ne $script:current) {
        foreach ($k in @($cfg.State.Keys)) { if ($script:current -notcontains $k) { $cfg.State.Remove($k) } }
    }
    Save-Config
}
function Set-Read($card, [bool]$read) {
    $i = $card.Tag
    $i.Read = $read
    $i.Button.Content = if ($read) { '✓ 確認済み' } else { '● 未確認' }
    $i.Button.Foreground = $brush.ConvertFromString($(if ($read) { '#A5A8AE' } else { '#FFC94D' }))
    $card.BorderBrush = $brush.ConvertFromString($(if ($read) { '#5C5F66' } else { '#5865F2' }))
    # 透けさせず、文字色だけ落とす
    $i.Title.Foreground = $brush.ConvertFromString($(if ($read) { '#A5A8AE' } else { '#FFFFFF' }))
    if ($i.Body) { $i.Body.Foreground = $brush.ConvertFromString($(if ($read) { '#A5A8AE' } else { '#DBDEE1' })) }
}
function Remove-Card($card) { $cards.Children.Remove($card); $cfgId = $card.Tag.Id; Save-State $cfgId 'gone' }

$script:hidden = $false; $script:forceShow = $false; $script:dragging = $false

# 下寄りに置けば上へ、上寄りに置けば下へ伸びる
function Set-Position {
    if ($script:dragging) { return }
    $wa = [System.Windows.SystemParameters]::WorkArea
    $scroll.MaxHeight = $wa.Height * 0.7
    if ($null -eq $cfg.Left -or $null -eq $cfg.Edge) {
        $left = $wa.Right - $window.Width - 8; $top = $wa.Bottom - $window.ActualHeight - 8
    } else {
        $left = $cfg.Left
        $top = if ($cfg.FromTop) { $cfg.Edge } else { $cfg.Edge - $window.ActualHeight }
    }
    # モニター構成が変わっても画面外に出さない
    $vl = [System.Windows.SystemParameters]::VirtualScreenLeft; $vt = [System.Windows.SystemParameters]::VirtualScreenTop
    $vr = $vl + [System.Windows.SystemParameters]::VirtualScreenWidth; $vb = $vt + [System.Windows.SystemParameters]::VirtualScreenHeight
    $window.Left = [Math]::Max($vl, [Math]::Min($left, $vr - $window.Width))
    $window.Top = [Math]::Max($vt, [Math]::Min($top, $vb - $window.ActualHeight))
}
function Save-Position {
    $wa = [System.Windows.SystemParameters]::WorkArea
    $cfg.Left = $window.Left
    $cfg.FromTop = ($window.Top + $window.ActualHeight / 2) -lt ($wa.Top + $wa.Height / 2)
    $cfg.Edge = if ($cfg.FromTop) { $window.Top } else { $window.Top + $window.ActualHeight }
    Save-Config
}
function Update-Pin {
    $pin.Content = if ($cfg.Locked) { '固定中' } else { '移動可' }
    $pin.ToolTip = if ($cfg.Locked) { 'クリックすると動かせるようになります' } else { '青い帯をドラッグで移動。クリックで固定' }
    $header.Cursor = if ($cfg.Locked) { 'Arrow' } else { 'SizeAll' }
}
function Update-View {
    $n = $cards.Children.Count
    $unread = @($cards.Children | Where-Object { -not $_.Tag.Read }).Count
    $script:dirty = $true
    $count.Text = "未確認 $unread / 全 $n"
    if ($tray) { $tray.Icon = if ($unread) { $script:iconNew } else { $script:iconIdle } }
    if ($script:hidden -or ($n -eq 0 -and -not $script:forceShow)) { $window.Hide() }
    else { if (-not $window.IsVisible) { $window.Show() }; $window.UpdateLayout(); Set-Position }
}
function Switch-Visible {
    if ($window.IsVisible) { $script:hidden = $true; $script:forceShow = $false }
    else { $script:hidden = $false; $script:forceShow = $true }
    Update-View
}

# リンク先: 「名前 (#チャンネル, カテゴリ)」ならチャンネル単位、それ以外(DM)は名前単位で覚える
function Get-LinkKey([string]$title) {
    $title = $title -replace '[\u200B-\u200F\u202A-\u202E\u2060-\u2069]', ''   # 見えない制御文字を除く
    if ($title -match '\s\((#.+)\)\s*$') { $Matches[1] } else { $title }
}
function Open-Discord([string]$key, [string]$path) {
    if (-not $path) { $path = $cfg.Links[$key] }
    if ($path -match '^(@me|\d+)/\d+(/\d+)?$') {
        try { Start-Process "discord://-/channels/$path" } catch { }
        return
    }
    # 未登録ならリンクは使わず、Discordの画面を前に出すだけ
    foreach ($d in 'Discord', 'DiscordPTB', 'DiscordCanary') {
        $exe = Join-Path (Join-Path $env:LOCALAPPDATA $d) 'Update.exe'
        if (Test-Path -LiteralPath $exe) {
            try { Start-Process $exe -ArgumentList '--processStart', "$d.exe" } catch { }
            return
        }
    }
    try { Start-Process 'discord://-/channels/@me' } catch { }
}
function Update-Hints {
    foreach ($c in $cards.Children) {
        $c.Tag.Hint.Text = if ($c.Tag.Path) { 'このメッセージへ飛べます' } elseif ($cfg.Links[$c.Tag.Key]) { 'チャンネルへ飛べます' } elseif ($c.Tag.Choices.Count) { "同じ名前が$($c.Tag.Choices.Count)サーバーにあります（クリックで選ぶ）" } elseif ($c.Tag.Tried) { 'リンクなし（チャンネルが見つかりません）' } else { 'リンクなし（Discordを開くだけ）' }
    }
}
#region CARDS
# カードの保存と復元。Windowsの暗号化(DPAPI)で、このPCのこのユーザーだけが読める形にする
$cardPath = Join-Path $cfgDir 'cards.dat'; $script:dirty = $false; $script:restoring = $false
function Protect-Bytes([byte[]]$b) { ,[System.Security.Cryptography.ProtectedData]::Protect($b, $null, 'CurrentUser') }
function Unprotect-Bytes([byte[]]$b) { ,[System.Security.Cryptography.ProtectedData]::Unprotect($b, $null, 'CurrentUser') }
function Save-Cards {
    if (-not $script:dirty -or $script:restoring) { return }
    try {
        $list = @(foreach ($c in $cards.Children) { $t = $c.Tag
            if ($t.Temp) { continue }
            @{ Title = [string]$t.RawTitle; Body = [string]$t.RawBody; Time = [string]$t.Time; Id = [string]$t.Id; Read = [bool]$t.Read; Path = [string]$t.Path; At = [string]$t.At.Ticks } })
        $json = @{ Cards = $list } | ConvertTo-Json -Depth 4 -Compress
        [void](New-Item -ItemType Directory -Force -Path $cfgDir)
        [System.IO.File]::WriteAllBytes("$cardPath.tmp", (Protect-Bytes ([Text.Encoding]::UTF8.GetBytes($json))))
        Move-Item -LiteralPath "$cardPath.tmp" -Destination $cardPath -Force
        $script:dirty = $false
    } catch { }
}
function Restore-Cards {
    if (-not (Test-Path -LiteralPath $cardPath)) { return }
    $script:restoring = $true
    try {
        $json = [Text.Encoding]::UTF8.GetString((Unprotect-Bytes ([System.IO.File]::ReadAllBytes($cardPath))))
        foreach ($x in ($json | ConvertFrom-Json).Cards) {
            # 前の版で二重になったカードは、ここで1枚に戻す
            $old = Find-Twin $x.Title $x.Body (New-Object DateTime ([long]$x.At)) 20
            if ($old -and (-not $old.Tag.Path -or -not $x.Path)) {
                if (-not $old.Tag.Path) { $old.Tag.Path = [string]$x.Path }
                $old.Tag.Id = (@($old.Tag.Id, $x.Id) | Where-Object { $_ }) -join '|'
                if ($x.Read) { Set-Read $old $true }
                continue
            }
            $c = Add-Card $x.Title $x.Body $x.Time $x.Id ([bool]$x.Read)
            $c.Tag.Path = [string]$x.Path; $c.Tag.At = New-Object DateTime ([long]$x.At)
        }
        Update-Hints; Update-View
    } catch { Copy-Item -LiteralPath $cardPath -Destination "$cardPath.bad" -Force -ErrorAction SilentlyContinue }
    finally { $script:restoring = $false }
}
#endregion CARDS
# 通知音。まとめて届いても2秒に1回まで
$sounds = [ordered]@{ 'トトン' = 'toton.wav'; 'ポロン' = 'poron.wav'; 'ポロン×2' = 'poron2.wav'; 'ティン' = 'tin.wav'; 'ポッ' = 'pop.wav'; 'ピロリン' = 'pirorin.wav' }
if (-not $sounds.Contains($cfg.Sound) -and -not (Test-Path -LiteralPath $cfg.Sound)) { $cfg.Sound = 'トトン' }   # 前の版の音が設定されていた場合
$script:player = $null; $script:lastSound = [DateTime]::MinValue
function Invoke-NotifySound([bool]$force = $false) {
    if (-not $force -and (-not $cfg.SoundOn -or ((Get-Date) - $script:lastSound).TotalSeconds -lt 3)) { return }
    $script:lastSound = Get-Date
    try {
        # 用意した音の名前か、自分で選んだwavのパス
        $wav = if ($sounds.Contains($cfg.Sound)) { Join-Path (Join-Path $PSScriptRoot 'sounds') $sounds[$cfg.Sound] } else { $cfg.Sound }
        if (Test-Path -LiteralPath $wav) { $script:player = New-Object System.Media.SoundPlayer $wav; $script:player.Play() }
        else { [System.Media.SystemSounds]::Exclamation.Play() }
    } catch { try { [System.Media.SystemSounds]::Exclamation.Play() } catch { } }
}
function Update-Bell {
    $bell.Content = if ($cfg.SoundOn) { '音オン' } else { '音オフ' }
    $bell.ToolTip = 'クリックで通知音のオン / オフを切り替え'
}
#region MERGE
# 同じ通知はWindows経由とDiscordからの直接連絡の両方で届くので、1枚にまとめる。
# 本当に同じ文が続けて投稿された場合は、直接連絡のメッセージIDが別なので、別のカードになる
function Find-Twin([string]$title, [string]$body, [DateTime]$at, [double]$seconds) {
    $t = Get-Plain $title; $b = Get-Plain $body
    @($cards.Children | Where-Object { $_.Tag.PlainTitle -eq $t -and $_.Tag.PlainBody -eq $b -and [Math]::Abs(($_.Tag.At - $at).TotalSeconds) -lt $seconds } |
        Sort-Object { [Math]::Abs(($_.Tag.At - $at).TotalSeconds) })[0]
}
function Join-Toast([string]$title, [string]$body, [DateTime]$at, [string]$id) {
    $twin = Find-Twin $title $body $at $(if ($cfg.Rpc.ClientId) { 20 } else { 2 })
    if (-not $twin) { return $false }
    $twin.Tag.Id = (@($twin.Tag.Id, $id) | Where-Object { $_ }) -join '|'
    if ($twin.Tag.Read) { Save-State $id 'read' }
    $script:dirty = $true
    return $true
}
#endregion MERGE
#region RPC
# Discord公式のRPC（PC内のDiscordアプリとの通信）で、通知のチャンネルID・メッセージIDを受け取る
$refs = if ($PSVersionTable.PSVersion.Major -le 5) { @{ ReferencedAssemblies = 'System.Core' } } else { @{} }
Add-Type @refs -TypeDefinition @'
using System;
using System.IO.Pipes;
using System.Text;
using System.Threading;
using System.Collections.Concurrent;
public class DiscordPipe {
    NamedPipeClientStream p; readonly object w = new object();
    public ConcurrentQueue<string> Inbox = new ConcurrentQueue<string>();
    public volatile bool Alive;
    public bool Open(string clientId) {
        for (int i = 0; i < 10; i++) {
            NamedPipeClientStream c = new NamedPipeClientStream(".", "discord-ipc-" + i, PipeDirection.InOut, PipeOptions.Asynchronous);
            try { c.Connect(30); } catch { c.Dispose(); continue; }
            p = c; Alive = true;
            Thread t = new Thread(ReadLoop); t.IsBackground = true; t.Start();
            Send(0, "{\"v\":1,\"client_id\":\"" + clientId + "\"}");
            return true;
        }
        return false;
    }
    public void Send(int op, string json) {
        byte[] b = Encoding.UTF8.GetBytes(json); byte[] f = new byte[8 + b.Length];
        BitConverter.GetBytes(op).CopyTo(f, 0); BitConverter.GetBytes(b.Length).CopyTo(f, 4); b.CopyTo(f, 8);
        try { lock (w) { p.Write(f, 0, f.Length); p.Flush(); } } catch { Close(); }
    }
    byte[] Take(int n) {
        byte[] b = new byte[n]; int o = 0;
        while (o < n) { int r = p.Read(b, o, n - o); if (r <= 0) throw new System.IO.EndOfStreamException(); o += r; }
        return b;
    }
    void ReadLoop() {
        try {
            while (true) {
                byte[] h = Take(8); int op = BitConverter.ToInt32(h, 0); int len = BitConverter.ToInt32(h, 4);
                if (len < 0 || len > 16777216) break;
                string s = Encoding.UTF8.GetString(Take(len));
                if (op == 3) Send(4, s); else if (op == 1) Inbox.Enqueue(s); else if (op == 2) break;
            }
        } catch { }
        Close();
    }
    public void Close() { Alive = false; try { p.Dispose(); } catch { } }
}
'@
$RpcRedirect = 'http://127.0.0.1'
$script:pipe = $null; $script:rpcReady = $false; $script:rpcStop = $false; $script:rpcRetry = [DateTime]::MinValue
$script:rpcStatus = '未設定'; $script:chan = @{}; $script:pending = New-Object System.Collections.ArrayList; $script:refreshed = $false

function Protect-Text([string]$t) { ConvertTo-SecureString $t -AsPlainText -Force | ConvertFrom-SecureString }
function Unprotect-Text([string]$t) { (New-Object System.Net.NetworkCredential('', (ConvertTo-SecureString $t))).Password }
function Send-Rpc([string]$cmd, $rpcArgs, [string]$nonce, [string]$evt) {
    $o = @{ cmd = $cmd; args = $rpcArgs; nonce = $nonce }
    if ($evt) { $o.evt = $evt }
    $script:pipe.Send(1, ($o | ConvertTo-Json -Depth 6 -Compress))
}
function Get-RpcToken([hashtable]$grant) {
    $body = @{ client_id = $cfg.Rpc.ClientId; client_secret = (Unprotect-Text $cfg.Rpc.Secret) } + $grant
    $r = Invoke-RestMethod -Method Post -Uri 'https://discord.com/api/oauth2/token' -Body $body -ContentType 'application/x-www-form-urlencoded' -TimeoutSec 15
    $cfg.Rpc.Token = Protect-Text $r.access_token; $cfg.Rpc.Refresh = Protect-Text $r.refresh_token
    Save-Config
}
function Start-RpcAuth {
    if ($cfg.Rpc.Token) { Send-Rpc 'AUTHENTICATE' @{ access_token = (Unprotect-Text $cfg.Rpc.Token) } 'auth'; return }
    $script:rpcStatus = 'Discordの画面で許可を待っています'
    Send-Rpc 'AUTHORIZE' @{ client_id = $cfg.Rpc.ClientId; scopes = @('rpc', 'rpc.notifications.read') } 'authorize'
}
function Stop-Rpc([string]$why) { $script:rpcStop = $true; $script:rpcReady = $false; $script:rpcStatus = $why; if ($script:pipe) { $script:pipe.Close() } }
function Receive-Rpc($m) {
    if ($m.evt -eq 'READY') { Start-RpcAuth; return }
    if ($m.evt -eq 'NOTIFICATION_CREATE') {
        $d = $m.data
        [void]$script:pending.Add(@{ Title = [string]$d.title; Body = [string]$d.body; Channel = [string]$d.channel_id; Message = [string]$d.message.id; At = Get-Date })
        if (-not $script:chan.ContainsKey([string]$d.channel_id)) { Send-Rpc 'GET_CHANNEL' @{ channel_id = [string]$d.channel_id } "ch:$($d.channel_id)" }
        return
    }
    $err = $m.evt -eq 'ERROR'
    if ($m.nonce -eq 'authorize') {
        if ($err) { Stop-Rpc "許可されませんでした: $($m.data.message)"; return }
        try { Get-RpcToken @{ grant_type = 'authorization_code'; code = [string]$m.data.code; redirect_uri = $RpcRedirect } }
        catch { Stop-Rpc "Discordの認証に失敗しました（Client Secret と Redirects を確認）: $($_.Exception.Message)"; return }
        Start-RpcAuth
    } elseif ($m.nonce -eq 'auth') {
        if (-not $err) { $script:refreshed = $false; Send-Rpc 'SUBSCRIBE' @{} 'sub' 'NOTIFICATION_CREATE'; return }
        $cfg.Rpc.Token = $null
        if ($cfg.Rpc.Refresh -and -not $script:refreshed) {
            $script:refreshed = $true
            try { Get-RpcToken @{ grant_type = 'refresh_token'; refresh_token = (Unprotect-Text $cfg.Rpc.Refresh) } } catch { $cfg.Rpc.Token = $null }
        } elseif ($script:refreshed) { Stop-Rpc "接続できませんでした: $($m.data.message)"; return }
        else { $script:refreshed = $true }
        Start-RpcAuth
    } elseif ($m.nonce -eq 'sub') {
        if ($err) { Stop-Rpc "通知の受け取りが許可されていません: $($m.data.message)" }
        else { $script:rpcReady = $true; $script:rpcStatus = '接続中（リンクは自動）'
            $script:listsDone = $false; $script:lists = @{}; $script:guilds.Clear(); Send-Rpc 'GET_GUILDS' @{} 'guilds' }
    } elseif ($m.nonce -eq 'guilds') {
        if (-not $err) { foreach ($g in $m.data.guilds) { $script:guilds.Enqueue([string]$g.id); $script:guildNames[[string]$g.id] = [string]$g.name }; Request-NextGuild }
    } elseif ("$($m.nonce)" -like 'list:*') {
        if (-not $err) { $script:lists["$($m.nonce)".Substring(5)] = @($m.data.channels) }
        Request-NextGuild
    } elseif ("$($m.nonce)" -like 'ch:*') {
        $id = "$($m.nonce)".Substring(3)
        $script:chan[$id] = if ($err) { '' } elseif ($m.data.guild_id) { [string]$m.data.guild_id } else { '@me' }
    }
}
# 接続前に届いた通知のカード用: チャンネル一覧から「#名前, カテゴリ」に当たるものを探す
$script:guildNames = @{}; $script:listsDone = $false; $script:lists = @{}; $script:guilds = New-Object 'System.Collections.Generic.Queue[string]'
function Request-NextGuild {
    if ($script:guilds.Count) { $id = $script:guilds.Dequeue(); Send-Rpc 'GET_CHANNELS' @{ guild_id = $id } "list:$id" }
    else {
        $script:rpcStatus = "接続中（リンクは自動・$($script:lists.Count)サーバー照合済み）"
        $script:listsDone = $true
    }
}
function Get-Norm([string]$t) { ($t.Normalize([Text.NormalizationForm]::FormKC) -replace '[\u200B-\u200F\uFE0E\uFE0F\s]', '').ToLowerInvariant() }
# 候補を全部返す。カテゴリまで一致するものが1つならそれだけに絞る
function Find-Channel([string]$key) {
    if ($key -notlike '#*') { return }
    $full = $key.Substring(1); $cut = $full.LastIndexOf(', ')
    $name = Get-Norm $(if ($cut -gt 0) { $full.Substring(0, $cut) } else { $full })
    $cat = Get-Norm $(if ($cut -gt 0) { $full.Substring($cut + 2) } else { '' })
    $found = @(foreach ($g in @($script:lists.Keys)) {
        foreach ($c in $script:lists[$g]) {
            if ($c.type -ne 4 -and (Get-Norm $c.name) -eq $name) {
                [pscustomobject]@{ Path = "$g/$($c.id)"; Server = $script:guildNames[$g]
                    Cat = [bool](@($script:lists[$g] | Where-Object { $_.type -eq 4 -and (Get-Norm $_.name) -eq $cat }).Count) }
            } } })
    $exact = @($found | Where-Object { $_.Cat })
    if ($exact.Count -eq 1) { $exact } else { $found }
}
function Resolve-OldCards {
    $new = $false
    foreach ($c in $cards.Children) {
        $k = $c.Tag.Key
        if ($c.Tag.Path -or $c.Tag.Tried -or $cfg.Links[$k]) { continue }
        $c.Tag.Tried = $true; $new = $true
        $f = @(Find-Channel $k)
        if ($f.Count -eq 1) { $cfg.Links[$k] = $f[0].Path } else { $c.Tag.Choices = $f }
    }
    if ($new) { Save-Config; Update-Hints }
}
function Update-Rpc {
    if (-not $cfg.Rpc.ClientId -or $script:rpcStop) { return }
    if (-not $script:pipe -or -not $script:pipe.Alive) {
        $script:rpcReady = $false
        if ((Get-Date) -lt $script:rpcRetry) { return }
        $script:rpcRetry = (Get-Date).AddSeconds(15); $script:rpcStatus = 'Discordの起動待ち'
        $script:pipe = New-Object DiscordPipe
        if (-not $script:pipe.Open($cfg.Rpc.ClientId)) { return }
        $script:rpcStatus = '接続しています'
    }
    $s = $null
    while ($script:pipe.Inbox.TryDequeue([ref]$s)) {
        try { Receive-Rpc ($s | ConvertFrom-Json) }
        catch { if (-not $script:listsDone -and $s -match '"GET_CHANNELS"') { Request-NextGuild } }   # 1サーバー読めなくても続ける
    }
    if ($script:listsDone) { Resolve-OldCards }   # 後から読み込まれたカードも照合する
}
function Get-Plain([string]$t) { $x = $t -replace '\s', ''; $x.Substring(0, [Math]::Min(30, $x.Length)) }
# 届いたIDを、同じ通知のカードに結び付ける
function Join-Pending {
    foreach ($p in @($script:pending)) {
        if (-not $script:chan.ContainsKey($p.Channel)) {
            if (((Get-Date) - $p.At).TotalSeconds -gt 10) { $script:chan[$p.Channel] = '' }
            continue
        }
        $g = $script:chan[$p.Channel]
        $path = if ($g) { "$g/$($p.Channel)/$($p.Message)".TrimEnd('/') } else { '' }
        $hit = @($cards.Children | Where-Object {
            -not $_.Tag.Path -and [Math]::Abs(($_.Tag.At - $p.At).TotalSeconds) -lt 15 -and
            $_.Tag.PlainTitle -eq (Get-Plain $p.Title) -and $_.Tag.PlainBody -eq (Get-Plain $p.Body) })[0]
        if (-not $hit) {
            if (((Get-Date) - $p.At).TotalSeconds -lt 5) { continue }   # Windows側の通知を少し待つ
            $hit = Add-Card $p.Title $p.Body $p.At.ToString('M/d HH:mm')
            Invoke-NotifySound
        }
        $hit.Tag.Path = $path; $script:dirty = $true
        if ($g) { $cfg.Links[$hit.Tag.Key] = "$g/$($p.Channel)"; Save-Config }
        [void]$script:pending.Remove($p); Update-Hints
    }
}
#endregion

function Show-RpcSetup {
    [xml]$dx = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="自動リンクの設定" Width="480" SizeToContent="Height" Topmost="True" ResizeMode="NoResize"
        WindowStartupLocation="CenterScreen" FontFamily="Yu Gothic UI, Meiryo UI" FontSize="13">
  <StackPanel Margin="16">
    <TextBlock x:Name="State" FontWeight="Bold" TextWrapping="Wrap"/>
    <TextBlock Margin="0,10,0,4" TextWrapping="Wrap" Text="1. 下のボタンでDiscordの開発者ページを開き、New Application でアプリを作る（名前は自由）"/>
    <Button x:Name="Portal" Content="開発者ページを開く" HorizontalAlignment="Left" Padding="10,3"/>
    <TextBlock Margin="0,8,0,4" TextWrapping="Wrap" Text="2. OAuth2 の Redirects に次のURLを追加して保存する"/>
    <TextBox Text="http://127.0.0.1" IsReadOnly="True" Padding="4"/>
    <TextBlock Margin="0,8,0,4" Text="3. 同じページの Client ID を貼る"/>
    <TextBox x:Name="Cid" Padding="4"/>
    <TextBlock Margin="0,8,0,4" TextWrapping="Wrap" Text="4. Client Secret を貼る（このPCに暗号化して保存。他人には見せないでください）"/>
    <PasswordBox x:Name="Sec" Padding="4"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,14,0,0">
      <Button x:Name="Ok" Content="接続" Width="90" Padding="0,4" Margin="0,0,8,0" IsDefault="True"/>
      <Button Content="閉じる" Width="90" Padding="0,4" IsCancel="True"/>
    </StackPanel>
  </StackPanel>
</Window>
"@
    $script:setup = [Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader $dx))
    $script:setup.FindName('State').Text = "現在の状態: $($script:rpcStatus)"
    $script:setup.FindName('Cid').Text = [string]$cfg.Rpc.ClientId
    $script:setup.FindName('Portal').Add_Click({ Start-Process 'https://discord.com/developers/applications' })
    $script:setup.FindName('Ok').Add_Click({
        $cid = $script:setup.FindName('Cid').Text.Trim(); $sec = $script:setup.FindName('Sec').Password.Trim()
        if ($cid -notmatch '^\d{15,22}$' -or -not $sec) { $script:setup.FindName('State').Text = 'Client ID（数字）と Client Secret の両方を入れてください'; return }
        $cfg.Rpc = @{ ClientId = $cid; Secret = (Protect-Text $sec) }; Save-Config
        if ($script:pipe) { $script:pipe.Close(); $script:pipe = $null }
        $script:rpcStop = $false; $script:refreshed = $false; $script:rpcRetry = [DateTime]::MinValue
        $script:setup.DialogResult = $true })
    [void]$script:setup.ShowDialog()
}

function New-Text($text, $size, $color, $bold) {
    $t = New-Object System.Windows.Controls.TextBlock
    $t.Text = $text; $t.FontSize = $size; $t.Foreground = $brush.ConvertFromString($color)
    $t.TextWrapping = 'Wrap'; $t.TextTrimming = 'CharacterEllipsis'; $t.MaxHeight = 80
    if ($bold) { $t.FontWeight = 'Bold' }
    $t
}
# 同じ名前のチャンネルが複数あるとき、サーバーを一度だけ選んでもらう
function Show-Choices($card) {
    $m = New-Object System.Windows.Controls.ContextMenu
    foreach ($o in $card.Tag.Choices) {
        $i = New-Object System.Windows.Controls.MenuItem
        $i.Header = New-Text "$($o.Server)" 13 '#000000' $false
        $i.Tag = @{ Card = $card; Path = $o.Path }
        $i.Add_Click({ param($s, $e)
            $c = $s.Tag.Card; $cfg.Links[$c.Tag.Key] = $s.Tag.Path; Save-Config; Update-Hints
            Open-Discord $c.Tag.Key ''; Set-Read $c $true; Save-State $c.Tag.Id 'read'; Update-View })
        [void]$m.Items.Add($i)
    }
    $m.PlacementTarget = $card; $m.IsOpen = $true
}
function Add-Card([string]$title, [string]$body, [string]$time, [string]$id = '', [bool]$read = $false) {
    $border = New-Object System.Windows.Controls.Border
    $border.Background = $brush.ConvertFromString('#2B2D31')
    $border.BorderBrush = $brush.ConvertFromString('#5865F2')
    $border.BorderThickness = '4,0,0,0'; $border.CornerRadius = '6'
    $border.Padding = '12,8,8,10'; $border.Margin = '6,0,6,6'; $border.Cursor = 'Hand'
    $key = Get-LinkKey $title
    $mark = New-Object System.Windows.Controls.Button
    $mark.Background = 'Transparent'; $mark.BorderThickness = '0'; $mark.FontSize = 12; $mark.FontWeight = 'Bold'
    $mark.HorizontalAlignment = 'Left'; $mark.Padding = '0,2,8,2'; $mark.Tag = $border
    $mark.ToolTip = 'クリックで 未確認 / 確認済み を切り替え'
    $border.Tag = @{ RawTitle = $title; RawBody = $body; Time = $time; Key = $key; Path = ''; At = Get-Date; PlainTitle = (Get-Plain $title); PlainBody = (Get-Plain $body); Id = $id; Read = $read; Button = $mark; Title = (New-Text $title 14 '#FFFFFF' $true); Body = $null; Hint = (New-Text '' 11 '#A5A8AE' $false) }
    if ($body) { $border.Tag.Body = New-Text $body 13 '#DBDEE1' $false }
    $mark.Add_Click({ param($s, $e) $e.Handled = $true
        $c = $s.Tag; Set-Read $c (-not $c.Tag.Read)
        Save-State $c.Tag.Id $(if ($c.Tag.Read) { 'read' } else { '' }); Update-View })
    $border.ToolTip = 'クリックでDiscordを開く'
    $dock = New-Object System.Windows.Controls.DockPanel
    $close = New-Object System.Windows.Controls.Button
    $close.Content = '×'; $close.Width = 26; $close.Height = 26; $close.FontSize = 15
    $close.VerticalAlignment = 'Top'; $close.Background = 'Transparent'; $close.BorderThickness = '0'
    $close.Foreground = $brush.ConvertFromString('#DBDEE1'); $close.ToolTip = '消す'; $close.Tag = $border
    [System.Windows.Controls.DockPanel]::SetDock($close, 'Right')
    $close.Add_Click({ param($s, $e) $e.Handled = $true; Remove-Card $s.Tag; Update-View })
    $stack = New-Object System.Windows.Controls.StackPanel
    [void]$stack.Children.Add($border.Tag.Title)
    if ($body) { [void]$stack.Children.Add($border.Tag.Body) }
    [void]$stack.Children.Add((New-Text $time 11 '#A5A8AE' $false))
    [void]$stack.Children.Add($border.Tag.Hint)
    [void]$stack.Children.Add($mark)
    [void]$dock.Children.Add($close); [void]$dock.Children.Add($stack)
    $border.Child = $dock
    $border.Add_MouseLeftButtonUp({ param($s, $e)
        if (-not $s.Tag.Path -and -not $cfg.Links[$s.Tag.Key] -and $s.Tag.Choices.Count) { Show-Choices $s; return }
        Open-Discord $s.Tag.Key $s.Tag.Path
        Set-Read $s $true; Save-State $s.Tag.Id 'read'; Update-View })   # 確認済みにするだけで消さない
    Set-Read $border $read
    [void]$cards.Children.Add($border)
    Update-Hints
    $script:hidden = $false   # 非表示中でも新着が来たら出す
    while ($cards.Children.Count -gt $MaxCards) {
        $old = @($cards.Children | Where-Object { $_.Tag.Read })[0]
        if (-not $old) { break }
        Remove-Card $old
    }
    Update-View
    $scroll.ScrollToEnd()
    $border
}

$pin.Add_Click({ $cfg.Locked = -not $cfg.Locked; Update-Pin; Save-Config })
$fold.Add_Click({
    if ($scroll.Visibility -eq 'Visible') { $scroll.Visibility = 'Collapsed'; $fold.Content = 'ひらく' }
    else { $scroll.Visibility = 'Visible'; $fold.Content = 'たたむ' }
    Update-View })
$header.Add_MouseLeftButtonDown({
    if ($cfg.Locked) { return }
    $script:dragging = $true
    try { $window.DragMove() } catch { } finally { $script:dragging = $false }
    Save-Position })
Update-Pin
$bell.Add_Click({ $cfg.SoundOn = -not $cfg.SoundOn; Save-Config; Update-Bell; if ($cfg.SoundOn) { Invoke-NotifySound $true } })
Update-Bell
$window.FindName('ClearAll').Add_Click({ 
    foreach ($c in @($cards.Children | Where-Object { $_.Tag.Read })) { Remove-Card $c }
    Update-View })
$window.Add_SizeChanged({ Set-Position })
$window.Add_Closing({ param($s, $e) if (-not $script:quitting) { $e.Cancel = $true; $script:hidden = $true; $script:forceShow = $false; Update-View } })

# タスクトレイのアイコン
$script:quitting = $false
$app = New-Object System.Windows.Application
$app.ShutdownMode = 'OnExplicitShutdown'
$tray = New-Object System.Windows.Forms.NotifyIcon
function Get-TrayIcon([string]$file) {
    try { New-Object System.Drawing.Icon (Join-Path $PSScriptRoot $file), ([System.Windows.Forms.SystemInformation]::SmallIconSize) }
    catch { [System.Drawing.SystemIcons]::Information }
}
$script:iconIdle = Get-TrayIcon 'icon.ico'; $script:iconNew = Get-TrayIcon 'icon_new.ico'
$tray.Icon = $script:iconIdle
$tray.Text = 'Discord通知スタック'
$menu = New-Object System.Windows.Forms.ContextMenuStrip
[void]$menu.Items.Add('表示 / 非表示', $null, { Switch-Visible })
[void]$menu.Items.Add('自動リンクの設定...', $null, { try { Show-RpcSetup } catch { Show-Problem '設定画面を開けませんでした。' $_ } })
$soundMenu = New-Object System.Windows.Forms.ToolStripMenuItem '通知音'
foreach ($k in $sounds.Keys) {
    $i = New-Object System.Windows.Forms.ToolStripMenuItem $k
    $i.Checked = ($k -eq $cfg.Sound)
    $i.Add_Click({ param($s, $e)
        $cfg.Sound = $s.Text; Save-Config
        foreach ($x in $soundMenu.DropDownItems) { $x.Checked = ($x.Text -eq $s.Text) }
        Invoke-NotifySound $true })
    [void]$soundMenu.DropDownItems.Add($i)
}
$own = New-Object System.Windows.Forms.ToolStripMenuItem '自分のwavファイルを選ぶ...'
$own.Checked = -not $sounds.Contains($cfg.Sound)
$own.Add_Click({
    $d = New-Object System.Windows.Forms.OpenFileDialog
    $d.Filter = '音声ファイル (*.wav)|*.wav'
    if ($d.ShowDialog() -eq 'OK') {
        $cfg.Sound = $d.FileName; Save-Config
        foreach ($x in $soundMenu.DropDownItems) { $x.Checked = ($x -eq $own) }
        Invoke-NotifySound $true
    } })
[void]$soundMenu.DropDownItems.Add($own)
[void]$menu.Items.Add($soundMenu)
[void]$menu.Items.Add('位置を右下に戻す', $null, { $cfg.Left = $null; $cfg.Edge = $null; $cfg.FromTop = $false; Save-Config; Set-Position })
[void]$menu.Items.Add('テスト表示', $null, { Add-Card 'テスト通知' '閉じるまでここに残ります。' (Get-Date).ToString('HH:mm') | ForEach-Object { $_.Tag.Temp = $true }; Invoke-NotifySound $true })
[void]$menu.Items.Add('終了', $null, { $script:quitting = $true; $app.Shutdown() })
$app.Add_DispatcherUnhandledException({ param($s, $e) $e.Handled = $true
    [void][System.Windows.MessageBox]::Show($e.Exception.Message, 'Discord通知スタック') })
$tray.ContextMenuStrip = $menu
$tray.Add_MouseClick({ param($s, $e) if ($e.Button -eq 'Left') { Switch-Visible } })
$tray.Visible = $true
$tray.ShowBalloonTip(4000, 'Discord通知スタック', '起動しました。右クリックでメニューが開きます。', 'Info')

# 1秒ごとに通知センターを見て、新しいDiscordの通知だけ追加する
$seen = New-Object 'System.Collections.Generic.HashSet[uint32]'
$script:task = $null
$timer = New-Object System.Windows.Threading.DispatcherTimer
$timer.Interval = [TimeSpan]::FromSeconds(1)
$timer.Add_Tick({
    try {
        if ($script:task) {
            if (-not $script:task.IsCompleted) { return }
            $done = $script:task; $script:task = $null
            $script:current = @($done.Result | ForEach-Object { "$($_.Id)-$($_.CreationTime.UtcTicks)" })
            foreach ($n in @($done.Result | Sort-Object CreationTime)) {
                if ($seen.Contains($n.Id)) { continue }
                [void]$seen.Add($n.Id)
                try {
                    $name = "$($n.AppInfo.DisplayInfo.DisplayName) $($n.AppInfo.AppUserModelId)"
                    if ($name -notmatch 'discord') { continue }
                    $id = "$($n.Id)-$($n.CreationTime.UtcTicks)"
                    if ($cfg.State[$id] -eq 'gone') { continue }
                    if (@($cards.Children | Where-Object { ($_.Tag.Id -split '\|') -contains $id }).Count) { continue }   # 復元済み
                    $bind = $n.Notification.Visual.GetBinding([Windows.UI.Notifications.KnownNotificationBindings]::ToastGeneric)
                    if (-not $bind) { continue }
                    $texts = @($bind.GetTextElements() | ForEach-Object { $_.Text })
                    $title = if ($texts.Count) { $texts[0] } else { 'Discord' }
                    $body = ($texts | Select-Object -Skip 1) -join "`n"
                    if (Join-Toast $title $body $n.CreationTime.LocalDateTime $id) { continue }
                    Add-Card $title $body ($n.CreationTime.ToLocalTime().ToString('M/d HH:mm')) $id ($cfg.State[$id] -eq 'read') | ForEach-Object { $_.Tag.At = $n.CreationTime.LocalDateTime }
                    if (((Get-Date) - $n.CreationTime.LocalDateTime).TotalSeconds -lt 30) { Invoke-NotifySound }   # 起動時に読み込む古い通知では鳴らさない
                } catch { }
            }
        }
        $script:task = ConvertTo-Task $listener.GetNotificationsAsync([Windows.UI.Notifications.NotificationKinds]::Toast) $listType
    } catch { $script:task = $null }
})
Restore-Cards
$timer.Start()
$rpcTimer = New-Object System.Windows.Threading.DispatcherTimer
$rpcTimer.Interval = [TimeSpan]::FromMilliseconds(500)
$rpcTimer.Add_Tick({
    $before = $script:rpcStatus; $stopBefore = $script:rpcStop
    try { Update-Rpc; Join-Pending } catch { }
    Save-Cards
    if ($before -ne $script:rpcStatus) {
        $t = "Discord通知スタック: $($script:rpcStatus)"
        $tray.Text = $t.Substring(0, [Math]::Min(63, $t.Length))
        if ($script:rpcStop -and -not $stopBefore) { [void][System.Windows.MessageBox]::Show($script:rpcStatus, '自動リンク') }
    }
})
$rpcTimer.Start()
try { [void]$app.Run() } finally { $timer.Stop(); $rpcTimer.Stop(); Save-Cards; if ($script:pipe) { $script:pipe.Close() }; $tray.Visible = $false; $tray.Dispose(); $mutex.ReleaseMutex() }
