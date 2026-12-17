# Scheduled Proton Pass backup

`proton-pass-backup.sh` uses Proton's official CLI to write a dated, password-encrypted HTML archive. It requests attachments and exports the vaults and items accessible to a dedicated read-only personal access token. Each successful run creates a new file and keeps previous archives.

The HTML opens offline in a browser, even if you lose access to your Proton account. For a backup that Proton Pass can import directly, use the app's encrypted ZIP export. Proton documents the HTML and ZIP as different formats. [CLI archive](https://developer.proton.me/pass-cli/reference/export) · [ZIP export and import](https://proton.me/support/pass-export)

## Run in Docker

The Compose service builds a Debian slim image for AMD64 or ARM64. It uses Proton's checksum-verified Linux CLI and Supercronic. The build uses Alpine for the scheduler builder stage. The runtime uses Debian because the official Proton binary needs glibc. [Proton binary manifest](https://proton.me/download/pass-cli/versions.json) · [Linux compatibility notes](https://code.aneur.in/cloud/pass-cli-docker) · [Supercronic](https://github.com/aptible/supercronic)

1. Create the token and secret files using steps 2 and 3 below. You can create the token on your Mac and store the resulting files on the Docker host. For Unraid, choose a persistent private directory for the secrets and a separate directory for the archives.
2. Copy `.env.example` to `.env`. Set `SECRETS_DIR` and `BACKUP_DIR` to the absolute paths of those existing directories on the Docker host. Set the `PUID` and `PGID` environment variables for the scheduler and backup process. They default to the Unraid `nobody:users` IDs (`99:100`). That user must own the secret files with mode `600` or `400`, be able to traverse the private directory, and be able to write to the archive directory.
3. Set `BACKUP_SCHEDULE` to a five-field numeric cron expression. The default is `15 3 * * *` for 3:15 a.m. daily. The default `TZ` is `Etc/UTC`. Set it to `America/Los_Angeles` for Pacific time, or to your host's desired IANA time zone. The token and password are supplied by the read-only secret directory mount.
4. Build and run a one-off backup. Open the archive on the host and verify the vaults and attachments before starting the scheduler.

   ```bash
   docker compose build
   docker compose run --rm proton-pass-backup once
   docker compose up -d
   docker compose logs -f proton-pass-backup
   ```

   After changing the schedule or time zone in `.env`, run `docker compose up -d` to recreate the service with the new environment. Scheduled runs use the current token file, so token renewal only requires replacing the file and running another one-off check. The job waits for the next scheduled time after startup. The container opens no inbound ports.

### Use the published image

GitHub Actions publishes `ghcr.io/aractor/protonpass-backup:latest` for Linux AMD64 and ARM64 on pushes to `main`. Each build also gets a `sha-<commit>` tag. The package is private. Sign in on the Docker host as a GitHub user with access and use a classic GitHub token with `read:packages` when Docker prompts for a password. [GitHub Container Registry authentication](https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry#authenticating-to-the-container-registry)

With the same `.env` and host directories configured above, use both Compose files to pull the image, verify a one-off backup, and start the scheduler.

```bash
docker login ghcr.io --username YOUR_GITHUB_USERNAME
docker compose -f compose.yaml -f compose.ghcr.yaml pull
docker compose -f compose.yaml -f compose.ghcr.yaml run --rm proton-pass-backup once
docker compose -f compose.yaml -f compose.ghcr.yaml up -d
```

## Set up the backup

1. Install the current [Proton Pass CLI](https://developer.proton.me/pass-cli/guides/install) on the Mac or Linux host that will run the job. Version 2.8.1 fixed token access to items inside folders. Check that `pass-cli export archive --help` lists `--encrypt`, `--password-env`, and `--include-attachments`. Proton lists CLI access on paid Pass plans and Proton bundles. [CLI changelog](https://github.com/protonpass/pass-cli/blob/main/CHANGELOG.md) · [Plan availability](https://proton.me/blog/proton-pass-cli)

2. In an interactive session, sign in and create a dedicated token. Repeat the grant command for every vault you want to back up. If you add a vault later, grant it separately. For a vault or item someone else shares with you, check whether you can grant token access and verify that it appears in the first archive.

   ```bash
   pass-cli login
   pass-cli vault list
   pass-cli pat create --name "Scheduled Backup" --expiration 3m
   pass-cli pat access grant --pat-name "Scheduled Backup" --vault-name "Personal" --role viewer
   pass-cli pat access list-access --pat-name "Scheduled Backup"
   ```

   Save only the token value after the equals sign. Put it in a private directory on the scheduler host, outside synced folders and separate from the backup destination. Record the archive password somewhere you can reach if you lose access to Proton Pass. Use the same password across runs unless you also keep the passwords needed to open older archives. [Proton token setup and renewal](https://developer.proton.me/pass-cli/reference/pat)

3. Run this block on the scheduler host as the same account that will run the script. It prompts locally and hides both values as you type. For Unraid, replace the final path with a private directory on persistent storage outside SMB exports, such as a private appdata directory.

   ```bash
   /bin/bash -c '
     set -eu
     umask 077
     mkdir -p "$1"
     chmod 700 "$1"
     read -r -s -p "Proton Pass token: " token
     printf "\n"
     read -r -s -p "Archive password: " password
     printf "\n"
     read -r -s -p "Confirm archive password: " confirmation
     printf "\n"
     [[ -n $token && -n $password && $password == "$confirmation" ]] || exit 1
     printf "%s\n" "$token" > "$1/token"
     printf "%s\n" "$password" > "$1/archive-password"
   ' bash "$HOME/.config/proton-pass-backup"
   ```

4. From this project directory, run one backup and open the reported HTML file locally. Confirm the password prompt appears, unlock it, and spot-check every intended vault, an item inside a folder, and an attachment if you have one.

   ```bash
   /bin/bash "./proton-pass-backup.sh" \
     "$HOME/.config/proton-pass-backup" "$HOME/Backups/Proton Pass" \
     "$(command -v pass-cli)"
   ```

## Schedule it

For an always-on host with cron, add a line like this with `crontab -e`. The example runs daily at 3:15 a.m. in the host's local time. Replace the paths with the same absolute paths used in the first run, including the result of `command -v pass-cli`.

```cron
15 3 * * * /bin/bash "/path/to/proton-pass-backup.sh" "/private/path/to/secrets" "/path/to/Proton Pass Backups" "/path/to/pass-cli"
```

On Unraid, use the same command in the User Scripts plugin, set its schedule to **Custom**, and enter `15 3 * * *`. Include the command in a Bash script with a `#!/bin/bash` header. Keep the script, CLI binary, token files, and output directory on persistent storage. Run it manually in User Scripts once and check the log for the archive path before enabling the schedule.

Use an always-on host if your Mac is usually asleep at the scheduled time. Check your scheduler's output after the first scheduled run and when rotating the token. The job only publishes an archive if login and export succeed and it detects neither a CLI warning nor a zero-vault summary. Proton can report a skipped attachment as a warning while still writing an archive. Verify coverage in the browser whenever vault access changes. [Proton's archive export implementation](https://github.com/protonpass/pass-cli/tree/main/pass-cli/src/commands/export)

Before the token expires, run `pass-cli pat renew --pat-name "Scheduled Backup" --expiration 3m` in your interactive account session, replace the private token file while preserving its permissions, and run the job again. Proton rotates the token value immediately and preserves its grants. [Token renewal](https://developer.proton.me/pass-cli/reference/pat#pat-renew)
