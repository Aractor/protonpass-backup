# Proton Pass Backup

Run scheduled Proton Pass backups with Docker. Each successful run saves a new password-encrypted HTML archive of the vaults your backup token can access, including attachments. Keep the archive password somewhere you can reach without Proton Pass. Open the archive offline in a browser to recover individual entries. For direct import into Proton Pass, use the app’s encrypted ZIP export. [Proton Pass export and import](https://proton.me/support/pass-export)

## 1. Create a Proton Pass backup token

Install the Proton Pass CLI on your workstation, then sign in and create a token. Replace `Personal` with a vault name and repeat the last command for each vault you want to back up. [Install the Proton Pass CLI](https://developer.proton.me/pass-cli/guides/install)

```bash
pass-cli login
pass-cli vault list
pass-cli pat create --name "Scheduled Backup" --expiration 3m
pass-cli pat access grant --pat-name "Scheduled Backup" --vault-name "Personal" --role viewer
```

## 2. Configure Docker Compose

On your Docker host, put [`compose.yaml`](compose.yaml), [`compose.ghcr.yaml`](compose.ghcr.yaml), and [`.env.example`](.env.example) in the same directory. Copy `.env.example` to `.env` and edit these settings.

| Setting | What to enter |
| --- | --- |
| `SECRETS_DIR` | Absolute path to an existing private directory for the two secret files. |
| `BACKUP_DIR` | Absolute path to a separate existing directory for the archives. |
| `PUID` and `PGID` | Numeric user and group IDs for the container. The defaults are `99` and `100` for Unraid. |
| `BACKUP_SCHEDULE` | A five-field numeric cron expression. The default, `15 3 * * *`, runs daily at 3:15 a.m. |
| `TZ` | Time zone for the schedule. The default is `Etc/UTC`. |

In `SECRETS_DIR`, create a file named `token` containing only the Proton token value and a file named `archive-password` containing only the password you want to use to open the archives. Put one value on one line in each file. The user identified by `PUID` must own both files, be able to access the secrets directory, and be able to write to `BACKUP_DIR`. Set both files to mode `600` or `400`.

## 3. Run a backup and start the scheduler

The image is private and supports Linux AMD64 and ARM64. On the Docker host, sign in with a GitHub account that has package access. At the password prompt, enter a **classic GitHub personal access token** with `read:packages`. [GitHub Container Registry authentication](https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry#authenticating-to-the-container-registry)

Run these commands from the directory containing the Compose files.

```bash
docker login ghcr.io --username YOUR_GITHUB_USERNAME
docker compose -f compose.yaml -f compose.ghcr.yaml pull
docker compose -f compose.yaml -f compose.ghcr.yaml run --rm proton-pass-backup once
```

Open the new HTML file in `BACKUP_DIR`, unlock it with your archive password, and check that the expected vaults, items, and attachments are present. Then start the scheduler and check its logs.

```bash
docker compose -f compose.yaml -f compose.ghcr.yaml up -d
docker compose -f compose.yaml -f compose.ghcr.yaml logs -f proton-pass-backup
```

## Keep backups running

- **Change the schedule or time zone.** Edit `.env` and run the same `up -d` command. The scheduler waits until the next scheduled time.
- **Renew the Proton token before it expires.** Run `pass-cli pat renew --pat-name "Scheduled Backup" --expiration 3m` in your signed-in Proton CLI session. Replace the value in the `token` file, preserve its owner and permissions, and repeat the one-off backup command. [Proton token renewal](https://developer.proton.me/pass-cli/reference/pat#pat-renew)
- **Update the container.** Run the same `pull` and `up -d` commands.
