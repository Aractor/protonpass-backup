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
    once)
        exec /usr/local/bin/proton-pass-backup.sh "$backup_dir" /usr/local/bin/pass-cli
        ;;
    schedule)
        ;;
    *)
        fail "Expected 'schedule' or 'once'."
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

# Deployments without a /data mount can still run with a temporary crontab.
config_dir=/tmp
if [[ -d /data ]]; then
    [[ -w /data && -x /data ]] || fail "Mount a directory at /data that PUID and PGID can write to."
    config_dir=/data
fi

crontab="$config_dir/proton-pass.crontab"
pending_crontab=$(mktemp "$config_dir/.proton-pass.crontab.XXXXXXXX") ||
    fail "Could not create the generated crontab."
trap 'rm -f -- "$pending_crontab"' EXIT
printf '%s %s %s %s %s exec /usr/local/bin/docker-entrypoint.sh once\n' \
    "${fields[@]}" > "$pending_crontab"
supercronic -test "$pending_crontab" || fail "BACKUP_SCHEDULE is invalid."
mv -fT -- "$pending_crontab" "$crontab" || fail "Could not save the generated crontab."
trap - EXIT
printf 'Proton Pass backup schedule: %s (%s)\n' "$schedule" "$TZ"
exec supercronic "$crontab"
