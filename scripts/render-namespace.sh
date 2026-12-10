#!/bin/sh
set -eu
usage() { echo "usage: $0 <values.env> <out-dir> [template-prefix ...]" >&2; exit 1; }
[ $# -ge 2 ] || usage
values=$1; out=$2; shift 2
tdir=$(dirname "$0")/../templates/namespace
[ ! -e "$out" ] || { echo "output folder already exists: $out" >&2; exit 1; }
mkdir -p "$out"
vars=$(grep -E '^[A-Z_]+=' "$values" | cut -d= -f1 | sed 's/^/$/' | tr '\n' ' ')
set -a; . "$values"; set +a
cr=$(printf '\r')
for f in "$tdir"/*.yaml; do
  name=$(basename "$f")
  if [ $# -gt 0 ]; then
    keep=no; for p in "$@"; do case "$name" in "$p"*) keep=yes;; esac; done
    [ "$keep" = yes ] || continue
  fi
  envsubst "$vars" < "$f" | tr -d "$cr" > "$out/$name"
  if grep -qE '\$\{[A-Z_]+\}' "$out/$name"; then echo "$name: unfilled placeholder" >&2; exit 1; fi
  echo "rendered $name"
done
