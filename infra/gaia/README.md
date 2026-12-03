# gaia

Single-node Talos cluster on Apollo for the core services (Vault, Postgres,
Authentik, Omni). Standalone Talos, not managed by Omni. Flux reconciles
`kubernetes/gaia/`.

| | |
|---|---|
| VM | `gaia`, VMID 1200, Apollo, 2 cores, 4.5 GB |
| Disks | `scsi0` 20G system (Talos + EPHEMERAL), `scsi1` 30G `local-path` volume |
| Node IP | `192.168.1.172` (static, set in the Talos config) |
| Talos | v1.14.1, Image Factory schematic `talos/schematic.yaml` |

## Build

1. Talos ISO on Apollo (schematic id from `talos/schematic.yaml`):

   ```sh
   ID=ce4c980550dd2ab1b17bbf2b08801c7eb59418eafe8f279833297925d67c7515
   pvesh create /nodes/apollo/storage/local/download-url --content iso \
     --filename gaia-1.14.1-${ID:0:6}.iso \
     --url https://factory.talos.dev/image/$ID/v1.14.1/metal-amd64.iso
   ```

2. VM (module `infra/modules/talos-vm`, shared with elysium):

   ```sh
   infra/tf.sh gaia init
   infra/tf.sh gaia apply
   ```

3. Talos. The VM boots the ISO into maintenance mode with a DHCP address
   (Proxmox console, or `qm guest cmd 1200 network-get-interfaces` on Apollo):

   ```sh
   ./bootstrap.sh install /path/to/gaia-secrets-*.age <maintenance-ip>
   ```

   It renders the config from `talos/patch.yaml` + the archive's Talos
   secrets + `infra/ca/root-ca.crt`, applies it, bootstraps etcd and applies
   the archive's `k8s/` Secrets. The node comes up on `192.168.1.172`.
   `./bootstrap.sh creds ARCHIVE` rewrites the admin kubeconfig to
   `~/.kube/gaia` and the talosconfig to `~/.talos/gaia`.

## Secrets

Not in git. One archive, encrypted with an `age` passphrase (kept in
Bitwarden), in Hades `/odin/backup/gaia/`. Keep a second copy off Hades.

| File in the archive | Holds |
|---|---|
| `talos-secrets.yaml` | Talos cluster secrets (`talosctl gen secrets`) |
| `k8s/vault-unseal.yaml` | `vault/vault-unseal` |
| `k8s/vault-tls.yaml` | `vault/vault-tls` (`pki_infra` leaf for `vault.bgalhardo.internal`) |
| `k8s/authentik.yaml` | `authentik/authentik` (`secret_key`, `pg_pass`) |
| `k8s/omni-asc.yaml` | `omni/omni-asc` (Omni etcd encryption key) |
| `k8s/omni-oidc.yaml` | `omni/omni-oidc` (Authentik client) |
| `k8s/omni-tls.yaml` | `omni/omni-tls` (`pki_infra` leaf for `omni.bgalhardo.internal`) |

`secrets.sh unpack FILE DIR` decrypts it (rebuild, or to change a secret);
`secrets.sh refresh DIR` rewrites `DIR/k8s/` from the live gaia Secrets;
`secrets.sh pack DIR` encrypts a folder and copies it to Hades. After a
secret changes in gaia: unpack, refresh, pack, delete the folder.

## Recovery: reset keeping the data disk

Rehearsed 2026-12-03 (about 30 minutes of downtime). It rebuilds the cluster from
nothing while keeping the `local-path` disk (`scsi1`): Vault, Omni and
Authentik keep their data, and Postgres comes back from a dump.

1. **Before:** a vzdump of VM 1200 (`vzdump 1200 --storage local --mode stop`), a fresh
   `pg-dump` job (`kubectl -n postgres create job --from=cronjob/pg-dump ...`), and
   the archive unpacked. Also export the Secrets that are *not* in the archive:
   `flux-system/flux-system`, `postgres/pg-backup-ssh`, `omni/omni-backup-ssh`,
   `vault/vault-backup-ssh`. Without these exports you need a new Flux deploy key and
   new SFTP keys on hades. Record each PVC's PV name: `kubectl get pv`.
2. **Reset:** `talosctl -n 192.168.1.172 reset --system-labels-to-wipe EPHEMERAL
   --graceful=false --reboot`, then `talosctl bootstrap` once the API answers.
   etcd is new; the old `pvc-*` folders stay in `/var/mnt/local-path`.
3. **Volumes:** before Flux, create one PV per old folder (hostPath = the folder,
   `claimRef` = namespace/name of its PVC, `persistentVolumeReclaimPolicy: Retain`,
   node affinity `gaia`). Flux's PVCs then bind to them. Leave out the old
   `pg-1` volume: CNPG starts on a new one, filled from the dump.
4. **Flux:** `kubectl apply -f ~/gaia-secrets/k8s/`, then
   `kubectl apply --server-side -f kubernetes/flux/clusters/gaia/flux-system/gotk-components.yaml`,
   the `flux-system` Secret, `kubectl apply -k kubernetes/flux/clusters/gaia/flux-system`,
   then the three backup SSH Secrets.
5. **Vault auth:** when Vault is unsealed, `infra/vault/k8s-auth-bootstrap.sh gaia`
   (the reviewer token is new). The ClusterIssuer has cached its 403 by then:
   annotate it (any key) to make it check again.
6. **Postgres:** run the restore *inside* the cluster, not through
   `kubectl exec -i`. A 230 MB stream through the API server timed out after
   80 s and left half-restored databases. Run a Job with the CNPG image, the
   `pg-backups` PVC (read-only), `pg-superuser` and `root-ca`:

   ```sh
   gunzip -c /backups/daily/<dump> | grep -v '^ALTER ROLE postgres ' | psql -d postgres
   ```

   Drop the `ALTER ROLE postgres` line: it sets the old superuser password, and
   the new `pg-superuser` Secret stops working. Expected errors: only
   "already exists" for roles and the `app` database. Suspend `30-apps` and scale
   authentik to 0 while it runs.
7. **Apps:** most reconnect by themselves. Home Assistant does not: its recorder
   holds rows written after the dump and fails every commit with `StaleDataError`.
   Restart it (`rollout restart deploy/homeassistant` in `home`).
8. **Check:** `vault secrets list` / `auth list`, database list and `pg_class`
   counts against a baseline taken before, Authentik `/-/health/ready/`, Omni
   machines, one `vault-snapshot` and `pg-dump` job by hand.
