#!/usr/bin/env bash
# Headless specs for neowar.
#
#   tests/run.sh [wc3-binary] [game-folder]
#
# Defaults: <plugin>/bin/wc3 if present, else `wc3` on PATH; game
# folder from $NEOWAR_TEST_GAME (checks that need common.j /
# TriggerData.txt are skipped without one). Set NEOWAR_TEST_BUILD=1 to
# also build the fixture project (its root/ gets a real map's files
# extracted by the fixture step below, needs a game map to extract
# from: pass the game folder, which has Maps/Melee/).
set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export NEOWAR_ROOT="$ROOT"

BIN="${1:-${NEOWAR_TEST_BIN:-$ROOT/bin/wc3}}"
GAME="${2:-${NEOWAR_TEST_GAME:-}}"
if [ ! -x "$BIN" ]; then
  if command -v wc3 >/dev/null 2>&1; then BIN="$(command -v wc3)"; else
    echo "no wc3 binary: pass one, or run :Wc3BuildServer / scripts/build-server.sh" >&2
    exit 2
  fi
fi
export NEOWAR_TEST_BIN="$BIN"
[ -n "$GAME" ] && export NEOWAR_TEST_GAME="$GAME"

FIX="$(mktemp -d)"
export NEOWAR_FIXTURE="$FIX"
trap 'rm -rf "$FIX"' EXIT
mkdir -p "$FIX/src" "$FIX/root"

{
  echo '// fixture project for neowar tests'
  if [ -n "$GAME" ]; then
    echo '[project]'
    echo "game=$GAME"
    echo
  fi
  cat <<'BNI'
[code]
sources=src

[map]
root=root

[jass]
dialect=vjass
BNI
} > "$FIX/wc3.bni"

# The Zinc demo from the extension's own test fixtures (onInit on
# line 5, 1-based -- the integration spec hovers there).
sed -n '1,200p' "$ROOT/../wc3-rs/extension/test/bni/src/demo.j" 2>/dev/null \
  > "$FIX/src/demo.j" || cat > "$FIX/src/demo.j" <<'JASS'
// No `// @dialect` header: the project's wc3.bni makes this file vJASS,
// so the `//! zinc` block below is Zinc, not a comment.
//! zinc
library Demo {
    function onInit() {
    }
}
//! endzinc
JASS

cat > "$FIX/src/sample.slk" <<'SLK'
ID;PWXL;N;E
B;Y3;X3;D0
C;Y1;X1;K"name"
C;X2;K"hp"
C;Y2;X1;K"hfoo"
C;X2;K420
E
SLK

cat > "$FIX/src/trig.trg" <<'TRG'
[trigger]
name="Spawn"
event=MapInitializationEvent()
action=ForLoopAMultiple("1", "10")
>action:0=DisplayTextToForce(GetPlayersAll(), "Hello")

[variable]
name="i"
type="integer"
scope=local
size=1
initial="0"
TRG

cat > "$FIX/src/main.j" <<'JASS'
function main takes nothing returns nothing
    local unit u = CreateUnit(Player(0), 'hfoo', 0, 0, 270.0)
    call UndefinedThing(u)
endfunction
JASS

run_spec() {
  local spec="$1"
  echo "== $spec"
  local out code
  out="$(timeout 120 nvim --headless -u "$ROOT/tests/minimal_init.lua" -i NONE \
    -c "luafile $ROOT/tests/$spec" 2>&1)"
  code=$?
  printf '%s\n' "$out"
  if [ $code -ne 0 ] || ! printf '%s' "$out" | grep -q ": OK"; then
    echo "FAILED: $spec (exit $code)" >&2
    exit 1
  fi
}

run_spec spec_protocol.lua
run_spec spec_integration.lua
run_spec spec_phase2.lua
echo "all specs passed"
