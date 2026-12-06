# Documentation Index

Declarative homelab configuration, bare-metal KVM hypervisor to VM workloads.
This page is the entry point: it says what each document is for, and what is
actually true on the host today.

## Start here

| If you want to… | Read |
|---|---|
| Rebuild the hypervisor from a wiped disk | [hypervisor-deploy-runbook.md](hypervisor-deploy-runbook.md) |
| Understand why it is built this way | [hypervisor-design.md](hypervisor-design.md) |
| Know which tool owns which layer | [automation-boundaries.md](automation-boundaries.md) |
| Set up the private inventory | [ansible-inventory.md](ansible-inventory.md) |
| See what is planned but unbuilt | [roadmap.md](roadmap.md) |

The runbook is the driver. It sequences the bootstrap and per-role deploy
guides into one ordered path with a verification gate at each phase; the other
operational documents are its steps, not alternatives to it.

---

## Architecture — design intent

Implementation-agnostic. Describes *why*, and deliberately contains no
environment-specific values.

| Document | Scope |
|---|---|
| [hypervisor-design.md](hypervisor-design.md) | Umbrella spec: principles, platform scope, identity, security controls, configuration ownership |
| [automation-boundaries.md](automation-boundaries.md) | Responsibility split between cloud-init, Ansible, and Terraform, and the rules that keep them from bleeding |
| [hypervisor-networking.md](hypervisor-networking.md) | Traffic model: VLAN trunk, bridge, guest connectivity, and the routing/filtering the host explicitly does *not* do |
| [hypervisor-virtualization.md](hypervisor-virtualization.md) | KVM/libvirt model, storage pool, operator access, coupling to Terraform |

## Operations — ordered procedures

Follow these at a keyboard. Listed in execution order.

| Order | Document | Phase |
|---|---|---|
| 0 | [hypervisor-deploy-runbook.md](hypervisor-deploy-runbook.md) | Driver for everything below; end-to-end rebuild with per-phase gates |
| 1 | [hypervisor-bootstrap.md](hypervisor-bootstrap.md) | Manual bare-metal bootstrap to an Ansible-manageable host (Phase 0) |
| 2 | [cloud-init-bootstrap-sop.md](cloud-init-bootstrap-sop.md) | `CIDATA` USB media prep from macOS; expands bootstrap Step 2 (Phase 0) |
| 3 | [hypervisor-virtualization-deploy.md](hypervisor-virtualization-deploy.md) | `kvm` role workflow (Phase 2) |
| 4 | [hypervisor-networking-deploy.md](hypervisor-networking-deploy.md) | `hypervisor-networking` role, stage-then-apply workflow (Phase 3, risky) |

## Reference — exact input shapes

| Document | Scope |
|---|---|
| [ansible-inventory.md](ansible-inventory.md) | Required inventory variables and privacy guidance. `ansible/inventory/` is gitignored |
| [ansible-inventory.example.yml](ansible-inventory.example.yml) | Placeholder-only template to copy |

## Decisions — why it changed

| Document | Scope |
|---|---|
| [adr/](adr/README.md) | Architecture Decision Records: one significant decision each, with context, options considered, and consequences |

## Planning — not yet built

| Document | Scope |
|---|---|
| [roadmap.md](roadmap.md) | Sequenced dependency chain from today's MVP to a push-button build. Milestone 0 (done) gated everything |
| [future-work.md](future-work.md) | Understood but unsettled changes, each with problem, approach, and what must be proven |
| [implementation-notes.md](implementation-notes.md) | Dated lessons learned that do not rise to architectural decisions |

Release history lives in [CHANGELOG.md](../CHANGELOG.md).

---

## Current state

What is implemented in the repository versus what has been proven on real
hardware. "Validated" means the project's bar: a fresh install converges with
zero changes on a second run.

**Last full rebuild: 2026-11-29.** Wiped disk → Debian 13 install over the
JetKVM console → cloud-init → `scripts/deploy.sh`. Every ADR-0001 stage
converged on its first run and reported zero changes on its rerun, both via the
lease-IP override and, after the Phase 2.5 reboot, via the permanent FQDN. Root
was refused over SSH and accepted at the console. The same day
`scripts/deploy.sh cutover` moved the host onto `br0.<vlan>` with the same
lease; after a reboot `stage-reachability.yml` passed and the earlier stages
reran with zero changes. Stage 4 (services) was applied to that host the same
day, and its zero-change rerun was confirmed again on 2026-12-06.

| Component | Implemented | Validated on hardware | Notes |
|---|---|---|---|
| cloud-init bootstrap | Yes | Yes | Runbook Phase 0 |
| `identity` role | Yes | Yes | Hostname, DHCP option 12, `svc-ansible`, prunes other human accounts |
| `baseline` role | Yes | Yes | Timezone, base packages, chrony |
| `security` role | Yes | Yes | Authoritative `sshd_config` and root-account policy. IPv6 caveat below |
| `kvm` role | Yes | Yes | libvirt, storage pool, `virsh` without sudo; removes default NAT network |
| `updates` role | Yes | Yes | Stage 4. Debian security plus the Tailscale repo, daily; automatic reboot is opt-in per host |
| `tailscale` role | Yes | Yes | Stage 4. Installs and runs the client; joining the tailnet is a one-time manual login |
| `firewall` role | Yes | Yes | Stage 4. nftables default-deny inbound; SSH from the inventory allowlist and `tailscale0` |
| DHCP-DNS registration | Yes | Yes | Runbook Phase 2.5: permanent name resolved via dnsmasq after reboot |
| `networkd` migration | Yes | Yes | Legacy stack handoff, run on the host as one `systemd-run` job; a `hypervisor-networking` dependency. Validated at the 2026-11-29 cutover |
| `hypervisor-networking` bridge/VLAN | Yes | Yes | Staged in stage 2, applied in stage 5 (cutover). Survived a reboot on 2026-11-29 |
| Bridge MAC pinning | Yes | Yes | The lease held across the 2026-11-29 cutover. See future-work.md |
| Terraform VM lifecycle | No | — | Roadmap Milestone 3; not in the repo |
| Overlay network client | Yes | Yes | Tailscale, via the `tailscale` role |
| CI (static validation) | Yes | Yes | Lint and syntax only, no lab access. Roadmap Milestone 1 |

### Known gaps in host security

The `security` role owns the whole `sshd_config` (templated, validated with
`sshd -t`), restricts SSH to `svc-ansible`, and manages root's account lock.
The host firewall and unattended updates are the `firewall` and `updates`
roles in stage 4 (`ansible/stage-services.yml`). Remaining gaps:

- **IPv6 is still declined, not secured.** The firewall's `inet` table covers
  IPv6, but SSH is allowlisted for IPv4 only, and `IPv6AcceptRA=no` on the
  server VLAN subinterface is still in place. Flipping it to `yes` (the TODO
  in `roles/security/defaults/main.yml`) needs an IPv6 allowlist decision
  first.
- **Automatic reboots are opt-in.** `updates_automatic_reboot` defaults to
  off, since a hypervisor reboot takes every guest down; a host that opts in
  reboots at `updates_automatic_reboot_time` only when an update needs it.
  Without it, check for `/var/run/reboot-required`.
- **Joining Tailscale is manual.** The role installs the client but cannot
  log in without an auth key, which waits on the secrets decision (roadmap
  Milestone 2).
