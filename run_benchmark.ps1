param (
    [int]$InitialStock = 100,
    [int]$Replications = 3,          # Ubah ke 5 untuk 5 kali replikasi per kombinasi
    [int]$CooldownSeconds = 5,       # Jeda stabilisasi async writer & pembersihan socket TCP
    [switch]$IncludeAsyncS4b         # Tambahkan flag -IncludeAsyncS4b jika ingin menguji S4b juga
)


$ErrorActionPreference = "Stop"


# Daftar skenario resmi
$scenarios = @(
    @{ Code = "s1";  Endpoint = "mysql-naive" },
    @{ Code = "s2";  Endpoint = "mysql-pessimistic" },
    @{ Code = "s3";  Endpoint = "redis-non-atomic" },
    @{ Code = "s4a"; Endpoint = "redis-lua" }
)


if ($IncludeAsyncS4b) {
    $scenarios += @{ Code = "s4b"; Endpoint = "redis-lua-async" }
}


$vuLevels = @(500, 1000, 2500)


if (-not (Test-Path "results")) {
    New-Item -ItemType Directory -Force -Path "results" | Out-Null
}


$timestamp = Get-Date -Format "yyyyMMdd_HHmmss"
$logFile   = "results/audit_log_$timestamp.txt"
"=== BENCHMARK STARTED: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') ===" | Out-File -FilePath $logFile -Encoding utf8


$totalRuns = $scenarios.Count * $vuLevels.Count * $Replications
$currentRun = 0


foreach ($sc in $scenarios) {
    foreach ($vu in $vuLevels) {
        for ($run = 1; $run -le $Replications; $run++) {
            $currentRun++
            $jsonPath = "results/$($sc.Code)_$($vu)vu_run$($run).json"
            $banner   = "=== [$currentRun/$totalRuns] $($sc.Code.ToUpper()) ($($sc.Endpoint)) | $vu VU | Run $run/$Replications ==="


            Write-Host "`n$banner" -ForegroundColor Cyan
            "`n$banner" | Out-File -FilePath $logFile -Append -Encoding utf8


            # 1. Reset State
            .\reset_state.ps1 -InitialStock $InitialStock


            # 2. Jalankan k6 (izinkan exit code != 0 jika ada check gagal akibat 5xx pada S2 beban ekstrem)
            $prevPref = $ErrorActionPreference
            $ErrorActionPreference = "Continue"
            k6 run -e ENDPOINT=$($sc.Endpoint) -e VUS=$vu --summary-export="$jsonPath" load_test.js
            $k6ExitCode = $LASTEXITCODE
            $ErrorActionPreference = $prevPref


            if (-not (Test-Path $jsonPath)) {
                $errMsg = "[WARNING] File JSON tidak terbentuk: $jsonPath (k6 exit code: $k6ExitCode)"
                Write-Host $errMsg -ForegroundColor Red
                $errMsg | Out-File -FilePath $logFile -Append -Encoding utf8
                continue
            }


            # 3. Tunggu stabilisasi (async order writer + pelepasan TCP TIME_WAIT)
            Start-Sleep -Seconds $CooldownSeconds


            # 4. Audit Konsistensi & simpan ke log
            $auditOut = .\audit.ps1 -InitialStock $InitialStock -ScenarioName $($sc.Endpoint) -K6SummaryPath $jsonPath 6>&1
            $auditOut | Tee-Object -FilePath $logFile -Append
        }
    }
}


Write-Host "`n=== SELURUH EKSPERIMEN TAHAP 4 SELESAI! ===" -ForegroundColor Green
Write-Host "File JSON mentah : C:\projects\flashsale\results\"
Write-Host "Log audit lengkap: C:\projects\flashsale\$logFile"
