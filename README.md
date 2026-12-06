# Lab-as-Code

Declarative configuration for a homelab, from a bare-metal KVM hypervisor
upward. A wiped disk becomes a hardened Debian 13 hypervisor on a VLAN-aware
bridge, ready to host virtual machines, from one USB seed and a staged deploy
script.

[![Static Validation](https://github.com/jmsryan/Lab-as-Code/actions/workflows/static-validation.yml/badge.svg)](https://github.com/jmsryan/Lab-as-Code/actions/workflows/static-validation.yml)

**Status: v0.3.0 (pre-release).** The hypervisor layer is complete and
validated on real hardware: rebuilt from a wiped disk on 2026-11-29, every
stage converged on its first run and changed nothing on its rerun, and the
cutover onto the bridge survived a reboot. The VM layer (Terraform) and guest
configuration are not built yet; see [What is not built](#what-is-not-built).

## What it builds

```mermaid
flowchart TD
    A["Bare metal<br/>Debian installer + cloud-init USB seed"] -->|"first boot: svc-ansible reachable over SSH"| B
    subgraph B["Ansible — scripts/deploy.sh, ADR-0001 stages"]
        S1["1 Base<br/>identity, baseline, security"] --> S2["2 Network<br/>stage bridge + VLAN config"]
        S2 --> S3["3 Virtualization<br/>KVM / libvirt, storage pool"]
        S3 --> S4["4 Services<br/>unattended security updates,<br/>Tailscale, nftables firewall"]
        S4 -.->|"operator-gated, console open"| S5["5 Cutover<br/>ifupdown → systemd-networkd on br0"]
        S5 --> S6["6 Reachability<br/>reconnect and assert"]
    end
    B -.-> C["Terraform VM lifecycle<br/>(not built)"]
```

| Layer | Tool | State |
|---|---|---|
| First boot | cloud-init | Disposable: only enough to make the host reachable by Ansible |
| Host configuration | Ansible | Authoritative, nine roles in six stages |
| VM lifecycle | Terraform | Planned |

On the finished host:

- **Networking** — the physical NIC is a port on a VLAN-aware Linux bridge;
  the host takes its address by DHCP on the server VLAN subinterface, and
  guests attach to whichever VLAN they need. The host does no routing, NAT or
  inter-VLAN filtering.
- **Access** — SSH only for a single service account, key-only; root is
  refused over SSH and kept as a console-only break-glass credential. Remote
  management is over Tailscale.
- **Security** — nftables default-deny inbound, SSH from an allowlist and the
  tailnet; unattended upgrades limited to the Debian security archive.
- **Virtualization** — KVM/libvirt with a storage pool, managed by the service
  account without sudo; libvirt's default NAT network removed.

## How it is run

Each stage is its own playbook. `scripts/deploy.sh` runs them in order and,
after each one, `scripts/assert-no-changes.py` reruns it and fails unless it
reports zero changes. Idempotence is the admission gate: nothing is considered
done until a second run changes nothing.

```bash
cd ansible
ansible-galaxy collection install -r requirements.yml
cd ..
scripts/deploy.sh            # stages 1-4, each followed by the zero-change gate
scripts/deploy.sh cutover    # then the bridge cutover; have the console open
```

Inventory is private and gitignored; copy
[docs/ansible-inventory.example.yml](docs/ansible-inventory.example.yml). CI runs
`yamllint`, `ansible-lint` and a syntax check of every stage on each push and
pull request.

## Design decisions worth reading

- **Staged deployment** ([ADR-0001](docs/adr/0001-staged-deployment.md)) — the
  networking cutover severs Ansible's own connection, so it is its own gated
  stage, and the play ending is the stage boundary rather than a defect.
- **No automatic rollback on the cutover** — a dead-man timer was built and
  removed: restoring config files cannot undo a running bridge, and the
  half-reverted state is harder to diagnose than an unreachable host. Recovery
  is a console job, documented in the
  [runbook](docs/hypervisor-deploy-runbook.md).
- **The handoff runs on the host** — the switch from ifupdown to
  systemd-networkd is one transient `systemd-run` job, so it completes even
  though the SSH session driving it is cut mid-way.
- **The firewall refuses to lock you out** — before loading, it checks that
  the controller's own address is allowed, and after loading it proves that a
  new connection gets through.
- **Tool boundaries** ([automation-boundaries.md](docs/automation-boundaries.md))
  — cloud-init state is disposable, Ansible owns everything persistent, and
  Terraform will own VM lifecycle and nothing inside the guest.
- **No operational values in the public repo** — hostnames, addresses and
  VLAN IDs live only in private inventory.

## What is not built

Stated plainly, so the project is not oversold. The sequencing is in
[docs/roadmap.md](docs/roadmap.md).

- **VMs and guests** — no Terraform layer or guest configuration yet.
- **Testing beyond lint** — CI is static only. Convergence tests (Molecule in
  containers, a rehearsal VM for the cutover) are a planned decision in the
  roadmap.
- **Secrets in CI** — CI has no inventory or credentials, so nothing deploys
  from it; joining Tailscale is a one-time manual login for the same reason.
- **IPv6** — router advertisements are declined on the server VLAN; the
  firewall covers IPv6 but the SSH allowlist is IPv4 only.
- **The physical install stays manual** by decision: a machine that can
  reinstall itself over the network is a bigger risk than a rare rebuild.

## Documentation

**[docs/README.md](docs/README.md)** is the index: every document grouped by
purpose, and a table of what is implemented versus validated on hardware.

- [docs/hypervisor-deploy-runbook.md](docs/hypervisor-deploy-runbook.md) — end-to-end rebuild with a verification gate per phase
- [docs/hypervisor-design.md](docs/hypervisor-design.md) — architectural intent and constraints
- [docs/roadmap.md](docs/roadmap.md) — milestones from here to a push-button build
- [CHANGELOG.md](CHANGELOG.md) — release history

## License

Apache 2.0 — see [LICENSE](LICENSE).
