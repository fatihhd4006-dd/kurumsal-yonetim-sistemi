param(
    [Parameter(Mandatory = $true)] [string]$BaseDir,
    [Parameter(Mandatory = $true)] [string]$BrowserExe,
    [string]$HtmlUri = '',
    [string]$HtmlPath = '',
    [Parameter(Mandatory = $true)] [string]$ProfileDir,
    [switch]$AutoSyncOnStart
)

$ErrorActionPreference = 'SilentlyContinue'
$BaseDir = $BaseDir.TrimEnd('\', '/')
$ProfileDir = $ProfileDir.TrimEnd('\', '/')
$BackupDir = Join-Path $BaseDir 'Otomatik_Yedekler'
if (-not (Test-Path $BackupDir)) { New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null }

if (-not $HtmlUri -and $HtmlPath) {
    try {
        $HtmlUri = ([System.Uri]::new($HtmlPath)).AbsoluteUri
    } catch {
        $HtmlUri = $HtmlPath
    }
}

$utf8NoBom = [System.Text.UTF8Encoding]::new($false)
$Token = [Guid]::NewGuid().ToString('N')

# Loopback 127.0.0.1 uzerinde bos port ac (Firewall penceresi cikarmaz, .exe gerektirmez)
$tcp = $null
foreach ($tryPort in @(18540, 18541, 18542, 0)) {
    try {
        $candidate = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $tryPort)
        $candidate.Start()
        $tcp = $candidate
        break
    } catch {
        $tcp = $null
    }
}
if (-not $tcp) { exit 1 }

$Port = $tcp.LocalEndpoint.Port
$AppUrl = "$HtmlUri#bridge=$Port&token=$Token"

function Get-ProfileBrowserProcesses {
    param([string]$TargetProfile)
    $all = Get-CimInstance Win32_Process -ErrorAction SilentlyContinue
    if (-not $all) { return @() }
    return @($all | Where-Object {
        ($_.Name -ieq 'chrome.exe' -or $_.Name -ieq 'msedge.exe') -and
        $_.CommandLine -and
        ($_.CommandLine.IndexOf($TargetProfile, [System.StringComparison]::OrdinalIgnoreCase) -ge 0)
    })
}

function Start-ManagedBrowser {
    $argList = @(
        "--app=`"$AppUrl`"",
        "--user-data-dir=`"$ProfileDir`"",
        "--no-first-run",
        "--no-default-browser-check"
    )
    Start-Process -FilePath $BrowserExe -ArgumentList $argList | Out-Null
}

function Stop-ManagedBrowser {
    $procs = Get-ProfileBrowserProcesses -TargetProfile $ProfileDir
    foreach ($p in $procs) {
        try {
            $procObj = Get-Process -Id $p.ProcessId -ErrorAction SilentlyContinue
            if ($procObj -and $procObj.MainWindowHandle -ne [IntPtr]::Zero) {
                $null = $procObj.CloseMainWindow()
            }
        } catch {}
    }

    $deadline = [DateTime]::UtcNow.AddSeconds(2.5)
    while ([DateTime]::UtcNow -lt $deadline) {
        $left = Get-ProfileBrowserProcesses -TargetProfile $ProfileDir
        if ($left.Count -eq 0) { break }
        Start-Sleep -Milliseconds 150
    }

    $remaining = Get-ProfileBrowserProcesses -TargetProfile $ProfileDir
    foreach ($p in $remaining) {
        try { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue } catch {}
    }
    Start-Sleep -Milliseconds 350
}

function Read-HttpRequest {
    param([System.Net.Sockets.NetworkStream]$Stream)
    $Stream.ReadTimeout = 5000
    $headerBuf = [System.Collections.Generic.List[byte]]::new()
    $prev3 = -1; $prev2 = -1; $prev1 = -1
    $headerDone = $false

    while ($headerBuf.Count -lt 32768) {
        $b = $Stream.ReadByte()
        if ($b -lt 0) { break }
        $headerBuf.Add([byte]$b)
        if ($prev3 -eq 13 -and $prev2 -eq 10 -and $prev1 -eq 13 -and $b -eq 10) {
            $headerDone = $true
            break
        }
        $prev3 = $prev2; $prev2 = $prev1; $prev1 = $b
    }
    if (-not $headerDone -or $headerBuf.Count -eq 0) { return $null }

    $headerText = [System.Text.Encoding]::ASCII.GetString($headerBuf.ToArray())
    $lines = $headerText -split "`r`n"
    $reqLine = $lines[0]
    $contentLength = 0
    foreach ($line in $lines) {
        if ($line -match '^\s*Content-Length\s*:\s*(\d+)\s*$') {
            $contentLength = [int]$matches[1]
        }
    }

    $bodyText = ''
    if ($contentLength -gt 0 -and $contentLength -le 20971520) {
        $bodyBytes = New-Object byte[] $contentLength
        $readTotal = 0
        while ($readTotal -lt $contentLength) {
            $n = $Stream.Read($bodyBytes, $readTotal, ($contentLength - $readTotal))
            if ($n -le 0) { break }
            $readTotal += $n
        }
        $bodyText = [System.Text.Encoding]::UTF8.GetString($bodyBytes, 0, $readTotal)
    }

    return @{
        RequestLine = $reqLine
        Body        = $bodyText
    }
}

function Send-HttpResponse {
    param(
        [System.Net.Sockets.NetworkStream]$Stream,
        [int]$StatusCode = 200,
        [string]$StatusText = 'OK',
        [string]$Body = '',
        [string]$ContentType = 'application/json; charset=utf-8'
    )
    $bodyBytes = $utf8NoBom.GetBytes($Body)
    $hdrText = @(
        "HTTP/1.1 $StatusCode $StatusText",
        "Content-Type: $ContentType",
        "Access-Control-Allow-Origin: *",
        "Access-Control-Allow-Methods: GET, POST, OPTIONS",
        "Access-Control-Allow-Headers: Content-Type",
        "Access-Control-Allow-Private-Network: true",
        "Cache-Control: no-store",
        "Content-Length: $($bodyBytes.Length)",
        "Connection: close",
        "",
        ""
    ) -join "`r`n"
    $hdrBytes = $utf8NoBom.GetBytes($hdrText)
    $Stream.Write($hdrBytes, 0, $hdrBytes.Length)
    if ($bodyBytes.Length -gt 0) {
        $Stream.Write($bodyBytes, 0, $bodyBytes.Length)
    }
    $Stream.Flush()
}

function Get-CurrentVersionSafe {
    $verFile = Join-Path $BaseDir 'Sistem\version.json'
    if (-not (Test-Path $verFile)) { $verFile = Join-Path $BaseDir 'version.json' }
    if (Test-Path $verFile) {
        try {
            $vObj = Get-Content $verFile -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($vObj.version) { return [string]$vObj.version }
        } catch {}
    }
    return ''
}

# Ilk tarayici penceresini BEKLETMEDEN hemen ac
Start-ManagedBrowser

# Eski guncellemelerden kokte kalmis kalabalik dosyalari arka planda temizle (Veri_Profili ve Otomatik_Yedekler dokunulmaz)
if (Test-Path (Join-Path $BaseDir 'Sistem\index.html')) {
    $keepRoot = @('sistemi_baslat.bat', 'sistem', 'veri_profili', 'otomatik_yedekler', '.git', '.github')
    $dropDirs = @('css', 'js', 'assets', 'kaynak_kodlar', 'moduller', 'belgeler', '_arsiv', 'backups', 'backup', 'temp', '__macosx')
    $dropExts = @('.bat', '.vbs', '.ps1', '.exe', '.html', '.htm', '.zip', '.txt', '.md', '.tmp', '.lnk')
    Get-ChildItem -Path $BaseDir -Force -ErrorAction SilentlyContinue | ForEach-Object {
        $nl = $_.Name.ToLowerInvariant()
        if ($keepRoot -contains $nl) { return }
        if ($nl -eq 'sistemi_baslat.bat.new') {
            try { Move-Item -Path $_.FullName -Destination (Join-Path $BaseDir 'Sistemi_Baslat.bat') -Force -ErrorAction SilentlyContinue } catch {}
            return
        }
        if ($_.PSIsContainer) {
            if ($dropDirs -contains $nl) { try { Remove-Item -Path $_.FullName -Recurse -Force -ErrorAction SilentlyContinue } catch {} }
            return
        }
        $extL = $_.Extension.ToLowerInvariant()
        if ($nl -eq 'version.json' -or ($extL -eq '.json' -and $nl -notmatch 'yedek')) {
            try { Remove-Item -Path $_.FullName -Force -ErrorAction SilentlyContinue } catch {}
        } elseif ($extL -eq '.json' -and $nl -match 'yedek') {
            try { Move-Item -Path $_.FullName -Destination (Join-Path $BackupDir $_.Name) -Force -ErrorAction SilentlyContinue } catch {}
        } elseif ($extL -in @('.xlsx', '.xls', '.xlsm')) {
            $arcDir = Join-Path $BaseDir 'Sistem\_Arsiv\kokten_tasinanlar'
            try {
                if (-not (Test-Path $arcDir)) { New-Item -ItemType Directory -Path $arcDir -Force | Out-Null }
                Move-Item -Path $_.FullName -Destination (Join-Path $arcDir $_.Name) -Force -ErrorAction SilentlyContinue
            } catch {}
        } elseif ($dropExts -contains $extL) {
            try { Remove-Item -Path $_.FullName -Force -ErrorAction SilentlyContinue } catch {}
        }
    }
}

# Guncelleme denetimini tarayici acildiktan SONRA sifir pencereli (CreateNoWindow) arka planda baslat
if ($AutoSyncOnStart) {
    $startupUpdater = Join-Path $BaseDir 'Sistem\kaynak_kodlar\AutoUpdate.ps1'
    if (-not (Test-Path $startupUpdater)) { $startupUpdater = Join-Path $BaseDir 'kaynak_kodlar\AutoUpdate.ps1' }
    if (Test-Path $startupUpdater) {
        try {
            $psiUpd = [System.Diagnostics.ProcessStartInfo]::new()
            $psiUpd.FileName = "powershell.exe"
            $psiUpd.Arguments = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$startupUpdater`" -BaseDir `"$BaseDir`" -DirectBatReplace"
            $psiUpd.CreateNoWindow = $true
            $psiUpd.UseShellExecute = $false
            $psiUpd.WindowStyle = [System.Diagnostics.ProcessWindowStyle]::Hidden
            [System.Diagnostics.Process]::Start($psiUpd) | Out-Null
        } catch {}
    }
}
$launchTime = [DateTime]::UtcNow
$lastWatchdog = [DateTime]::UtcNow
$seenBrowserOnce = $false

try {
    while ($true) {
        if ($tcp.Pending()) {
            $client = $tcp.AcceptTcpClient()
            $shouldRelaunch = $false
            try {
                $stream = $client.GetStream()
                $req = Read-HttpRequest -Stream $stream
                if (-not $req) { continue }
                $reqLine = $req.RequestLine

                if ($reqLine -match '^OPTIONS\s+') {
                    Send-HttpResponse -Stream $stream -StatusCode 204 -StatusText 'No Content' -Body ''
                } elseif ($reqLine -match '^(GET|POST)\s+([^\s]+)') {
                    $method = $matches[1]
                    $rawUrl = $matches[2]
                    $parts = $rawUrl.Split('?', 2)
                    $path = $parts[0]
                    $query = if ($parts.Count -gt 1) { $parts[1] } else { '' }

                    $reqToken = ''
                    if ($query -match '(?:^|&)token=([^&]+)') {
                        $reqToken = [System.Uri]::UnescapeDataString($matches[1])
                    }

                    if ($reqToken -ne $Token) {
                        Send-HttpResponse -Stream $stream -StatusCode 403 -StatusText 'Forbidden' -Body '{"ok":false,"error":"Yetkisiz erisim"}'
                    } elseif ($path -eq '/ping' -and $method -eq 'GET') {
                        $localVer = Get-CurrentVersionSafe
                        if (-not $localVer) { $localVer = '1.5.7' }
                        $json = "{`"ok`":true,`"bridge`":`"ready`",`"version`":`"$localVer`",`"backupReady`":true}"
                        Send-HttpResponse -Stream $stream -StatusCode 200 -StatusText 'OK' -Body $json
                    } elseif ($path -eq '/apply-update' -and $method -eq 'POST') {
                        $updater = Join-Path $BaseDir 'Sistem\kaynak_kodlar\AutoUpdate.ps1'
                        if (-not (Test-Path $updater)) { $updater = Join-Path $BaseDir 'kaynak_kodlar\AutoUpdate.ps1' }
                        if (-not (Test-Path $updater)) {
                            Send-HttpResponse -Stream $stream -StatusCode 500 -StatusText 'Error' -Body '{"ok":false,"error":"AutoUpdate.ps1 bulunamadi"}'
                        } else {
                            $oldVer = Get-CurrentVersionSafe
                            $null = & $updater -BaseDir $BaseDir -DirectBatReplace *>&1
                            $newVer = Get-CurrentVersionSafe
                            $applied = ($newVer -and $newVer -ne $oldVer)
                            $appliedStr = if ($applied) { 'true' } else { 'false' }
                            $okJson = "{`"ok`":true,`"applied`":$appliedStr,`"oldVersion`":`"$oldVer`",`"version`":`"$newVer`"}"
                            Send-HttpResponse -Stream $stream -StatusCode 200 -StatusText 'OK' -Body $okJson
                        }
                    } elseif ($path -eq '/save-backup' -and $method -eq 'POST') {
                        if (-not $req.Body) {
                            Send-HttpResponse -Stream $stream -StatusCode 400 -StatusText 'Bad Request' -Body '{"ok":false,"error":"Bos yedek icerigi"}'
                        } else {
                            try {
                                $parsed = $req.Body | ConvertFrom-Json
                                $inHash = if ($parsed.dataHash) { [string]$parsed.dataHash } else { '' }
                                $payloadJson = $req.Body
                                if ($null -ne $parsed.payload) {
                                    $payloadJson = $parsed.payload | ConvertTo-Json -Depth 30
                                }

                                $hashFile = Join-Path $BackupDir '.last_backup_hash'
                                $existingFiles = @(Get-ChildItem -Path $BackupDir -Filter 'Yedek_*.json' -File -ErrorAction SilentlyContinue)
                                $lastHash = if (Test-Path $hashFile) { ([System.IO.File]::ReadAllText($hashFile, $utf8NoBom)).Trim() } else { '' }

                                if ($inHash -and $lastHash -eq $inHash -and $existingFiles.Count -gt 0) {
                                    Send-HttpResponse -Stream $stream -StatusCode 200 -StatusText 'OK' -Body '{"ok":true,"skipped":true,"reason":"no_changes"}'
                                } else {
                                    $stamp = Get-Date -Format 'yyyy-MM-dd_HH-mm-ss'
                                    $fileName = "Yedek_${stamp}.json"
                                    $destFile = Join-Path $BackupDir $fileName
                                    $suffix = 1
                                    while (Test-Path $destFile) {
                                        $fileName = "Yedek_${stamp}_${suffix}.json"
                                        $destFile = Join-Path $BackupDir $fileName
                                        $suffix++
                                    }

                                    [System.IO.File]::WriteAllText($destFile, $payloadJson, $utf8NoBom)
                                    if ($inHash) {
                                        [System.IO.File]::WriteAllText($hashFile, $inHash, $utf8NoBom)
                                    }

                                    # En son 40 saat/tarihli yedegi koru, daha eskileri temizle
                                    $allBackups = @(Get-ChildItem -Path $BackupDir -Filter 'Yedek_*.json' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
                                    if ($allBackups.Count -gt 40) {
                                        $allBackups | Select-Object -Skip 40 | Remove-Item -Force -ErrorAction SilentlyContinue
                                    }

                                    $respObj = @{ ok = $true; saved = $true; file = $fileName; count = ([Math]::Min($allBackups.Count, 40)) } | ConvertTo-Json -Compress
                                    Send-HttpResponse -Stream $stream -StatusCode 200 -StatusText 'OK' -Body $respObj
                                }
                            } catch {
                                Send-HttpResponse -Stream $stream -StatusCode 500 -StatusText 'Error' -Body '{"ok":false,"error":"Yedek yazma hatasi"}'
                            }
                        }
                    } elseif ($path -eq '/list-backups' -and $method -eq 'GET') {
                        $files = @(Get-ChildItem -Path $BackupDir -Filter 'Yedek_*.json' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 20 | ForEach-Object {
                            @{
                                name = $_.Name
                                sizeKb = [math]::Round($_.Length / 1KB, 1)
                                time = $_.LastWriteTime.ToString('dd.MM.yyyy HH:mm:ss')
                            }
                        })
                        $listJson = @{ ok = $true; files = $files } | ConvertTo-Json -Depth 4 -Compress
                        Send-HttpResponse -Stream $stream -StatusCode 200 -StatusText 'OK' -Body $listJson
                    } elseif ($path -eq '/relaunch' -and $method -eq 'POST') {
                        Send-HttpResponse -Stream $stream -StatusCode 200 -StatusText 'OK' -Body '{"ok":true,"relaunching":true}'
                        $shouldRelaunch = $true
                    } else {
                        Send-HttpResponse -Stream $stream -StatusCode 404 -StatusText 'Not Found' -Body '{"ok":false}'
                    }
                } else {
                    Send-HttpResponse -Stream $stream -StatusCode 400 -StatusText 'Bad Request' -Body '{"ok":false}'
                }
            } catch {
            } finally {
                try { $client.Close() } catch {}
            }

            if ($shouldRelaunch) {
                Start-Sleep -Milliseconds 250
                Stop-ManagedBrowser
                Start-ManagedBrowser
                $launchTime = [DateTime]::UtcNow
                $seenBrowserOnce = $false
            }
        } else {
            Start-Sleep -Milliseconds 80
            if (([DateTime]::UtcNow - $lastWatchdog).TotalSeconds -ge 3) {
                $lastWatchdog = [DateTime]::UtcNow
                $active = Get-ProfileBrowserProcesses -TargetProfile $ProfileDir
                if ($active.Count -gt 0) {
                    $seenBrowserOnce = $true
                } elseif ($seenBrowserOnce -or (([DateTime]::UtcNow - $launchTime).TotalSeconds -ge 12)) {
                    # Kullanici program penceresini kapatti; kopruyu temizce sonlandir
                    break
                }
            }
        }
    }
} finally {
    try { $tcp.Stop() } catch {}
}
