#!/usr/bin/env bash
# Sends one anypush message, or a heartbeat, from a GitHub Actions step. The channel address is a secret: it is
# masked before anything runs, and nothing here prints it.
set -euo pipefail

channel="${ANYPUSH_CHANNEL:-}"
channel="${channel%/}"
if [ -z "$channel" ]; then
  echo "::error title=anypush::The channel input is empty. Put your channel address in a secret and pass it as channel: \${{ secrets.ANYPUSH_CHANNEL }}."
  exit 1
fi
token="${channel##*/}"
echo "::add-mask::$channel"
echo "::add-mask::$token"
case "$channel" in
  https://*/h/*) ;;
  *)
    if [[ "$channel" =~ ^[a-z2-7]{24,52}$ ]]; then
      channel="https://anypush.app/h/$channel"
    else
      echo "::error title=anypush::The channel is not an anypush channel address (https://anypush.app/h/...)."
      exit 1
    fi
    ;;
esac

status="$(printf '%s' "${ANYPUSH_JOB_STATUS:-}" | tr '[:upper:]' '[:lower:]')"
agent="anypush-github-action/1"
curl_opts=(-sS -m 20 --retry 3 --retry-connrefused -A "$agent" -o "$RUNNER_TEMP/anypush-answer.json" -w '%{http_code}')

if [ "${ANYPUSH_HEARTBEAT:-false}" = "true" ] && { [ "$status" = "success" ] || [ -z "$status" ]; }; then
  code=$(curl "${curl_opts[@]}" -X POST "$channel/0") || code=000
  if [ "$code" = "202" ]; then
    echo "anypush: heartbeat sent."
    echo "message-id=" >> "$GITHUB_OUTPUT"
    exit 0
  fi
  echo "::error title=anypush::The heartbeat was not taken (HTTP $code)."
  exit 1
fi

case "$status" in
  success)   word="succeeded" ;;
  failure)   word="failed" ;;
  cancelled) word="was cancelled" ;;
  "")        word="" ;;
  *)         word="$status" ;;
esac

message="${ANYPUSH_MESSAGE:-}"
if [ -z "$message" ]; then
  message="${ANYPUSH_DEFAULT_TEXT}${word:+ $word}"
fi
title="${ANYPUSH_TITLE:-$ANYPUSH_DEFAULT_TITLE}"
priority="${ANYPUSH_PRIORITY:-}"
if [ -z "$priority" ]; then
  if [ "$status" = "failure" ]; then priority="high"; else priority="normal"; fi
fi
url="${ANYPUSH_URL:-$ANYPUSH_RUN_URL}"

body=$(jq -nc --arg m "$message" --arg t "$title" --arg p "$priority" --arg u "$url" \
  '{message: $m, title: $t, priority: $p, url: $u}')
code=$(curl "${curl_opts[@]}" -X POST "$channel" -H 'Content-Type: application/json' \
  -H "Idempotency-Key: $ANYPUSH_KEY" --data-binary "$body") || code=000

case "$code" in
  202|200)
    id=$(jq -r '.id // empty' "$RUNNER_TEMP/anypush-answer.json" 2>/dev/null || true)
    echo "anypush: sent (message $id)."
    echo "message-id=$id" >> "$GITHUB_OUTPUT"
    ;;
  404)
    echo "::error title=anypush::No channel at this address. It may have been deleted: copy the address again from the app."
    exit 1 ;;
  422)
    reason=$(jq -r '.message // empty' "$RUNNER_TEMP/anypush-answer.json" 2>/dev/null || true)
    echo "::error title=anypush::The message was refused: ${reason:-invalid}."
    exit 1 ;;
  429)
    echo "::warning title=anypush::Too many messages for this channel just now; this one was not sent."
    exit 1 ;;
  *)
    echo "::error title=anypush::anypush did not take the message (HTTP $code)."
    exit 1 ;;
esac
