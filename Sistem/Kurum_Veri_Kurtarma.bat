@echo off
chcp 65001 >nul
title Kurumsal Yonetim Sistemi - Veri Kurtarma Araci
set "TARGET_ARG=%~1"
set "SELF_BAT=%~f0"
set "BAT_DIR=%~dp0"
if "%BAT_DIR:~-1%"=="\" set "BAT_DIR=%BAT_DIR:~0,-1%"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$c = [System.IO.File]::ReadAllText($env:SELF_BAT, [System.Text.Encoding]::UTF8); $m = '# ===PS_' + 'START==='; $i = $c.IndexOf($m); if ($i -lt 0) { exit 1 }; $sb = [ScriptBlock]::Create($c.Substring($i)); & $sb -BatDir $env:BAT_DIR -CustomTarget $env:TARGET_ARG"
echo.
if not defined KYS_NOPAUSE pause
exit /b
# ===PS_START===
param(
    [string]$BatDir = "",
    [string]$CustomTarget = ""
)

$ErrorActionPreference = "Continue"

Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.IO;
using System.Text;

public static class KysLevelDbRecovery
{
    public static byte[] DecompressSnappy(byte[] src, int offset, int length)
    {
        if (src == null || offset < 0 || length <= 0 || offset + length > src.Length) return null;
        int end = offset + length;
        int pos = offset;
        int uncompressedLen = ReadVarint(src, ref pos, end);
        if (uncompressedLen < 0 || uncompressedLen > 64 * 1024 * 1024) return null;

        byte[] dst = new byte[uncompressedLen];
        int dPos = 0;

        while (pos < end)
        {
            byte tag = src[pos++];
            int type = tag & 0x03;
            if (type == 0)
            {
                int len = (tag >> 2);
                if (len < 60) { len += 1; }
                else
                {
                    int extraBytes = len - 59;
                    if (pos + extraBytes > end) return null;
                    len = 0;
                    for (int i = 0; i < extraBytes; i++) len |= (src[pos++] << (8 * i));
                    len += 1;
                }
                if (pos + len > end || dPos + len > dst.Length) return null;
                Buffer.BlockCopy(src, pos, dst, dPos, len);
                pos += len;
                dPos += len;
            }
            else
            {
                int copyLen = 0;
                int copyOff = 0;
                if (type == 1)
                {
                    if (pos >= end) return null;
                    copyLen = ((tag >> 2) & 0x07) + 4;
                    copyOff = ((tag & 0xe0) << 3) | src[pos++];
                }
                else if (type == 2)
                {
                    if (pos + 2 > end) return null;
                    copyLen = (tag >> 2) + 1;
                    copyOff = src[pos] | (src[pos + 1] << 8);
                    pos += 2;
                }
                else
                {
                    if (pos + 4 > end) return null;
                    copyLen = (tag >> 2) + 1;
                    copyOff = src[pos] | (src[pos + 1] << 8) | (src[pos + 2] << 16) | (src[pos + 3] << 24);
                    pos += 4;
                }
                if (copyOff <= 0 || copyOff > dPos || dPos + copyLen > dst.Length) return null;
                for (int i = 0; i < copyLen; i++)
                {
                    dst[dPos] = dst[dPos - copyOff];
                    dPos++;
                }
            }
        }
        return dst;
    }

    private static int ReadVarint(byte[] src, ref int pos, int end)
    {
        int result = 0;
        int shift = 0;
        while (pos < end && shift < 35)
        {
            byte b = src[pos++];
            result |= (b & 0x7F) << shift;
            if ((b & 0x80) == 0) return result;
            shift += 7;
        }
        return -1;
    }

    private static uint ReadVarintU32(byte[] src, ref int pos, int end)
    {
        uint result = 0;
        int shift = 0;
        while (pos < end && shift < 35)
        {
            byte b = src[pos++];
            result |= (uint)(b & 0x7F) << shift;
            if ((b & 0x80) == 0) return result;
            shift += 7;
        }
        return 0;
    }

    private static ulong ReadVarintU64(byte[] src, ref int pos, int end)
    {
        ulong result = 0;
        int shift = 0;
        while (pos < end && shift < 70)
        {
            byte b = src[pos++];
            result |= (ulong)(b & 0x7F) << shift;
            if ((b & 0x80) == 0) return result;
            shift += 7;
        }
        return 0;
    }

    public static List<string[]> ParseDirectory(string leveldbDir)
    {
        var all = new List<string[]>();
        if (string.IsNullOrEmpty(leveldbDir) || !Directory.Exists(leveldbDir)) return all;

        var files = new List<FileInfo>();
        try
        {
            foreach (var f in new DirectoryInfo(leveldbDir).GetFiles("*.ldb")) files.Add(f);
            foreach (var f in new DirectoryInfo(leveldbDir).GetFiles("*.log")) files.Add(f);
        }
        catch { return all; }

        files.Sort((a, b) => string.Compare(a.Name, b.Name, StringComparison.OrdinalIgnoreCase));

        foreach (var fi in files)
        {
            byte[] bytes = SafeReadAllBytes(fi.FullName);
            if (bytes == null || bytes.Length == 0) continue;

            if (fi.Extension.Equals(".ldb", StringComparison.OrdinalIgnoreCase))
                all.AddRange(ParseLdbFile(bytes));
            else if (fi.Extension.Equals(".log", StringComparison.OrdinalIgnoreCase))
                all.AddRange(ParseWalLogFile(bytes));
        }
        return all;
    }

    private static byte[] SafeReadAllBytes(string path)
    {
        try
        {
            using (var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
            using (var ms = new MemoryStream())
            {
                fs.CopyTo(ms);
                return ms.ToArray();
            }
        }
        catch { return null; }
    }

    public static List<string[]> ParseWalLogFile(byte[] logBytes)
    {
        var entries = new List<string[]>();
        if (logBytes == null || logBytes.Length < 7) return entries;

        const int BlockSize = 32768;
        int blockOffset = 0;
        var assembled = new MemoryStream();

        while (blockOffset < logBytes.Length)
        {
            int blockEnd = Math.Min(blockOffset + BlockSize, logBytes.Length);
            int pos = blockOffset;
            while (pos + 7 <= blockEnd)
            {
                int len = logBytes[pos + 4] | (logBytes[pos + 5] << 8);
                byte recType = logBytes[pos + 6];
                pos += 7;
                if (len < 0 || pos + len > blockEnd || recType == 0) break;

                if (recType == 1)
                {
                    ParseWriteBatch(logBytes, pos, len, entries);
                }
                else if (recType == 2)
                {
                    assembled.SetLength(0);
                    assembled.Write(logBytes, pos, len);
                }
                else if (recType == 3)
                {
                    assembled.Write(logBytes, pos, len);
                }
                else if (recType == 4)
                {
                    assembled.Write(logBytes, pos, len);
                    byte[] batch = assembled.ToArray();
                    ParseWriteBatch(batch, 0, batch.Length, entries);
                    assembled.SetLength(0);
                }
                pos += len;
            }
            blockOffset += BlockSize;
        }
        return entries;
    }

    private static void ParseWriteBatch(byte[] data, int offset, int length, List<string[]> entries)
    {
        int end = offset + length;
        int pos = offset + 12;
        if (pos > end) return;
        while (pos < end)
        {
            byte opType = data[pos++];
            uint kLen = ReadVarintU32(data, ref pos, end);
            if (pos + (int)kLen > end) break;
            byte[] rawKey = new byte[(int)kLen];
            Buffer.BlockCopy(data, pos, rawKey, 0, (int)kLen);
            pos += (int)kLen;

            string keyStr = DecodeStorageKey(rawKey);
            if (opType == 1)
            {
                uint vLen = ReadVarintU32(data, ref pos, end);
                if (pos + (int)vLen > end) break;
                byte[] rawVal = new byte[(int)vLen];
                Buffer.BlockCopy(data, pos, rawVal, 0, (int)vLen);
                pos += (int)vLen;
                if (!string.IsNullOrEmpty(keyStr))
                {
                    entries.Add(new string[] { keyStr, DecodeStorageValue(rawVal) ?? "" });
                }
            }
            else if (opType == 0)
            {
                if (!string.IsNullOrEmpty(keyStr))
                {
                    entries.Add(new string[] { keyStr, null });
                }
            }
            else break;
        }
    }

    public static List<string[]> ParseLdbFile(byte[] fileBytes)
    {
        var entries = new List<string[]>();
        if (fileBytes == null || fileBytes.Length < 48) return entries;

        ulong magic = BitConverter.ToUInt64(fileBytes, fileBytes.Length - 8);
        if (magic != 0xdb4775248b80fb57UL) return entries;

        int fPos = fileBytes.Length - 48;
        ulong metaOff = ReadVarintU64(fileBytes, ref fPos, fileBytes.Length - 8);
        ulong metaSize = ReadVarintU64(fileBytes, ref fPos, fileBytes.Length - 8);
        ulong idxOff = ReadVarintU64(fileBytes, ref fPos, fileBytes.Length - 8);
        ulong idxSize = ReadVarintU64(fileBytes, ref fPos, fileBytes.Length - 8);

        byte[] idxBlock = ReadBlock(fileBytes, (int)idxOff, (int)idxSize);
        if (idxBlock == null) return entries;

        var blockHandles = ParseDataBlock(idxBlock);
        foreach (var kv in blockHandles)
        {
            byte[] handleBytes = kv.Item2;
            int hPos = 0;
            ulong bOff = ReadVarintU64(handleBytes, ref hPos, handleBytes.Length);
            ulong bSize = ReadVarintU64(handleBytes, ref hPos, handleBytes.Length);
            byte[] dataBlock = ReadBlock(fileBytes, (int)bOff, (int)bSize);
            if (dataBlock == null) continue;
            var kvs = ParseDataBlock(dataBlock);
            foreach (var item in kvs)
            {
                byte[] rawFull = item.Item1;
                if (rawFull.Length <= 8) continue;
                byte recType = rawFull[rawFull.Length - 8];
                byte[] payloadKey = new byte[rawFull.Length - 8];
                Buffer.BlockCopy(rawFull, 0, payloadKey, 0, payloadKey.Length);
                string key = DecodeStorageKey(payloadKey);
                if (string.IsNullOrEmpty(key)) continue;
                if (recType == 0)
                    entries.Add(new string[] { key, null });
                else
                    entries.Add(new string[] { key, DecodeStorageValue(item.Item2) ?? "" });
            }
        }
        return entries;
    }

    private static byte[] ReadBlock(byte[] fileBytes, int offset, int size)
    {
        if (offset < 0 || size <= 0 || offset + size + 5 > fileBytes.Length) return null;
        byte compType = fileBytes[offset + size];
        if (compType == 0)
        {
            byte[] raw = new byte[size];
            Buffer.BlockCopy(fileBytes, offset, raw, 0, size);
            return raw;
        }
        else if (compType == 1)
        {
            return DecompressSnappy(fileBytes, offset, size);
        }
        return null;
    }

    private static List<Tuple<byte[], byte[]>> ParseDataBlock(byte[] block)
    {
        var result = new List<Tuple<byte[], byte[]>>();
        if (block == null || block.Length < 4) return result;
        int numRestarts = BitConverter.ToInt32(block, block.Length - 4);
        if (numRestarts <= 0 || block.Length < 4 + numRestarts * 4) return result;
        int limit = block.Length - 4 - numRestarts * 4;

        int pos = 0;
        byte[] lastKey = new byte[0];
        while (pos < limit)
        {
            uint shared = ReadVarintU32(block, ref pos, limit);
            uint nonShared = ReadVarintU32(block, ref pos, limit);
            uint valLen = ReadVarintU32(block, ref pos, limit);
            if (pos + (int)nonShared + (int)valLen > limit) break;
            if ((int)shared > lastKey.Length) break;

            byte[] fullKey = new byte[(int)shared + (int)nonShared];
            if (shared > 0) Buffer.BlockCopy(lastKey, 0, fullKey, 0, (int)shared);
            if (nonShared > 0) Buffer.BlockCopy(block, pos, fullKey, (int)shared, (int)nonShared);
            pos += (int)nonShared;

            byte[] val = new byte[(int)valLen];
            if (valLen > 0) Buffer.BlockCopy(block, pos, val, 0, (int)valLen);
            pos += (int)valLen;

            lastKey = fullKey;
            result.Add(Tuple.Create(fullKey, val));
        }
        return result;
    }

    private static string DecodeStorageKey(byte[] payload)
    {
        if (payload == null || payload.Length == 0) return "";
        if (payload[0] == (byte)'_')
        {
            int sepIdx = Array.IndexOf(payload, (byte)0);
            if (sepIdx > 0 && sepIdx + 2 <= payload.Length)
            {
                string origin = Encoding.UTF8.GetString(payload, 1, sepIdx - 1);
                byte enc = payload[sepIdx + 1];
                int kOff = sepIdx + 2;
                int kLen = payload.Length - kOff;
                string kName = (enc == 0) ? Encoding.Unicode.GetString(payload, kOff, kLen) : Encoding.GetEncoding(28591).GetString(payload, kOff, kLen);
                return origin + "|" + kName;
            }
        }
        return Encoding.UTF8.GetString(payload);
    }

    private static string DecodeStorageValue(byte[] payload)
    {
        if (payload == null || payload.Length == 0) return "";
        if (payload.Length == 1 && (payload[0] == 0 || payload[0] == 1)) return "";
        byte enc = payload[0];
        if (enc == 0) return Encoding.Unicode.GetString(payload, 1, payload.Length - 1);
        if (enc == 1) return Encoding.GetEncoding(28591).GetString(payload, 1, payload.Length - 1);
        return Encoding.UTF8.GetString(payload);
    }
}
"@

Write-Host "=================================================================" -ForegroundColor Cyan
Write-Host "  KURUMSAL YONETIM SISTEMI - ARKA PLAN VERI KURTARMA ARACI" -ForegroundColor Cyan
Write-Host "=================================================================" -ForegroundColor Cyan
Write-Host ""

$targetKeys = @(
    'portal_kurum', 'portal_master_pwd', 'alacak_db', 'okul_v25_db',
    'app_personnel', 'app_changes', 'app_payments', 'app_social_labels',
    'app_borclar', 'app_borc_odemeler', 'portal_auto_backups_history'
)

$candidates = New-Object System.Collections.Generic.List[string]
$seenPaths = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)

function Add-CandidateLevelDbPath {
    param([string]$LdbPath)
    if (-not $LdbPath -or -not (Test-Path $LdbPath)) { return }
    $canon = [System.IO.Path]::GetFullPath($LdbPath).TrimEnd('\', '/')
    if ($seenPaths.Add($canon)) {
        $candidates.Add($canon)
    }
}

function Add-LevelDbSearchRoot {
    param([string]$RootPath)
    if (-not $RootPath -or -not (Test-Path $RootPath)) { return }
    $canonRoot = [System.IO.Path]::GetFullPath($RootPath).TrimEnd('\', '/')
    if ((Split-Path $canonRoot -Leaf) -ieq "leveldb") {
        Add-CandidateLevelDbPath $canonRoot
        return
    }
    Add-CandidateLevelDbPath (Join-Path $canonRoot "Default\Local Storage\leveldb")
    Add-CandidateLevelDbPath (Join-Path $canonRoot "Local Storage\leveldb")
    Get-ChildItem -Path $canonRoot -Directory -ErrorAction SilentlyContinue | ForEach-Object {
        Add-CandidateLevelDbPath (Join-Path $_.FullName "Local Storage\leveldb")
        Add-CandidateLevelDbPath (Join-Path $_.FullName "Default\Local Storage\leveldb")
    }
}

if ($CustomTarget -and (Test-Path $CustomTarget)) {
    Write-Host "[Ozel Hedef] Taraniyor: $CustomTarget" -ForegroundColor Yellow
    Add-LevelDbSearchRoot $CustomTarget
}

if ($BatDir) {
    Add-LevelDbSearchRoot (Join-Path $BatDir "Veri_Profili")
    $parentBat = Split-Path -Path $BatDir -Parent
    if ($parentBat) {
        Add-LevelDbSearchRoot (Join-Path $parentBat "Veri_Profili")
        Add-LevelDbSearchRoot $parentBat
    }
    Add-LevelDbSearchRoot $BatDir
}

$desktop = [Environment]::GetFolderPath('Desktop')
$docs = [Environment]::GetFolderPath('MyDocuments')
$downloads = Join-Path $env:USERPROFILE "Downloads"

foreach ($base in @($desktop, $docs, $downloads)) {
    if (Test-Path $base) {
        Get-ChildItem -Path $base -Directory -ErrorAction SilentlyContinue | Where-Object {
            $_.Name -match 'Kurumsal|Ogrenci|Veri_Profili|Yeni klas'
        } | ForEach-Object {
            Add-LevelDbSearchRoot (Join-Path $_.FullName "Veri_Profili")
            Add-LevelDbSearchRoot $_.FullName
        }
    }
}

Add-LevelDbSearchRoot (Join-Path $env:LOCALAPPDATA "Microsoft\Edge\User Data")
Add-LevelDbSearchRoot (Join-Path $env:LOCALAPPDATA "Google\Chrome\User Data")
Add-LevelDbSearchRoot (Join-Path $env:LOCALAPPDATA "BraveSoftware\Brave-Browser\User Data")

# Also check existing JSON backup files on Desktop/Downloads/Documents/Otomatik_Yedekler
$jsonHits = New-Object System.Collections.Generic.List[string]
foreach ($dir in @($desktop, $downloads, $docs, (Join-Path $BatDir "Otomatik_Yedekler"))) {
    if ($dir -and (Test-Path $dir)) {
        Get-ChildItem -Path $dir -Filter "*.json" -File -ErrorAction SilentlyContinue | Where-Object {
            $_.Name -match 'Kurumsal|Yedek|Ogrenci|Personel|Alacak|Borc|Backup'
        } | ForEach-Object {
            $jsonHits.Add($_.FullName)
        }
    }
}

Write-Host "Bulunan LevelDB profil sayisi: $($candidates.Count)" -ForegroundColor Gray
if ($jsonHits.Count -gt 0) {
    Write-Host ""
    Write-Host "[!] Diskte hazir JSON yedek dosyalari bulundu:" -ForegroundColor Green
    $jsonHits | ForEach-Object { Write-Host "  -> $_" -ForegroundColor Green }
}

$stamp = Get-Date -Format "yyyyMMdd_HHmmss"
$outFolder = Join-Path $desktop "Kurtarilan_Veriler_$stamp"
$exportedCount = 0

foreach ($ldbDir in $candidates) {
    $entries = [KysLevelDbRecovery]::ParseDirectory($ldbDir)
    if (-not $entries -or $entries.Count -eq 0) { continue }

    # Group by origin while keeping last non-null value AND also keeping last-known deleted snapshot fallback
    $byOrigin = @{}
    $lastNonEmptyByOriginKey = @{}

    foreach ($pair in $entries) {
        $fullKey = [string]$pair[0]
        $val = $pair[1]
        $pipe = $fullKey.IndexOf('|')
        if ($pipe -le 0) { continue }
        $origin = $fullKey.Substring(0, $pipe)
        $kName = $fullKey.Substring($pipe + 1)
        if ($targetKeys -notcontains $kName) { continue }

        if (-not $byOrigin.ContainsKey($origin)) { $byOrigin[$origin] = @{} }
        if ($null -ne $val -and $val.Trim() -ne "") {
            $byOrigin[$origin][$kName] = $val
            $lastNonEmptyByOriginKey["$origin|$kName"] = $val
        } else {
            # Even if overwritten/deleted later, keep previous copy in fallback map
            $byOrigin[$origin].Remove($kName)
        }
    }

    # Include origins from fallback if all keys were cleared
    foreach ($fk in $lastNonEmptyByOriginKey.Keys) {
        $pipe = $fk.IndexOf('|')
        $origin = $fk.Substring(0, $pipe)
        $kName = $fk.Substring($pipe + 1)
        if (-not $byOrigin.ContainsKey($origin)) { $byOrigin[$origin] = @{} }
        if (-not $byOrigin[$origin].ContainsKey($kName)) {
            $byOrigin[$origin][$kName] = $lastNonEmptyByOriginKey[$fk]
        }
    }

    foreach ($origin in $byOrigin.Keys) {
        $map = $byOrigin[$origin]
        if ($map.Count -eq 0) { continue }

        $parseSafe = {
            param($raw)
            if (-not $raw) { return $null }
            try { return ($raw | ConvertFrom-Json) } catch { return $null }
        }

        $kurumObj  = & $parseSafe $map['portal_kurum']
        $alacakObj = & $parseSafe $map['alacak_db']
        $okulObj   = & $parseSafe $map['okul_v25_db']
        $persObj   = & $parseSafe $map['app_personnel']
        $chgObj    = & $parseSafe $map['app_changes']
        $payObj    = & $parseSafe $map['app_payments']
        $lblObj    = & $parseSafe $map['app_social_labels']
        $borcObj   = & $parseSafe $map['app_borclar']
        $bPayObj   = & $parseSafe $map['app_borc_odemeler']
        $histObj   = & $parseSafe $map['portal_auto_backups_history']

        $ogrCount = if ($okulObj -and $okulObj.ogrenciler) { @($okulObj.ogrenciler).Count } else { 0 }
        $odemeCount = if ($okulObj -and $okulObj.odemeler) { @($okulObj.odemeler).Count } else { 0 }
        $alCount  = if ($alacakObj -and $alacakObj.alacaklar) { @($alacakObj.alacaklar).Count } else { 0 }
        $prCount  = if ($persObj) { @($persObj).Count } else { 0 }
        $brCount  = if ($borcObj) { @($borcObj).Count } else { 0 }
        $kName    = if ($kurumObj -and $kurumObj.name) { [string]$kurumObj.name } else { "(Bilinmeyen Kurum)" }

        if (($ogrCount + $odemeCount + $alCount + $prCount + $brCount) -eq 0 -and -not $histObj) { continue }

        $exportedCount++
        if (-not (Test-Path $outFolder)) { New-Item -ItemType Directory -Path $outFolder -Force | Out-Null }

        Write-Host ""
        Write-Host "[$exportedCount] KAYIT BULUNDU!" -ForegroundColor Green
        Write-Host "    Profil : $ldbDir"
        Write-Host "    Kaynak : $origin"
        Write-Host "    Kurum  : $kName | Ogrenci: $ogrCount (Tahsilat: $odemeCount) | Personel: $prCount | Alacak: $alCount | Borc: $brCount" -ForegroundColor White

        $payload = [ordered]@{
            exportedAt       = (Get-Date).ToString("o")
            system           = "Kurumsal_Yonetim_Sistemi"
            version          = "5.0-recovery"
            recoveredFrom    = $ldbDir
            recoveredOrigin  = $origin
            kurumInfo        = $kurumObj
            master_pwd       = if ($map['portal_master_pwd']) { [string]$map['portal_master_pwd'] } else { "1234" }
            alacak_db        = $alacakObj
            okul_v25_db      = $okulObj
            app_personnel    = $persObj
            app_changes      = $chgObj
            app_payments     = $payObj
            app_social_labels = if ($lblObj) { $lblObj } else { @{} }
            app_borclar      = $borcObj
            app_borc_odemeler = $bPayObj
        }

        $safeKurum = ($kName -replace '[^a-zA-Z0-9_-]', '_')
        $outFile = Join-Path $outFolder "Kurtarilan_Yedek_${exportedCount}_${safeKurum}.json"
        $jsonOut = $payload | ConvertTo-Json -Depth 20
        [System.IO.File]::WriteAllText($outFile, $jsonOut, [System.Text.UTF8Encoding]::new($false))
        Write-Host "    Kaydedildi -> $outFile" -ForegroundColor Cyan

        # If portal_auto_backups_history exists inside LevelDB, also extract each snapshot!
        if ($histObj) {
            $hIdx = 0
            foreach ($snap in @($histObj)) {
                if ($snap -and $snap.data) {
                    $hIdx++
                    $snapPayload = [ordered]@{
                        exportedAt        = if ($snap.timestamp) { $snap.timestamp } else { (Get-Date).ToString("o") }
                        system            = "Kurumsal_Yonetim_Sistemi"
                        version           = "5.0-recovery-snapshot"
                        kurumInfo         = & $parseSafe $snap.data.portal_kurum
                        master_pwd        = if ($map['portal_master_pwd']) { [string]$map['portal_master_pwd'] } else { "1234" }
                        alacak_db         = & $parseSafe $snap.data.alacak_db
                        okul_v25_db       = & $parseSafe $snap.data.okul_v25_db
                        app_personnel     = & $parseSafe $snap.data.app_personnel
                        app_changes       = & $parseSafe $snap.data.app_changes
                        app_payments      = & $parseSafe $snap.data.app_payments
                        app_borclar       = & $parseSafe $snap.data.app_borclar
                        app_borc_odemeler = & $parseSafe $snap.data.app_borc_odemeler
                    }
                    $snapFile = Join-Path $outFolder "Kurtarilan_OtomatikSnapshot_${exportedCount}_${hIdx}.json"
                    [System.IO.File]::WriteAllText($snapFile, ($snapPayload | ConvertTo-Json -Depth 20), [System.Text.UTF8Encoding]::new($false))
                    Write-Host "    Ek Otomatik Snapshot ($($snap.displayDate)) -> $snapFile" -ForegroundColor Cyan
                }
            }
        }
    }
}

Write-Host ""
Write-Host "=================================================================" -ForegroundColor Cyan
if ($exportedCount -gt 0) {
    Write-Host " [TAMAMLANDI] Toplam $exportedCount farkli kayit kaynagi bulundu!" -ForegroundColor Green
    Write-Host " Klasor: $outFolder" -ForegroundColor Green
    Write-Host " Geri yuklemek icin: Kurumsal Yonetim Sistemi -> Ayarlar ->" -ForegroundColor Yellow
    Write-Host " 'Yedek Dosyasi Sec (.JSON Geri Yukle)' kismindan dosyayi secin." -ForegroundColor Yellow
} else {
    Write-Host " [BILGI] Hicbir tarayici profilinde kurtarilabilir kayit bulunamadi." -ForegroundColor Red
    Write-Host " Eger farkli bir USB veya klasor varsa, o klasoru bu .bat dosyasinin uzerine surukleyin." -ForegroundColor Yellow
}
Write-Host "=================================================================" -ForegroundColor Cyan
