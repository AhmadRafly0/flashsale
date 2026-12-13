param (
    [int]$InitialStock = 100,
    [string]$MysqlUser = "root",
    [string]$MysqlPassword = "rootpassword",
    [string]$MysqlCli = "mysql",
    [string]$RedisCli = "memurai-cli" # Ubah ke "redis-cli" jika memakai Redis for Windows portable
)

$ErrorActionPreference = "Stop"

if (-not (Get-Command $MysqlCli -ErrorAction SilentlyContinue)) {
    Write-Host "[ERROR] Perintah '$MysqlCli' tidak ditemukan di PATH!" -ForegroundColor Red
    exit 1
}
if (-not (Get-Command $RedisCli -ErrorAction SilentlyContinue)) {
    Write-Host "[ERROR] Perintah '$RedisCli' tidak ditemukan di PATH!" -ForegroundColor Red
    exit 1
}

Write-Host "=== Mereset State MySQL & Redis Native (Stok Awal: $InitialStock) ===" -ForegroundColor Cyan

# Kirim password lewat environment variable agar mysql.exe tidak mencetak warning ke stderr
$env:MYSQL_PWD = $MysqlPassword

try {
    # 1. Reset MySQL
    $mysqlCmd = "TRUNCATE TABLE orders; INSERT INTO products (id, name, stock) VALUES (1, 'Flash Sale Item A', $InitialStock) ON DUPLICATE KEY UPDATE stock = $InitialStock;"
    & $MysqlCli -h 127.0.0.1 -u $MysqlUser flashsale_db -e "$mysqlCmd"
    if ($LASTEXITCODE -ne 0) {
        throw "Gagal mereset MySQL (exit code: $LASTEXITCODE)."
    }

    # 2. Reset Memurai
    & $RedisCli -h 127.0.0.1 -p 6379 FLUSHDB | Out-Null
    & $RedisCli -h 127.0.0.1 -p 6379 SET flashsale:stock:1 $InitialStock | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "Gagal mereset Redis/Memurai (exit code: $LASTEXITCODE)."
    }

    # 3. Verifikasi State Awal
    Write-Host "`n[Verifikasi State Awal]" -ForegroundColor Green
    & $MysqlCli -h 127.0.0.1 -u $MysqlUser flashsale_db -e "SELECT id, stock FROM products WHERE id = 1; SELECT COUNT(*) AS total_orders FROM orders;"
    $redisStock = & $RedisCli -h 127.0.0.1 -p 6379 GET flashsale:stock:1
    Write-Host "Redis Stock (flashsale:stock:1): $redisStock"
}
finally {
    Remove-Item Env:MYSQL_PWD -ErrorAction SilentlyContinue
}