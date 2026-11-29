# omni (retired)

Omni runs on gaia since 2026-11-29: `kubernetes/gaia/30-apps/omni/`. VM 100
`omni` is stopped with `onboot 0` and kept only for rollback. It must stay off,
because it would claim `192.168.1.171` next to gaia's MetalLB. Its data was
copied, not moved: started again, it holds the state of 2026-11-29. This
compose file is what the VM last ran. Delete it with the VM.
