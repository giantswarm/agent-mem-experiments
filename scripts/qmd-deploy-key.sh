#!/usr/bin/env bash
# Creates the read-only deploy key qmd uses to clone the KB, and its Secret.
#
# On the current branch of a giantswarm/workload-clusters-fleet clone it:
#   1. generates an ed25519 key pair in a temporary directory,
#   2. adds the public key as a read-only deploy key of the KB repository,
#   3. writes the private key and github.com's host keys (from GitHub's API) as the
#      SOPS-encrypted Secret qmd-git in operations-out-of-band/agent-mem-experiments,
#      and lists it in that directory's kustomization.yaml,
#   4. commits both files.
# The private key never leaves the temporary directory unencrypted, which is removed
# on exit. Details: docs/qmd.md.

set -euo pipefail

KB_REPO=${KB_REPO:-giantswarm/agent-mem-experiments-kb}
DIR=management-clusters/gazelle/organizations/giantswarm-production/workload-clusters/operations-out-of-band/agent-mem-experiments
SECRET=$DIR/qmd-git-secret.enc.yaml
SOPS_PUBKEY=management-clusters/gazelle/.sops.keys/.sops.operations.asc
SOPS_FPR=262E46EC171FF16AC517D37BD17F605E180DDAF8

die() { echo "error: $*" >&2; exit 1; }
[ "${1:-}" = --fleet ] && [ -n "${2:-}" ] || die "usage: $0 --fleet <workload-clusters-fleet clone>"
for t in git gh sops gpg ssh-keygen python3; do command -v "$t" >/dev/null || die "$t is required"; done

cd "$2"
[ -f "$DIR/kustomization.yaml" ] || die "$2 is not a workload-clusters-fleet clone"
[ "$(git branch --show-current)" != main ] || die "switch to the branch of the qmd pull request first"
[ -z "$(git status --porcelain)" ] || die "the working tree is not clean"
[ ! -e "$SECRET" ] || die "$SECRET exists already: rotate by deleting it and the old deploy key first"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
ssh-keygen -q -t ed25519 -N "" -C "qmd on gazelle/operations (read-only)" -f "$tmp/key"

gh api -X POST "repos/$KB_REPO/keys" -f title="qmd on gazelle/operations (read-only)" \
  -f key="$(cat "$tmp/key.pub")" -F read_only=true --jq '"deploy key \(.id) added to '"$KB_REPO"' (read-only: \(.read_only))"'
gh api meta --jq '.ssh_keys[] | "github.com " + .' > "$tmp/known_hosts"
[ -s "$tmp/known_hosts" ] || die "got no host keys from GitHub's API"

gpg --list-keys "$SOPS_FPR" >/dev/null 2>&1 || gpg --quiet --import "$SOPS_PUBKEY"
python3 - "$tmp/key" "$tmp/known_hosts" <<'PY' |
import sys
def block(path):
    return "\n".join("        " + l for l in open(path).read().rstrip("\n").split("\n"))
print("# qmd: read-only deploy key of the KB repository, and github.com's host keys.")
print("apiVersion: v1\nkind: Secret\nmetadata:\n    name: qmd-git\n    namespace: agent-mem-experiments\ntype: Opaque\nstringData:")
print("    ssh: |\n" + block(sys.argv[1]))
print("    known_hosts: |\n" + block(sys.argv[2]))
PY
  sops --encrypt --filename-override "$SECRET" --input-type yaml --output-type yaml /dev/stdin > "$SECRET.new"
mv "$SECRET.new" "$SECRET"

values=$(awk '/^stringData:/{f=1; next} /^[^ ]/{f=0} f && /^    [a-z_]+:/' "$SECRET")
[ "$(printf '%s\n' "$values" | grep -c 'ENC\[')" = 2 ] || die "the Secret is not encrypted as expected; not committing"

grep -q 'qmd-git-secret.enc.yaml' "$DIR/kustomization.yaml" \
  || printf '  - qmd-git-secret.enc.yaml\n' >> "$DIR/kustomization.yaml"

git add "$SECRET" "$DIR/kustomization.yaml"
git commit -q -m "chore(operations): read-only deploy key of the KB for qmd" \
  -m "Added with agent-mem-experiments scripts/qmd-deploy-key.sh."
echo "committed $SECRET on $(git branch --show-current); push the branch to update the pull request"
