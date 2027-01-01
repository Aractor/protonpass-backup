# Proton Pass Backup

Back up Proton Pass vaults on a schedule with Docker Compose. Each run writes a UTC timestamped ZIP such as `20261217T031500Z.zip`, with a separate Proton Pass import ZIP for each vault. If the token has access to items shared directly with it, they go in a separate “Shared with me” ZIP.

The ZIPs contain **unencrypted vault data**. Keep them on a private backup volume. The CLI export supplies passkey metadata only. The backup stores that metadata in login fields and records alias addresses as notes.

## 1. Create a backup token

Open **Settings → Access tokens → New token** in the Proton Pass app or browser extension. If your client doesn’t show **Access tokens**, open the Proton Pass web app and follow the same steps. [Proton Pass web app](https://pass.proton.me/) · [Proton access token guide](https://proton.me/support/pass-access-tokens)

1. Give the token a name such as **Scheduled Backup** and choose when it expires.
2. Leave **Use for AI agent** off.
3. Under **Vault access**, select one vault for a single-vault backup or select multiple vaults to back them up with one token. Set the role to **Viewer** for each selected vault. Viewer access is sufficient because backups only read vault items and download attachments when enabled.
4. Select **Create token**, copy the full token value, and use it as `PROTON_PASS_PERSONAL_ACCESS_TOKEN` in the next step.

> [!WARNING]
> The **Expires in** setting determines when backups will stop authenticating. Proton Pass allows a maximum token lifetime of **one year**. Before your chosen expiration date, renew the token or create a replacement with the same vault access. Replace `PROTON_PASS_PERSONAL_ACCESS_TOKEN` in `.env` and run `docker compose up -d` so the scheduler uses the new token. [Proton token expiration and renewal](https://developer.proton.me/pass-cli/reference/pat#pat-renew)

Each container uses one token and backs up the vaults that token can access. The container includes the Proton Pass CLI.

## 2. Configure the container

Save the [Docker Compose template](compose.yaml) and [`.env.example`](.env.example) from `dev` in the same directory on your Unraid host. The template pulls `ghcr.io/aractor/protonpass-backup:dev` for Linux AMD64.

In `compose.yaml`, replace `/path/to/proton-pass-backup` with your Unraid backup directory. `/backup` holds the ZIP archives. On first startup, the container assigns a fresh Docker-created backup directory to `PUID:PGID`. If you reuse a populated directory, make it writable by the configured user. The backup filesystem must support hard links and flushing files and directories with `fsync`.

The container generates its active scheduler crontab in a private directory under `/tmp`, alongside other temporary files such as the Proton Pass session and intermediate exports. Older deployments can remove the `/data` mount. With a writable `/data` mount, the container also saves a copy of the schedule there for reference.

Copy `.env.example` to `.env` and set these values. Keep `.env` private with `chmod 600 .env`. Users with access to Docker can read the container’s environment.

| Variable | Value |
| --- | --- |
| `PUID`, `PGID` | Container user and group IDs. Defaults to `99:100` for Unraid. |
| `TZ` | IANA time zone for the schedule, such as `America/Los_Angeles`. Defaults to `Etc/UTC`. |
| `BACKUP_SCHEDULE` | Five-field numeric cron expression. Defaults to `15 3 * * *` for 3:15 a.m. daily. |
| `PROTON_PASS_PERSONAL_ACCESS_TOKEN` | The token value returned by Proton. |
| `INCLUDE_ATTACHMENTS` | Set to `true` to include attachments. Defaults to `false`. |

## 3. Test and schedule backups

The GitHub Container Registry package is private. On Unraid, sign in as a GitHub user with package access. Enter a **classic GitHub personal access token** with `read:packages` at Docker’s password prompt. [GitHub Container Registry authentication](https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry#authenticating-to-the-container-registry)

From the directory containing `compose.yaml` and `.env`, pull the image and run a one-off backup.

```bash
docker login ghcr.io --username YOUR_GITHUB_USERNAME
docker compose pull
docker compose run --rm proton-pass-backup once
```

Open the new ZIP in the backup directory you mounted and check that it contains a ZIP for each vault you expected. Test an import before relying on scheduled backups. Then start the scheduler.

The one-off command prints live progress in your terminal. Scheduled runs write the same progress to the container logs.

At startup, scheduled mode looks up the token expiration with Proton and keeps it in memory. Container logs warn at 30 days, 7 days, and daily during the final week. After expiration, they warn hourly and scheduled backups are skipped. Proton uses the same rejection for expired, revoked, and invalid tokens. The scheduler skips backups for all three. If expiration cannot be verified due to a temporary API failure, scheduled backups wait for the lookup to succeed.

```bash
docker compose up -d
docker compose logs -f proton-pass-backup
```

To change the settings, edit `.env` and run `docker compose up -d` again. Before the token expires, create a replacement in **Settings → Access tokens** with the same vault access. Update `PROTON_PASS_PERSONAL_ACCESS_TOKEN` in `.env`, repeat the one-off backup, then run `docker compose up -d` so the scheduler uses the new token. Each run keeps earlier backups.

## Restore a vault

Extract the timestamped outer ZIP, then import the individual vault ZIP in Proton Pass. Select **Proton Pass** as the import source and upload the vault ZIP without extracting it. Backups created by earlier versions that contain `vault.html` can still be opened offline in a browser. [Proton Pass import instructions](https://proton.me/support/pass-import)
