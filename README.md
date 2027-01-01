# Proton Pass Backup

Proton Pass Backup exports your vaults on a schedule using the Proton Pass CLI. Each run writes a UTC-timestamped ZIP, such as `20261217T031500Z.zip`, with a separate Proton Pass import ZIP for each vault. Items shared directly with the token are grouped in a separate **Shared with me** ZIP.

> [!CAUTION]
> Proton Pass Backup 1.0.0 encrypts the outer ZIP with AES-256 and requires an export password. Keep your backup directory private and store the password somewhere you can access without Proton Pass. ZIPs made by older images may contain plaintext vault data.

## Supported architectures

Main-branch releases support Linux AMD64 (`x86_64`, including Unraid) and ARM64 (`aarch64`). Development builds support Linux AMD64.

## Version tags

| Tag | Description |
| --- | --- |
| `latest` | Current stable release. |
| `1.0.0` | Proton Pass Backup 1.0.0 for Linux AMD64 and ARM64. |
| `dev` | Current development build from `dev`. |
| `sha-<commit>` | A specific published build pinned by its full Git commit SHA. |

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

Save the Compose template and environment example for the image you want to run.

| Image tag | Compose template | Environment example |
| --- | --- | --- |
| `latest` | [Main Compose template](https://github.com/Aractor/protonpass-backup/blob/main/compose.yaml) | [Main environment example](https://github.com/Aractor/protonpass-backup/blob/main/.env.example) |
| `1.0.0` | [Version 1.0.0 Compose template](https://github.com/Aractor/protonpass-backup/blob/v1.0.0/compose.yaml) | [Version 1.0.0 environment example](https://github.com/Aractor/protonpass-backup/blob/v1.0.0/.env.example) |
| `dev` | [DEV Compose template](https://github.com/Aractor/protonpass-backup/blob/dev/compose.yaml) | [DEV environment example](https://github.com/Aractor/protonpass-backup/blob/dev/.env.example) |

Copy `.env.example` to `.env`, set your token and schedule, and protect it with `chmod 600 .env`. Set `PROTON_PASS_BACKUP_TAG=1.0.0` to pin the release or `PROTON_PASS_BACKUP_TAG=dev` to follow development builds. Users with access to Docker can read the container environment. Replace `/path/to/proton-pass-backup` in Compose with the host directory where you want to save ZIPs.

Generate an export password with `openssl rand -hex 32` and put the result in `EXPORT_ENCRYPTION_PASSWORD` in `.env`. Save the password for as long as you keep backups encrypted with it. Changing it applies to future backups.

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
| `PROTON_PASS_BACKUP_TAG` | `latest` | Image tag. Use a release version or a published `sha-<commit>` tag to pin a build. |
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

1. Open the outer ZIP and extract the individual vault ZIPs. For encrypted backups, use an AES-capable tool such as 7-Zip, enter the export password, and check `vaults.json` for the vault names.
2. Open **Import** in Proton Pass and choose **Proton Pass** as the source.
3. Upload the vault ZIP directly. [Proton Pass import guide](https://proton.me/support/pass-import)

Backups preserve passkey metadata in login fields and alias addresses as notes. The CLI does not export the private credential data needed to restore usable passkeys.

## Updating

```bash
docker compose pull
docker compose up -d
```

To change only the schedule or time zone, edit `.env` and run `docker compose up -d` to apply the new settings.

## Release workflow

Make changes on `dev` first. Advance `main` only to commits already on `dev`. Every build gets a commit SHA tag. Main builds become `latest` after the Compose deployment check passes. Publishing a stable GitHub release also tags its verified image with the release version.
