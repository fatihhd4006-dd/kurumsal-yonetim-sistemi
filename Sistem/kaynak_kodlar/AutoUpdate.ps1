param(
    [Parameter(Mandatory = $true)]
    [string]$BaseDir,
    [switch]$DirectBatReplace
)

$ErrorActionPreference = "Stop"

# GitHub Kaynak Ayarlari
$GitHubUser   = "fatihhd4006-dd"
$GitHubRepo   = "kurumsal-yonetim-sistemi"
$GitHubBranch = "main"

$BaseDir = $BaseDir.TrimEnd('\', '/')
$Nonce = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
$ManifestUrl = "https://raw.githubusercontent.com/$GitHubUser/$GitHubRepo/$GitHubBranch/version.json?t=$Nonce"
$DefaultZipUrl = "https://github.com/$GitHubUser/$GitHubRepo/archive/refs/heads/$GitHubBranch.zip"

try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls11 -bor [Net.SecurityProtocolType]::Tls
} catch {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
}

function Compare-SemVer {
    param([string]$RemoteVer, [string]$LocalVer)
    $rClean = ($RemoteVer -replace '[^0-9.]', '').Split('.', [System.StringSplitOptions]::RemoveEmptyEntries)
    $lClean = ($LocalVer -replace '[^0-9.]', '').Split('.', [System.StringSplitOptions]::RemoveEmptyEntries)
    $max = [Math]::Max($rClean.Count, $lClean.Count)
    for ($i = 0; $i -lt $max; $i++) {
        $r = 0; $l = 0
        if ($i -lt $rClean.Count) { [void][int]::TryParse($rClean[$i], [ref]$r) }
        if ($i -lt $lClean.Count) { [void][int]::TryParse($lClean[$i], [ref]$l) }
        if ($r -gt $l) { return 1 }
        if ($r -lt $l) { return -1 }
    }
    return 0
}

function Get-HttpUtf8Text {
    param([string]$Url, [int]$TimeoutMs = 4000)
    $req = [System.Net.HttpWebRequest]::Create($Url)
    $req.Method = "GET"
    $req.Timeout = $TimeoutMs
    $req.ReadWriteTimeout = $TimeoutMs
    $req.UserAgent = "KurumsalYonetimUpdater/1.5"
    $req.CachePolicy = New-Object System.Net.Cache.RequestCachePolicy([System.Net.Cache.RequestCacheLevel]::NoCacheNoStore)
    $resp = $req.GetResponse()
    try {
        $stream = $resp.GetResponseStream()
        $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::UTF8)
        try {
            return $reader.ReadToEnd()
        } finally {
            $reader.Dispose()
            $stream.Dispose()
        }
    } finally {
        $resp.Close()
    }
}

function Download-FileWithTimeout {
    param([string]$Url, [string]$DestPath, [int]$TimeoutMs = 30000)
    $req = [System.Net.HttpWebRequest]::Create($Url)
    $req.Method = "GET"
    $req.Timeout = $TimeoutMs
    $req.ReadWriteTimeout = $TimeoutMs
    $req.AllowAutoRedirect = $true
    $req.UserAgent = "KurumsalYonetimUpdater/1.5"
    $resp = $req.GetResponse()
    try {
        $inStream = $resp.GetResponseStream()
        $outStream = [System.IO.File]::Create($DestPath)
        try {
            $inStream.CopyTo($outStream)
        } finally {
            $outStream.Dispose()
            $inStream.Dispose()
        }
    } finally {
        $resp.Close()
    }
}

function Invoke-KurumRootCleanup {
    param([string]$RootDir)
    if (-not $RootDir -or -not (Test-Path $RootDir)) { return }
    # Sadece bu 4 ana oge (ve varsa .git/.github) kokte kalir:
    # Sistemi_Baslat.bat, Sistem\, Veri_Profili\, Otomatik_Yedekler\
    $keepExact = @("sistemi_baslat.bat", "sistem", "veri_profili", "otomatik_yedekler", ".git", ".github")
    $legacyDirs = @("css", "js", "assets", "kaynak_kodlar", "moduller", "belgeler", "_arsiv", "backups", "backup", "temp", "__macosx")
    $legacyExts = @(".bat", ".vbs", ".ps1", ".exe", ".html", ".htm", ".zip", ".txt", ".md", ".tmp", ".lnk")

    $backupDir = Join-Path $RootDir "Otomatik_Yedekler"
    $archiveRoot = Join-Path $RootDir "Sistem\_Arsiv\kokten_tasinanlar"

    Get-ChildItem -Path $RootDir -Force -ErrorAction SilentlyContinue | ForEach-Object {
        $nameLower = $_.Name.ToLowerInvariant()
        if ($keepExact -contains $nameLower) { return }

        if ($nameLower -eq "sistemi_baslat.bat.new") {
            try { Move-Item -Path $_.FullName -Destination (Join-Path $RootDir "Sistemi_Baslat.bat") -Force -ErrorAction SilentlyContinue } catch {}
            return
        }

        if ($_.PSIsContainer) {
            if ($legacyDirs -contains $nameLower) {
                try { Remove-Item -Path $_.FullName -Recurse -Force -ErrorAction SilentlyContinue } catch {}
            }
            return
        }

        $extLower = $_.Extension.ToLowerInvariant()
        if ($nameLower -eq "version.json" -or ($extLower -eq ".json" -and $nameLower -notmatch 'yedek')) {
            try { Remove-Item -Path $_.FullName -Force -ErrorAction SilentlyContinue } catch {}
            return
        }
        if ($extLower -eq ".json" -and $nameLower -match 'yedek') {
            try {
                if (-not (Test-Path $backupDir)) { New-Item -ItemType Directory -Path $backupDir -Force | Out-Null }
                Move-Item -Path $_.FullName -Destination (Join-Path $backupDir $_.Name) -Force -ErrorAction SilentlyContinue
            } catch {}
            return
        }
        if ($extLower -in @(".xlsx", ".xls", ".xlsm")) {
            try {
                if (-not (Test-Path $archiveRoot)) { New-Item -ItemType Directory -Path $archiveRoot -Force | Out-Null }
                Move-Item -Path $_.FullName -Destination (Join-Path $archiveRoot $_.Name) -Force -ErrorAction SilentlyContinue
            } catch {}
            return
        }
        if ($legacyExts -contains $extLower) {
            try { Remove-Item -Path $_.FullName -Force -ErrorAction SilentlyContinue } catch {}
        }
    }
}

$tempZip = Join-Path ([System.IO.Path]::GetTempPath()) ("kys_upd_" + [Guid]::NewGuid().ToString("N") + ".zip")
$tempExtract = Join-Path ([System.IO.Path]::GetTempPath()) ("kys_ext_" + [Guid]::NewGuid().ToString("N"))

try {
    # Kok klasor sadeleştirmesi HER calismada (guncel olsa bile) uygulanir
    if (Test-Path (Join-Path $BaseDir "Sistem\index.html")) {
        Invoke-KurumRootCleanup -RootDir $BaseDir
    }

    # 1. Yerel surum bilgisini oku (Sistem\version.json veya kok version.json)
    $localVer = "1.0.0"
    $localVerPath = Join-Path $BaseDir "Sistem\version.json"
    if (-not (Test-Path $localVerPath)) {
        $localVerPath = Join-Path $BaseDir "version.json"
    }
    if (Test-Path $localVerPath) {
        try {
            $localObj = Get-Content -Path $localVerPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($localObj.version) { $localVer = [string]$localObj.version }
        } catch {}
    }

    # 2. GitHub uzerinden uzak version.json kontrolu (max 4 sn)
    $remoteText = Get-HttpUtf8Text -Url $ManifestUrl -TimeoutMs 4000
    $remoteObj = $remoteText | ConvertFrom-Json
    if (-not $remoteObj -or -not $remoteObj.version) {
        exit 0
    }

    $remoteVer = [string]$remoteObj.version
    if ((Compare-SemVer -RemoteVer $remoteVer -LocalVer $localVer) -le 0) {
        Write-Host "[Guncelleme] Sisteminiz guncel (v$localVer)."
        exit 0
    }

    Write-Host "[Guncelleme] Yeni surum bulundu: v$remoteVer (Mevcut: v$localVer)"
    Write-Host "[Guncelleme] Guncel dosyalar indiriliyor, verileriniz (Veri_Profili) korunuyor..."

    $zipUrl = $DefaultZipUrl
    if ($remoteObj.downloadUrl -and ([string]$remoteObj.downloadUrl).Trim() -ne "") {
        $zipUrl = ([string]$remoteObj.downloadUrl).Trim()
    }

    # 3. ZIP paketini indir ve ayikla
    Download-FileWithTimeout -Url $zipUrl -DestPath $tempZip -TimeoutMs 35000
    if (-not (Test-Path $tempZip) -or ((Get-Item $tempZip).Length -lt 10240)) {
        Write-Host "[Guncelleme] Indirilen paket dogrulanamadi, yerel surum aciliyor."
        exit 0
    }

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [System.IO.Compression.ZipFile]::ExtractToDirectory($tempZip, $tempExtract)

    # 4. Ayiklanan klasorde once duzenli Sistem\ yapisini ara, yoksa eski kok yapiya bak
    $appRoot = $null
    $isStructuredSistem = $false
    $candidates = @($tempExtract) + (Get-ChildItem -Path $tempExtract -Directory -Recurse | Select-Object -ExpandProperty FullName)
    foreach ($dir in $candidates) {
        if ((Test-Path (Join-Path $dir "Sistem\index.html")) -and (Test-Path (Join-Path $dir "Sistem\version.json"))) {
            $appRoot = $dir
            $isStructuredSistem = $true
            break
        }
    }
    if (-not $appRoot) {
        foreach ($dir in $candidates) {
            if ((Test-Path (Join-Path $dir "index.html")) -and (Test-Path (Join-Path $dir "version.json"))) {
                $appRoot = $dir
                break
            }
        }
    }

    if (-not $appRoot) {
        Write-Host "[Guncelleme] Paket icinde uygulama dosyalari bulunamadi, atlandi."
        exit 0
    }

    # 5. Kurum verilerini (Veri_Profili ve Otomatik_Yedekler) ASLA ezmeden guncelle
    $protectedTopEntries = @("veri_profili", "otomatik_yedekler", ".git", ".github", "_arsiv")
    $deferredFiles = @()
    $targetSistemDir = Join-Path $BaseDir "Sistem"
    if (-not (Test-Path $targetSistemDir)) { New-Item -ItemType Directory -Path $targetSistemDir -Force | Out-Null }

    if ($isStructuredSistem) {
        # Yeni duzenli yapi: Sistem\ icerigini $BaseDir\Sistem\ altina ve Sistemi_Baslat.bat'i koke yaz
        $srcSistemDir = Join-Path $appRoot "Sistem"
        $sistemFiles = Get-ChildItem -Path $srcSistemDir -File -Recurse
        foreach ($file in $sistemFiles) {
            $relPath = $file.FullName.Substring($srcSistemDir.Length).TrimStart('\', '/')
            $topSeg = (($relPath -split '[\\/]')[0]).ToLowerInvariant()
            if ($protectedTopEntries -contains $topSeg) { continue }
            if ($relPath -match '\.zip$') { continue }

            if ($relPath.ToLowerInvariant() -eq "version.json") {
                $deferredFiles += @{ src = $file.FullName; dst = (Join-Path $targetSistemDir "version.json") }
                continue
            }

            $destFile = Join-Path $targetSistemDir $relPath
            $destDir = Split-Path -Path $destFile -Parent
            if (-not (Test-Path $destDir)) { New-Item -ItemType Directory -Path $destDir -Force | Out-Null }
            try { Copy-Item -Path $file.FullName -Destination $destFile -Force } catch {}
        }

        $batSrc = Join-Path $appRoot "Sistemi_Baslat.bat"
        if (Test-Path $batSrc) {
            $batDest = if ($DirectBatReplace) { Join-Path $BaseDir "Sistemi_Baslat.bat" } else { Join-Path $BaseDir "Sistemi_Baslat.bat.new" }
            try { Copy-Item -Path $batSrc -Destination $batDest -Force } catch {}
        }

        # Eski surumlerden kokte kalan tum gereksiz dosya/klasorleri sadele (Veri_Profili ve Otomatik_Yedekler korunur)
        Invoke-KurumRootCleanup -RootDir $BaseDir
    } else {
        $allFiles = Get-ChildItem -Path $appRoot -File -Recurse
        foreach ($file in $allFiles) {
            $relPath = $file.FullName.Substring($appRoot.Length).TrimStart('\', '/')
            $topSeg = (($relPath -split '[\\/]')[0]).ToLowerInvariant()
            if ($protectedTopEntries -contains $topSeg) { continue }
            if ($relPath -match '\.zip$') { continue }

            if ($relPath.ToLowerInvariant() -eq "version.json") {
                $deferredFiles += @{ src = $file.FullName; dst = (Join-Path $targetSistemDir "version.json") }
                continue
            }
            if ($relPath.ToLowerInvariant() -eq "sistemi_baslat.bat") {
                $batDest = if ($DirectBatReplace) { Join-Path $BaseDir "Sistemi_Baslat.bat" } else { Join-Path $BaseDir "Sistemi_Baslat.bat.new" }
                try { Copy-Item -Path $file.FullName -Destination $batDest -Force } catch {}
                continue
            }

            $destFile = Join-Path $targetSistemDir $relPath
            $destDir = Split-Path -Path $destFile -Parent
            if (-not (Test-Path $destDir)) { New-Item -ItemType Directory -Path $destDir -Force | Out-Null }
            try { Copy-Item -Path $file.FullName -Destination $destFile -Force } catch {}
        }
    }

    foreach ($df in $deferredFiles) {
        try { Copy-Item -Path $df.src -Destination $df.dst -Force } catch {}
    }

    Write-Host "[BASARILI] Sistem v$remoteVer surumune guncellendi! Verileriniz korundu."
    Start-Sleep -Milliseconds 900
} catch {
    # Internet yoksa veya sunucuya erisilemiyorsa sistemi bekletmeden baslat
    Write-Host "[Bilgi] Cevrimdisi mod: Guncelleme kontrolu atlandi, mevcut surum aciliyor."
} finally {
    if (Test-Path $tempZip) { Remove-Item -Path $tempZip -Force -ErrorAction SilentlyContinue }
    if (Test-Path $tempExtract) { Remove-Item -Path $tempExtract -Recurse -Force -ErrorAction SilentlyContinue }
}
