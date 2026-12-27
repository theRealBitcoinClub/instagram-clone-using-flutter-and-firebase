#!/usr/bin/env bash
set -euo pipefail

# =============================================================================
# Packages the relevant source files of the Mahakka project for review.
# Usage:  ./package_for_claude.sh
# Output: mahakka_for_review.zip  (in repo root)
#
# Fixes vs previous version:
#  - creates destination dirs before rsync (rsync cannot create multi-level
#    destinations when --include='*/' is used)
#  - only runs rsync on source dirs that actually exist
#  - prints per-source file counts so you can see what was staged
# =============================================================================

OUT="mahakka_for_review.zip"
TMP="$(mktemp -d)"
STAGE="$TMP/mahakka_for_review"
mkdir -p "$STAGE"

# --- Helper: copy only .dart files from a source dir into a dest dir ---------

copy_dart_tree() {
  local src="$1"
  local dst="$2"
  if [ ! -d "$src" ]; then
    return 0
  fi
  mkdir -p "$dst"
  rsync -a \
    --include='*/' \
    --include='*.dart' \
    --exclude='*' \
    "$src"/ "$dst"/
  local n
  n=$(find "$dst" -type f -name '*.dart' | wc -l | tr -d ' ')
  if [ "$n" -gt 0 ]; then
    echo "  + $src -> $dst ($n dart files)"
  fi
}

# --- Helper: copy a specific list of files if they exist ---------------------

copy_files() {
  local dst="$1"
  shift
  mkdir -p "$dst"
  for f in "$@"; do
    if [ -f "$f" ]; then
      cp "$f" "$dst"/
      echo "  + $f"
    fi
  done
}

echo "Staging files..."

# --- Manifest / config -------------------------------------------------------

copy_files "$STAGE" \
  pubspec.yaml \
  pubspec.lock \
  analysis_options.yaml \
  firestore.rules \
  firebase.json \
  .firebaserc

# --- Dart source under lib/ (all of it — .dart only) -------------------------

copy_dart_tree lib "$STAGE/lib"

# --- Entry points and tests --------------------------------------------------

copy_dart_tree bin "$STAGE/bin"
copy_dart_tree tool "$STAGE/tool"
copy_dart_tree scripts "$STAGE/scripts"
copy_dart_tree test "$STAGE/test"

# --- Non-dart shell scripts under bin/tool/scripts (nice to have) ------------
for d in bin tool scripts; do
  if [ -d "$d" ]; then
    find "$d" -type f -name '*.sh' -exec sh -c '
      for f; do
        rel="${f#'"$d"'/}"
        mkdir -p "'"$STAGE"'/'"$d"'/$(dirname "$rel")"
        cp "$f" "'"$STAGE"'/'"$d"'/$rel"
      done
    ' _ {} +
  fi
done

# --- Exclude secrets (belt and braces) ---------------------------------------

find "$STAGE" -type f \( \
    -name '*.env' -o \
    -name '.env*' -o \
    -name 'google-services.json' -o \
    -name 'GoogleService-Info.plist' -o \
    -name '*.keystore' -o \
    -name '*.jks' -o \
    -name 'key.properties' -o \
    -name 'telegram.env' -o \
    -name 'shorebird.yaml' \
  \) -delete 2>/dev/null || true

# Prune empty dirs
find "$STAGE" -type d -empty -delete

echo ""
echo "Staged $(find "$STAGE" -type f | wc -l | tr -d ' ') files total."
echo "  .dart files: $(find "$STAGE" -type f -name '*.dart' | wc -l | tr -d ' ')"
echo "  other files: $(find "$STAGE" -type f ! -name '*.dart' | wc -l | tr -d ' ')"

# --- Zip ---------------------------------------------------------------------

( cd "$TMP" && zip -rq "$OLDPWD/$OUT" "mahakka_for_review" )
rm -rf "$TMP"

SIZE=$(du -h "$OUT" | cut -f1)
echo ""
echo "Created: $OUT  ($SIZE)"
echo ""
echo "Top-level entries in the zip:"
unzip -l "$OUT" | awk '
  NR>3 {
    split($4, a, "/");
    key = a[1] "/" a[2] "/" a[3];
    if (!seen[key]++) print "  " key;
  }
' | sort | head -40
echo ""
echo "Sanity check — secrets:"
if unzip -l "$OUT" | grep -Eqi '\.env$|\.env\.|keystore|google-services|GoogleService|\.jks$|key\.properties'; then
  echo "  !! POSSIBLE SECRETS FOUND — inspect the list below and clean up"
  unzip -l "$OUT" | grep -Ei '\.env|keystore|google-services|GoogleService|\.jks|key\.properties'
else
  echo "  OK — no obvious secrets"
fi