param (
    [int]$InitialStock = 100,
    [string]$ScenarioName = "redis-lua",
    [int]$Http200Count = -1,
    [string]$K6SummaryPath = "",               # Opsional: path file JSON output --summary-export dari k6
    [string]$MysqlUser = "root",
    [string]$MysqlPassword = "rootpassword",   # <-- GANTI sesuai password root MySQL Anda
    [string]$MysqlCli = "mysql",
    [string]$RedisCli = "memurai-cli"          # <-- GANTI ke "redis-cli" jika memakai Redis portable
)

$ErrorActionPreference = "Stop"

# Validasi ketersediaan CLI di PATH
if (-not (Get-Command $MysqlCli -ErrorAction SilentlyContinue)) {
    Write-Host "[ERROR] Perintah '$MysqlCli' tidak ditemukan di PATH!" -ForegroundColor Red
    exit 1
}
if (-not (Get-Command $RedisCli -ErrorAction SilentlyContinue)) {
    Write-Host "[ERROR] Perintah '$RedisCli' tidak ditemukan di PATH!" -ForegroundColor Red
    exit 1
}

# Opsional: Ambil otomatis Http200Count dari file JSON summary k6 jika -K6SummaryPath diisi
if (-not [string]::IsNullOrWhiteSpace($K6SummaryPath)) {
    if (-not (Test-Path $K6SummaryPath)) {
        Write-Host "[ERROR] File summary k6 tidak ditemukan: $K6SummaryPath" -ForegroundColor Red
        exit 1
    }
    $k6Json = Get-Content -Raw -Path $K6SummaryPath | ConvertFrom-Json
    $m200 = $k6Json.metrics.flashsale_http_200
    if ($null -ne $m200) {
        if ($m200.PSObject.Properties['values']) {
            $Http200Count = [int]$m200.values.count
        } else {
            $Http200Count = [int]$m200.count
        }
    } else {
        $Http200Count = 0
    }
} elseif ($Http200Count -lt 0) {
    $Http200Count = 0
}

Write-Host "=== Audit Konsistensi Pasca-Uji ($ScenarioName) ===" -ForegroundColor Yellow

# Helper fungsi kueri MySQL (memakai $env:MYSQL_PWD, tanpa flag -p dan tanpa 2>$null)
function Invoke-MysqlScalar([string]$Query) {
    $output = (& $MysqlCli -h 127.0.0.1 -u $MysqlUser -N -s flashsale_db -e "$Query") | Out-String
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($output)) {
        Write-Host "[ERROR] Gagal membaca data dari MySQL untuk query: $Query" -ForegroundColor Red
        exit 1
    }
    return [int]($output.Trim())
}

# Kirim password lewat environment variable agar mysql.exe tidak mencetak warning ke stderr
$env:MYSQL_PWD = $MysqlPassword

try {
    # 1. Ambil data dari MySQL
    $mysqlStock      = Invoke-MysqlScalar "SELECT stock FROM products WHERE id = 1;"
    $totalOrders     = Invoke-MysqlScalar "SELECT COUNT(*) FROM orders;"
    $totalQtyOrdered = Invoke-MysqlScalar "SELECT COALESCE(SUM(qty), 0) FROM orders;"

    # 2. Ambil data dari Redis / Memurai
    $redisRaw = (& $RedisCli -h 127.0.0.1 -p 6379 GET flashsale:stock:1) | Out-String
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($redisRaw) -or $redisRaw.Trim() -eq "(nil)") {
        Write-Host "[ERROR] Gagal membaca key 'flashsale:stock:1' dari Redis/Memurai!" -ForegroundColor Red
        exit 1
    }
    $redisStock = [int]($redisRaw.Trim())

    $redisBuyersRaw = (& $RedisCli -h 127.0.0.1 -p 6379 SCARD flashsale:buyers:1) | Out-String
    $redisBuyers    = if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($redisBuyersRaw)) {
        [int]($redisBuyersRaw.Trim())
    } else {
        0
    }

    # 3. Tentukan sisa stok acuan berdasarkan jenis skenario (S1/S2 -> MySQL, S3/S4 -> Redis)
    $isRedisScenario  = $ScenarioName -like "redis*"
    $activeFinalStock = if ($isRedisScenario) { $redisStock } else { $mysqlStock }
    $stockSourceLabel = if ($isRedisScenario) { "Redis" } else { "MySQL" }

    # 4. Hitung 4 Metrik Konsistensi
    $overselling  = [Math]::Max(0, $totalQtyOrdered - $InitialStock)
    $underselling = [Math]::Max(0, $activeFinalStock)
    $syncDiff     = [Math]::Abs($Http200Count - $totalOrders)
    $stockDiff    = [Math]::Abs(($InitialStock - $activeFinalStock) - $totalQtyOrdered)

    # Tentukan status konsistensi akhir
    $isConsistent = ($overselling -eq 0) -and ($underselling -eq 0) -and ($syncDiff -eq 0) -and ($stockDiff -eq 0) -and ($activeFinalStock -ge 0)
    $statusText   = if ($isConsistent) { "KONSISTEN (0 ANOMALI)" } else { "TIDAK KONSISTEN" }
    $statusColor  = if ($isConsistent) { "Green" } else { "Red" }

    # 5. Tampilkan Laporan Audit
    Write-Host "Sumber Stok Acuan    : $stockSourceLabel"
    Write-Host "Stok Awal            : $InitialStock"
    Write-Host "Sisa Stok MySQL      : $mysqlStock"
    Write-Host "Sisa Stok Redis      : $redisStock (Unique Buyers Set: $redisBuyers)"
    Write-Host "Total HTTP 200 (k6)  : $Http200Count"
    Write-Host "Total Row Orders     : $totalOrders (Total Qty: $totalQtyOrdered)"
    Write-Host "--------------------------------------------------"
    Write-Host "Overselling          : $overselling"  -ForegroundColor $(if ($overselling -gt 0)  { "Red" }    else { "Green" })
    Write-Host "Underselling         : $underselling" -ForegroundColor $(if ($underselling -gt 0) { "Yellow" } else { "Green" })
    Write-Host "Anomali Sync (Delta) : $syncDiff"     -ForegroundColor $(if ($syncDiff -gt 0)     { "Red" }    else { "Green" })
    Write-Host "Selisih Stok vs Order: $stockDiff"    -ForegroundColor $(if ($stockDiff -gt 0)    { "Red" }    else { "Green" })
    Write-Host "--------------------------------------------------"
    Write-Host "Status Konsistensi   : $statusText"   -ForegroundColor $statusColor
}
finally {
    Remove-Item Env:MYSQL_PWD -ErrorAction SilentlyContinue
}