param (
    [string]$ResultsDir = "results",
    [string]$AuditLogPath = "results\audit_console_log.txt",
    [string]$RawCsvPath = "results\rekap_mentah_per_run.csv",
    [string]$SummaryCsvPath = "results\rekap_statistik_summary.csv"
)

$ErrorActionPreference = "Stop"

function Get-K6MetricValues($metricsObj, [string]$metricName) {
    if ($null -eq $metricsObj) { return $null }
    $prop = $metricsObj.PSObject.Properties[$metricName]
    if ($null -eq $prop -or $null -eq $prop.Value) { return $null }
    $val = $prop.Value
    if ($val.PSObject.Properties['values']) { return $val.values }
    return $val
}

function Get-MetricNumber($metricValues, [string]$fieldName, [double]$defaultVal = 0) {
    if ($null -eq $metricValues) { return $defaultVal }
    $prop = $metricValues.PSObject.Properties[$fieldName]
    if ($null -eq $prop -or $null -eq $prop.Value) { return $defaultVal }
    return [double]$prop.Value
}

function Get-MeanStd([double[]]$values) {
    if ($null -eq $values -or $values.Count -eq 0) {
        return @{ Mean = $null; Std = $null }
    }
    $n = $values.Count
    $sum = 0.0
    foreach ($v in $values) { $sum += $v }
    $mean = $sum / $n

    if ($n -le 1) {
        return @{ Mean = [math]::Round($mean, 2); Std = 0.0 }
    }
    $sqSum = 0.0
    foreach ($v in $values) { $sqSum += [math]::Pow(($v - $mean), 2) }
    $std = [math]::Sqrt($sqSum / ($n - 1))

    return @{
        Mean = [math]::Round($mean, 2)
        Std  = [math]::Round($std, 2)
    }
}

# --- 1. Parse Log Audit Konsistensi ---
$auditMap = @{}
if (Test-Path $AuditLogPath) {
    $currentData = $null
    $lines = Get-Content -Path $AuditLogPath

    foreach ($rawLine in $lines) {
        $line = ($rawLine -replace '[\x00\uFEFF\uFFFD]', '').Trim()
        if ([string]::IsNullOrWhiteSpace($line)) { continue }

        # Cocokkan berbagai variasi header:
        # "=== [1/36] S1 (mysql-naive) | 500 VU | Run 1/3 ===" atau "=== [S1] ... ==="
        if ($line -match '^===\s*(?:\[\d+/\d+\]\s*)?\[?(S\d+[A-Z]?)\]?.*?\|\s*(\d+)\s*VU\s*\|\s*Run\s*(\d+)/\d+\s*===$') {
            $scKey  = $Matches[1].ToUpper()
            $vuKey  = [int]$Matches[2]
            $runKey = [int]$Matches[3]

            $currentData = @{
                Source       = ""
                InitialStock = 100
                MysqlStock   = $null
                RedisStock   = $null
                TotalOrders  = $null
                Overselling  = $null
                Underselling = $null
                SyncDelta    = $null
                StockDelta   = $null
                Status       = ""
            }

            $auditMap["$scKey|$vuKey|$runKey"] = $currentData
            # Alias otomatis S4 <-> S4A agar cocok dengan nama file JSON s4a_*.json
            if ($scKey -eq "S4")  { $auditMap["S4A|$vuKey|$runKey"] = $currentData }
            if ($scKey -eq "S4A") { $auditMap["S4|$vuKey|$runKey"]  = $currentData }
            continue
        }

        if ($null -eq $currentData) { continue }

        if ($line -match 'Sumber Stok Acuan\s*:\s*(\S+)')          { $currentData.Source       = $Matches[1].Trim() }
        elseif ($line -match 'Stok Awal\s*:\s*(-?\d+)')            { $currentData.InitialStock = [int]$Matches[1] }
        elseif ($line -match 'Sisa Stok MySQL\s*:\s*(-?\d+)')      { $currentData.MysqlStock   = [int]$Matches[1] }
        elseif ($line -match 'Sisa Stok Redis\s*:\s*(-?\d+)')      { $currentData.RedisStock   = [int]$Matches[1] }
        elseif ($line -match 'Total Row Orders\s*:\s*(\d+)')       { $currentData.TotalOrders  = [int]$Matches[1] }
        elseif ($line -match 'Overselling\s*:\s*(\d+)')            { $currentData.Overselling  = [int]$Matches[1] }
        elseif ($line -match 'Underselling\s*:\s*(\d+)')           { $currentData.Underselling = [int]$Matches[1] }
        elseif ($line -match 'Anomali Sync \(Delta\)\s*:\s*(\d+)') { $currentData.SyncDelta    = [int]$Matches[1] }
        elseif ($line -match 'Selisih Stok vs Order\s*:\s*(\d+)')  { $currentData.StockDelta   = [int]$Matches[1] }
        elseif ($line -match 'Status Konsistensi\s*:\s*(.+)$')     { $currentData.Status       = $Matches[1].Trim() }
    }

    Write-Host "Berhasil memuat $($auditMap.Count) kunci audit dari $AuditLogPath" -ForegroundColor Cyan
    if ($auditMap.Count -eq 0) {
        Write-Host "[DIAGNOSTIK] 5 baris pertama yang mengandung '===' di log:" -ForegroundColor Yellow
        $lines | Where-Object { $_ -match '===' } | Select-Object -First 5 | ForEach-Object { Write-Host "  $_" }
    }
} else {
    Write-Host "[WARNING] File log audit tidak ditemukan di $AuditLogPath." -ForegroundColor Yellow
}

# --- 2. Parse Seluruh File JSON Output k6 ---
$jsonFiles = Get-ChildItem -Path $ResultsDir -Filter "*.json" -ErrorAction SilentlyContinue
if (-not $jsonFiles -or $jsonFiles.Count -eq 0) {
    Write-Host "[ERROR] Tidak ditemukan file JSON k6 di folder '$ResultsDir'!" -ForegroundColor Red
    exit 1
}

$rawRows = @()
$unmatchedKeys = @()

foreach ($file in $jsonFiles) {
    if ($file.BaseName -notmatch '^(s\d+[a-z]?)_(\d+)vu_run(\d+)$') {
        continue
    }

    $scenario = $Matches[1].ToUpper()
    $vu       = [int]$Matches[2]
    $run      = [int]$Matches[3]
    $key      = "$scenario|$vu|$run"

    $json = Get-Content -Raw -Path $file.FullName | ConvertFrom-Json
    $m    = $json.metrics

    $m200     = Get-K6MetricValues $m 'flashsale_http_200'
    $m409     = Get-K6MetricValues $m 'flashsale_http_409'
    $m5xx     = Get-K6MetricValues $m 'flashsale_http_5xx'
    $mNet0    = Get-K6MetricValues $m 'flashsale_net_err_0'
    $mReused  = Get-K6MetricValues $m 'flashsale_tcp_reused'
    $mBuyDur  = Get-K6MetricValues $m 'flashsale_buy_duration'
    $mElapsed = Get-K6MetricValues $m 'flashsale_buy_elapsed_ms'
    $mReqs    = Get-K6MetricValues $m 'http_reqs'
    $mHttpDur = Get-K6MetricValues $m 'http_req_duration'

    $http200   = [int](Get-MetricNumber $m200    'count' 0)
    $http409   = [int](Get-MetricNumber $m409    'count' 0)
    $http5xx   = [int](Get-MetricNumber $m5xx    'count' 0)
    $netErr0   = [int](Get-MetricNumber $mNet0   'count' 0)
    $tcpReused = [int](Get-MetricNumber $mReused 'count' 0)

    $err5xxPct = [math]::Round(($http5xx / $vu) * 100.0, 2)
    $netErrPct = [math]::Round(($netErr0 / $vu) * 100.0, 2)

    $durSource = if ($null -ne $mBuyDur) { $mBuyDur } else { $mHttpDur }
    $avgMs = [math]::Round((Get-MetricNumber $durSource 'avg'   0), 2)
    $p95Ms = [math]::Round((Get-MetricNumber $durSource 'p(95)' 0), 2)
    $p99Ms = [math]::Round((Get-MetricNumber $durSource 'p(99)' 0), 2)

    $elapsedMaxMs = Get-MetricNumber $mElapsed 'max' 0
    if ($elapsedMaxMs -gt 0) {
        $rps = [math]::Round($vu / ($elapsedMaxMs / 1000.0), 2)
    } else {
        $rps = [math]::Round((Get-MetricNumber $mReqs 'rate' 0), 2)
    }

    $audit        = $auditMap[$key]
    $initialStock = 100
    $finalStock   = $null
    $totalOrders  = $null
    $overselling  = $null
    $underselling = $null
    $syncDelta    = $null
    $stockDelta   = $null

    if ($null -ne $audit) {
        $initialStock = $audit.InitialStock
        $finalStock   = if ($audit.Source -eq 'Redis') { $audit.RedisStock } else { $audit.MysqlStock }
        $totalOrders  = $audit.TotalOrders
        $overselling  = $audit.Overselling
        $underselling = $audit.Underselling
        $syncDelta    = $audit.SyncDelta
        $stockDelta   = $audit.StockDelta
    } else {
        $unmatchedKeys += $key
    }

    $rawRows += [PSCustomObject]@{
        Scenario      = $scenario
        VU            = $vu
        Run           = $run
        InitialStock  = $initialStock
        FinalStock    = $finalStock
        HTTP_200      = $http200
        HTTP_409      = $http409
        HTTP_5xx      = $http5xx
        Net_Err_0     = $netErr0
        TCP_Reused    = $tcpReused
        Error_5xx_Pct = $err5xxPct
        Net_Err_Pct   = $netErrPct
        Total_Orders  = $totalOrders
        Overselling   = $overselling
        Underselling  = $underselling
        Sync_Delta    = $syncDelta
        Stock_Delta   = $stockDelta
        RPS           = $rps
        Avg_ms        = $avgMs
        P95_ms        = $p95Ms
        P99_ms        = $p99Ms
    }
}

if ($unmatchedKeys.Count -gt 0) {
    Write-Host "[DIAGNOSTIK] $($unmatchedKeys.Count) file JSON tidak menemukan pasangan audit. Contoh key JSON: $($unmatchedKeys[0..([Math]::Min(2, $unmatchedKeys.Count-1))] -join ', ')" -ForegroundColor Yellow
}

$rawRows = $rawRows | Sort-Object Scenario, VU, Run
$rawRows | Export-Csv -Path $RawCsvPath -NoTypeInformation -Encoding UTF8
Write-Host "Rekap mentah ($($rawRows.Count) baris) tersimpan di: $RawCsvPath" -ForegroundColor Green

# --- 3. Agregasi Statistik (Mean & StdDev) per Skenario & Level VU ---
$summaryRows = @()
$groups = $rawRows | Group-Object Scenario, VU

foreach ($g in $groups) {
    $items = $g.Group
    $first = $items[0]

    $sFinal   = Get-MeanStd (@($items | Where-Object { $null -ne $_.FinalStock }   | ForEach-Object { [double]$_.FinalStock }))
    $s200     = Get-MeanStd (@($items | ForEach-Object { [double]$_.HTTP_200 }))
    $sOrders  = Get-MeanStd (@($items | Where-Object { $null -ne $_.Total_Orders } | ForEach-Object { [double]$_.Total_Orders }))
    $sOver    = Get-MeanStd (@($items | Where-Object { $null -ne $_.Overselling }  | ForEach-Object { [double]$_.Overselling }))
    $sUnder   = Get-MeanStd (@($items | Where-Object { $null -ne $_.Underselling } | ForEach-Object { [double]$_.Underselling }))
    $sSync    = Get-MeanStd (@($items | Where-Object { $null -ne $_.Sync_Delta }   | ForEach-Object { [double]$_.Sync_Delta }))
    $sErr5xx  = Get-MeanStd (@($items | ForEach-Object { [double]$_.Error_5xx_Pct }))
    $sNetErr  = Get-MeanStd (@($items | ForEach-Object { [double]$_.Net_Err_Pct }))
    $sRps     = Get-MeanStd (@($items | ForEach-Object { [double]$_.RPS }))
    $sAvg     = Get-MeanStd (@($items | ForEach-Object { [double]$_.Avg_ms }))
    $sP95     = Get-MeanStd (@($items | ForEach-Object { [double]$_.P95_ms }))
    $sP99     = Get-MeanStd (@($items | ForEach-Object { [double]$_.P99_ms }))

    $isConsistent = ($null -ne $sOver.Mean) -and ($sOver.Mean -eq 0) -and ($sUnder.Mean -eq 0) -and ($sSync.Mean -eq 0)
    $statusLabel  = if ($null -eq $sOver.Mean) { "AUDIT KOSONG" } elseif ($isConsistent) { "Konsisten" } else { "Tidak Konsisten" }

    $summaryRows += [PSCustomObject]@{
        Scenario          = $first.Scenario
        VU                = $first.VU
        Runs              = $items.Count
        FinalStock_Mean   = $sFinal.Mean
        HTTP200_Mean      = $s200.Mean
        Orders_Mean       = $sOrders.Mean
        Overselling_Mean  = $sOver.Mean
        Overselling_Std   = $sOver.Std
        Underselling_Mean = $sUnder.Mean
        SyncDelta_Mean    = $sSync.Mean
        Status            = $statusLabel
        Error5xx_Pct_Mean = $sErr5xx.Mean
        NetErr_Pct_Mean   = $sNetErr.Mean
        RPS_Mean          = $sRps.Mean
        RPS_Std           = $sRps.Std
        Avg_ms_Mean       = $sAvg.Mean
        Avg_ms_Std        = $sAvg.Std
        P95_ms_Mean       = $sP95.Mean
        P95_ms_Std        = $sP95.Std
        P99_ms_Mean       = $sP99.Mean
        P99_ms_Std        = $sP99.Std
    }
}

$summaryRows = $summaryRows | Sort-Object Scenario, VU
$summaryRows | Export-Csv -Path $SummaryCsvPath -NoTypeInformation -Encoding UTF8
Write-Host "Rekap statistik ringkas tersimpan di: $SummaryCsvPath" -ForegroundColor Green

Write-Host "`n=== RINGKASAN STATISTIK EKSPERIMEN ===" -ForegroundColor Yellow
$summaryRows | Select-Object Scenario, VU, Runs, FinalStock_Mean, Orders_Mean, Overselling_Mean, Status, Error5xx_Pct_Mean, NetErr_Pct_Mean, RPS_Mean, Avg_ms_Mean, P95_ms_Mean, P99_ms_Mean |
    Format-Table -AutoSize