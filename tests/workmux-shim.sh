#!/bin/bash

# shims/workmux, the workmux first on PATH for the agents this plugin starts: status calls
# (set-window-status, register-agent) do nothing, anything else reaches the real workmux with its
# arguments, also when the shim's folder is on PATH twice or through a symlink, and when
# only the file is linked from another folder; a PATH entry with * is not expanded.
# usage: tests/workmux-shim.sh

set -u
repo=$(dirname -- "$(readlink -f -- "$0")")/..
work=$(mktemp -d "${TMPDIR:-/tmp}/workmux-shim-test.XXXXXX") || exit 1
trap 'rm -rf -- "$work"' EXIT
source "$repo/tests/lib.sh"
mkdir -p "$work/real"
ln -s "$repo/shims" "$work/linked"
printf '#!/bin/sh\necho "real: $*" >>"%s/log"\n' "$work" >"$work/real/workmux"
chmod +x "$work/real/workmux"
shim="$repo/shims/workmux"
path="$work/linked:$repo/shims:$work/real:/usr/bin:/bin"

PATH=$path "$shim" set-window-status working
PATH=$path "$shim" register-agent
check "" "$(cat "$work/log" 2>/dev/null)" 'status calls do nothing'
PATH=$path "$shim" add "my branch"
check "real: add my branch" "$(cat "$work/log")" 'other commands reach the real workmux'
PATH="$work/linked:/usr/bin:/bin" "$shim" list 2>/dev/null
check "127" "$?" 'no real workmux: exits 127 instead of calling itself'
PATH="$work/linked:$work/re*:/usr/bin:/bin" "$shim" list 2>/dev/null
check "127" "$?" 'a PATH entry with * is a folder name, not a pattern'

# only the file linked from another folder (as stow --no-folding installs it)
mkdir -p "$work/stowed"
ln -s "$shim" "$work/stowed/workmux"
: >"$work/log"
PATH="$work/stowed:$work/real:/usr/bin:/bin" timeout 5 "$work/stowed/workmux" list
check "real: list" "$(cat "$work/log")" 'file linked: other commands reach the real workmux'
PATH="$work/stowed:/usr/bin:/bin" timeout 5 "$work/stowed/workmux" list 2>/dev/null
check "127" "$?" 'file linked, no real workmux: exits 127 instead of calling itself'

[ "$fails" = 0 ] && echo "ok: workmux shim"
exit "$fails"
