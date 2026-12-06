#!/usr/bin/env bash
# Login-handling tests for the macOS/Linux script. Runs it as "linux" with a fake
# secret-tool keyring and a fake agy; never touches a real keyring or profile.
set -u

repo="$(cd "$(dirname "$0")/.." && pwd)"
mg="$repo/multigravity"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

export MULTIGRAVITY_PLATFORM=linux
export MULTIGRAVITY_HOME="$work/home"
export FAKE_KEYRING="$work/keyring"
export MULTIGRAVITY_AGY="$work/bin/fake-agy"
mkdir -p "$work/bin" "$MULTIGRAVITY_HOME"

cat > "$work/bin/secret-tool" <<'EOF'
#!/usr/bin/env bash
case "$1" in
  lookup) [ -f "$FAKE_KEYRING" ] && cat "$FAKE_KEYRING" ;;
  store) cat > "$FAKE_KEYRING" ;;
  clear) rm -f "$FAKE_KEYRING" ;;
esac
exit 0
EOF
cat > "$work/bin/fake-agy" <<'EOF'
#!/usr/bin/env bash
case "${FAKE_AGY_MODE-}" in
  logout) rm -f "$FAKE_KEYRING" ;;
  sigint) kill -INT "$PPID"; kill -INT $$ ;;  # what Ctrl+C does to the process group
esac
exit 0
EOF
chmod +x "$work/bin/secret-tool" "$work/bin/fake-agy"
export PATH="$work/bin:$PATH"

passed=0
failed=0
result() {
  if [ "$1" = 0 ]; then echo "[PASS] $2"; passed=$((passed + 1)); else echo "[FAIL] $2"; failed=$((failed + 1)); fi
}

sys_cred='{"token":{"access_token":"sys"},"id_token_email":"system@example.test"}'
p1_cred='{"token":{"access_token":"p1"},"id_token_email":"p1@example.test"}'
mkdir -p "$MULTIGRAVITY_HOME/p1"
printf '%s' "$p1_cred" > "$MULTIGRAVITY_HOME/p1/.auth_vault"

# Email is read from id_token_email, as on Windows.
out="$("$mg" auth load p1 2>&1)"
[[ "$out" == *"(p1@example.test)"* ]]
result $? "auth load identifies the account from id_token_email"

# An empty keyring after agy exits must not delete the saved session.
printf '%s' "$sys_cred" > "$FAKE_KEYRING"
FAKE_AGY_MODE=logout "$mg" agy p1 >/dev/null 2>&1
[ "$(cat "$MULTIGRAVITY_HOME/p1/.auth_vault" 2>/dev/null)" = "$p1_cred" ]
result $? "empty keyring keeps the profile's saved session"
[ "$(cat "$FAKE_KEYRING" 2>/dev/null)" = "$sys_cred" ]
result $? "previous keyring login is restored after agy exits"

# Ctrl+C during agy must still restore the previous keyring login.
printf '%s' "$sys_cred" > "$FAKE_KEYRING"
FAKE_AGY_MODE=sigint "$mg" agy p1 >/dev/null 2>&1
[ "$(cat "$FAKE_KEYRING" 2>/dev/null)" = "$sys_cred" ]
result $? "Ctrl+C during agy still restores the previous keyring login"

# Copies keep settings but never the login. HOME is sandboxed for the shortcut files.
printf 'keep' > "$MULTIGRAVITY_HOME/p1/settings-marker"
keeps_settings_only() {
  [ -f "$MULTIGRAVITY_HOME/$1/settings-marker" ] && [ ! -e "$MULTIGRAVITY_HOME/$1/.auth_vault" ]
  result $? "$1 keeps settings but not the saved login"
}
HOME="$work/fakehome" "$mg" template save p1 tpl >/dev/null 2>&1
keeps_settings_only .templates/tpl
HOME="$work/fakehome" "$mg" clone p1 p1copy >/dev/null 2>&1
keeps_settings_only p1copy
cp "$MULTIGRAVITY_HOME/p1/.auth_vault" "$MULTIGRAVITY_HOME/.templates/tpl/"  # template from an older version
HOME="$work/fakehome" "$mg" new fromtpl --from tpl >/dev/null 2>&1
keeps_settings_only fromtpl

# Saved tokens are owner-only (NTFS under Git Bash cannot show this).
case "$(uname -s)" in
  MINGW* | MSYS* | CYGWIN*) echo "[SKIP] vault permissions (not observable on Windows)" ;;
  *)
    "$mg" auth save p1 >/dev/null 2>&1
    perms="$(stat -c %a "$MULTIGRAVITY_HOME/p1/.auth_vault" 2>/dev/null || stat -f %Lp "$MULTIGRAVITY_HOME/p1/.auth_vault")"
    [ "$perms" = 600 ]
    result $? "saved session file is owner-only (600)"
    ;;
esac

echo "$passed / $((passed + failed)) bash checks passed."
[ "$failed" = 0 ]
