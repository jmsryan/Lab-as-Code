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
| [roadmap.md](roadmap.md) | Sequenced dependency chain from today's MVP to a push-button build. Stage 0 gates everything |
| [future-work.md](future-work.md) | Understood but unsettled changes, each with problem, approach, and what must be proven |
| [implementation-notes.md](implementation-notes.md) | Dated lessons learned that do not rise to architectural decisions |

Release history lives in [CHANGELOG.md](../CHANGELOG.md).

---

## Current state

What is implemented in the repository versus what has been proven on real
hardware. "Validated" means the project's bar: a fresh install converges with
zero changes on a second run.

**Last full rebuild: 2026-09-29.** Wiped disk → Debian install → cloud-init →
`site.yml`, following the runbook through every gate from Phase 0 to Phase 2.5.
First run: no failures. Second run: `changed=0`. After the Phase 2.5 reboot, a
run against the permanent FQDN with no override: `changed=0`. Root was refused
over SSH and accepted at the console. The "Yes" rows below were all exercised
by that rebuild.

| Component | Implemented | Validated on hardware | Notes |
|---|---|---|---|
| cloud-init bootstrap | Yes | Yes | Runbook Phase 0 |
| `identity` role | Yes | Yes | Hostname, DHCP option 12, `svc-ansible`, prunes other human accounts |
| `baseline` role | Yes | Yes | Timezone, base packages, chrony |
| `security` role | Yes | Yes | Authoritative `sshd_config` and root-account policy. IPv6 caveat below |
| `kvm` role | Yes | Yes | libvirt, storage pool, `virsh` without sudo; removes default NAT network |
| `updates` role | Yes | Yes | Stage 4. Security origin plus the Tailscale repo, daily; no automatic reboot |
| `tailscale` role | Yes | Yes | Stage 4. Installs and runs the client; joining the tailnet is a one-time manual login |
| `firewall` role | Yes | Yes | Stage 4. nftables default-deny inbound; SSH from the inventory allowlist and `tailscale0` |
| DHCP-DNS registration | Yes | Yes | Runbook Phase 2.5: permanent name resolved via dnsmasq after reboot |
| `networkd` migration | Yes | **No** | Legacy stack handoff; runs as a `hypervisor-networking` dependency. A suspected ordering defect blocks the next cutover — see future-work.md |
| `hypervisor-networking` bridge/VLAN | Yes | Staged only | The 2026-09-29 rebuild staged the bridge config and did not cut over. A cutover on the previous install (2026-08-15) survived a reboot |
| Bridge MAC pinning | Yes | **No** | On this install the pin applies at the cutover, since no bridge exists yet. See future-work.md |
| Terraform VM lifecycle | No | — | Roadmap Stage 3; not in the repo |
| Overlay network client | Yes | Yes | Tailscale, via the `tailscale` role |
| CI (static validation) | Yes | Yes | Lint and syntax only, no lab access. Roadmap Stage 1 |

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
- **Reboots after kernel updates are manual.** `updates_automatic_reboot` is
  off by design; check for `/var/run/reboot-required`.
- **Joining Tailscale is manual.** The role installs the client but cannot
  log in without an auth key, which waits on the secrets decision (roadmap
  Stage 2).
