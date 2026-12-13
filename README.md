# Flash Sale High-Concurrency Experiment (Spring Boot + MySQL + Redis)

Project ini adalah simulasi & benchmark sistem **Flash Sale** untuk membandingkan **konsistensi stok** (*overselling / underselling*) dan **performa** (*throughput* & *tail latency* p95/p99) pada kondisi trafik serentak (*high-concurrency / thundering herd*) menggunakan **Spring Boot 4.2 (Java 25 + Virtual Threads)**, **MySQL 8.0**, dan **Redis / Memurai**.

## Skenario yang Diuji

| Kode | Endpoint | Strategi | Karakteristik |
| :--- | :--- | :--- | :--- |
| **S1** | `POST /api/v1/buy/mysql-naive` | MySQL `SELECT` → validasi di aplikasi → `UPDATE` | Rentan *race condition* & *overselling* (TOCTOU) |
| **S2** | `POST /api/v1/buy/mysql-pessimistic` | MySQL `SELECT ... FOR UPDATE` (`@Transactional`) | Konsisten (0 *overselling*), tetapi *row-lock contention* tinggi |
| **S3** | `POST /api/v1/buy/redis-non-atomic` | Redis `GET` → validasi di aplikasi → `DECRBY` | Cepat (*in-memory*), tetapi tetap *overselling* karena non-atomik |
| **S4a** | `POST /api/v1/buy/redis-lua` | Redis **Lua Script** atomik (`EVALSHA`) + insert order **sinkron** ke MySQL | Konsisten (0 *overselling*), 1 user maks 1 transaksi, throughput tinggi |
| **S4b** | `POST /api/v1/buy/redis-lua-async` | Redis **Lua Script** atomik (`EVALSHA`) + insert order **asinkron** via thread pool | Konsisten di Redis, latensi paling rendah (eventual persistence ke MySQL) |

---

## Prasyarat (Prerequisites)

### Wajib (untuk menjalankan aplikasi)
1. **Java JDK 25** — sesuai konfigurasi `<java.version>25</java.version>` di `pom.xml`.
   - Verifikasi dengan `java -version`.
   - *Catatan: Maven tidak perlu di-install secara terpisah karena project sudah menyertakan Maven Wrapper (`mvnw.cmd` / `mvnw`).*
2. **MySQL 8.0** — berjalan di `127.0.0.1:3306` (pastikan CLI `mysql` tersedia di `PATH` jika ingin memakai skrip otomasi).
3. **Redis** atau **Memurai** (Redis-compatible native untuk Windows) — berjalan di `127.0.0.1:6379` (pastikan CLI `memurai-cli` atau `redis-cli` tersedia di `PATH`).

### Opsional (untuk load testing, rekap CSV, dan grafik)
4. **Grafana k6** — untuk menjalankan *load test* (`load_test.js`).
   - Windows (winget): `winget install k6 --source winget`
   - Windows (Chocolatey): `choco install k6`
   - macOS (Homebrew): `brew install k6`
5. **PowerShell** — Windows PowerShell 5.1 atau PowerShell 7+ (untuk skrip `.ps1`).
6. **Python 3** — dengan pustaka `pandas`, `numpy`, dan `matplotlib` (untuk `plot_charts.py`).

---

## Panduan Setup Step-by-Step

### Langkah 1: Clone Repository

```bash
git clone https://github.com/AhmadRafly0/flashsale.git
cd flashsale
```

---

### Langkah 2: Setup Database MySQL

1. Pastikan layanan **MySQL 8.0** sedang berjalan di `127.0.0.1:3306`.
2. *(Direkomendasikan untuk benchmark beban tinggi)* Atur `max_connections = 300` pada file konfigurasi MySQL (`my.ini` di Windows atau `my.cnf` di Linux/macOS), lalu restart layanan MySQL. Konfigurasi HikariCP di aplikasi memakai `maximum-pool-size: 100`.
3. Masuk ke MySQL CLI (`mysql -u root -p`) lalu jalankan skrip SQL berikut untuk membuat database, tabel, dan data produk awal:

```sql
CREATE DATABASE IF NOT EXISTS flashsale_db;
USE flashsale_db;

CREATE TABLE IF NOT EXISTS products (
    id BIGINT PRIMARY KEY,
    name VARCHAR(255) NOT NULL,
    stock INT NOT NULL
) ENGINE=InnoDB;

CREATE TABLE IF NOT EXISTS orders (
    id BIGINT AUTO_INCREMENT PRIMARY KEY,
    user_id VARCHAR(100) NOT NULL,
    product_id BIGINT NOT NULL,
    qty INT NOT NULL,
    scenario VARCHAR(50) NOT NULL,
    created_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP
) ENGINE=InnoDB;

INSERT INTO products (id, name, stock)
VALUES (1, 'Flash Sale Item A', 100)
ON DUPLICATE KEY UPDATE stock = 100;
```

> **Catatan Penting:**
> - Kolom `stock` sengaja menggunakan `INT` (*signed*, **bukan** `UNSIGNED`) agar skenario **S1 (`mysql-naive`)** dapat mendemonstrasikan fenomena *overselling* hingga stok bernilai minus tanpa terhenti oleh error SQL.
> - Tabel `orders` sengaja tidak diberi *foreign key constraint* ke `products` agar tidak menimbulkan *shared lock* tambahan pada baris produk saat pengujian konkurensi tinggi.

---

### Langkah 3: Setup Redis / Memurai

Pastikan server Redis/Memurai aktif di `127.0.0.1:6379` (tanpa password).

- **Opsi A — Windows Native (Memurai):**
  1. Install & jalankan service **Memurai**.
  2. Set stok awal di Redis:
     ```powershell
     memurai-cli -h 127.0.0.1 -p 6379 SET flashsale:stock:1 100
     ```

- **Opsi B — Redis (Linux / macOS / WSL / Docker):**
  1. Jalankan Redis lokal atau via Docker:
     ```bash
     docker run -d --name flashsale-redis -p 6379:6379 redis:7
     ```
  2. Set stok awal di Redis:
     ```bash
     redis-cli -h 127.0.0.1 -p 6379 SET flashsale:stock:1 100
     ```

---

### Langkah 4: Sesuaikan Konfigurasi Kredensial

1. Buka file `src/main/resources/application.yml` dan sesuaikan `username` serta `password` MySQL Anda:

```yaml
spring:
  datasource:
    url: jdbc:mysql://127.0.0.1:3306/flashsale_db?useSSL=false&allowPublicKeyRetrieval=true&serverTimezone=Asia/Jakarta
    username: root
    password: rootpassword    # <-- Ganti sesuai password MySQL Anda
```

2. Jika Anda ingin menjalankan skrip otomasi PowerShell (`reset_state.ps1`, `audit.ps1`, `run_benchmark.ps1`), sesuaikan juga nilai parameter default berikut di bagian atas file **`reset_state.ps1`** dan **`audit.ps1`**:
   - `$MysqlUser` (default: `"root"`)
   - `$MysqlPassword` (default: `"rootpassword"`)
   - `$RedisCli` (default: `"memurai-cli"` — ubah ke `"redis-cli"` jika menggunakan Redis biasa)

---

### Langkah 5: Build & Jalankan Aplikasi Spring Boot

#### Cara 1 — Langsung via Maven Wrapper (Development)

**Windows (PowerShell / CMD):**
```powershell
.\mvnw.cmd spring-boot:run
```

**Linux / macOS:**
```bash
./mvnw spring-boot:run
```

#### Cara 2 — Build JAR lalu Jalankan (Disarankan untuk Benchmark)

```powershell
# Windows
.\mvnw.cmd clean package -DskipTests
java -jar target/flashsale-0.0.1-SNAPSHOT.jar
```

```bash
# Linux / macOS
./mvnw clean package -DskipTests
java -jar target/flashsale-0.0.1-SNAPSHOT.jar
```

#### Verifikasi Aplikasi Berjalan

Buka terminal baru dan uji endpoint health check:

```bash
curl http://127.0.0.1:8080/api/v1/ping
```

Jika berhasil, respons yang keluar adalah:

```text
pong
```

---

### Langkah 6: Uji Coba Endpoint Pembelian Secara Manual

Format JSON payload untuk semua endpoint `/api/v1/buy/*`:

```json
{
  "user_id": "user-1",
  "product_id": 1,
  "qty": 1
}
```

**Contoh via `curl`:**
```bash
curl -X POST http://127.0.0.1:8080/api/v1/buy/redis-lua \
  -H "Content-Type: application/json" \
  -d '{"user_id":"user-1","product_id":1,"qty":1}'
```

**Contoh via PowerShell:**
```powershell
Invoke-RestMethod -Method Post `
  -Uri "http://127.0.0.1:8080/api/v1/buy/redis-lua" `
  -ContentType "application/json" `
  -Body '{"user_id":"user-1","product_id":1,"qty":1}'
```

**Kemungkinan Respons HTTP:**
- `200 OK` (`SUCCESS`) — Pembelian berhasil.
- `409 Conflict` (`OUT_OF_STOCK`) — Stok habis atau tidak mencukupi.
- `409 Conflict` (`ALREADY_PURCHASED`) — User sudah pernah membeli produk ini (khusus `redis-lua` & `redis-lua-async`).
- `404 Not Found` (`NOT_FOUND`) — Produk tidak ditemukan di MySQL/Redis.
- `400 Bad Request` (`BAD_REQUEST`) — Payload tidak valid.

---

### Langkah 7: Menjalankan Load Test & Benchmark (k6)

Pastikan aplikasi Spring Boot tetap berjalan di port `8080`.

> **Khusus Windows PowerShell:** Jika muncul error *execution policy* saat menjalankan file `.ps1`, aktifkan izin sementara untuk sesi terminal saat ini:
> ```powershell
> Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
> ```

#### Opsi A — Menjalankan 1 Skenario Secara Manual

1. **Reset state MySQL & Redis** ke stok awal `100`:
   ```powershell
   .\reset_state.ps1 -InitialStock 100
   ```
   *(Anda bisa override parameter jika belum mengedit default-nya, misalnya: `.\reset_state.ps1 -InitialStock 100 -MysqlPassword "pass_anda" -RedisCli "redis-cli"`).*

2. **Jalankan load test k6** (contoh: skenario `redis-lua` dengan `500` Virtual Users):
   ```powershell
   k6 run -e ENDPOINT=redis-lua -e VUS=500 --summary-export="results/manual_run.json" load_test.js
   ```
   Nilai `ENDPOINT` yang tersedia: `mysql-naive`, `mysql-pessimistic`, `redis-non-atomic`, `redis-lua`, `redis-lua-async`.

3. **Audit konsistensi data** pasca-uji:
   ```powershell
   .\audit.ps1 -InitialStock 100 -ScenarioName "redis-lua" -K6SummaryPath "results/manual_run.json"
   ```

#### Opsi B — Menjalankan Seluruh Rangkaian Benchmark Otomatis

Skrip `run_benchmark.ps1` akan otomatis menjalankan kombinasi **4 skenario** (`s1`, `s2`, `s3`, `s4a`) × **3 level beban** (`500`, `1000`, `2500` VU) × **3 replikasi** (= 36 run), lengkap dengan reset state, cooldown, dan audit konsistensi di setiap run.

```powershell
# Pastikan default $MysqlPassword & $RedisCli di reset_state.ps1 dan audit.ps1 sudah benar
.\run_benchmark.ps1
```

Parameter opsional:
```powershell
# Contoh: 5 replikasi, stok awal 100, jeda 5 detik, dan ikutkan S4b (redis-lua-async)
.\run_benchmark.ps1 -InitialStock 100 -Replications 5 -CooldownSeconds 5 -IncludeAsyncS4b
```

Hasil mentah akan tersimpan di folder `results/`:
- File JSON k6: `results/<kode>_<vu>vu_run<n>.json`
- Log audit lengkap: `results/audit_log_<timestamp>.txt`

---

### Langkah 8: Rekap Laporan CSV & Generate Grafik

#### 1. Membuat Rekap CSV Statistik (`generate_report.ps1`)

Arahkan `-AuditLogPath` ke file log audit terbaru hasil `run_benchmark.ps1`:

```powershell
.\generate_report.ps1 -AuditLogPath "results\audit_log_<timestamp>.txt"
```

*(Jika ingin merekap ulang dataset bawaan yang sudah tersedia di repo ini, cukup jalankan `.\generate_report.ps1` tanpa parameter.)*

Output yang dihasilkan:
- `results/rekap_mentah_per_run.csv` — metrik detail per run.
- `results/rekap_statistik_summary.csv` — rata-rata (*mean*) & standar deviasi (*std*) per skenario dan level VU.

#### 2. Membuat Grafik Perbandingan (`plot_charts.py`)

Install dependensi Python lalu jalankan skrip plotting:

```bash
pip install pandas numpy matplotlib
python plot_charts.py
```

Skrip akan membaca `results/rekap_statistik_summary.csv` dan menghasilkan 4 grafik resolusi 300 DPI di `results/charts/`:
- `01_perbandingan_overselling.png`
- `02_perbandingan_throughput_rps.png`
- `03_perbandingan_latensi_p95_p99.png`
- `04_head_to_head_s2_vs_s4a.png`

---

## Struktur Project

```text
flashsale/
├── pom.xml                                    # Konfigurasi Maven & Spring Boot 4.2.0 (Java 25)
├── mvnw / mvnw.cmd                            # Maven Wrapper
├── src/main/
│   ├── java/com/eksperimen/flashsale/
│   │   ├── FlashSaleApplication.java          # Entry point Spring Boot
│   │   ├── config/
│   │   │   ├── AsyncConfig.java               # ThreadPoolTaskExecutor untuk S4b (async order writer)
│   │   │   └── RedisScriptConfig.java         # Registrasi Bean Lua Script (EVALSHA)
│   │   ├── controller/
│   │   │   ├── FlashSaleController.java       # Endpoint /api/v1/buy/*
│   │   │   └── PingController.java            # Endpoint /api/v1/ping (pre-connect Keep-Alive)
│   │   ├── dto/                               # BuyRequest & BuyResponse
│   │   └── service/
│   │       ├── BuyResult.java                 # Enum hasil transaksi
│   │       └── FlashSaleService.java          # Implementasi logika S1, S2, S3, S4a, S4b
│   └── resources/
│       ├── application.yml                    # Konfigurasi Tomcat, Virtual Threads, MySQL & Redis
│       └── scripts/deduct_stock.lua           # Lua Script atomik pengurangan stok & cek pembeli unik
├── load_test.js                               # Skrip load test k6 (pre-connect + barrier thundering herd)
├── reset_state.ps1                            # Reset tabel orders, stok MySQL, dan key Redis
├── audit.ps1                                  # Audit konsistensi stok vs order vs HTTP 200
├── run_benchmark.ps1                          # Runner benchmark otomatis semua skenario
├── generate_report.ps1                        # Agregasi JSON k6 + log audit menjadi CSV
├── plot_charts.py                             # Generator 4 grafik perbandingan (300 DPI)
└── results/                                   # Dataset hasil eksperimen & output laporan/grafik
```

---

## Troubleshooting

| Masalah | Penyebab & Solusi |
| :--- | :--- |
| `release version 25 not supported` saat build | Versi JDK aktif bukan Java 25. Install **JDK 25** dan pastikan variabel `JAVA_HOME` & `PATH` mengarah ke JDK 25. |
| `Access denied for user 'root'@'localhost'` | Password MySQL belum cocok. Perbarui password di `src/main/resources/application.yml`, `reset_state.ps1`, dan `audit.ps1`. |
| `Perintah 'memurai-cli' tidak ditemukan di PATH` | Jika pakai Memurai, tambahkan folder instalasinya ke `PATH`. Jika pakai Redis biasa, ganti `-RedisCli "redis-cli"` (atau edit default-nya di `reset_state.ps1` dan `audit.ps1`). |
| `running scripts is disabled on this system` | Kebijakan eksekusi PowerShell memblokir skrip `.ps1`. Jalankan `Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass`. |
| `Out of range value for column 'stock'` di S1 | Kolom `stock` di tabel `products` terlanjur memakai `UNSIGNED`. Ubah menjadi `INT NOT NULL` (signed) dengan `ALTER TABLE products MODIFY stock INT NOT NULL;`. |
| `Audit` menampilkan `File summary k6 tidak ditemukan` | Pastikan folder `results/` ada dan path `--summary-export` di k6 sama dengan `-K6SummaryPath` di `audit.ps1`. |
