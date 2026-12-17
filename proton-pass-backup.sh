#!/bin/bash
set +x
set +a
set -euo pipefail
umask 077
ulimit -c 0

fail() {
    printf 'Proton Pass backup failed: %s\n' "$1" >&2
    exit 1
}

if [[ $# -lt 2 || $# -gt 3 ]]; then
    printf 'Usage: %s /absolute/secret-directory /absolute/backup-directory [absolute/pass-cli]\n' "$0" >&2
    exit 2
fi

secret_dir=$1
backup_dir=$2
pass_cli=${3:-pass-cli}
[[ $secret_dir == /* && $backup_dir == /* ]] || fail "Use absolute directory paths."
[[ $# -eq 2 || $pass_cli == /* ]] || fail "Use an absolute path for pass-cli."
command -v "$pass_cli" >/dev/null || fail "Install pass-cli or supply its absolute path."

# Read single-line credentials without sourcing a shell file or inheriting
# previously exported variables with these names.
unset backup_token backup_password
for secret in token archive-password; do
    path="$secret_dir/$secret"
    [[ -f $path && ! -L $path ]] || fail "Missing regular secret file $path."
    if [[ $OSTYPE == darwin* ]]; then
        metadata=$(stat -f '%u:%Lp' "$path")
    else
        metadata=$(stat -c '%u:%a' "$path")
    fi
    [[ $metadata == "$EUID:600" || $metadata == "$EUID:400" ]] ||
        fail "Set $path to mode 600 or 400 and own it with the scheduled account."
done
backup_token=$(<"$secret_dir/token")
backup_password=$(<"$secret_dir/archive-password")
[[ -n $backup_token && $backup_token != *$'\n'* ]] || fail "Expected a single-line token."
[[ -n $backup_password && $backup_password != *$'\n'* ]] || fail "Expected a single-line archive password."

mkdir -p "$backup_dir" || fail "Cannot create the backup directory."
session_dir=''
staging_dir=''
logged_in=false
cleanup() {
    if "$logged_in"; then
        "$pass_cli" logout </dev/null >/dev/null 2>&1 || true
    fi
    if [[ -n $session_dir ]]; then
        rm -rf "$session_dir"
    fi
    if [[ -n $staging_dir ]]; then
        rm -rf "$staging_dir"
    fi
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

session_dir=$(mktemp -d "${TMPDIR:-/tmp}/proton-pass-backup.XXXXXXXX") ||
    fail "Cannot create the temporary session directory."
staging_dir=$(mktemp -d "${backup_dir%/}/.proton-pass.XXXXXXXX") ||
    fail "Cannot stage an archive in the backup directory."
export PROTON_PASS_SESSION_DIR="$session_dir"
export PROTON_PASS_KEY_PROVIDER=fs
export PROTON_PASS_NO_UPDATE_CHECK=1
export PASS_LOG_LEVEL=warn

if ! PROTON_PASS_PERSONAL_ACCESS_TOKEN="$backup_token" "$pass_cli" login \
    </dev/null >/dev/null 2>&1; then
    fail "Token login failed. Check the token, its expiration, and network access."
fi
logged_in=true
unset backup_token PROTON_PASS_PERSONAL_ACCESS_TOKEN

archive="$staging_dir/archive.html"
if ! PROTON_PASS_ARCHIVE_PASSWORD="$backup_password" "$pass_cli" export archive \
    --encrypt --password-env PROTON_PASS_ARCHIVE_PASSWORD --include-attachments \
    --output "$archive" </dev/null >/dev/null 2>"$session_dir/export.stderr"; then
    fail "Archive export failed. Check CLI support, network access, and token grants."
fi
unset backup_password

# The CLI prints progress to stderr too. Normalize its carriage returns and
# terminal escapes before checking for timestamped Rust log messages.
LC_ALL=C tr '\r' '\n' < "$session_dir/export.stderr" |
    LC_ALL=C sed -E $'s/\033\\[[0-9;]*[[:alpha:]]//g' > "$session_dir/export.log"
if LC_ALL=C grep -Eq '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[^[:space:]]+[[:space:]]+(WARN|ERROR)[[:space:]]' \
    "$session_dir/export.log"; then
    fail "Proton reported an export warning or error. Check vault and attachment access."
fi
if LC_ALL=C grep -Eq '^Collected [0-9]+ item\(s\) across 0 vault\(s\)' "$session_dir/export.log"; then
    fail "The export found zero vaults. Check the token grants."
fi
[[ -f $archive && -s $archive ]] || fail "The CLI did not write a nonempty archive."
chmod 600 "$archive"

timestamp=$(date -u +%Y%m%dT%H%M%SZ)
destination="${backup_dir%/}/proton-pass-$timestamp-${staging_dir##*.}.html"
mv "$archive" "$destination" || fail "Cannot publish the completed archive."
printf 'Proton Pass backup saved to %s\n' "$destination"
