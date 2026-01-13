#!/usr/bin/env bash
set -euo pipefail

DATASET="${1:-./qoy_png}"
ITERS="${2:-1000}"
RUNS="${3:-5}"
OUTDIR="${4:-bench_runs}"

# 允許指定兩個可執行檔：BASE_BENCH / NEON_BENCH
BASE_BENCH="${BASE_BENCH:-./qoybench_baseline}"
NEON_BENCH="${NEON_BENCH:-./qoybench_neon}"

mkdir -p "$OUTDIR"

# 環境資訊
{
  echo "date: $(date)"
  echo "pwd:  $(pwd)"
  echo "dataset: $DATASET"
  echo "iters: $ITERS  runs: $RUNS"
  echo "base_bench: $BASE_BENCH"
  echo "neon_bench: $NEON_BENCH"
  echo
  echo "uname:"
  uname -a
  echo
  echo "cpu:"
  sysctl -n machdep.cpu.brand_string 2>/dev/null || true
  sysctl -n hw.ncpu 2>/dev/null || true
  sysctl -n hw.memsize 2>/dev/null || true
  echo
  echo "clang:"
  clang --version || true
} > "$OUTDIR/env.txt"

# 驗證資料夾內是否有 .png
if ! find "$DATASET" -type f -name '*.png' | head -n 1 | grep -q . ; then
  echo "ERROR: $DATASET 裡找不到 .png 檔，benchmark 會直接結束。"
  exit 1
fi

# 從總結抓 decode/encode mpps
extract() {
  local tag="$1"
  local file="$2"
  awk '
    $0 ~ /^# Grand total/ {seen=1; next}
    seen && $1=="qoi:"     {print "'"$tag"'", "qoi",     $4, $5; c++}
    seen && $1=="qoy-rgb:" {print "'"$tag"'", "qoy-rgb", $4, $5; c++}
    seen && $1=="qoy-ycc:" {print "'"$tag"'", "qoy-ycc", $4, $5; c++}
    seen && c==3 {exit}
  ' "$file"
}

run_many() {
  local label="$1"
  local bench="$2"

  if [[ ! -x "$bench" ]]; then
    echo "ERROR: 找不到或不可執行：$bench"
    exit 1
  fi
  echo ">>> [$label] using bench: $bench"

  for i in $(seq 1 "$RUNS"); do
    local out="$OUTDIR/${label}_${i}.txt"
    echo "== $label run $i ==" | tee "$out"
    "$bench" "$ITERS" "$DATASET" --nopng --noverify --onlytotals | tee -a "$out"
  done
}

# 跑 baseline 與 neon
run_many "baseline" "$BASE_BENCH"
run_many "neon"     "$NEON_BENCH"

# 彙整
echo "phase,codec,decode_mpps,encode_mpps" > "$OUTDIR/raw.csv"
for i in $(seq 1 "$RUNS"); do
  extract "baseline" "$OUTDIR/baseline_${i}.txt" >> "$OUTDIR/raw.csv"
  extract "neon"     "$OUTDIR/neon_${i}.txt"     >> "$OUTDIR/raw.csv"
done

python3 - <<'PY'
import pandas as pd

df = pd.read_csv("bench_runs/raw.csv",
                 dtype={"phase": "string", "codec": "string", "decode_mpps": "float64", "encode_mpps": "float64"})
# 丟掉任何有缺值的行（避免殘留）
df = df.dropna(subset=["phase","codec","decode_mpps","encode_mpps"]).copy()
df["phase"] = df["phase"].str.strip()
df["codec"] = df["codec"].str.strip()

g = df.groupby(["phase","codec"], as_index=False).agg(
    decode_mean=("decode_mpps","mean"),
    decode_std=("decode_mpps","std"),
    encode_mean=("encode_mpps","mean"),
    encode_std=("encode_mpps","std"),
)

before = g[g.phase=="before"].set_index("codec")
after  = g[g.phase=="after"].set_index("codec")

rows=[]
for codec in sorted(set(g["codec"])):
    if codec in before.index and codec in after.index:
        sp_dec = after.loc[codec,"decode_mean"] / before.loc[codec,"decode_mean"]
        sp_enc = after.loc[codec,"encode_mean"] / before.loc[codec,"encode_mean"]
        rows.append((codec, sp_dec, sp_enc))
speed = pd.DataFrame(rows, columns=["codec","decode_speedup_x","encode_speedup_x"])

out = g.merge(speed, on="codec", how="left")
out.to_csv("bench_runs/summary.csv", index=False)
print(out.to_string(index=False))
PY

echo
echo "Done. See:"
echo "  $OUTDIR/summary.csv"
echo "  $OUTDIR/env.txt"

