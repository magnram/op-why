#!/bin/bash
# Tests with a fake CLI in a temporary folder. Never calls 1Password.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
unset CLAUDECODE CLAUDE_CODE_SESSION_ID CLAUDE_CODE_HOST_SESSION_ID OP_REASON OP_SERVICE_ACCOUNT_TOKEN OP_CONNECT_HOST
export OP_WHY_LANG=en OP_WHY_HOME="$tmp/share" OP_WHY_BIN="$tmp/bin"
passed=0 failed=0

check() { # name, expected text, actual text
  if [[ "$3" == *"$2"* ]]; then passed=$((passed + 1)); else failed=$((failed + 1)); printf 'FAIL %s\n  expected: %s\n  got: %s\n' "$1" "$2" "$3"; fi
}
refute() { # name, unwanted text, actual text
  if [[ "$3" != *"$2"* ]]; then passed=$((passed + 1)); else failed=$((failed + 1)); printf 'FAIL %s\n  unwanted: %s\n  got: %s\n' "$1" "$2" "$3"; fi
}
pause() { perl -e "select undef,undef,undef,$1"; }
alive() { [ -n "$(ps -o stat= -p "$1" | grep -v Z)" ] && echo yes || echo no; }

# Installer
mkdir -p "$tmp/bin" "$tmp/real"
echo "something else" > "$tmp/bin/op"
check "keeps a file that is not ours" "Nothing was changed" "$("$here/install.sh" 2>&1)"
rm "$tmp/bin/op"
check "installs" "Installed" "$("$here/install.sh" 2>&1)"
panel="$tmp/share/op-why"

# Text
text() { OP_WHY_TEXT=1 "$panel" "$$" "$@"; }
check "summary from the command" "In short: Wants to get «GitHub»." "$(text item get GitHub)"
check "flags are not the item" "Wants to get «GitHub»." "$(text item get --vault Work GitHub)"
check "reason from the caller" "In short: Needs it for the test." "$(OP_REASON='Needs it for the test.' text item get GitHub)"
check "title from the caller" "My agent" "$(OP_WHY_TITLE='My agent' text vault list)"
check "Norwegian" "Kort fortalt: Vil hente «GitHub»." "$(OP_WHY_LANG=nb text item get GitHub)"
check "reference in plain words" "the field «token» of «GitHub» in the vault «Work»" "$(text read 'x://Work/GitHub/token')"
check "label: names" "[Names only]" "$(text vault list)"
check "label: secrets" "[Can read secrets]" "$(text item get GitHub)"
check "label: changes" "[Makes changes]" "$(text item edit GitHub)"
check "label: deletes" "[Deletes]" "$(text item delete GitHub)"
check "label ignores the caller's reason" "[Deletes]" "$(OP_REASON='Only reads names.' text item delete GitHub)"
refute "no label for sign-in" "[" "$(text signin)"
check "shows which field" "--fields label=username" "$(text item get GitHub --fields label=username)"
check "quotes names with spaces" 'get "My item"' "$(text item get "My item")"
refute "hides an assigned value" "hunter2" "$(text item create password=hunter2)"
refute "hides a session token" "hunter2" "$(text vault list --session hunter2)"
refute "hides the started program" "hunter2" "$(text run -- env KEY=hunter2 serve)"

# Wrapper
cat > "$tmp/real/op" <<'EOF'
#!/bin/bash
echo "real: $*"; cat; exit 7
EOF
chmod +x "$tmp/real/op"
out="$(echo input | PATH="$tmp/bin:$tmp/real:$PATH" "$tmp/bin/op" item "two words"; echo "code $?")"
check "passes arguments" "real: item two words" "$out"
check "passes input" "input" "$out"
check "passes the exit code" "code 7" "$out"

# Window. Needs a signed-in desktop.
if [ "${SKIP_WINDOW:-}" != 1 ]; then
  sleep 6 & target=$!
  OP_WHY_PICTURE="$tmp/panel.png" "$panel" "$target" vault list & window=$!
  pause 4
  check "window is open while the CLI waits" "yes" "$(alive "$window")"
  check "window was drawn" "PNG" "$(file "$tmp/panel.png")"
  wait "$target"; pause 1
  check "window closes with the CLI" "no" "$(alive "$window")"

  # Placement by the prompt, on every screen. "1Password" here is an empty stand-in window.
  swiftc "$here/tests/fake-prompt.swift" -o "$tmp/1Password"
  screens=$(osascript -l JavaScript -e 'ObjC.import("AppKit"); $.NSScreen.screens.count')
  for ((n = 0; n < screens; n++)); do
    for case in "260 above" "60 below"; do
      sleep 20 & target=$!
      "$panel" "$target" vault list & window=$!
      check "screen $n: $case" "${case#* } centered" "$("$tmp/1Password" "$n" "${case% *}" "$window")"
      kill "$target" 2>/dev/null; wait "$target" 2>/dev/null
    done
  done

  perl -e 'system("sleep 6; true")' & target=$!
  "$panel" "$target" run -- program & window=$!
  pause 4
  check "window closes when the program has started" "no" "$(alive "$window")"
  kill "$target" 2>/dev/null
fi

check "uninstalls" "removed" "$("$here/install.sh" --uninstall)"
check "wrapper is gone" "gone" "$([ -e "$tmp/bin/op" ] || echo gone)"

echo "$passed passed, $failed failed"
[ "$failed" = 0 ]
