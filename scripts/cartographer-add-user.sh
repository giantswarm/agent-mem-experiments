#!/usr/bin/env bash
# Adds a Cartographer user of the PoC: a team member, or a read-only user.
#
# Works on a clone of giantswarm/workload-clusters-fleet. With --pr, on a new branch from
# origin/main; without --pr, on the current branch (not main), so that several runs put
# several users into one branch and one pull request. It:
#   1. creates a random token and adds it as TOKEN_<ID> to the SOPS-encrypted Secret,
#   2. adds the team to cartographer.auth.teams when it is not there yet,
#   3. adds the user to cartographer.auth.users: a team member writes team-<team>, company,
#      people and topics (topics comes from sharedWriteMaps); --read-only writes nothing,
# and commits both files. --pr pushes the branch and opens the pull request.
# With CARTOGRAPHER_ADMIN_TOKEN set it also creates the map team-<team> of a new team.
#
# The token is never committed in clear, printed to a log or passed on a command line:
# it goes to 1Password (--op-vault), or to --token-file, or to the clipboard, or (last resort)
# to the terminal.
#
# Details and the manual steps: docs/enrollment.md.

set -euo pipefail

FLEET_SUBDIR=management-clusters/gazelle/organizations/giantswarm-production/workload-clusters
CONFIGMAP=$FLEET_SUBDIR/operations/apps/agent-mem-experiments/cartographer-configmap.yaml
SECRET=$FLEET_SUBDIR/operations-out-of-band/agent-mem-experiments/cartographer-tokens-secret.enc.yaml
SOPS_PUBKEY=management-clusters/gazelle/.sops.keys/.sops.operations.asc
SOPS_FPR=262E46EC171FF16AC517D37BD17F605E180DDAF8
NAMESPACE=agent-mem-experiments
CARTOGRAPHER_URL=${CARTOGRAPHER_URL:-https://cartographer.operations.awsprod.gigantic.io}
KB=gs-memory

usage() {
  cat <<EOF
Usage: $0 --fleet DIR --user ID (--team SLUG | --read-only) [--op-vault VAULT | --token-file PATH] [--pr]

  --fleet DIR        clone of giantswarm/workload-clusters-fleet (clean working tree)
  --user ID          user id, lowercase kebab-case (jane, jane-doe)
  --team SLUG        the user's team (octopus); added to the team list when new
  --read-only        the user reads the whole KB and writes nothing (no team)
  --op-vault VAULT   store the new token in 1Password: an API Credential item
                     cartographer-<id> in VAULT, token in the field credential
  --token-file PATH  write the new token to PATH (mode 0600, must not exist)
  --pr               make the branch cartographer-user-<id> from origin/main, push it and
                     open the pull request with gh; without --pr, commit on the current
                     branch of DIR, which must not be main

Environment:
  KUBE_CONTEXT              kubectl context of the operations cluster, used to read the
                            existing tokens when you cannot decrypt the Secret yourself
  CARTOGRAPHER_ADMIN_TOKEN  creates the map team-<team> of a new team
EOF
  exit "${1:-2}"
}

HINT=  # how to undo a run that stopped halfway; set once the run changes the fleet clone
die() { echo "error: $*" >&2; [ -z "$HINT" ] || echo "$HINT" >&2; exit 1; }
need() { command -v "$1" >/dev/null || die "$1 is required"; }

FLEET= USER_ID= TEAM= READ_ONLY=false TOKEN_FILE= OP_VAULT= OPEN_PR=false
while [ $# -gt 0 ]; do
  case $1 in
    --fleet) FLEET=${2:?}; shift 2 ;;
    --user) USER_ID=${2:?}; shift 2 ;;
    --team) TEAM=${2:?}; shift 2 ;;
    --read-only) READ_ONLY=true; shift ;;
    --token-file) TOKEN_FILE=${2:?}; shift 2 ;;
    --op-vault) OP_VAULT=${2:?}; shift 2 ;;
    --pr) OPEN_PR=true; shift ;;
    -h|--help) usage 0 ;;
    *) echo "unknown argument: $1" >&2; usage ;;
  esac
done

[ -n "$FLEET" ] && [ -n "$USER_ID" ] || usage
if $READ_ONLY; then [ -z "$TEAM" ] || die "--read-only takes no --team"
else [ -n "$TEAM" ] || die "give --team SLUG, or --read-only"; fi
[[ $USER_ID =~ ^[a-z][a-z0-9-]{0,62}$ ]] || die "user id must match ^[a-z][a-z0-9-]*$"
[ -z "$TEAM" ] || [[ $TEAM =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]] || die "team must be lowercase kebab-case"
[ -z "$TOKEN_FILE" ] || [ ! -e "$TOKEN_FILE" ] || die "$TOKEN_FILE already exists"
[ -z "$TOKEN_FILE" ] || [ -z "$OP_VAULT" ] || die "give --op-vault or --token-file, not both"
for t in git sops gpg openssl python3; do need "$t"; done
! $OPEN_PR || need gh
OP_ITEM=cartographer-$USER_ID
if [ -n "$OP_VAULT" ]; then
  need op; need jq
  # Fail before any change: a token that cannot be stored is lost.
  op vault get "$OP_VAULT" >/dev/null || die "cannot open the 1Password vault $OP_VAULT (signed in?)"
  ! op item get "$OP_ITEM" --vault "$OP_VAULT" >/dev/null 2>&1 || die "1Password item $OP_ITEM already exists in $OP_VAULT"
fi

FLEET=$(cd "$FLEET" && pwd)
cd "$FLEET"
[ -f "$CONFIGMAP" ] && [ -f "$SECRET" ] || die "$FLEET is not a workload-clusters-fleet clone"
[ -z "$(git status --porcelain)" ] || die "the working tree of $FLEET is not clean"

KEY=TOKEN_$(printf '%s' "$USER_ID" | tr 'a-z-' 'A-Z_')
# --- the branch: a new one from the newest main with --pr, else the current one -------
if $OPEN_PR; then
  BRANCH=cartographer-user-$USER_ID
  git fetch -q origin main
  git switch -q -c "$BRANCH" origin/main
  HINT="stopped; the branch $BRANCH in $FLEET may hold partial changes: git -C $FLEET restore . && git -C $FLEET switch - && git -C $FLEET branch -D $BRANCH"
else
  BRANCH=$(git symbolic-ref --short -q HEAD) || die "HEAD of $FLEET is detached: switch to a branch"
  [ "$BRANCH" != main ] || die "$FLEET is on main: make a branch first, for example: git -C $FLEET switch -c cartographer-users origin/main"
  HINT="stopped; $FLEET may hold partial changes on $BRANCH: git -C $FLEET restore ."
fi
trap 'echo "$HINT" >&2' ERR

# --- 2 and 3: the team and the user in the ConfigMap ----------------------------------
# A line-based edit that keeps every comment: appends to the lists under cartographer.auth.
TEAM_ADDED=$(python3 - "$CONFIGMAP" "$USER_ID" "$TEAM" "$READ_ONLY" <<'PY'
import re, sys
path, uid, team, read_only = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4] == "true"
lines = open(path).read().split("\n")
ind = lambda l: len(l) - len(l.lstrip(" "))

def block(start):
    """Index after the last line of the block that starts at `start` (deeper-indented lines)."""
    base, end = ind(lines[start]), start + 1
    for i in range(start + 1, len(lines)):
        if lines[i].strip() == "":
            continue
        if ind(lines[i]) <= base:
            break
        end = i + 1
    return end

def find(key, lo, hi, depth):
    for i in range(lo, hi):
        if ind(lines[i]) == depth and re.match(rf"\s*{key}:(\s|$)", lines[i]):
            return i
    sys.exit(f"error: no {key}: in {path}")

def auth_block():
    a = next((i for i, l in enumerate(lines) if re.match(r"\s*auth:\s*$", l)), None)
    if a is None:
        sys.exit(f"error: no auth: in {path}")
    return a, block(a), ind(lines[a]) + 2

added = False
if team:
    auth, a_end, d = auth_block()
    teams = find("teams", auth + 1, a_end, d)
    t_end = block(teams)
    flow = re.match(r"(\s*teams:\s*)\[(.*)\]\s*$", lines[teams])
    current = [t.strip() for t in flow.group(2).split(",") if t.strip()] if flow else \
              [l.strip()[2:].strip() for l in lines[teams + 1:t_end] if l.strip().startswith("- ")]
    if team not in current:
        added = True
        if flow:
            lines[teams] = f"{flow.group(1)}[{', '.join(current + [team])}]"
        else:
            t_item = ind(lines[teams + 1]) if t_end > teams + 1 else d + 2
            lines[t_end:t_end] = [f"{' ' * t_item}- {team}"]

auth, a_end, d = auth_block()
users = find("users", auth + 1, a_end, d)
u_end = block(users)
ids = [m.group(1) for l in lines[users + 1:u_end] if (m := re.match(r"\s*- id:\s*(\S+)", l))]
if uid in ids:
    sys.exit(f"error: user {uid} is already in {path}")
item = ind(next(l for l in lines[users + 1:u_end] if l.lstrip().startswith("- ")))
if read_only:
    entry = [f"{' ' * item}- id: {uid}", f"{' ' * (item + 2)}readOnly: true"]
else:
    entry = [f"{' ' * item}- id: {uid}", f"{' ' * (item + 2)}teams: [{team}]",
             f"{' ' * (item + 2)}writeMaps: [company, people]"]
lines[u_end:u_end] = entry

open(path, "w").write("\n".join(lines))
print("true" if added else "false")
PY
)

# --- 1: the token and the Secret ------------------------------------------------------
gpg --list-keys "$SOPS_FPR" >/dev/null 2>&1 || gpg --quiet --import "$SOPS_PUBKEY"

# The existing tokens as JSON {KEY: value}: from the Secret file when you hold the
# private key, otherwise from the cluster.
if existing=$(sops -d --output-type json "$SECRET" 2>/dev/null); then
  existing=$(printf '%s' "$existing" | python3 -c 'import json,sys; print(json.dumps(json.load(sys.stdin).get("stringData", {})))')
  echo "existing tokens: from the Secret file"
else
  need kubectl
  existing=$(kubectl ${KUBE_CONTEXT:+--context "$KUBE_CONTEXT"} -n "$NAMESPACE" get secret cartographer-tokens -o json \
    | python3 -c 'import base64,json,sys; print(json.dumps({k: base64.b64decode(v).decode() for k, v in json.load(sys.stdin)["data"].items()}))')
  echo "existing tokens: from the cluster (you cannot decrypt the Secret file)"
  # Users that earlier runs added on this branch are not in the cluster yet: their tokens
  # come from 1Password, where those runs stored them.
  for k in $(awk '/^stringData:/{f=1; next} /^[^ ]/{f=0} f && /^ +TOKEN_[A-Z0-9_]+:/{sub(/:.*/, ""); print $1}' "$SECRET"); do
    printf '%s' "$existing" | python3 -c 'import json,sys; sys.exit(sys.argv[1] not in json.load(sys.stdin))' "$k" && continue
    id=$(printf '%s' "${k#TOKEN_}" | tr 'A-Z_' 'a-z-')
    [ -n "$OP_VAULT" ] || die "the Secret on $BRANCH has $k, which the cluster does not have yet: rerun with the --op-vault that stored it"
    v=$(op read --no-newline "op://$OP_VAULT/cartographer-$id/credential") || die "cannot read $k from op://$OP_VAULT/cartographer-$id/credential"
    existing=$(EXISTING=$existing K=$k V=$v python3 -c 'import json,os; t=json.loads(os.environ["EXISTING"]); t[os.environ["K"]]=os.environ["V"]; print(json.dumps(t))')
    echo "existing tokens: $k from 1Password"
  done
  unset v
fi

TOKEN=$(openssl rand -hex 32)
# Plain text goes from stdin to sops: it never touches the disk.
plain=$(EXISTING=$existing NEWKEY=$KEY NEWTOKEN=$TOKEN python3 - <<'PY'
import json, os
tokens = json.loads(os.environ["EXISTING"])
if os.environ["NEWKEY"] in tokens:
    raise SystemExit(f"error: the Secret already has {os.environ['NEWKEY']}")
tokens[os.environ["NEWKEY"]] = os.environ["NEWTOKEN"]
out = ["# Cartographer: one bearer token per user (TOKEN_<ID>, ids in cartographer.auth.users).",
       "apiVersion: v1", "kind: Secret", "metadata:", "    name: cartographer-tokens",
       "    namespace: agent-mem-experiments", "type: Opaque", "stringData:"]
out += [f"    {k}: {json.dumps(v)}" for k, v in tokens.items()]
print("\n".join(out))
PY
)
printf '%s\n' "$plain" | sops --encrypt --filename-override "$SECRET" --input-type yaml --output-type yaml /dev/stdin > "$SECRET.new"
mv "$SECRET.new" "$SECRET"
unset plain existing

values=$(awk '/^stringData:/{f=1; next} /^[^ ]/{f=0} f' "$SECRET")
[ -n "$values" ] && ! printf '%s\n' "$values" | grep -qv 'ENC\[' || die "the Secret has a value that is not encrypted; not committing"
printf '%s\n' "$values" | grep -q "^    $KEY: ENC\[" || die "$KEY is missing from the Secret"

# --- commit, and optionally the pull request -----------------------------------------
if $READ_ONLY; then what="read-only user $USER_ID"; else what="user $USER_ID of team $TEAM"; fi
git add "$CONFIGMAP" "$SECRET"
git commit -q -m "chore(operations): Cartographer $what" -m "Added with agent-mem-experiments scripts/cartographer-add-user.sh."
trap - ERR; HINT=
echo "committed on branch $BRANCH in $FLEET"
$OPEN_PR || echo "add more users, then push $BRANCH and open one pull request"

if $OPEN_PR; then
  git push -q -u origin "$BRANCH"
  if $READ_ONLY; then access="reads the whole KB and writes nothing"
  else access="reads the whole KB and writes \`team-$TEAM\`, \`company\`, \`people\` and \`topics\`"; fi
  gh pr create --base main --head "$BRANCH" --title "chore(operations): Cartographer $what" --body "Adds the Cartographer $what: their token (\`$KEY\` in the \`cartographer-tokens\` Secret) and their entry in \`cartographer.auth.users\`. The user $access.$($TEAM_ADDED && printf '\n\nAlso adds the team `%s` to `cartographer.auth.teams`.' "$TEAM")

After the merge Flux applies both and the config change restarts Cartographer.

Made with [\`scripts/cartographer-add-user.sh\`](https://github.com/giantswarm/agent-mem-experiments/blob/main/scripts/cartographer-add-user.sh)."
fi

# --- the map of a new team ------------------------------------------------------------
mcp() { # tool arguments-json
  local h=(-H "Authorization: Bearer $CARTOGRAPHER_ADMIN_TOKEN" -H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream')
  local u="$CARTOGRAPHER_URL/mcp/routed?kbs=$KB" sid
  sid=$(curl -sf -D - -o /dev/null "${h[@]}" -X POST "$u" -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"cartographer-add-user","version":"1"}}}' \
    | awk -F': ' 'tolower($1)=="mcp-session-id"{print $2}' | tr -d '\r')
  curl -sf "${h[@]}" ${sid:+-H "Mcp-Session-Id: $sid"} -X POST "$u" -d '{"jsonrpc":"2.0","method":"notifications/initialized"}' >/dev/null
  curl -sf "${h[@]}" ${sid:+-H "Mcp-Session-Id: $sid"} -X POST "$u" \
    -d "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"$1\",\"arguments\":$2}}"
}
if $TEAM_ADDED; then
  title="Team $(python3 -c 'import sys; print(sys.argv[1].replace("-", " ").title())' "$TEAM")"
  if [ -n "${CARTOGRAPHER_ADMIN_TOKEN:-}" ]; then
    need curl
    mcp map_create "{\"kb\":\"$KB\",\"name\":\"team-$TEAM\",\"title\":\"$title\",\"kind\":\"map\"}" | grep -q 'created' \
      && echo "created the map team-$TEAM" || echo "warning: map_create for team-$TEAM did not report created; check it" >&2
    mcp map_update "{\"kb\":\"$KB\",\"map\":\"team-$TEAM\",\"index\":\"generated\"}" >/dev/null || true
  else
    echo "new team: create the map team-$TEAM once, with the admin token (docs/enrollment.md, A new team)," \
      "or run this script with CARTOGRAPHER_ADMIN_TOKEN set. Writes to it are refused until it exists."
  fi
fi

# --- hand the token over --------------------------------------------------------------
OP_REF="op://$OP_VAULT/$OP_ITEM/credential"
stored=false
if [ -n "$OP_VAULT" ]; then
  # The token goes to op on stdin, in the item template, never on a command line.
  if printf %s "$TOKEN" | jq -Rs --arg t "$OP_ITEM" --arg u "$USER_ID" --arg h "$CARTOGRAPHER_URL" \
       '{title: $t, category: "API_CREDENTIAL", fields: [
          {id: "credential", type: "CONCEALED", value: .},
          {id: "username", type: "STRING", value: $u},
          {id: "hostname", type: "STRING", value: $h}]}' \
     | op item create --vault "$OP_VAULT" - >/dev/null; then
    stored=true
    echo "token for $USER_ID: stored in 1Password as $OP_REF"
  else
    echo "warning: op item create failed; handing the token over another way" >&2
  fi
fi
if $stored; then :
elif [ -n "$TOKEN_FILE" ]; then
  (umask 077; printf '%s\n' "$TOKEN" > "$TOKEN_FILE")
  echo "token for $USER_ID: written to $TOKEN_FILE"
elif command -v pbcopy >/dev/null; then printf '%s' "$TOKEN" | pbcopy; echo "token for $USER_ID: copied to the clipboard"
elif command -v wl-copy >/dev/null; then printf '%s' "$TOKEN" | wl-copy; echo "token for $USER_ID: copied to the clipboard"
elif command -v xclip >/dev/null; then printf '%s' "$TOKEN" | xclip -selection clipboard; echo "token for $USER_ID: copied to the clipboard"
elif [ -w /dev/tty ]; then printf 'token for %s (shown once): %s\n' "$USER_ID" "$TOKEN" > /dev/tty
else die "no way to hand over the token: rerun with --token-file"; fi
unset TOKEN
if $stored; then
  echo "Give $USER_ID access to the item, and the reference $OP_REF for step 3 of docs/user-guide.md."
else
  echo "Put it into a 1Password item shared with $USER_ID."
fi
echo "The token works once the pull request is merged and Cartographer restarted."
