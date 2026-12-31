#!/bin/bash
set +x
set -euo pipefail
umask 077
ulimit -c 0

fail() {
    printf 'Proton Pass backup failed: %s\n' "$1" >&2
    exit 1
}

backup_dir=${1:-/backups}
pass_cli=${2:-pass-cli}
[[ $backup_dir == /* && -d $backup_dir && -w $backup_dir && -x $backup_dir ]] ||
    fail "Use an existing, writable absolute backup directory."
[[ -n ${PROTON_PASS_PERSONAL_ACCESS_TOKEN:-} ]] || fail "Set PROTON_PASS_PERSONAL_ACCESS_TOKEN."
command -v "$pass_cli" >/dev/null || fail "Install pass-cli or supply its path."

export_args=(export archive)
case "${INCLUDE_ATTACHMENTS-false}" in
    true) export_args+=(--include-attachments) ;;
    false) ;;
    *) fail "INCLUDE_ATTACHMENTS must be true or false." ;;
esac

session_dir=''
staging_dir=''
logged_in=false
cleanup() {
    if "$logged_in"; then
        "$pass_cli" logout </dev/null >/dev/null 2>&1 || true
    fi
    [[ -z $session_dir ]] || rm -rf -- "$session_dir"
    [[ -z $staging_dir ]] || rm -rf -- "$staging_dir"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

session_dir=$(mktemp -d "${TMPDIR:-/tmp}/proton-pass-backup.XXXXXXXX") ||
    fail "Cannot create the temporary session directory."
export PROTON_PASS_SESSION_DIR="$session_dir"
export PROTON_PASS_KEY_PROVIDER=fs
export PROTON_PASS_NO_UPDATE_CHECK=1
export PASS_LOG_LEVEL=warn

if ! "$pass_cli" login </dev/null >/dev/null 2>&1; then
    fail "Token login failed. Check the token, its expiration, and network access."
fi
logged_in=true
unset PROTON_PASS_PERSONAL_ACCESS_TOKEN

archive="$session_dir/archive.html"
if ! "$pass_cli" "${export_args[@]}" --output "$archive" \
    </dev/null >/dev/null 2>"$session_dir/export.stderr"; then
    fail "Archive export failed. Check network access and token grants."
fi

# Proton can report missing items, folders, or attachments while still writing an archive.
LC_ALL=C tr '\r' '\n' < "$session_dir/export.stderr" |
    LC_ALL=C sed -E $'s/\033\\[[0-9;]*[[:alpha:]]//g' > "$session_dir/export.log"
if LC_ALL=C grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[^[:space:]]+[[:space:]]+(WARN|ERROR)[[:space:]]' \
    "$session_dir/export.log"; then
    fail "Proton reported an export warning or error. Check vault and attachment access."
fi
[[ -s $archive ]] || fail "The CLI did not write a nonempty archive."

staging_dir=$(mktemp -d "${backup_dir%/}/.proton-pass.XXXXXXXX") ||
    fail "Cannot stage a ZIP in the backup directory."
script_dir=$(cd -- "$(dirname -- "$0")" && pwd)
timestamp=$(date -u +%Y%m%dT%H%M%SZ)
destination="${backup_dir%/}/$timestamp.zip"
if ! python3 -I "$script_dir/package-vaults.py" "$archive" "$staging_dir/backup.zip" "$destination"; then
    fail "Could not package or publish the Proton Pass export."
fi
printf 'Proton Pass backup saved to %s\n' "$destination"
