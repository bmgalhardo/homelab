#!/usr/bin/env bash
# gaia's bootstrap secrets, kept out of git: one passphrase-encrypted archive
# in /odin/backup/gaia/ on Hades. Run in an interactive terminal (age asks for
# the passphrase).
#
#   ./secrets.sh unpack FILE DIR   # decrypt FILE into DIR (created, mode 700)
#   ./secrets.sh refresh DIR       # rewrite DIR/k8s/ from the live gaia Secrets
#   ./secrets.sh pack DIR          # encrypt DIR, copy to Hades
#
# To change a secret: unpack, edit (or change it in gaia and refresh), pack,
# delete DIR. refresh uses $KUBECONFIG (default ~/.kube/gaia).
#
# Archive layout:
#   talos-secrets.yaml   talosctl gen secrets (input to talosctl gen config)
#   k8s/*.yaml           Namespaces + Secrets, applied once at bootstrap

set -euo pipefail

HADES_DIR=/odin/backup/gaia

# The hand-made Secrets the archive restores: namespace/name.
SECRETS=(vault/vault-unseal vault/vault-tls authentik/authentik omni/omni-asc omni/omni-oidc omni/omni-tls)
# Files from earlier layouts that refresh removes.
STALE=(authentik-secret-key.yaml)

refresh() {
  local dir=${1:?dir} s ns name f
  [ -d "$dir/k8s" ] || { echo "$dir/k8s: not found (unpack first)" >&2; exit 1; }
  export KUBECONFIG=${KUBECONFIG:-$HOME/.kube/gaia}
  for s in "${SECRETS[@]}"; do
    ns=${s%%/*} name=${s#*/} f="$dir/k8s/$name.yaml"
    # A Namespace + the Secret, without server-set metadata. JSON is valid YAML.
    kubectl -n "$ns" get secret "$name" -o json | python3 -c '
import json, sys
s = json.load(sys.stdin)
s["metadata"] = {"name": s["metadata"]["name"], "namespace": s["metadata"]["namespace"]}
ns = {"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": s["metadata"]["namespace"]}}
json.dump({"apiVersion": "v1", "kind": "List", "items": [ns, s]}, sys.stdout, indent=1)
' > "$f.new"
    mv "$f.new" "$f"
    echo "  $f"
  done
  for f in "${STALE[@]}"; do rm -fv "$dir/k8s/$f"; done
}

pack() {
  local dir=${1:?dir} name out
  [ -s "$dir/talos-secrets.yaml" ] && [ -d "$dir/k8s" ] ||
    { echo "$dir: expected talos-secrets.yaml and k8s/" >&2; exit 1; }
  echo "archive contents:"
  (cd "$dir" && find . -type f | sort | sed 's/^/  /')

  name="gaia-secrets-$(date +%Y%m%d-%H%M).age"
  out=$(umask 077 && mktemp)
  trap 'rm -f "$out"' EXIT
  tar -C "$dir" -c . | age -p > "$out"

  ssh -o BatchMode=yes hades "umask 077; mkdir -p $HADES_DIR; cat > $HADES_DIR/$name; sha256sum $HADES_DIR/$name" < "$out"
  echo "local sha256: $(sha256sum "$out" | cut -d' ' -f1)"
}

unpack() {
  local file=${1:?archive} dir=${2:?target dir}
  # umask: the archive stores 0664 files; unpacked secrets must be 0600.
  (umask 077 && mkdir -p "$dir" && age -d "$file" | tar -C "$dir" -x --no-same-permissions)
  echo "decrypted into $dir; delete it when done"
}

case "${1:-}" in
  pack)    shift; pack "$@" ;;
  refresh) shift; refresh "$@" ;;
  unpack)  shift; unpack "$@" ;;
  *)       sed -n '2,15p' "$0" >&2; exit 1 ;;
esac
