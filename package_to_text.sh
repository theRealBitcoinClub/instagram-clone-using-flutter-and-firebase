#!/usr/bin/env bash
set -euo pipefail

# =============================================================================
# Packages the relevant Mahakka source files into a single plain text file.
# Usage:  ./package_to_txt.sh
# Output: mahakka_for_review.txt  (in repo root)
#
# Format per file:
#   ==== FILE: <relative/path> (<bytes> bytes) ====
#   <file contents verbatim>
#   ==== END: <relative/path> ====
# =============================================================================

OUT="mahakka_for_review.txt"
REPO_ROOT="$(pwd)"

if [ ! -f "pubspec.yaml" ] || [ ! -d "lib" ]; then
  echo "ERROR: run this from the repo root (expected pubspec.yaml and lib/ here)."
  echo "Current dir: $REPO_ROOT"
  exit 1
fi

# --- File selection ----------------------------------------------------------

FILES_TMP="$(mktemp)"

# Always-include manifest/config files (only if present)
for f in \
  pubspec.yaml \
  pubspec.lock \
  analysis_options.yaml \
  firestore.rules \
  firebase.json \
  .firebaserc \
  dart_test.yaml
do
  [ -f "$f" ] && echo "$f" >> "$FILES_TMP"
done

# Dart source under lib/ — all of it
find lib -type f -name '*.dart' >> "$FILES_TMP"

# Entry points and tests
for d in bin tool scripts test; do
  if [ -d "$d" ]; then
    find "$d" -type f \( -name '*.dart' -o -name '*.sh' \) >> "$FILES_TMP"
  fi
done

# Dedupe + sort
sort -u "$FILES_TMP" -o "$FILES_TMP"

# Drop anything that looks like a secret or a generated blob
FILTERED_TMP="$(mktemp)"
while IFS= read -r f; do
  base="$(basename "$f")"
  case "$base" in
    *.env|.env*|google-services.json|GoogleService-Info.plist|*.keystore|*.jks|key.properties|telegram.env|shorebird.yaml)
      continue
      ;;
  esac
  # Skip files larger than 400 KB
  size=$(stat -c%s "$f" 2>/dev/null || stat -f%z "$f" 2>/dev/null || echo 0)
  if [ "$size" -gt 400000 ]; then
    echo "  skipping (too large): $f ($size bytes)"
    continue
  fi
  echo "$f" >> "$FILTERED_TMP"
done < "$FILES_TMP"

COUNT=$(wc -l < "$FILTERED_TMP" | tr -d ' ')
if [ "$COUNT" -eq 0 ]; then
  echo "ERROR: no files matched. Are you in the repo root?"
  rm -f "$FILES_TMP" "$FILTERED_TMP"
  exit 1
fi

echo "Collected $COUNT files."

# --- Concatenate -------------------------------------------------------------

: > "$OUT"

# Header
{
  echo "MAHAKKA SOURCE BUNDLE"
  echo "generated: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "files: $COUNT"
  echo "repo: $REPO_ROOT"
  echo ""
} >> "$OUT"

i=0
while IFS= read -r f; do
  i=$((i + 1))
  size=$(stat -c%s "$f" 2>/dev/null || stat -f%z "$f" 2>/dev/null || echo 0)
  {
    echo ""
    echo "================================================================"
    echo "==== FILE [$i/$COUNT]: $f ($size bytes)"
    echo "================================================================"
  } >> "$OUT"
  cat "$f" >> "$OUT" || true
  echo "" >> "$OUT"
  echo "==== END: $f ====" >> "$OUT"
done < "$FILTERED_TMP"

rm -f "$FILES_TMP" "$FILTERED_TMP"

SIZE=$(du -h "$OUT" | cut -f1)
LINES=$(wc -l < "$OUT" | tr -d ' ')
echo ""
echo "Wrote $OUT  ($SIZE, $LINES lines)"
echo ""
echo "Sanity check — secrets:"
if grep -Eq '^==== FILE: .*\.(env|keystore|jks)|google-services\.json|GoogleService-Info\.plist|key\.properties' "$OUT"; then
  echo "  !! POSSIBLE SECRETS — inspect and remove before upload"
  grep -nE '^==== FILE: ' "$OUT" | grep -Ei '\.env|keystore|google-services|GoogleService|\.jks|key\.properties'
else
  echo "  OK — no obvious secrets"
fi

echo ""
echo "First 5 file headers:"
grep '^==== FILE:' "$OUT" | head -5