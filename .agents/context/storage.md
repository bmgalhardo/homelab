# Storage Architecture

## K8s Storage (elysium) — rebuilt 2026-09-11, NFS retired

Two classes, and the distinction matters for backups:

| class | backing | used for | survives node loss? |
|-------|---------|----------|---------------------|
| **virtiofs** (static PVs) | host disks, node-bound: Hades → `elysium-hades`, Apollo → `elysium-apollo` | Hades: `series`, `series2`, `movies`, `downloads` (mediacenter). Apollo: `immich` | yes — lives on the host |
| **local-path** | per-node data disk (`scsi1`), Talos user volume at `/var/mnt/local-path` | every other PVC | **no — treat as volatile** |

- **NFS is retired.** Hades' NFS server was turned off at the rebuild;
  `storageClassName: ""` + `volumeName:` now binds the static virtiofs PVs
  (`kubernetes/elysium/20-infra-wiring/virtiofs-pvs.yaml`).
- **Media disks are named by disk, not content** (XFS labels match):
  `/mnt/media1` = `sdc` (Series), `/mnt/media2` = `sdd` (Movies, Series,
  Downloads). `media1` runs full by design (accepted); new shows go to
  `series2` (`/mnt/media2/Series`), a second root folder in Sonarr and Plex.
- **virtiofs is node-bound.** Each share exists only on its host's worker, so
  any pod using it pins there. A pod on Apollo cannot mount them — which is
  why an Apollo local-path PVC cannot be backed up to Hades storage by any
  single pod.
- **local-path is a plain node-local directory.** No replication. Node lost =
  data lost. Manifests come back from git via Flux; only *data* needs
  restoring.

gaia has the same `local-path` class on its own `scsi1` (30G), holding the
Postgres data (`pg-1`, 15Gi), its dumps (`pg-backups`, 10Gi), Authentik's
`/data` (1Gi) and Omni's state (`omni-data`, 2Gi: etcd + sqlite) and its
snapshots (`omni-backups`, 2Gi), Vault's raft data (`vault-data`, 2Gi) and its
snapshots (`vault-backups`, 1Gi).

The local-path disk is selected in `infra/elysium/omni/patches/local-path.yaml`.
Talos reports these disks' transport as **virtio** (the `virtio-scsi-single`
controller), although they appear as `/dev/sdX`. `talosctl get volumestatus`
shows the volume's state.

## Local Storage (Hades)

### XFS Pool
- **Capacity:** TODO
- **Purpose:** Movies, videos (separate from critical data)
- **Backup:** Optional (media replicated or re-downloaded)

### ZFS Pool
- **Capacity:** 8TB (2x 8TB HDDs)
- **Purpose:** Photos, backups (critical)
- **Snapshots:** `odin/photos` via sanoid (7d/4w/6m)
- **Redundancy:** RAID-1 (2 drives)

## VM Storage (Apollo + Hades)

### Local Proxmox Storage
- **Purpose:** VMs (vault, talos nodes, gaia)
- **Backend:** Proxmox local storage on each node
- **Capacity:** TODO

### Per-node data disk (k8s)
- **Purpose:** the Talos `local-path` user volume — every non-virtiofs PVC
- **Backing:** a second disk per worker (`scsi1`): elysium-apollo 60G,
  elysium-hades 100G, declared in `infra/elysium/terraform/`
- **Separate from the system disk on purpose** — EPHEMERAL owns the system
  disk

## Backups

| What | How | When |
|------|-----|------|
| Postgres (gaia) | CronJob `pg-dump`: `pg_dumpall` over TLS to PVC `pg-backups` (daily 7, weekly 4, monthly 12) | 02:00 Europe/Lisbon |
| Postgres → Hades | CronJob `pg-upload`: SFTP mirror to `/odin/k8s-backups/gaia-postgres` (skips while Hades is off) | hourly :30 |
| Omni (gaia) | sidecar `backup` in the omni pod: `etcdctl snapshot save` + sqlite `VACUUM INTO`, one tarball to PVC `omni-backups` (daily 7, weekly 4, monthly 6) | daily after 02:30 UTC |
| Omni → Hades | CronJob `omni-upload`: SFTP mirror to `/odin/k8s-backups/gaia-omni` | hourly :45 |
| Vault (gaia) | CronJob `vault-snapshot`: `vault operator raft snapshot save` (k8s auth role `vault-backup`) to PVC `vault-backups` (daily 7, weekly 4, monthly 12) | 02:15 Europe/Lisbon |
| Vault → Hades | CronJob `vault-upload`: SFTP mirror to `/odin/k8s-backups/gaia-vault` | hourly :40 |
| Immich library | Hades `photos-mirror` pulls apollo `/mnt/immich` → `/odin/photos` | boot + 03:00 (needs Hades up) |
| `odin/photos` | sanoid snapshots 7d/4w/6m | sanoid.timer |
| Forgejo (elysium) | CronJob `forgejo-dump`: `forgejo dump` to `backups/` at the PVC root, outside the dumped tree (keeps 3 days) | 03:30 |
| Forgejo → Hades | CronJob `forgejo-upload`: SFTP mirror to `/odin/k8s-backups/elysium-forgejo/dumps` | hourly :50 |
| Home Assistant (elysium) | HA's own backups, encrypted (key: Vault `kv/apps/homeassistant` → `backup_encryption_key`), `/config` without the DB (recorder is on gaia Postgres); to PVC `homeassistant-config` (`backups/`) and via the `sftp_storage` agent to `/odin/k8s-backups/homeassistant` (user `homeassistant`, key in Vault `backup_ssh_key`). Keeps 7; a run while Hades is off fails for that copy | daily 04:15 Europe/Lisbon |

**Hades SFTP drop** (`infra/olympus/hosts/README.md`): ZFS `odin/k8s-backups`
(200G quota), one chrooted SFTP-only user per client. Clients: `gaia-postgres`,
`gaia-omni`, `gaia-vault`, `elysium-forgejo`. The client's private key lives only in its cluster Secret (gaia:
`postgres/pg-backup-ssh`, `omni/omni-backup-ssh`, `vault/vault-backup-ssh`; elysium: `forgejo/forgejo-backup-ssh`; key `id_ed25519`). After a rebuild, generate a new
key, re-run `k8s-backup-client.sh <client> <pubkey>` on Hades, and recreate
the Secret; nothing needs restoring.

**Restore (Postgres):** `gunzip -c all_pg_daily_<date>.sql.gz | psql -U postgres -d postgres` (into a new cluster: drop the `ALTER ROLE postgres` line and run it in-cluster, see `infra/gaia/README.md` Recovery)
into a fresh instance with `vchord.so` preloaded. The only expected error is
`role "postgres" already exists`. Verified 2026-11-24: all databases, roles and
extensions identical to live.

**Restore (Omni):** the tarball holds `etcd.db` (snapshot) and `omni.db`. With
Omni stopped: `etcdutl snapshot restore etcd.db --data-dir <PVC>/etcd` (etcd
**3.7**, as embedded in Omni; 3.6 rejects the schema), copy `omni.db` to
`<PVC>/sqlite/`, start Omni with the same `omni-asc` key. Verified 2026-11-29:
697 keys restored (698 live), sqlite `integrity_check` ok.

**Restore (Vault):** a snapshot is barrier-encrypted; it needs the unseal key
(`vault-unseal`, in the gaia secrets archive). Into an empty Vault: `vault
operator init -key-shares=1 -key-threshold=1`, unseal and log in with that
throwaway key and token, `vault operator raft snapshot restore -force <file>`.
Vault seals itself; the `unsealer` sidecar opens it with the real key, and the
old tokens work again. Verified 2026-12-02 (the cutover from VM 107 was this
procedure).

Targets and plan: `overmind memory get homelab/backup-strategy.md`.
