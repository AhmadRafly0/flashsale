import os
import pandas as pd
import numpy as np
import matplotlib.pyplot as plt

SUMMARY_CSV = os.path.join("results", "rekap_statistik_summary.csv")
OUT_DIR = os.path.join("results", "charts")
os.makedirs(OUT_DIR, exist_ok=True)

df = pd.read_csv(SUMMARY_CSV)

SCENARIOS = ["S1", "S2", "S3", "S4A"]
LABELS = {
    "S1": "S1: MySQL Naive",
    "S2": "S2: MySQL Pessimistic Lock",
    "S3": "S3: Redis Non-Atomik",
    "S4A": "S4A: Redis + Lua Script",
}
COLORS = {
    "S1": "#D95F02",
    "S2": "#7570B3",
    "S3": "#E7298A",
    "S4A": "#1B9E77",
}
MARKERS = {"S1": "o", "S2": "s", "S3": "^", "S4A": "D"}
VUS = sorted(df["VU"].unique())

plt.rcParams.update({
    "font.size": 10,
    "axes.titlesize": 12,
    "axes.titleweight": "bold",
    "axes.grid": True,
    "grid.alpha": 0.3,
})

# --- Grafik 1: Perbandingan Overselling (Grouped Bar Chart) ---
fig, ax = plt.subplots(figsize=(9, 5))
x = np.arange(len(VUS))
width = 0.19

for idx, sc in enumerate(SCENARIOS):
    sub = df[df["Scenario"] == sc].set_index("VU").reindex(VUS)
    means = sub["Overselling_Mean"].values
    stds = sub["Overselling_Std"].values
    bars = ax.bar(
        x + (idx - 1.5) * width, means, width,
        yerr=stds, capsize=3, label=LABELS[sc], color=COLORS[sc]
    )
    for bar, val in zip(bars, means):
        ax.text(
            bar.get_x() + bar.get_width() / 2, val + 35,
            f"{val:.0f}", ha="center", va="bottom", fontsize=8, fontweight="bold"
        )

ax.set_title("Perbandingan Rata-Rata Overselling per Skenario (Stok Awal = 100)")
ax.set_xlabel("Jumlah Concurrent Virtual Users (VU)")
ax.set_ylabel("Jumlah Overselling (Unit)")
ax.set_xticks(x)
ax.set_xticklabels([f"{v:,} VU".replace(",", ".") for v in VUS])
ax.set_ylim(0, df["Overselling_Mean"].max() * 1.18)
ax.legend(frameon=True)
plt.tight_layout()
plt.savefig(os.path.join(OUT_DIR, "01_perbandingan_overselling.png"), dpi=300)
plt.close()

# --- Grafik 2: Throughput (RPS) terhadap Jumlah VU ---
fig, ax = plt.subplots(figsize=(8.5, 5))
for sc in SCENARIOS:
    sub = df[df["Scenario"] == sc].set_index("VU").reindex(VUS)
    ax.errorbar(
        VUS, sub["RPS_Mean"], yerr=sub["RPS_Std"],
        marker=MARKERS[sc], linewidth=2.2, markersize=7, capsize=4,
        label=LABELS[sc], color=COLORS[sc]
    )

ax.set_title("Perbandingan Throughput (RPS) terhadap Peningkatan Beban Konkuren")
ax.set_xlabel("Jumlah Concurrent Virtual Users (VU)")
ax.set_ylabel("Throughput (Requests per Second)")
ax.set_xticks(VUS)
ax.set_xticklabels([f"{v:,}".replace(",", ".") for v in VUS])
ax.legend(frameon=True)
plt.tight_layout()
plt.savefig(os.path.join(OUT_DIR, "02_perbandingan_throughput_rps.png"), dpi=300)
plt.close()

# --- Grafik 3: Latensi p95 & p99 terhadap Jumlah VU (2 Panel) ---
fig, axes = plt.subplots(1, 2, figsize=(12, 4.8), sharey=True)
for ax, (col, std_col, title) in zip(axes, [
    ("P95_ms_Mean", "P95_ms_Std", "Latensi Persentil ke-95 (p95)"),
    ("P99_ms_Mean", "P99_ms_Std", "Latensi Persentil ke-99 (p99)"),
]):
    for sc in SCENARIOS:
        sub = df[df["Scenario"] == sc].set_index("VU").reindex(VUS)
        ax.errorbar(
            VUS, sub[col], yerr=sub[std_col],
            marker=MARKERS[sc], linewidth=2.2, markersize=7, capsize=4,
            label=LABELS[sc], color=COLORS[sc]
        )
    ax.set_title(title)
    ax.set_xlabel("Jumlah Concurrent Virtual Users (VU)")
    ax.set_xticks(VUS)
    ax.set_xticklabels([f"{v:,}".replace(",", ".") for v in VUS])

axes[0].set_ylabel("Latensi (ms)")
axes[1].legend(frameon=True, loc="upper left")
fig.suptitle("Perbandingan Tail Latency (p95 & p99) pada Kondisi High-Concurrency", fontweight="bold")
plt.tight_layout()
plt.savefig(os.path.join(OUT_DIR, "03_perbandingan_latensi_p95_p99.png"), dpi=300)
plt.close()

# --- Grafik 4: Head-to-Head Sistem Konsisten (S2 vs S4A) ---
fig, axes = plt.subplots(1, 2, figsize=(11.5, 4.6))
x = np.arange(len(VUS))
w = 0.34

for metric_col, std_col, ax, ylabel, title in [
    ("RPS_Mean", "RPS_Std", axes[0], "Throughput (RPS)", "Throughput: S2 vs S4A"),
    ("P99_ms_Mean", "P99_ms_Std", axes[1], "Latensi p99 (ms)", "Tail Latency p99: S2 vs S4A"),
]:
    s2 = df[df["Scenario"] == "S2"].set_index("VU").reindex(VUS)
    s4 = df[df["Scenario"] == "S4A"].set_index("VU").reindex(VUS)
    b1 = ax.bar(x - w/2, s2[metric_col], w, yerr=s2[std_col], capsize=4, label=LABELS["S2"], color=COLORS["S2"])
    b2 = ax.bar(x + w/2, s4[metric_col], w, yerr=s4[std_col], capsize=4, label=LABELS["S4A"], color=COLORS["S4A"])
    for bars in (b1, b2):
        for bar in bars:
            h = bar.get_height()
            ax.text(bar.get_x() + bar.get_width()/2, h + (h * 0.03), f"{h:.0f}", ha="center", va="bottom", fontsize=8.5, fontweight="bold")
    ax.set_title(title)
    ax.set_xlabel("Concurrent VU")
    ax.set_ylabel(ylabel)
    ax.set_xticks(x)
    ax.set_xticklabels([f"{v:,}".replace(",", ".") for v in VUS])
    ax.legend(frameon=True)

fig.suptitle("Perbandingan Performa Antar-Skenario Konsisten (0 Overselling)", fontweight="bold")
plt.tight_layout()
plt.savefig(os.path.join(OUT_DIR, "04_head_to_head_s2_vs_s4a.png"), dpi=300)
plt.close()

print(f"Selesai! 4 grafik 300 DPI tersimpan di: {OUT_DIR}")