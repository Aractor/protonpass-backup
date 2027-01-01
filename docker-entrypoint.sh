#!/bin/bash
set -euo pipefail
umask 077

fail() {
    printf 'Proton Pass container: %s\n' "$1" >&2
    exit 1
}

# Docker's short bind syntax can create host directories as root-owned with mode 755.
initialize_mount() (
    local directory=$1
    mountpoint -q -- "$directory" || return 0
    case "$(stat -c '%u:%a' -- "$directory")" in
        0:755|0:2755) ;;
        *) return 0 ;;
    esac

    shopt -s dotglob nullglob
    local entries=("$directory"/*)
    if (( ${#entries[@]} > 0 )); then
        # The default config bind can be the only entry in a fresh backup directory.
        [[ $directory == /backup && ${#entries[@]} == 1 &&
            ${entries[0]} == /backup/config && /backup/config -ef /data ]] || return 0
    fi

    chown --no-dereference -- "+$puid:+$pgid" "$directory" ||
        printf 'Proton Pass container: Could not initialize ownership of %s for %s:%s.\n' \
            "$directory" "$puid" "$pgid" >&2
)

if (( EUID == 0 )); then
    puid=${PUID:-99}
    pgid=${PGID:-100}
    [[ $puid =~ ^[1-9][0-9]*$ && $pgid =~ ^[1-9][0-9]*$ ]] ||
        fail "PUID and PGID must be positive numeric IDs."
    initialize_mount /backup
    initialize_mount /data
    exec setpriv --reuid="$puid" --regid="$pgid" --clear-groups --inh-caps=-all \
        --no-new-privs -- "$0" "$@"
fi

[[ -n ${PROTON_PASS_PERSONAL_ACCESS_TOKEN:-} ]] ||
    fail "Set PROTON_PASS_PERSONAL_ACCESS_TOKEN."
[[ -n ${EXPORT_ENCRYPTION_PASSWORD:-} ]] ||
    fail "Set EXPORT_ENCRYPTION_PASSWORD. Generate one with: openssl rand -hex 32"
case "${INCLUDE_ATTACHMENTS-false}" in
    true|false) ;;
    *) fail "INCLUDE_ATTACHMENTS must be true or false." ;;
esac
backup_dir=/backup
# Keep older deployments working when their Compose file still mounts /backups.
if [[ ! -d $backup_dir && -d /backups ]]; then
    backup_dir=/backups
fi
[[ -d $backup_dir && -w $backup_dir && -x $backup_dir ]] ||
    fail "Mount a directory at /backup that PUID and PGID can write to."

case "${1:-schedule}" in
    scheduled)
        expiration=${PROTON_PASS_TOKEN_EXPIRES_AT:-}
        if [[ ! $expiration =~ ^[1-9][0-9]{0,11}$ ]] || (( $(date -u +%s) >= expiration )); then
            exit 0
        fi
        exec /usr/local/bin/proton-pass-backup.sh "$backup_dir" /usr/local/bin/pass-cli
        ;;
    once)
        exec /usr/local/bin/proton-pass-backup.sh "$backup_dir" /usr/local/bin/pass-cli
        ;;
    schedule)
        ;;
    *)
        fail "Expected 'schedule', 'scheduled', or 'once'."
        ;;
esac

export TZ="${TZ:-Etc/UTC}"
[[ $TZ != /* && $TZ != *..* && -f /usr/share/zoneinfo/$TZ ]] ||
    fail "Set TZ to an installed time zone such as Etc/UTC."

# Accept five numeric cron fields. Only the fixed backup command goes into
# the command portion of the generated crontab.
schedule=${BACKUP_SCHEDULE:-15 3 * * *}
[[ $schedule != *$'\n'* && $schedule != *$'\r'* ]] ||
    fail "BACKUP_SCHEDULE must be a single line."
IFS=$' \t' read -r -a fields <<< "$schedule"
[[ ${#fields[@]} -eq 5 ]] || fail "BACKUP_SCHEDULE must have five cron fields."
for field in "${fields[@]}"; do
    [[ $field =~ ^[0-9*/,-]+$ ]] || fail "Use numeric cron fields in BACKUP_SCHEDULE."
done

scheduler_dir=$(mktemp -d /tmp/proton-pass-scheduler.XXXXXXXX) ||
    fail "Could not create the private scheduler directory."
crontab="$scheduler_dir/proton-pass.crontab"
pending_record=''
cleanup_schedule() {
    rm -rf -- "$scheduler_dir"
    [[ -z $pending_record ]] || rm -f -- "$pending_record"
}
trap cleanup_schedule EXIT
printf '%s %s %s %s %s exec /usr/local/bin/docker-entrypoint.sh scheduled\n' \
    "${fields[@]}" > "$crontab"
supercronic -test "$crontab" || fail "BACKUP_SCHEDULE is invalid."

# Older deployments may still mount /data. Write a record there for reference.
if [[ -d /data ]]; then
    [[ -w /data && -x /data ]] || fail "Mount a directory at /data that PUID and PGID can write to."
    pending_record=$(mktemp /data/.proton-pass.crontab.XXXXXXXX) ||
        fail "Could not create the schedule record."
    cat -- "$crontab" > "$pending_record" || fail "Could not write the schedule record."
    mv -fT -- "$pending_record" /data/proton-pass.crontab ||
        fail "Could not save the schedule record."
fi
PROTON_PASS_TOKEN_EXPIRES_AT=$(env -u EXPORT_ENCRYPTION_PASSWORD python3 -I /usr/local/bin/token-expiration.py discover) ||
    fail "Could not determine the Proton token expiration."
export PROTON_PASS_TOKEN_EXPIRES_AT
printf 'Proton Pass backup schedule: %s (%s)\n' "$schedule" "$TZ"
env -u PROTON_PASS_PERSONAL_ACCESS_TOKEN -u EXPORT_ENCRYPTION_PASSWORD \
    python3 -I /usr/local/bin/token-expiration.py monitor &
exec supercronic "$crontab"
