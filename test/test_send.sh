#!/usr/bin/env bash
# Runs send.sh against a fake curl that records what it was asked to send and answers with a canned reply.
# No network, no real channel address: the address below is a made-up token.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"

cat > "$work/bin/curl" <<'EOF'
#!/usr/bin/env bash
# Fake curl: keep the arguments and the body, write the canned answer to -o, print the canned status.
out=""; body=""; args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
  case "${args[$i]}" in
    -o) out="${args[$((i + 1))]}" ;;
    --data-binary) body="${args[$((i + 1))]}" ;;
  esac
done
printf '%s\n' "$@" > "$FAKE_DIR/args"
printf '%s' "$body" > "$FAKE_DIR/body"
[ -z "$out" ] || cp "$FAKE_DIR/answer.json" "$out"
cat "$FAKE_DIR/code"
EOF
chmod +x "$work/bin/curl"

# 0. action.yml parses as the runner reads it (an unquoted ": " in a description broke it once), is within the
#    Marketplace's description limit, and declares the outputs send.sh writes.
python3 - "$here/action.yml" "$here/send.sh" <<'PY' && echo "ok   action.yml parses" || { echo "FAIL action.yml parses"; exit 1; }
import re, sys, yaml
d = yaml.safe_load(open(sys.argv[1]))
sh = open(sys.argv[2]).read()
assert len(d["description"]) <= 125, "description over 125 characters"
for out in re.findall(r'echo "([a-z-]+)=', sh) + re.findall(r'echo "([a-z-]+)<<', sh):
    assert out in d["outputs"], f"send.sh writes the output {out}, action.yml does not declare it"
for name, spec in d["inputs"].items():
    assert "description" in spec, f"input {name} has no description"
PY

channel="https://anypush.app/h/aaaaaaaaaaaaaaaaaaaaaaaa"
fails=0
check() { # name, condition result
  if [ "$2" = "ok" ]; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi
}

run() { # env assignments... ; runs send.sh with a clean output file
  : > "$work/output"
  env -i PATH="$work/bin:/usr/bin:/bin" HOME="$work" RUNNER_TEMP="$work" GITHUB_OUTPUT="$work/output" FAKE_DIR="$work" \
    ANYPUSH_CHANNEL="$channel" ANYPUSH_KEY=k1 ANYPUSH_DEFAULT_TITLE=repo ANYPUSH_DEFAULT_TEXT=text ANYPUSH_RUN_URL=https://example.com/run \
    "$@" bash "$here/send.sh" > "$work/log" 2>&1
}

# 1. A plain message has no ask, no ring, no image.
echo 202 > "$work/code"; echo '{"id": 7}' > "$work/answer.json"
run ANYPUSH_MESSAGE=hello
[ "$(jq -c 'keys' "$work/body")" = '["message","priority","title","url"]' ] && check "plain message body" ok || check "plain message body" no
grep -q '^message-id=7$' "$work/output" && check "message-id output" ok || check "message-id output" no

# 2. A question that waits: the ask object, a seconds wait, the answer in the outputs, a long curl timeout.
echo 200 > "$work/code"; echo '{"id": 8, "answer": "Deploy", "timed_out": false, "ask": {"answered_via": "app"}}' > "$work/answer.json"
run ANYPUSH_MESSAGE="Deploy build 412?" ANYPUSH_ACTIONS="Deploy, Hold" ANYPUSH_DEFAULT=Hold ANYPUSH_WAIT=10m ANYPUSH_EXPIRES=2h \
  ANYPUSH_RING=true ANYPUSH_IMAGE=https://example.com/p.png
[ "$(jq -c '.ask' "$work/body")" = '{"choices":["Deploy","Hold"],"default":"Hold","expires":"2h","wait":600}' ] && check "ask object" ok || check "ask object" no
[ "$(jq -r '.ring, .image' "$work/body" | paste -sd' ')" = 'true https://example.com/p.png' ] && check "ring and image" ok || check "ring and image" no
grep -q -x -- '630' "$work/args" && check "curl waits wait+30 s" ok || check "curl waits wait+30 s" no
grep -q '^answered-via=app$' "$work/output" && check "answered-via output" ok || check "answered-via output" no
grep -q '^timed-out=false$' "$work/output" && sed -n '/^answer<</,/^ANYPUSH_/p' "$work/output" | grep -q '^Deploy$' && check "answer outputs" ok || check "answer outputs" no

# 3. A typed reply with a newline and a fake output cannot add an output or a command.
echo 200 > "$work/code"; printf '{"id": 9, "answer": "yes\\nmessage-id=1\\n::error::x", "timed_out": false}\n' > "$work/answer.json"
run ANYPUSH_MESSAGE=q ANYPUSH_REPLY=true ANYPUSH_WAIT=30
# Read the file as the runner does: what sits between `answer<<DELIM` and DELIM is the value, not more outputs.
awk '/^answer<</ { d = substr($0, 9); inblock = 1; next } inblock && $0 == d { inblock = 0; next } !inblock' "$work/output" > "$work/outside"
[ "$(grep -c '^message-id=' "$work/outside")" = 1 ] && grep -q '^message-id=9$' "$work/outside" \
  && [ "$(grep -c '^answer<<' "$work/output")" = 1 ] && check "a reply cannot add an output" ok || check "a reply cannot add an output" no
! grep -q '::error::x' "$work/log" && check "a reply is not echoed to the log" ok || check "a reply is not echoed to the log" no

# 4. Refusals before anything is sent.
echo 202 > "$work/code"; echo '{"id": 1}' > "$work/answer.json"
rm -f "$work/body"
run ANYPUSH_MESSAGE=q ANYPUSH_WAIT=5m && r=0 || r=$?
{ [ "$r" != 0 ] && [ ! -e "$work/body" ]; } && check "wait without actions is refused" ok || check "wait without actions is refused" no
run ANYPUSH_MESSAGE=q ANYPUSH_ACTIONS="a,b" ANYPUSH_WAIT=20m && r=0 || r=$?
{ [ "$r" != 0 ] && [ ! -e "$work/body" ]; } && check "wait over 15m is refused" ok || check "wait over 15m is refused" no
run ANYPUSH_MESSAGE=q ANYPUSH_IMAGE=http://example.com/p.png && r=0 || r=$?
{ [ "$r" != 0 ] && [ ! -e "$work/body" ]; } && check "a non-https image is refused" ok || check "a non-https image is refused" no

[ "$fails" = 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }
