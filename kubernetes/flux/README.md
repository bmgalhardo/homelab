# Flux — GitOps for the elysium and gaia clusters

Each cluster's Flux reconciles only its own folder under `kubernetes/`.
Only what is **committed** is reconciled.

## Layout

```
kubernetes/
├── flux/clusters/<cluster>/  Flux entrypoint: flux-system + one root Kustomization per tier
├── shared/                   manifests used by both clusters, included by relative path
│                             (rbac-claude.yaml, monitoring/)
├── elysium/
│   ├── 10-infra-base/        cert-manager, VSO, MetalLB, nginx-gateway-fabric,
│   │                         Gateway API CRDs, local-path        (HelmReleases + CRDs)
│   ├── 20-infra-wiring/      Gateways, cert Issuers, MetalLB pool,
│   │                         Hades virtiofs PVs, external-dns
│   └── 30-apps/              the workloads (system/, immich/, _parked/)
└── gaia/                     same three tiers, the core services
```

Reconcile order, via `dependsOn`: `10-infra-base` → `20-infra-wiring` →
`30-apps`. Directory names and Kustomization names are identical, so
`flux get kustomizations` maps 1:1 onto the tree.

Moving a tier: move the folder and change its `path:` in
`flux/clusters/<cluster>/` in the same commit. A path that points at nothing
makes Flux prune everything the tier owned.

Shared manifests stay identical on both clusters; a cluster only patches
them from its own kustomization (monitoring: the Alloy env and node
placement). A shared chart bump reaches both clusters at once. Platform
charts (cert-manager, MetalLB, ...) are per cluster, so each upgrades on its
own.

**Which tier does a thing go in?** If tier 1 has to install its API before
the object can even be applied, it belongs in tier 2. Every custom resource
in `20-infra-wiring` (`Issuer`, `Gateway`, `IPAddressPool`,
`VaultStaticSecret`) has its CRD installed by tier 1 — that dependency *is*
the reason for the split, not a tidiness preference.

Tier 1 is reconciled with `wait: true`: Flux holds tier 2 until every
object in tier 1 is actually healthy. A `HelmRelease` is only a *request* —
kustomize-controller applies it and reports success immediately, while
helm-controller installs the chart asynchronously afterwards. Without the
gate, tier 2's custom resources would race the CRDs into existence.

## Bootstrap

With a classic GitHub token (`repo` scope, short expiry):
```sh
export GITHUB_TOKEN=...
flux bootstrap github \
  --context=<admin context> \
  --owner=bmgalhardo \
  --repository=homelab \
  --branch=main \
  --path=kubernetes/flux/clusters/<cluster> \
  --personal                                  # <cluster>: elysium | gaia
```

This installs the controllers, adds a deploy key to the GitHub repo, and
**commits a `flux-system/` dir** under `flux/clusters/<cluster>/`.

The uploaded deploy key goes away with the token. Replace it with one added
by hand, then delete the token:
```sh
flux create secret git flux-system --context=<admin context> \
  --url=ssh://git@github.com/bmgalhardo/homelab
# GitHub: repo Settings → Deploy keys → add the printed key, read-only, as flux-<cluster>
flux reconcile source git flux-system --context=<admin context>
```

Watching it:
```sh
flux get kustomizations --watch
flux get helmreleases -A
```

VSO syncs nothing until Vault trusts the cluster. Run once per cluster, with
the admin kubeconfig (see `infra/vault/README.md`):
```sh
VAULT_ADDR=https://vault.bgalhardo.internal \
VAULT_TOKEN=... \
./infra/vault/k8s-auth-bootstrap.sh <cluster>   # elysium | gaia
```