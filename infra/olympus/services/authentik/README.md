# authentik (retired)

Authentik runs on gaia since 2026-11-29: `kubernetes/gaia/30-apps/authentik/`.
VM 103 `authentik` is stopped with `onboot 0` and kept only for rollback. It
must stay off, because it would claim `192.168.1.174` next to gaia's MetalLB.
This compose file is what the VM last ran. Delete it with the VM.
