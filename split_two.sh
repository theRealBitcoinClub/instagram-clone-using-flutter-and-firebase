#!/usr/bin/env bash
set -euo pipefail

IN="mahakka_for_review.txt"
MAX_KB=100
PREFIX="mahakka_p"

if [ ! -f "$IN" ]; then
  echo "ERROR: $IN not found. Run from repo root."
  exit 1
fi

TOTAL=$(grep -c '^==== FILE \[' "$IN" || true)
if [ "$TOTAL" -eq 0 ]; then
  echo "ERROR: no '==== FILE [' headers in $IN"
  exit 1
fi
echo "Found $TOTAL files in $IN."

# Remove any previous parts so re-runs don't leave stale files
rm -f ${PREFIX}_*.txt

python3 - "$IN" "$MAX_KB" "$PREFIX" <<'PY'
import re
import sys
from pathlib import Path

in_path = Path(sys.argv[1])
max_kb = int(sys.argv[2])
prefix = sys.argv[3]

text = in_path.read_text(encoding="utf-8", errors="replace")

# Split at each "==== FILE [" header; keep header with its file.
header_re = re.compile(r"(?=^==== FILE \[)", re.MULTILINE)
chunks = header_re.split(text)

bundle_header = chunks[0] if chunks and chunks[0].strip() else ""
file_blocks = [c for c in chunks[1:] if c.strip()]

total = len(file_blocks)
max_bytes = max_kb * 1024

# Sanity: report any single file over the cap
oversize = []
for b in file_blocks:
    if len(b.encode("utf-8")) > max_bytes:
        m = re.match(r"==== FILE \[[^\]]+\]: ([^\s]+)", b)
        name = m.group(1) if m else "<unknown>"
        oversize.append((name, len(b.encode("utf-8"))))

if oversize:
    print("WARNING: files larger than the cap (will be emitted alone):")
    for name, size in oversize:
        print(f"  {name}  ({size/1024:.0f} KB)")

# Greedy pack: add blocks until the cap would be exceeded, then flush.
parts = []
current = []
current_size = len(bundle_header.encode("utf-8"))

def flush():
    global current, current_size
    if not current:
        return
    parts.append((current, current_size))
    current = []
    current_size = len(bundle_header.encode("utf-8"))

for block in file_blocks:
    bsize = len(block.encode("utf-8"))
    if current and current_size + bsize > max_bytes:
        flush()
    current.append(block)
    current_size += bsize

flush()

# Write parts
for i, (blocks, _size) in enumerate(parts, start=1):
    out = Path(f"{prefix}_{i:03d}.txt")
    with out.open("w", encoding="utf-8") as f:
        f.write(bundle_header)
        first_idx = 1 + sum(len(b) for b, _ in parts[:i-1])
        last_idx = first_idx + len(blocks) - 1
        f.write(f"\n### PART {i} of {len(parts)} — files {first_idx} through {last_idx} "
                f"of {total} ###\n")
        for block in blocks:
            f.write(block)
    kb = out.stat().st_size / 1024
    flag = "  <-- OVER CAP" if kb > max_kb else ""
    print(f"  wrote {out}  ({kb:.0f} KB, {len(blocks)} files){flag}")

print(f"\nWrote {len(parts)} parts.")
PY

echo ""
echo "Final sizes:"
ls -lh ${PREFIX}_*.txt | awk '{printf "  %-24s %s\n", $9, $5}'

echo ""
echo "Verify sum of files:"
cat ${PREFIX}_*.txt | grep -c '^==== FILE \['

echo ""
echo "Any part still over 100 KB:"
for f in ${PREFIX}_*.txt; do
  sz=$(stat -c%s "$f" 2>/dev/null || stat -f%z "$f" 2>/dev/null)
  if [ "$sz" -gt 102400 ]; then echo "  $f  ($((sz/1024)) KB)"; fi
done
echo "(nothing listed above means all parts are ≤ 100 KB)"