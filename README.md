# Faberi Inbox

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="branding/logo_dark.svg">
  <img alt="Faberi" src="branding/logo.svg" width="230">
</picture>

Faberi Inbox runs Chatwoot Community Edition with Faberi branding on Linux amd64. [Faberi Inbox](https://inbox.faberi.dev) · [Chatwoot Community Edition](https://github.com/chatwoot/chatwoot)

## Image publishing

The workflow checks for the latest stable Chatwoot release every day. Before publishing a new image, the workflow checks `/`, `/app/login`, the favicon, and the page title. [Publishing workflow](https://github.com/faberi-dev/inbox/actions/workflows/publish.yml)

Each release has a version tag, a major version tag, and the `latest` tag. One example is `v4.20.3-ce`, `4`, and `latest`. The VPS tracks `ghcr.io/faberi-dev/inbox:4`. To upgrade to a new major version, change the tag in Docker Compose. [Public container package](https://github.com/orgs/faberi-dev/packages/container/package/inbox)

GitHub can disable the schedule after 60 days of repository inactivity. To restore the schedule, select **Enable workflow** on the **Actions** tab. [GitHub documentation](https://docs.github.com/en/actions/how-tos/manage-workflow-runs/disable-and-enable-workflows)

Build and test the image locally.

```sh
docker build --platform linux/amd64 \
  --build-arg CHATWOOT_VERSION=v4.20.3 -t faberi-inbox:test .
./scripts/test-image.sh faberi-inbox:test
```

## Manual updates

To check for a new Chatwoot release, select **Run workflow** in GitHub Actions. Check that the run succeeds.

Run these commands as root to apply an update on the VPS.

```sh
cd /opt/faberi-inbox
./update.sh
docker compose ps
curl -fsS https://inbox.faberi.dev/api
```

The timer runs the same script every day at 04:30 in `America/Sao_Paulo`. Check the next run and the update log.

```sh
systemctl list-timers --all faberi-inbox-update.timer
tail -n 20 /var/log/faberi-inbox-update.log
```

## Rollback

The script backs up PostgreSQL before each update. The script rolls back the image and database if the migration fails or `/api` fails to return HTTP 200 within three minutes.

Run these commands as root to roll back to the previous version.

```sh
cd /opt/faberi-inbox
./update.sh --rollback
curl -fsS https://inbox.faberi.dev/api
```

Rollback restores the backup from before the update. You lose any PostgreSQL changes after that backup. Rollback requires the associated backup within its retention period. Automatic updates resume when the `4` tag points to a different digest.

## Backups and secrets

The VPS keeps compressed PostgreSQL backups in `/opt/faberi-inbox/backups` for seven days. The script makes one backup each day and another before each migration.

The VPS stores `.env` at `/opt/faberi-inbox/.env`. Keep this file outside Git and the Docker build context. GitHub Actions supplies `GITHUB_TOKEN` during the workflow run. The VPS pulls the public image without credentials.
