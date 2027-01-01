# Proton Pass Backup

Proton Pass Backup exports your vaults on a schedule using the Proton Pass CLI. Each run writes a UTC-timestamped ZIP, such as `20261217T031500Z.zip`, with a separate Proton Pass import ZIP for each vault. Items shared directly with the token are grouped in a separate **Shared with me** ZIP.

> [!CAUTION]
> The outer ZIP is encrypted with AES-256. Keep the export password somewhere you can access without Proton Pass. Older backups created before encryption was added may contain plaintext vault data.

## Supported architectures

The `dev` image supports Linux AMD64 (`x86_64`), including AMD64 Unraid hosts.

## Version tags

| Tag | Description |
| --- | --- |
| `dev` | Current build from the `dev` branch. |
| `sha-<commit>` | Build tagged with its full Git commit SHA. Use the SHA of a `dev` build to pin that version. |

The image is hosted on GitHub Container Registry. [Package page](https://github.com/users/Aractor/packages/container/package/protonpass-backup)

## Application setup

### Create a Proton Pass token

1. Open **Settings → Access tokens → New token** in the Proton Pass app or browser extension. If that menu is unavailable in your client, use the web app. [Proton Pass web app](https://pass.proton.me/)
2. Give the token a name, choose an expiration, and leave **Use for AI agent** off.
3. Select each vault you want to back up and set its role to **Viewer**. This read-only role is sufficient for all backup operations, including attachment downloads. One token can cover several vaults.
4. Copy the full token value into `PROTON_PASS_PERSONAL_ACCESS_TOKEN` in your `.env` file. The container includes the Proton Pass CLI. [Proton access token guide](https://proton.me/support/pass-access-tokens)

> [!IMPORTANT]
> Proton Pass tokens expire after the period you select, up to **one year**. Scheduled backups stop when the token expires. Renew or replace the token before that date, update `PROTON_PASS_PERSONAL_ACCESS_TOKEN` in `.env`, and run `docker compose up -d` to apply it. [Token expiration and reminders](#token-expiration)

### Prepare the backup directory

Choose a private directory on your Unraid host and map it to `/backup`. The host filesystem must support hard links and `fsync` on files and directories. The container assigns fresh Docker-created directories to the configured user and group. For an existing directory, make sure that user can write to it.

## Usage

### Docker Compose

Save the DEV Compose template and environment example in the same directory. Copy `.env.example` to `.env`, set your token and schedule, and protect it with `chmod 600 .env`. Users with access to Docker can read the container’s environment. [Compose template](https://github.com/Aractor/protonpass-backup/blob/dev/compose.yaml) · [Environment example](https://github.com/Aractor/protonpass-backup/blob/dev/.env.example)

Generate an export password with `openssl rand -hex 32` and put the result in `EXPORT_ENCRYPTION_PASSWORD` in `.env`. Save the password for as long as you keep backups encrypted with it. Changing it applies to future backups.

Replace `/path/to/proton-pass-backup` with the host directory where you want to save ZIPs.

```yaml
services:
  proton-pass-backup:
    image: ghcr.io/aractor/protonpass-backup:dev
    pull_policy: always
    environment:
      PUID: "${PUID:-99}"
      PGID: "${PGID:-100}"
      TZ: "${TZ:-Etc/UTC}"
      BACKUP_SCHEDULE: "${BACKUP_SCHEDULE:-15 3 * * *}"
      PROTON_PASS_PERSONAL_ACCESS_TOKEN: "${PROTON_PASS_PERSONAL_ACCESS_TOKEN:?Set the Proton Pass token}"
      EXPORT_ENCRYPTION_PASSWORD: "${EXPORT_ENCRYPTION_PASSWORD:?Set EXPORT_ENCRYPTION_PASSWORD. Generate one with openssl rand -hex 32.}"
      INCLUDE_ATTACHMENTS: "${INCLUDE_ATTACHMENTS:-false}"
    restart: unless-stopped
    read_only: true
    security_opt:
      - no-new-privileges:true
    tmpfs:
      - /tmp:mode=1777
    volumes:
      - /path/to/proton-pass-backup:/backup
```

```bash
docker compose pull
docker compose run --rm proton-pass-backup once
```

Check the ZIP and test importing a vault before relying on scheduled backups. Then start the service and follow its logs.

```bash
docker compose up -d
docker compose logs -f proton-pass-backup
```

### Run a backup manually

From the running container’s terminal, run:

```bash
/usr/local/bin/docker-entrypoint.sh once
```

A manual run shows progress in the terminal. Scheduled runs show the same progress in the container logs. A successful run prints the ZIP path under `/backup`. Earlier backups are kept.

## Parameters

| Setting | Default | Description |
| --- | --- | --- |
| `PUID` | `99` | Numeric user ID for the scheduler and backups. |
| `PGID` | `100` | Numeric group ID for the scheduler and backups. |
| `TZ` | `Etc/UTC` | Time zone for the schedule, such as `America/Los_Angeles`. Archive filenames use UTC. |
| `BACKUP_SCHEDULE` | `15 3 * * *` | Five-field numeric cron expression. Runs daily at 3:15 a.m. in `TZ` by default. |
| `PROTON_PASS_PERSONAL_ACCESS_TOKEN` | Required | Full Proton Pass token value. Replace the example placeholder with your own token. |
| `EXPORT_ENCRYPTION_PASSWORD` | Required | Password for the outer AES-256 ZIP. Generate it with `openssl rand -hex 32`. |
| `INCLUDE_ATTACHMENTS` | `false` | Set to `true` to include attachments. |
| `/backup` | Bind mount | Host directory where the container saves completed ZIPs. |

The container uses a read-only root filesystem and a temporary `/tmp` mount for the active crontab, Proton Pass session, and intermediate export. It requires no inbound port mappings.

## Token expiration

On startup, scheduled mode retrieves the token’s expiration from Proton and keeps it in memory. The container logs reminders 30 days and 7 days before expiration, then daily through the final week. After expiration it warns hourly and skips scheduled backups. Proton reports expired, revoked, and invalid tokens through the same rejection. A temporary lookup failure pauses scheduled backups while the container retries.

To renew access, update `PROTON_PASS_PERSONAL_ACCESS_TOKEN` in `.env` with the renewed or replacement token and run `docker compose up -d`. [Proton token renewal](https://developer.proton.me/pass-cli/reference/pat#pat-renew)

## Restore a vault

1. Open the outer ZIP with an AES ZIP tool such as 7-Zip and enter the export password. Extract the individual vault ZIPs and `vaults.json`, which maps the numbered files to vault names.
2. Open **Import** in Proton Pass and choose **Proton Pass** as the source.
3. Upload the vault ZIP directly. [Proton Pass import guide](https://proton.me/support/pass-import)

Backups preserve passkey metadata in login fields and alias addresses as notes. The CLI does not export the private credential data needed to restore usable passkeys.

## Updating

```bash
docker compose pull
docker compose up -d
```

To change only the schedule or time zone, edit `.env` and run `docker compose up -d` to apply the new settings.
