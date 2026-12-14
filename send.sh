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

# A question: answers to tap and/or a typed reply, and optionally the step waits for the answer.
fail() { echo "::error title=anypush::$1"; exit 1; }
wait_s=0
if [ -n "${ANYPUSH_WAIT:-}" ]; then
  if [[ "$ANYPUSH_WAIT" =~ ^([0-9]+)([smh]?)$ ]]; then
    n="${BASH_REMATCH[1]}"
    case "${BASH_REMATCH[2]}" in m) wait_s=$((n * 60)) ;; h) wait_s=$((n * 3600)) ;; *) wait_s=$n ;; esac
  else
    fail "The wait input is a number of seconds or a duration such as 90s or 10m."
  fi
  [ "$wait_s" -le 900 ] || fail "The wait input is at most 15 minutes."
fi
reply="${ANYPUSH_REPLY:-false}"
if [ -z "${ANYPUSH_ACTIONS:-}" ] && [ "$reply" != "true" ]; then
  [ -z "${ANYPUSH_WAIT:-}${ANYPUSH_DEFAULT:-}${ANYPUSH_EXPIRES:-}" ] || fail "wait, default and expires need actions or reply: true."
  ask_json=null
else
  ask_json=$(jq -nc --arg a "${ANYPUSH_ACTIONS:-}" --arg r "$reply" --arg d "${ANYPUSH_DEFAULT:-}" \
    --arg e "${ANYPUSH_EXPIRES:-}" --argjson w "$wait_s" '
    ($a | split(",") | map(gsub("^\\s+|\\s+$"; "")) | map(select(length > 0))) as $c
    | (if ($c | length) > 0 then {choices: $c} else {} end)
      + (if $r == "true" then {reply: true} else {} end)
      + (if $d != "" then {default: $d} else {} end)
      + (if $e != "" then {expires: (if ($e | test("^[0-9]+$")) then ($e | tonumber) else $e end)} else {} end)
      + (if $w > 0 then {wait: $w} else {} end)')
fi
image="${ANYPUSH_IMAGE:-}"
case "$image" in
  ""|https://*) ;;
  *) fail "The image input is the https address of a picture." ;;
esac

body=$(jq -nc --arg m "$message" --arg t "$title" --arg p "$priority" --arg u "$url" \
  --argjson ask "$ask_json" --arg ring "${ANYPUSH_RING:-false}" --arg image "$image" \
  '{message: $m, title: $t, priority: $p, url: $u}
   + (if $ask != null then {ask: $ask} else {} end)
   + (if $ring == "true" then {ring: true} else {} end)
   + (if $image != "" then {image: $image} else {} end)')
if [ "$wait_s" -gt 0 ]; then
  # The request is open until the answer comes; the idempotency key keeps a retry on the same question.
  curl_opts=(-sS -m $((wait_s + 30)) -A "$agent" -o "$RUNNER_TEMP/anypush-answer.json" -w '%{http_code}')
fi
code=$(curl "${curl_opts[@]}" -X POST "$channel" -H 'Content-Type: application/json' \
  -H "Idempotency-Key: $ANYPUSH_KEY" --data-binary "$body") || code=000

case "$code" in
  202|200)
    id=$(jq -r '.id // empty' "$RUNNER_TEMP/anypush-answer.json" 2>/dev/null || true)
    echo "anypush: sent (message $id)."
    echo "message-id=$id" >> "$GITHUB_OUTPUT"
    if [ "$wait_s" -gt 0 ]; then
      answer=$(jq -r '.answer // empty' "$RUNNER_TEMP/anypush-answer.json" 2>/dev/null || true)
      timed_out=$(jq -r '.timed_out // false' "$RUNNER_TEMP/anypush-answer.json" 2>/dev/null || echo false)
      via=$(jq -r '.ask.answered_via // empty' "$RUNNER_TEMP/anypush-answer.json" 2>/dev/null || true)
      # A typed reply is free text: write it as a multi-line output, so it cannot add outputs or commands.
      delim="ANYPUSH_$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"
      { echo "answer<<$delim"; printf '%s\n' "$answer"; echo "$delim"; echo "timed-out=$timed_out"; echo "answered-via=$via"; } >> "$GITHUB_OUTPUT"
      if [ "$via" = "default" ]; then
        echo "anypush: nobody answered in time; the default answer applies."
      elif [ -n "$answer" ]; then
        echo "anypush: the question was answered."
      else
        echo "anypush: nobody answered in time."
      fi
    fi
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
