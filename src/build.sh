#!/usr/bin/env bash
set -euo pipefail

DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${1:-$DIR/bin/autoclicker-helper}"
mkdir -p "$(dirname "$OUT")"
gcc -O2 -Wall -Wextra -std=c11 -o "$OUT" "$DIR/src/clicker.c"
chmod 755 "$OUT"
