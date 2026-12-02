param(
    [string]$SourceDir = (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Kurumsal_Yonetim_Sistemi'),
    [string]$GitHubDir = (Join-Path ([Environment]::GetFolderPath('Desktop')) 'GitHub_Yukleme_Paketi'),
    [string]$PortableZip = (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Kurumsal_Yonetim_Sistemi_Portable.zip'),
    [string]$StandaloneOgrenciHtml = (Join-Path (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Yeni klasör (2)') 'ogrenci_takip_paneli.html'),
    [switch]$NoBump
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem

$SourceDir = $SourceDir.TrimEnd('\', '/')
if (-not (Test-Path (Join-Path $SourceDir 'index.html')) -or -not (Test-Path (Join-Path $SourceDir 'version.json'))) {
    throw "Kaynak klasorde index.html veya version.json bulunamadi: $SourceDir"
}

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$verJsonPath = Join-Path $SourceDir 'version.json'
$verRaw = [System.IO.File]::ReadAllText($verJsonPath, [System.Text.Encoding]::UTF8)
$verObj = $verRaw | ConvertFrom-Json
$oldVer = if ($verObj.version) { [string]$verObj.version } else { '1.0.0' }
$verStr = $oldVer

if (-not $NoBump -and $env:KYS_NOBUMP -ne '1') {
    $parts = $oldVer.Split('.')
    if ($parts.Count -ge 3) {
        $patch = 0
        if ([int]::TryParse($parts[2], [ref]$patch)) {
            $verStr = "$($parts[0]).$($parts[1]).$($patch + 1)"
        }
    }
}

if ($verStr -ne $oldVer) {
    $isoDate = (Get-Date).ToString('yyyy-MM-dd')
    $trDate = (Get-Date).ToString('dd.MM.yyyy')

    # 1. version.json guncelle (UTF-8 Turkce karakterleri bozmadan)
    $verUpdated = $verRaw
    $verUpdated = [regex]::Replace($verUpdated, '("version"\s*:\s*")[^"]+(")', "`${1}$verStr`${2}")
    $verUpdated = [regex]::Replace($verUpdated, '("releaseDate"\s*:\s*")[^"]+(")', "`${1}$isoDate`${2}")
    $verUpdated = [regex]::Replace($verUpdated, '("ogrenciVersion"\s*:\s*")[^"]+(")', "`${1}$verStr`${2}")
    $verUpdated = [regex]::Replace($verUpdated, '("ogrenciReleaseDate"\s*:\s*")[^"]+(")', "`${1}$isoDate`${2}")
    [System.IO.File]::WriteAllText($verJsonPath, $verUpdated, $utf8NoBom)

    # 2. js/updater.js guncelle
    $updaterPath = Join-Path $SourceDir 'js\updater.js'
    if (Test-Path $updaterPath) {
        $upRaw = [System.IO.File]::ReadAllText($updaterPath, [System.Text.Encoding]::UTF8)
        $upRaw = [regex]::Replace($upRaw, '(const\s+APP_CURRENT_VERSION\s*=\s*")[^"]+(")', "`${1}$verStr`${2}")
        $upRaw = [regex]::Replace($upRaw, '(const\s+APP_VERSION_DATE\s*=\s*")[^"]+(")', "`${1}$trDate`${2}")
        $upRaw = [regex]::Replace($upRaw, '(const\s+APP_VERSION_TITLE\s*=\s*")v?\d+\.\d+\.\d+', "`${1}v$verStr")
        $upRaw = [regex]::Replace($upRaw, '(version\s*:\s*")\d+\.\d+\.\d+(")', "`${1}$verStr`${2}")
        $upRaw = [regex]::Replace($upRaw, '(releaseDate\s*:\s*")\d{4}-\d{2}-\d{2}(")', "`${1}$isoDate`${2}")
        [System.IO.File]::WriteAllText($updaterPath, $upRaw, $utf8NoBom)
    }

    # 3. index.html guncelle
    $idxPath = Join-Path $SourceDir 'index.html'
    if (Test-Path $idxPath) {
        $idxRaw = [System.IO.File]::ReadAllText($idxPath, [System.Text.Encoding]::UTF8)
        $oldEsc = [regex]::Escape($oldVer)
        $idxRaw = $idxRaw -replace "v$oldEsc", "v$verStr"
        $idxRaw = [regex]::Replace($idxRaw, "runInAppSystemUpdate\('$oldEsc',\s*true\)", "runInAppSystemUpdate('$verStr', true)")
        $idxRaw = [regex]::Replace($idxRaw, "(Mevcut Sürüm:\s*v$([regex]::Escape($verStr))\s*\()\d{2}\.\d{2}\.\d{4}(\))", "`${1}$trDate`${2}")
        [System.IO.File]::WriteAllText($idxPath, $idxRaw, $utf8NoBom)
    }

    # 4. Beni_Oku.txt guncelle
    $readmePath = Join-Path $SourceDir 'Beni_Oku.txt'
    if (Test-Path $readmePath) {
        $rdRaw = [System.IO.File]::ReadAllText($readmePath, [System.Text.Encoding]::UTF8)
        $rdRaw = $rdRaw -replace "v$([regex]::Escape($oldVer))", "v$verStr"
        [System.IO.File]::WriteAllText($readmePath, $rdRaw, $utf8NoBom)
    }

    # 5. Bagimsiz ogrenci_takip_paneli.html guncelle
    if ($StandaloneOgrenciHtml -and (Test-Path $StandaloneOgrenciHtml)) {
        $ogrRaw = [System.IO.File]::ReadAllText($StandaloneOgrenciHtml, [System.Text.Encoding]::UTF8)
        $oldOgrVer = $oldVer
        if ($ogrRaw -match 'const\s+APP_CURRENT_VERSION\s*=\s*"([^"]+)"') { $oldOgrVer = $matches[1] }
        $ogrEsc = [regex]::Escape($oldOgrVer)
        $ogrRaw = $ogrRaw -replace "v$ogrEsc", "v$verStr"
        $ogrRaw = [regex]::Replace($ogrRaw, '(const\s+APP_CURRENT_VERSION\s*=\s*")[^"]+(")', "`${1}$verStr`${2}")
        $ogrRaw = [regex]::Replace($ogrRaw, '(const\s+APP_VERSION_DATE\s*=\s*")[^"]+(")', "`${1}$trDate`${2}")
        $ogrRaw = [regex]::Replace($ogrRaw, "(Mevcut Sürüm:\s*v$([regex]::Escape($verStr))\s*\()\d{2}\.\d{2}\.\d{4}(\))", "`${1}$trDate`${2}")
        [System.IO.File]::WriteAllText($StandaloneOgrenciHtml, $ogrRaw, $utf8NoBom)
    }

    Write-Host "[Surum Yukseltildi] v$oldVer -> v$verStr ($trDate)"
}

$excludedTop = @('veri_profili', 'otomatik_yedekler', '.git', '.github')

if (Test-Path $GitHubDir) {
    Remove-Item -Path $GitHubDir -Recurse -Force
}
New-Item -ItemType Directory -Path $GitHubDir -Force | Out-Null

$allItems = Get-ChildItem -Path $SourceDir -Force
foreach ($entry in $allItems) {
    $lowerName = $entry.Name.ToLowerInvariant()
    if ($excludedTop -contains $lowerName) { continue }
    if ($lowerName.StartsWith('__')) { continue }
    if ($lowerName.EndsWith('.zip') -or $lowerName.EndsWith('.tmp') -or $lowerName.EndsWith('.bat.new')) { continue }

    $destPath = Join-Path $GitHubDir $entry.Name
    if ($entry.PSIsContainer) {
        Copy-Item -Path $entry.FullName -Destination $destPath -Recurse -Force
    } else {
        Copy-Item -Path $entry.FullName -Destination $destPath -Force
    }
}

# Portable ZIP olustur (kurumlarin tek tıkla acmasi icin Kurumsal_Yonetim_Sistemi alt klasoruyle)
$tempStage = Join-Path ([System.IO.Path]::GetTempPath()) ('kys_pkg_' + [Guid]::NewGuid().ToString('N'))
try {
    $stageInner = Join-Path $tempStage 'Kurumsal_Yonetim_Sistemi'
    New-Item -ItemType Directory -Path $stageInner -Force | Out-Null

    Get-ChildItem -Path $GitHubDir -Force | ForEach-Object {
        $dest = Join-Path $stageInner $_.Name
        if ($_.PSIsContainer) {
            Copy-Item -Path $_.FullName -Destination $dest -Recurse -Force
        } else {
            Copy-Item -Path $_.FullName -Destination $dest -Force
        }
    }

    if (Test-Path $PortableZip) {
        Remove-Item -Path $PortableZip -Force
    }
    [System.IO.Compression.ZipFile]::CreateFromDirectory(
        $tempStage,
        $PortableZip,
        [System.IO.Compression.CompressionLevel]::Optimal,
        $false
    )
} finally {
    if (Test-Path $tempStage) {
        Remove-Item -Path $tempStage -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# Bagimsiz Ogrenci Takip Paneli dosyasini ve tasinabilir ZIP paketini hazirla
$StandaloneDir = Split-Path -Path $StandaloneOgrenciHtml -Parent
$OgrenciPortableZip = Join-Path $StandaloneDir 'Ogrenci_Takip_Paneli_Portable.zip'

if ($StandaloneOgrenciHtml -and (Test-Path $StandaloneOgrenciHtml)) {
    Copy-Item -Path $StandaloneOgrenciHtml -Destination (Join-Path $GitHubDir 'ogrenci_takip_paneli.html') -Force

    $ogrTempStage = Join-Path ([System.IO.Path]::GetTempPath()) ('ogr_pkg_' + [Guid]::NewGuid().ToString('N'))
    try {
        $ogrStageInner = Join-Path $ogrTempStage 'Ogrenci_Takip_Paneli'
        New-Item -ItemType Directory -Path $ogrStageInner -Force | Out-Null

        Copy-Item -Path $StandaloneOgrenciHtml -Destination (Join-Path $ogrStageInner 'ogrenci_takip_paneli.html') -Force
        foreach ($extraFile in @('Ogrenci_Panelini_Baslat.bat', 'Ogrenci_Guncelle.ps1', 'Beni_Oku.txt')) {
            $srcExtra = Join-Path $StandaloneDir $extraFile
            if (Test-Path $srcExtra) {
                Copy-Item -Path $srcExtra -Destination (Join-Path $ogrStageInner $extraFile) -Force
            }
        }

        if (Test-Path $OgrenciPortableZip) {
            Remove-Item -Path $OgrenciPortableZip -Force
        }
        [System.IO.Compression.ZipFile]::CreateFromDirectory(
            $ogrTempStage,
            $OgrenciPortableZip,
            [System.IO.Compression.CompressionLevel]::Optimal,
            $false
        )
        Copy-Item -Path $OgrenciPortableZip -Destination (Join-Path $GitHubDir 'Ogrenci_Takip_Paneli_Portable.zip') -Force
    } finally {
        if (Test-Path $ogrTempStage) {
            Remove-Item -Path $ogrTempStage -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

$ghCount = (Get-ChildItem -Path $GitHubDir -File -Recurse).Count
$zipSizeMb = [math]::Round(((Get-Item $PortableZip).Length / 1MB), 2)
$ogrZipSizeKb = if (Test-Path $OgrenciPortableZip) { [math]::Round(((Get-Item $OgrenciPortableZip).Length / 1KB), 1) } else { 0 }

Write-Host ""
Write-Host "========================================================"
Write-Host " [BASARILI] Bulut ve Kurum Paketleri Guncellendi! (v$verStr)"
Write-Host " - GitHub Klasoru     : $GitHubDir ($ghCount dosya)"
Write-Host " - Kurumsal ZIP       : $PortableZip ($zipSizeMb MB)"
Write-Host " - Ogrenci Paneli ZIP : $OgrenciPortableZip ($ogrZipSizeKb KB)"
Write-Host " - Veri_Profili ve Otomatik_Yedekler haric tutuldu."
Write-Host "========================================================"
