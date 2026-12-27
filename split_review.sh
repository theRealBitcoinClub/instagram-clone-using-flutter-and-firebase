#!/usr/bin/env bash
set -euo pipefail

IN="mahakka_for_review.txt"
PARTS=10
PREFIX="mahakka_part"

if [ ! -f "$IN" ]; then
  echo "ERROR: $IN not found. Run from repo root."
  exit 1
fi

# Count files in the bundle (matches "==== FILE [" lines)
TOTAL=$(grep -c '^==== FILE \[' "$IN" || true)
if [ "$TOTAL" -eq 0 ]; then
  echo "ERROR: no '==== FILE [' headers in $IN"
  exit 1
fi
echo "Found $TOTAL files in $IN."

# Use python to split on file boundaries so no file is truncated.
python3 - "$IN" "$PARTS" "$PREFIX" <<'PY'
import re
import sys
from pathlib import Path

in_path = Path(sys.argv[1])
parts = int(sys.argv[2])
prefix = sys.argv[3]

text = in_path.read_text(encoding="utf-8", errors="replace")

# Split at each "==== FILE [" header.
# We keep the header as part of the following file.
header_re = re.compile(r"(?=^==== FILE \[)", re.MULTILINE)
chunks = header_re.split(text)

# chunks[0] is the bundle header (before the first FILE block).
bundle_header = chunks[0] if chunks and chunks[0].strip() else ""
file_blocks = [c for c in chunks[1:] if c.strip()]

total = len(file_blocks)
print(f"Split into {total} file blocks.")

# Partition blocks into `parts` roughly-equal-count groups.
base = total // parts
rem = total % parts
groups = []
start = 0
for i in range(parts):
    size = base + (1 if i < rem else 0)
    groups.append(file_blocks[start:start + size])
    start += size

# Write each part with the bundle header prepended so each file is
# self-contained.
for i, group in enumerate(groups, start=1):
    out = Path(f"{prefix}_{i:02d}.txt")
    with out.open("w", encoding="utf-8") as f:
        f.write(bundle_header)
        f.write(f"\n\n### PART {i} of {parts} — files {sum(len(g) for g in groups[:i-1])+1} "
                f"through {sum(len(g) for g in groups[:i])} of {total} ###\n")
        for block in group:
            f.write(block)
    size_kb = out.stat().st_size / 1024
    print(f"  wrote {out} ({size_kb:.0f} KB, {len(group)} files)")
PY

echo ""
ls -lh mahakka_part_*.txt