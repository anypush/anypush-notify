# anypush notify

Push a notification to your Android phone from a GitHub Actions workflow, with [anypush](https://anypush.app).
Or send a silent heartbeat, and let anypush tell you when a scheduled workflow **stops running**.

- One step, no account token: your channel's address is the only setting.
- `job-status: ${{ job.status }}` turns "the build failed" into a high-priority push.
- `heartbeat: true` makes a successful run silent. Give the channel a deadline in the app ("tell me if this goes
  quiet for 1 day"), and you hear about the nightly job that quietly stopped: a disabled schedule, a broken cron
  expression, a runner that never picked it up.

## Setup

1. Install anypush on your Android phone ([Google Play](https://play.google.com/store/apps/details?id=app.anypush&utm_source=github&utm_medium=action&utm_campaign=anypush-notify)),
   make a channel and copy its address (`https://anypush.app/h/...`).
2. In your repository: **Settings → Secrets and variables → Actions → New repository secret**, name
   `ANYPUSH_CHANNEL`, value the address. Anyone with the address can push to your phone, so keep it in a secret.

## Examples

Tell me when a build fails:

```yaml
- uses: anypush/anypush-notify@v1
  if: failure()
  with:
    channel: ${{ secrets.ANYPUSH_CHANNEL }}
    job-status: ${{ job.status }}
```

Every run, with how it went (a failure is high priority, a success normal):

```yaml
- uses: anypush/anypush-notify@v1
  if: always()
  with:
    channel: ${{ secrets.ANYPUSH_CHANNEL }}
    job-status: ${{ job.status }}
```

A nightly job that stays silent while it works, and buzzes when it fails or stops running:

```yaml
on:
  schedule:
    - cron: "17 3 * * *"
jobs:
  backup:
    runs-on: ubuntu-latest
    steps:
      - run: ./backup.sh
      - uses: anypush/anypush-notify@v1
        if: always()
        with:
          channel: ${{ secrets.ANYPUSH_CHANNEL }}
          job-status: ${{ job.status }}
          heartbeat: true
```

Then, in the app, open the channel and switch on **Alert me if it goes quiet** with 1 day. A successful run is a
heartbeat (no notification); a failed run is a high-priority notification; no run at all is an alert from anypush
once the day is up.

Your own words, and a link:

```yaml
- uses: anypush/anypush-notify@v1
  with:
    channel: ${{ secrets.ANYPUSH_CHANNEL }}
    title: Release
    message: v${{ github.ref_name }} is on the store
    priority: low
    url: https://github.com/${{ github.repository }}/releases
```

## Inputs

| Input | Default | |
|---|---|---|
| `channel` | (required) | Your channel's address, from a secret. |
| `message` | workflow, run number, branch, and the job's status | The notification's text (up to 4096 characters). |
| `title` | the repository | Up to 256 characters. |
| `priority` | `high` for a failure, else `normal` | `low`, `normal` or `high`. |
| `url` | the run's page | Opened when you tap the notification. |
| `job-status` | | `${{ job.status }}`: `success`, `failure` or `cancelled`. |
| `heartbeat` | `false` | `true`: a successful run sends a silent heartbeat instead of a notification. |

Output: `message-id`, the id of the message the channel kept.

A retried step sends once: each message carries an idempotency key made of the run, its attempt, the job (and its place in a matrix) and the step.

## Without this action

It is one HTTP call, so `curl` works in any CI:

```sh
curl -fsS -m 10 --retry 3 -H "Title: Build" -d "Build failed on main" "$ANYPUSH_CHANNEL"
# or, after a job, its exit status: 0 is a silent heartbeat, anything else an alert
./job.sh; curl -fsS -m 10 --retry 3 -X POST "$ANYPUSH_CHANNEL/$?"
```

More at [anypush.app/webhooks](https://anypush.app/webhooks).

## About anypush

anypush is an Android app (Android 7 and up), free to start, with no ads. It has no iPhone or desktop app. Each
channel is one address you can POST to from scripts, cron, CI and home automation.

MIT licensed.
