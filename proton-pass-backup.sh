#!/bin/bash
set +x
set -euo pipefail
umask 077
ulimit -c 0

fail() {
    printf 'Proton Pass backup failed: %s\n' "$1" >&2
    exit 1
}

backup_dir=${1:-/backup}
pass_cli=${2:-pass-cli}
[[ $backup_dir == /* && -d $backup_dir && -w $backup_dir && -x $backup_dir ]] ||
    fail "Use an existing, writable absolute backup directory."
[[ -n ${PROTON_PASS_PERSONAL_ACCESS_TOKEN:-} ]] || fail "Set PROTON_PASS_PERSONAL_ACCESS_TOKEN."
[[ -n ${EXPORT_ENCRYPTION_PASSWORD:-} ]] ||
    fail "Set EXPORT_ENCRYPTION_PASSWORD. Generate one with: openssl rand -hex 32"
export -n EXPORT_ENCRYPTION_PASSWORD
command -v "$pass_cli" >/dev/null || fail "Install pass-cli or supply its path."
script_dir=$(cd -- "$(dirname -- "$0")" && pwd)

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

printf 'Proton Pass backup: Signing in.\n'
if ! "$pass_cli" login </dev/null >/dev/null 2>&1; then
    fail "Token login failed. Check the token, its expiration, and network access."
fi
logged_in=true
unset PROTON_PASS_PERSONAL_ACCESS_TOKEN

archive="$session_dir/archive.html"
printf 'Proton Pass backup: Exporting vaults and items.\n'
if "$pass_cli" "${export_args[@]}" --output "$archive" \
    </dev/null 2>&1 >/dev/null | python3 -I "$script_dir/export-progress.py"; then
    :
else
    export_status=("${PIPESTATUS[@]}")
    [[ ${export_status[0]} == 0 ]] || fail "Archive export failed. Check network access and token grants."
    if [[ ${export_status[1]} == 3 ]]; then
        fail "Proton reported an export warning or error. Check vault and attachment access."
    fi
    fail "Could not read Proton Pass export progress."
fi
[[ -s $archive ]] || fail "The CLI did not write a nonempty archive."

staging_dir=$(mktemp -d "${backup_dir%/}/.proton-pass.XXXXXXXX") ||
    fail "Cannot stage a ZIP in the backup directory."
timestamp=$(date -u +%Y%m%dT%H%M%SZ)
destination="${backup_dir%/}/$timestamp.zip"
printf 'Proton Pass backup: Packaging the backup ZIP.\n'
if ! EXPORT_ENCRYPTION_PASSWORD="$EXPORT_ENCRYPTION_PASSWORD" \
    python3 -I "$script_dir/package-vaults.py" "$archive" "$staging_dir/backup.zip" "$destination"; then
    fail "Could not package or publish the Proton Pass export."
fi
printf 'Proton Pass backup saved to %s\n' "$destination"
