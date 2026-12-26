#!/usr/bin/env bash
# Headless specs for neowar.
#
#   tests/run.sh [wc3-binary] [game-folder]
#
# Defaults: <plugin>/bin/wc3 if present, else `wc3` on PATH; game
# folder from $NEOWAR_TEST_GAME (checks that need common.j /
# TriggerData.txt are skipped without one). Set NEOWAR_TEST_BUILD=1 to
# also build the fixture project: its root/ gets a new map's files from
# the wc3 mcp tool map_new (fixture step below; needs the full wc3 CLI,
# not a lone wc3-server), and :Wc3Build must produce build/map.w3x. A
# game folder is required too: without one the fixture's trig.trg has
# no UI\TriggerData.txt to check against and the build writes no map.
# The fixture step also builds $NEOWAR_FIXTURE/sample.w3x when it can
# (wc3 mcp + wc3 build), which the commands spec's map checks use;
# without it those checks skip.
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

# Isolate the specs from the user's own state (remembered games,
# declarations cache): stdpath('state') hangs off XDG_STATE_HOME.
export XDG_STATE_HOME="$FIX/state"
mkdir -p "$XDG_STATE_HOME"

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
  out="$(timeout 240 nvim --headless -u "$ROOT/tests/minimal_init.lua" -i NONE \
    -c "luafile $ROOT/tests/$spec" 2>&1)"
  code=$?
  printf '%s\n' "$out"
  if [ $code -ne 0 ] || ! printf '%s' "$out" | grep -q ": OK"; then
    echo "FAILED: $spec (exit $code)" >&2
    exit 1
  fi
}

# Make a new map's files in a project's map root (wc3 mcp map_new);
# $1 = project folder. Fails with a lone wc3-server binary.
make_map() {
  NEOWAR_MAP_PROJECT="$1" timeout 90 nvim --headless -u NONE -i NONE \
    -c "luafile $ROOT/tests/build_fixture_map.lua"
}

# The sample map for the commands spec's map checks: a tiny project
# built by the CLI. Best-effort: if the file does not land (e.g. a
# lone wc3-server binary), the map checks skip.
mkdir -p "$FIX/mapbuild/src" "$FIX/mapbuild/root"
{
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
BNI
} > "$FIX/mapbuild/wc3.bni"
printf 'function main takes nothing returns nothing\nendfunction\n' \
  > "$FIX/mapbuild/src/main.j"
if make_map "$FIX/mapbuild" >/dev/null 2>&1 \
  && { "$BIN" build --project "$FIX/mapbuild" >/dev/null 2>&1 || true; } \
  && [ -f "$FIX/mapbuild/build/map.w3x" ]; then
  cp "$FIX/mapbuild/build/map.w3x" "$FIX/sample.w3x"
  export NEOWAR_TEST_MAP="$FIX/sample.w3x"
else
  echo "note: no sample map fixture (commands spec map checks will skip)"
fi

if [ "${NEOWAR_TEST_BUILD:-}" = "1" ]; then
  if [ -z "$GAME" ]; then
    echo "note: NEOWAR_TEST_BUILD=1 needs a game folder (fixture trig.trg has no TriggerData.txt without one); build spec skipped"
    unset NEOWAR_TEST_BUILD
  else
    export NEOWAR_TEST_BUILD
    if ! make_map "$FIX"; then
      echo "NEOWAR_TEST_BUILD=1 but the build fixture's map could not be made (needs the full wc3 CLI)" >&2
      exit 2
    fi
  fi
fi

run_spec spec_protocol.lua
run_spec spec_integration.lua
run_spec spec_phase2.lua
run_spec spec_aiobj.lua
run_spec spec_commands.lua
run_spec spec_refactor.lua
run_spec spec_tiles.lua
run_spec spec_transitions.lua
run_spec spec_cli.lua
run_spec spec_filters.lua
run_spec spec_terminal.lua
run_spec spec_comment.lua
run_spec spec_log.lua
run_spec spec_agent.lua
run_spec spec_ui.lua
run_spec spec_hub.lua
run_spec spec_diagnostics.lua
run_spec spec_wts.lua
run_spec spec_grep.lua
run_spec spec_help.lua
run_spec spec_toggles.lua
run_spec spec_mapfiles.lua
run_spec spec_objects.lua
run_spec spec_symbols.lua
run_spec spec_codeactions.lua
run_spec spec_telescope_preview.lua
run_spec spec_placement.lua
run_spec spec_mapmeta.lua
run_spec spec_catalog.lua
run_spec spec_mapimages.lua
run_spec spec_imageedit.lua
run_spec spec_icons.lua
run_spec spec_audit.lua
run_spec spec_preflight.lua
run_spec spec_ujapi.lua
run_spec spec_asproject.lua
run_spec spec_asincludes.lua
run_spec spec_asapi.lua
run_spec spec_quickfix.lua
echo "all specs passed"
