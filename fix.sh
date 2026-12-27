#!/usr/bin/env bash
set -euo pipefail

SCRIPT="create_graph_cash2.sh"

if [ ! -f "$SCRIPT" ]; then
  echo "ERROR: $SCRIPT not found. Run from the repo root."
  exit 1
fi

# Find the line numbers of the two "cat > bin/manual_sync.dart <<'EOF'" headers
FIRST=$(grep -n "^cat > bin/manual_sync.dart <<'EOF'$" "$SCRIPT" | sed -n '1p' | cut -d: -f1)
SECOND=$(grep -n "^cat > bin/manual_sync.dart <<'EOF'$" "$SCRIPT" | sed -n '2p' | cut -d: -f1)

if [ -z "${FIRST:-}" ] || [ -z "${SECOND:-}" ]; then
  echo "ERROR: expected two 'cat > bin/manual_sync.dart <<EOF' blocks; found:"
  grep -n "bin/manual_sync.dart" "$SCRIPT" || true
  exit 1
fi

# Find the line with the comment right before the second block, so we can
# delete everything from the first `cat` up to that comment.
BEFORE_SECOND=$(awk -v s="$FIRST" -v t="$SECOND" 'NR>=s && NR<=t && /^# The bin script above ended up/ {print NR; exit}' "$SCRIPT")

if [ -z "${BEFORE_SECOND:-}" ]; then
  # Fallback: delete from FIRST to (SECOND-1) inclusive
  BEFORE_SECOND=$((SECOND - 1))
fi

echo "Removing lines $FIRST through $BEFORE_SECOND (the dead first bin/manual_sync.dart block)."
cp "$SCRIPT" "$SCRIPT.bak"
sed -i "${FIRST},${BEFORE_SECOND}d" "$SCRIPT"

# Re-count the heredoc openings/closings so we can fail fast if something
# else is also broken.
OPEN=$(grep -c "<<'EOF'" "$SCRIPT" || true)
CLOSE=$(grep -c "^EOF$" "$SCRIPT" || true)
echo "After fix: heredoc openings=$OPEN, closings=$CLOSE"

if [ "$OPEN" -ne "$CLOSE" ]; then
  echo "WARNING: heredoc count still mismatched — there may be another broken block."
  echo "Showing all heredoc lines:"
  grep -n "<<'EOF'" "$SCRIPT"
  echo "Showing all bare EOF lines:"
  grep -n "^EOF$" "$SCRIPT"
  exit 1
fi

echo "OK. Backup saved as $SCRIPT.bak"
echo "Now run: ./apply_refactor_stage2.sh"
