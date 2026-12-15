#!/usr/bin/env bash
# check-tools.sh -- check that the tools a gate needs exist and are new enough.
#
# Usage: check-tools.sh LISTFILE [SETUP_HINT]
#
# LISTFILE has one tool per line: `tool [minimum-version]`. Blank lines are
# skipped and `#` starts a comment (also after the entry). The version is the
# first dotted number in `tool --version`; it is compared component by
# component. Exit 0 when everything is there, 1 when a tool is missing or too
# old (the message names them, then the hint), 2 when the list is unreadable.

set -u -f # -f: a glob character in the list is text, not a pattern

list=${1:-}
hint=${2:-}
[ -n "$list" ] && [ -r "$list" ] || {
  echo "check-tools: cannot read '${list}'" >&2
  exit 2
}

# tool_version TOOL -> the first dotted number in `TOOL --version`
tool_version() {
  "$1" --version 2>&1 | awk 'match($0, /[0-9]+(\.[0-9]+)+/) { print substr($0, RSTART, RLENGTH); exit }'
}

# ver_ge HAVE WANT -> success when HAVE >= WANT, component by component
ver_ge() {
  awk -v a="$1" -v b="$2" 'BEGIN {
    na = split(a, x, "."); nb = split(b, y, ".")
    n = (na > nb) ? na : nb
    for (i = 1; i <= n; i++) {
      xi = x[i] + 0; yi = y[i] + 0
      if (xi > yi) exit 0
      if (xi < yi) exit 1
    }
    exit 0
  }'
}

bad=""
while IFS= read -r line || [ -n "$line" ]; do
  line=${line%%#*}
  # shellcheck disable=SC2086 # word splitting into tool and minimum is the point
  set -- $line
  [ "$#" -gt 0 ] || continue
  t=$1
  min=${2:-}
  if ! command -v "$t" >/dev/null 2>&1; then
    bad="$bad $t"
  elif [ -n "$min" ]; then
    have=$(tool_version "$t")
    if [ -z "$have" ]; then
      echo "check-tools: $t: version unreadable, need $min" >&2
      bad="$bad $t"
    elif ! ver_ge "$have" "$min"; then
      echo "check-tools: $t $have is older than the required $min" >&2
      bad="$bad $t"
    fi
  fi
done <"$list"

[ -z "$bad" ] && exit 0
echo "check-tools: missing or outdated:$bad" >&2
if [ -n "$hint" ]; then
  echo "check-tools: run: $hint" >&2
else
  echo "check-tools: install them and push again" >&2
fi
exit 1
