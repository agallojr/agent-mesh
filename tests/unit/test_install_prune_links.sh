#!/usr/bin/env bash
# Unit test of install/node-config.py prune-links (R5): an installer rerun
# removes each link directly under the config dir's hooks, skills and agents
# that points into the bus and resolves to nothing, through the bus path or
# its real path, and prints one line for each. It leaves a live link, a dead
# link that points outside the bus and a regular file as they were, and a
# second run changes nothing.
set -u
. "$(dirname "$0")/lib.sh"
unit_setup
HELPER="$UNIT_ROOT/install/node-config.py"
C="$CLAUDE_CONFIG_DIR"

mkdir -p "$T/bus/product/skills/lens" "$T/bus/spaces/core/roles/skeptic" \
  "$C/hooks" "$C/skills" "$C/agents"
echo skill > "$T/bus/product/skills/lens/SKILL.md"
echo agent > "$T/bus/spaces/core/roles/skeptic/agent.md"
ln -s "$T/bus" "$T/buslink"
ln -s "$T/bus/product/skills/retired-a" "$C/skills/retired-a"
ln -s "$T/bus/product/skills/retired-b" "$C/skills/retired-b"
ln -s "$T/bus/spaces/core/roles/retired/agent.md" "$C/agents/user-retired.md"
ln -s "$T/bus/product/skills/lens" "$C/skills/lens"
ln -s "$T/bus/spaces/core/roles/skeptic/agent.md" "$C/agents/user-skeptic.md"
ln -s "$T/buslink/product/skills/old" "$C/skills/old"
ln -s "$T/elsewhere/gone" "$C/skills/outside"
printf 'keep me\n' > "$C/skills/notes.txt"
cp "$C/skills/notes.txt" "$T/notes.ref"
gone() { [ ! -e "$1" ] && [ ! -L "$1" ]; }
live() { [ -L "$1" ] && [ -e "$1" ]; }
dead() { [ -L "$1" ] && [ ! -e "$1" ]; }

# The bus is named through its link, so the "old" link (made through the
# link) matches on the bus path and the rest match on its real path.
out=$(/usr/bin/python3 "$HELPER" prune-links "$C" "$T/buslink")
rc=$?
check "prune-links exits 0" eq "$rc" 0
want=$(printf '==> removed dead link %s\n' \
  "$C/agents/user-retired.md" "$C/skills/old" \
  "$C/skills/retired-a" "$C/skills/retired-b")
check "four dead bus links reported" eq "$(printf '%s\n' "$out" | sort)" "$want"
check "retired-a removed" gone "$C/skills/retired-a"
check "retired-b removed" gone "$C/skills/retired-b"
check "user-retired.md removed" gone "$C/agents/user-retired.md"
check "old removed" gone "$C/skills/old"
check "live skill link kept" live "$C/skills/lens"
check "live agent link kept" live "$C/agents/user-skeptic.md"
check "dead link outside the bus kept" dead "$C/skills/outside"
check "outside link target unchanged" \
  eq "$(readlink "$C/skills/outside")" "$T/elsewhere/gone"
check "regular file kept, same bytes" \
  cmp -s "$C/skills/notes.txt" "$T/notes.ref"
check "regular file still not a link" test ! -L "$C/skills/notes.txt"

out2=$(/usr/bin/python3 "$HELPER" prune-links "$C" "$T/buslink")
rc=$?
check "second run exits 0" eq "$rc" 0
check "second run prints nothing" eq "$out2" ""

# Links made through the bus's link, and the bus then named by its real
# path: a target counts as into the bus once its existing folders resolve.
# A dead link through a link that leads outside the bus is still kept.
mkdir -p "$T/outside-real"
ln -s "$T/outside-real" "$T/outlink"
ln -s "$T/buslink/product/skills/via-a" "$C/skills/via-a"
ln -s "$T/buslink/spaces/core/roles/via/agent.md" "$C/agents/user-via.md"
ln -s "$T/outlink/gone" "$C/skills/via-outside"
outb=$(/usr/bin/python3 "$HELPER" prune-links "$C" "$T/bus")
rc=$?
check "alias links, real bus path: exits 0" eq "$rc" 0
want=$(printf '==> removed dead link %s\n' \
  "$C/agents/user-via.md" "$C/skills/via-a")
check "alias links, real bus path: two reported" \
  eq "$(printf '%s\n' "$outb" | sort)" "$want"
check "alias skill link removed" gone "$C/skills/via-a"
check "alias agent link removed" gone "$C/agents/user-via.md"
check "dead link through an outside link kept" dead "$C/skills/via-outside"
check "live skill link still kept" live "$C/skills/lens"
check "dead link outside the bus still kept" dead "$C/skills/outside"
check "regular file still kept" cmp -s "$C/skills/notes.txt" "$T/notes.ref"

# A relative link into the bus is made absolute against its own folder.
ln -s "../../../bus/product/skills/rel" "$C/skills/rel"
out3=$(/usr/bin/python3 "$HELPER" prune-links "$C" "$T/bus")
check "relative dead bus link removed" \
  eq "$out3" "==> removed dead link $C/skills/rel"

# The hooks folder is looked at too.
ln -s "$T/bus/product/hooks/retired.py" "$C/hooks/retired.py"
out4=$(/usr/bin/python3 "$HELPER" prune-links "$C" "$T/bus")
check "dead bus hook link removed" \
  eq "$out4" "==> removed dead link $C/hooks/retired.py"

# A sibling folder whose name only starts with the bus name is not the bus.
mkdir -p "$T/bus2"
ln -s "$T/bus2/product/skills/x" "$C/skills/sibling"
out5=$(/usr/bin/python3 "$HELPER" prune-links "$C" "$T/bus")
check "prefix-named sibling of the bus not matched" eq "$out5" ""
check "sibling link kept" dead "$C/skills/sibling"

# Entries below the first level are not looked at; a missing folder is fine.
mkdir -p "$C/skills/deep"
ln -s "$T/bus/product/skills/nested" "$C/skills/deep/nested"
rm -rf "$C/hooks"
out6=$(/usr/bin/python3 "$HELPER" prune-links "$C" "$T/bus")
rc=$?
check "missing hooks folder is no error" eq "$rc" 0
check "nested dead link not looked at" eq "$out6" ""
check "nested link kept" dead "$C/skills/deep/nested"

unit_done
