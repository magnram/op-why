#!/bin/bash
# Builds the panel and installs the wrapper. "./install.sh --uninstall" removes both.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
bin="${OP_WHY_BIN:-$HOME/.local/bin}"
share="${OP_WHY_HOME:-$HOME/.local/share/op-why}"
wrapper="$bin/op"

ours() { head -c 200 "$wrapper" 2>/dev/null | LC_ALL=C grep -aq "op-why wrapper"; }

if [ "${1:-}" = "--uninstall" ]; then
  if ours; then rm "$wrapper"; fi
  rm -f "$share/op-why"
  rmdir "$share" 2>/dev/null || true
  echo "op-why is removed."
  exit 0
fi

[ "$(uname)" = Darwin ] || { echo "op-why works on macOS only." >&2; exit 1; }
command -v swiftc >/dev/null || { echo "Install the Xcode command line tools first: xcode-select --install" >&2; exit 1; }
if [ -e "$wrapper" ] && ! ours; then
  echo "$wrapper exists and is not from op-why. Nothing was changed." >&2
  exit 1
fi

mkdir -p "$bin" "$share"
swiftc -O -swift-version 5 "$here/op-why.swift" -o "$share/op-why.new"
mv "$share/op-why.new" "$share/op-why"
install -m 755 "$here/bin/op" "$wrapper"
echo "Installed $wrapper"

first="$(type -P op || true)"
if [ "$first" != "$wrapper" ]; then
  echo "Put $bin before ${first:-the other folders} in your PATH, or the panel will not show." >&2
fi
