# Proton Pass Backup

Back up Proton Pass vaults on a schedule with Docker Compose. Each run writes a UTC timestamped ZIP such as `20261217T031500Z.zip`, with a separate ZIP for each vault. Open the `vault.html` file inside a vault ZIP to browse its backup offline. If the token has access to items shared directly with it, Proton groups them in a separate “Shared with me” ZIP.

The ZIPs contain **unencrypted vault data**. Keep them on a private backup volume. The HTML is for offline recovery of data the Proton CLI exports. It uses a different format from the Proton Pass app’s importable ZIP and contains passkey metadata only. [Proton CLI export](https://developer.proton.me/pass-cli/reference/export) · [Proton Pass import and export](https://proton.me/support/pass-export)

## 1. Create a backup token

Use the Proton Pass CLI on your workstation to create a dedicated token. Repeat the last command for every vault you want to back up, replacing `Personal` with the vault name. [Proton token setup](https://developer.proton.me/pass-cli/reference/pat)

```bash
pass-cli login
pass-cli vault list
pass-cli pat create --name "Scheduled Backup" --expiration 3m
pass-cli pat access grant --pat-name "Scheduled Backup" --vault-name "Personal" --role viewer
```

## 2. Configure the container

The repository includes a [Docker Compose template](compose.yaml). Use `compose.yaml` from the `dev` checkout to build and run the container.

Copy [`.env.example`](.env.example) to `.env` in the project directory and set these values. Keep `.env` private with `chmod 600 .env`. Users with access to Docker can read the container’s environment.

| Variable | Value |
| --- | --- |
| `PUID`, `PGID` | Container user and group IDs. Defaults to `99:100` for Unraid. |
| `TZ` | IANA time zone for the schedule, such as `America/Los_Angeles`. Defaults to `Etc/UTC`. |
| `BACKUP_SCHEDULE` | Five-field numeric cron expression. Defaults to `15 3 * * *` for 3:15 a.m. daily. |
| `BACKUP_DIR` | Existing absolute path on the Docker host. Compose mounts it at `/backups`. The container user needs write access, and the filesystem must support hard links for atomic publication. |
| `PROTON_PASS_PERSONAL_ACCESS_TOKEN` | The token value returned by Proton. |
| `INCLUDE_ATTACHMENTS` | Set to `true` to include attachments. Defaults to `false`. |

## 3. Test and schedule backups

From the `dev` checkout, build the image and run a one-off backup.

```bash
docker compose build
docker compose run --rm proton-pass-backup once
```

Open the new ZIP in `BACKUP_DIR` and check the contents of each vault you expected. Then start the scheduler.

```bash
docker compose up -d
docker compose logs -f proton-pass-backup
```

To change the settings, edit `.env` and run `docker compose up -d` again. Before the token expires, renew it in your signed-in Proton CLI session, replace its value in `.env`, and repeat the one-off backup. Each run keeps earlier backups. [Proton token renewal](https://developer.proton.me/pass-cli/reference/pat#pat-renew)
