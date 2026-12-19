# Homelab Atlas - Project Instructions

Shared instructions for Claude Code and Codex. `CLAUDE.md` points to this
file, and `.claude/` points to `.agents/`. Keep shared context in `.agents/`.

## What This Is

2-node Proxmox cluster (Olympus) running K8s and VMs.
Domain: `bgalhardo.internal`
Network: `192.168.1.0/24`

**Nodes:**
- **Apollo (197)** — Beelink S12 Pro, always-on. Proxmox host + K8s control/worker + corosync LXC
- **Hades (198)** — Ryzen 5 PC, power-managed. Proxmox host + NAS (NFS)
- **Hermes (199)** — Pi B+ (Alpine), power-managed. DNS + load balancer (independent)

## Key Facts

| Aspect | Status |
|--------|--------|
| **Cluster** | 2-node + Apollo LXC qdevice |
| **K8s** | Single control plane (not HA) |
| **Deployment** | Static Docker Compose per VM (Ansible retired 2026-08-21) |
| **DNS** | dnsmasq on Hermes (independent) |
| **Storage** | virtiofs from Hades for k8s media/photos; `local-path` on a dedicated per-node disk for PVCs (NFS retired at the elysium rebuild) |
| **Certificates** | Vault-managed, *.bgalhardo.internal |

## Documentation

**Quick Reference:** Start in `.agents/context`
- `hardware.md` — Rack layout, specs, devices
- `network.md` — IPs, DNS, VLANs
- `services.md` — What runs where, dependencies; where to read the last
  Argus report (athena section)
- `storage.md` — NFS, backups, snapshots
- `deployment.md` — How to deploy (static compose per VM, no Ansible)

**Plans, private:** `homelab/` in the context store (`overmind memory ls homelab`, `overmind memory get homelab/<file>`)
- `backup-strategy.md` — 3-2-1 plan, RTO/RPO
- `known-issues.md` — Open problems that are known and accepted for now. Argus
  reads it every run, so a problem listed there is reported once as info,
  not as a new finding each night. Short: one line per issue
- `todos.md` — Actions, blockers, priorities: the plans behind the issues
- `argus.md` — Centralized logging + daily report agent (design & progress)
- `ai-poc.md` — GPU node + MLOps POC (what the 750 Ti can run, build order)

### Public homelab, private home

This repo is public: the platform and how it runs. The private `home` repo
(Forgejo) holds everything personal that runs on it.
- Here: hosts, clusters, networking, storage, secrets wiring, shared services
  and the apps' platform side (namespaces, deployments, Vault paths).
- In `home`: the house, Home Assistant, the Shellys, and personal config such as
  Kometa's collection rules. Flux deploys it from `home` (`40-home*` in
  `kubernetes/flux/clusters/elysium/40-home.yaml`).
- A new deployment that is personal goes in `home`; this repo adds only the
  Flux Kustomization and the infra it needs.

### Public context vs private plans

- `.agents/context/` (L1) is a neutral description of how the homelab is built
  and run: what exists, where, how to operate it. It names no open weakness,
  gap, incident, security finding or "not yet".
- Plans, todos, known issues, incident write-ups, backup gaps and security
  findings go in the private context store under `homelab/`, read and
  written with `overmind memory` (`../ai-development/tools/overmind.sh memory`). Not in this repo, not
  even git-ignored.
- Point to a private file by path (`overmind memory get homelab/todos.md`). Never copy its content into a tracked
  file, a manifest comment or a commit message.
- Keep `homelab/known-issues.md` true, with `overmind memory put`, in the same task as
  the change:
  - a fix closes an issue: remove its line, describe the new state in L1,
    and close the item in `todos.md`;
  - a change opens a gap, or the user accepts a finding as known: add a line.

  A stale line makes Argus treat a real problem as known; a missing one
  makes it alert every night.

## Access for assistants/automation

**Credentials come from Vault**, as the read-only `claude` AppRole, through
`infra/daedalus/agent-secret.sh` (`get`, `env`, `file`; see the script):
`kv/agents/<service>` holds `unifi`, `homeassistant`, `forgejo`, `kube`,
`kube-gaia`, `talos-gaia`, `proxmox`, `proxmox-power`, `omni`.

- Capture a value into a variable or a file. Never print one: anything a
  command prints leaves this host.
- The role cannot write. The user rotates credentials in Vault.

**Use the scoped kubeconfig, not the admin context:**

```sh
export KUBECONFIG=$(infra/daedalus/agent-secret.sh file kube kubeconfig)        # elysium
export KUBECONFIG=$(infra/daedalus/agent-secret.sh file kube-gaia kubeconfig)   # gaia
export TALOSCONFIG=$(infra/daedalus/agent-secret.sh file talos-gaia talosconfig) # gaia, os:reader
```

`~/.kube/config` is the human Omni OIDC identity with **full cluster-admin**.
The scoped one is a ServiceAccount (`automation/claude`) that is read-only and
cannot read Secrets, exec into pods, or mutate anything. Identity declared in
`kubernetes/shared/rbac-claude.yaml`; the user mints the credentials
into Vault with `infra/make-claude-creds.sh`.

Ask before doing anything the scoped identity cannot do — don't reach for the
admin context to work around a Forbidden.

**Home Assistant:** REST/websocket API at `https://home.bgalhardo.internal` (internal CA) with
`agent-secret.sh get homeassistant token`. The token is admin; use it read-only unless
the user asks for a change. HA logic goes in git packages, not through the API.

**UniFi (UDM Pro):** API at `https://unifi.bgalhardo.internal` (internal CA)
with `X-API-KEY` from `agent-secret.sh get unifi api_key`. The key has write access;
use it read-only. Change anything only after the user agrees to that change.
Paths: `/proxy/network/api/s/default/...`, `/proxy/network/v2/api/site/default/...`,
`/proxy/network/integration/v1/...`.

**Proxmox / hosts:** SSH with the user's key (`~/.ssh/bastion`, root by IP).
Read-only unless the user says otherwise.

**Do not commit or push.** Leave changes in the working tree — the user
reviews and commits. This holds even when the change is needed for a GitOps
reconcile; say so and let the user push.

**What RBAC does not protect**, so don't rely on it alone:
- pod **logs** and pod **env vars** leak credentials the app puts there
- shell access reads any file the user can read (`~/.config/vault/claude/`, Vault
  tokens, `.env` files)

The durable fix for the first one is keeping credentials out of pod specs —
use `secretKeyRef`, never an inline password in `env:`.

## Conventions

**Code & Config:**
- **Manifests, configs and README.md are not a logbook.** Keep YAML/HCL to the config
  itself. No rationale, no incident history, no dated notes, no "do not
  re-add X because Y". A comment earns its place only when the line is
  actively misleading without it — and then it is one line.
  `README.md` is for human facing instruction related only to that folder; decisions belong in
  `.agents/context/`; incidents, root causes and open issues in
  the context store (`homelab/`). Same rule this file states about
  itself: keep it small, reference detailed docs, don't duplicate.
- Terraform for VM provisioning (`infra/{elysium,gaia}/terraform`)
- Static Docker Compose per host for the few non-k8s services (`infra/athena/`)
- K8s manifests in `kubernetes/`
- **Any app or service with an `HTTPRoute` also gets an entry in the homepage
  dashboard** (`kubernetes/elysium/30-apps/system/homepage.yaml`, `services.yaml`):
  `icon`, `href` (the public hostname), and `siteMonitor` (the in-cluster
  `http://<service>.<namespace>[:port]`). Adding the route without the tile
  means the app exists but nothing links to it.
- No sensitive data in git — `.env` per VM (gitignored), Vault for
  everything else. See `.gitignore` before adding anything under `infra/`

**File Organization:**
- `infra/gaia/` — single-node Talos for the core services (Vault, Postgres,
  Authentik, Omni): terraform, Talos config, bootstrap
- `infra/elysium/terraform/` — Talos k8s cluster VM provisioning.
  `infra/hal9000/` is the retired predecessor — VMs stopped, not yet destroyed
- `infra/olympus/services/` — the LXCs on the Proxmox hosts (cerberus, hephaestus)
- `infra/athena/` — monitoring stack on the athena Pi4 (Loki, Prometheus, Grafana, Alloy)
- `argus/` — argus, the daily report agent (Python, uv). Deploys to athena
- `infra/olympus/hosts/` — agents on the Proxmox hosts themselves (node_exporter,
  Alloy journald → athena)
- `infra/vault/` — Vault-side config: AppRole bootstrap (`roles/<service>.env`)
  and elysium's kubernetes auth. Talks only to Vault, never shipped to a node
- `infra/ca/` — internal root CA certificate. Public, committed deliberately
  (the *private* key stays in Vault)
- `infra/daedalus/` — scripts for daedalus (Apollo VM, remote agents):
  Proxmox power token, hephaestus wake/start/stop
- `infra/hermes/` — DNS + LB configs (Pi 1, native Alpine, not compose).
  **There is no SSH bastion** — SSH is direct from a workstation whose key is
  authorized on the target; the user keeps the keys off-cluster
- `kubernetes/` — k8s manifests per cluster (`elysium/`, `gaia/`), plus
  `shared/` used by both, reconciled by Flux in three tiers:
  `10-infra-base` → `20-infra-wiring` → `30-apps`. A thing belongs in
  tier 2 if tier 1 has to install its CRD first. See `kubernetes/flux/README.md`

**Naming:** Greek pantheon. `olympus` = Proxmox cluster (Apollo, Hades).
`elysium` (was `hal9000`) = k8s, the plane above. `hermes`/`athena` =
standalone Pis; `athena` is the monitoring node. `argus` = the report
agent that runs on it. `daedalus` = remote-agent VM; `hephaestus` =
Blender worker LXC on Hades. `manager` was deleted 2026-09-14 (no bastion since).
Possible later: `qdevice` → `themis`.

## When to Update This File

- Architecture changes (node additions, network changes)
- Major decision points
- **NOT:** Day-to-day operational updates (those go in context/)

Keep this file small. Reference detailed docs, don't duplicate.
