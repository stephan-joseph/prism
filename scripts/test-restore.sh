#!/usr/bin/env bash
# Checks the safety rules of scripts/restore-data.sh without a cluster or Docker: a fake kubectl stands in for the pod.
#   scripts/test-restore.sh
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/out"
# fake kubectl: "exec ... tar czf -" (the safety backup) prints an empty archive; "exec -i ... tar xzf -" records what it was asked to extract
cat > "$T/bin/kubectl" <<'SH'
#!/bin/sh
case "$*" in
  *"tar czf -"*) tar czf - -C "$FAKE_EMPTY" . ;;
  *"tar xzf -"*) cat > "$FAKE_OUT/restored.tgz"; echo "$*" > "$FAKE_OUT/args" ;;
esac
SH
chmod +x "$T/bin/kubectl"; mkdir -p "$T/empty"
export PATH="$T/bin:$PATH" FAKE_EMPTY="$T/empty" FAKE_OUT="$T/out"

mk() {   # mk <name> <entries...>: an archive with those entries (each a file with a little content)
  local n="$1"; shift; local d="$T/src-$n"; mkdir -p "$d"
  for e in "$@"; do case "$e" in */) mkdir -p "$d/$e";; *) mkdir -p "$d/$(dirname "$e")"; echo x > "$d/$e";; esac; done
  tar czf "$T/$n.tgz" -C "$d" .
}
fail=0; n=0
check() {   # check "<what>" <expected exit> <archive>
  n=$((n+1)); rm -f "$T/out/args"
  ( cd "$T" && echo yes | "$HERE/restore-data.sh" "$3" >"$T/log" 2>&1 ); code=$?
  if [ "$code" = "$2" ]; then echo "ok $n  $1"; else echo "FAIL $n  $1 (exit $code, wanted $2)"; sed 's/^/      /' "$T/log" | tail -3; fail=1; fi
}
mk plain  users/a%40x.test audit/a1 estimates/e%2F0123456789abcdef usage/u1
mk lostfound users/a%40x.test audit/a1 lost+found/
mk extra  users/a%40x.test other/evil.txt
mk lostplus users/a%40x.test lost+found/sneaky.txt
mk shell  users/a%40x.test .ssh/authorized_keys
check "an ordinary backup is restored" 0 "$T/plain.tgz"
check "a backup of a whole disk, with its empty lost+found folder, is restored" 0 "$T/lostfound.tgz"
if grep -q -- "--exclude=./lost+found" "$T/out/args" 2>/dev/null; then n=$((n+1)); echo "ok $n  lost+found is not extracted"; else n=$((n+1)); echo "FAIL $n  lost+found is not excluded from the extraction"; fail=1; fi
check "a folder the tool does not own is refused" 1 "$T/extra.tgz"
check "a file hidden inside lost+found is refused" 1 "$T/lostplus.tgz"
check "a dot-folder such as .ssh is refused" 1 "$T/shell.tgz"
printf 'this is not an archive\n' > "$T/junk.tgz"; : > "$T/empty-file.tgz"
tar czf "$T/no-accounts.tgz" -C "$T/empty" .
mk onlyaudit audit/a1 usage/u1
check "a file that is not an archive is refused" 1 "$T/junk.tgz"
check "an empty file is refused" 1 "$T/empty-file.tgz"
check "a valid archive with nothing in it is refused" 1 "$T/no-accounts.tgz"
check "an archive with no accounts is refused" 1 "$T/onlyaudit.tgz"
check "a missing file is refused" 1 "$T/none.tgz"
[ "$fail" = 0 ] && echo "all restore checks pass" || { echo "restore checks FAILED"; exit 1; }
