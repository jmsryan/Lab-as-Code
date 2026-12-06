# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

Declarative homelab configuration from bare-metal KVM hypervisor to VM workloads. Three tools own distinct layers with no overlap:

| Tool | Responsibility |
|------|---------------|
| cloud-init | Non-authoritative first-boot bootstrap to enable Ansible |
| Ansible | Authoritative host configuration — sole long-term source of truth |
| Terraform | VM lifecycle management (not yet in repo) |

**Key principle**: cloud-init state is disposable. Ansible owns all persistent state. Never let responsibilities bleed across tool boundaries.

## Running Ansible

All commands run from the `ansible/` directory:

```bash
# Install required collections (once)
ansible-galaxy collection install -r requirements.yml

# Dry-run check mode against hypervisor
ansible-playbook site.yml --check --diff

# Full run (stages 1-4; no cutover)
ansible-playbook site.yml

# Staged run with the zero-change gate after each stage (ADR-0001). From the
# repo root; extra args pass through to every stage.
scripts/deploy.sh

# A single stage
ansible-playbook stage-base.yml

# Run only the kvm role. Ansible does NOT auto-tag roles by name. kvm,
# updates, tailscale, firewall (and the two networking roles) carry tags —
# identity, baseline, and security are untagged; select them with
# stage-base.yml instead.
# A --tags value matching nothing exits 0 with an empty PLAY RECAP.
ansible-playbook site.yml --tags kvm

# Stage networking config only (safe, no restart)
ansible-playbook stage-network.yml

# Cut over to the bridge (restarts systemd-networkd — risky; prompts for
# console confirmation, then reconnects and re-checks). Have the JetKVM
# console open first: there is no automatic rollback.
scripts/deploy.sh cutover

# Lint
ansible-lint
```

## Inventory (Private)

`ansible/inventory/` is gitignored. Create `ansible/inventory/hosts.yml` with:

```yaml
all:
  hosts:
    hypervisor:
      ansible_host: "<HOST_IP>"
      system_hostname: "<HOSTNAME>"
      system_timezone: "<TIMEZONE>"
      net_phys_iface: "<NIC_NAME>"      # e.g., eno1
      net_bridge_name: "br0"
      net_server_vlan: <VLAN_ID>
      net_allowed_vlans: [<VLAN_ID>, ...]
```

See `docs/ansible-inventory.md` for full variable notes and `docs/ansible-inventory.example.yml` for a placeholder template.

## Role Architecture

Per ADR-0001 (`docs/adr/0001-staged-deployment.md`), the run is split into stage playbooks in `ansible/`, and `site.yml` only imports stages 1-4:

| Stage | Playbook | In `site.yml` |
|---|---|---|
| 1 Base | `stage-base.yml` — identity, baseline, security | yes |
| 2 Network | `stage-network.yml` — hypervisor-networking, stage only; asserts apply is off | yes |
| 3 Virtualization | `stage-virtualization.yml` — kvm | yes |
| 4 Services | `stage-services.yml` — updates, tailscale, firewall | yes |
| 5 Cutover | `stage-cutover.yml` — apply on; refuses without `-e hypervisor_cutover_confirmed=true` | **no** |
| 6 Reachability | `stage-reachability.yml` — reset connection, `wait_for_connection`; read-only | no |

`scripts/deploy.sh` runs the stages in order and, after each, `scripts/assert-no-changes.py`, which reruns the stage and fails if anything changed. It is a thin sequencer that a CI pipeline will replace; keep gates in playbooks or the checker, not in shell.

The roles, in order:

1. **identity** — permanent hostname and system identity (replaces cloud-init bootstrap identity)
2. **baseline** — base packages and OS configuration
3. **security** — SSH hardening (authoritative `sshd_config`, SSH restricted to
   `svc-ansible`, `PermitRootLogin no`) and root account policy. The host firewall
   and unattended updates are their own roles in stage 4, below.
4. **hypervisor-networking** — configures a VLAN-aware Linux bridge (`br0`) with the physical NIC enslaved; stages configs under `/etc/systemd/network/`; apply is gated behind `hypervisor_networking_apply: false` by default
5. **updates** (stage 4) — unattended-upgrades limited to Debian security and the Tailscale repo; overrides go in `52unattended-upgrades-local` so the package's own conffile stays untouched. **No automatic reboot** by default (`updates_automatic_reboot: false`): rebooting a hypervisor takes every guest down
6. **tailscale** (stage 4) — installs the client and keeps `tailscaled` running; does **not** join the tailnet (that needs a login or an auth key, and there is no secrets mechanism yet). Once joined, asserts `accept-dns=false` and `accept-routes=false`
7. **firewall** (stage 4) — nftables, one table (`inet hypervisor_filter`), input policy drop; SSH from `firewall_ssh_allowed_cidrs` (private inventory) and on `tailscale0`. Never flushes the ruleset, so libvirt's and tailscaled's own tables survive. Refuses to load a ruleset that would lock out the running controller, then proves a fresh connection gets in

**networkd** is not listed in any stage playbook. It is a dependency of `hypervisor-networking` (`roles/hypervisor-networking/meta/main.yml`), which passes it `networkd_stage_primary: false` and `networkd_apply: false`. Listing it separately would invoke it a second time with different parameters — Ansible only deduplicates a role when its parameters match — and that run would stage a `10-<iface>.network` competing with the bridge config. Dependencies inherit the parent's tags, so it carries `networking` exactly as its parent does.

The **networkd** role migrates a host from its legacy network stack (ifupdown + dhcpcd, NetworkManager) to systemd-networkd. It is config-agnostic and reusable on any server:
- **standalone** (default): stages a DHCP `.network` for the default-route NIC and performs the cutover itself
- **supplied** (`networkd_stage_primary: false`): another role stages the config and imports `networkd/tasks/handoff.yml` via `import_role` + `tasks_from` at the moment of cutover

### Networking Two-Phase Design

The networking roles run on a default `site.yml` run (stage 2). They carry a `networking` tag so they can be selected on their own.

This means a plain `site.yml` stages the bridge config and runs the networkd-config cleanup. It does **not** cut over: that is `stage-cutover.yml`, which sets `hypervisor_networking_apply: true` for itself. `stage-network.yml` fails if that variable is passed as an extra var.

Both roles gate the connection-breaking step behind a variable, not a tag. Tags alone are not a safety mechanism: role-level tags are additive, so a task tagged `risky` inside a role tagged `networking` is still selected by `--tags networking`.

- **Stage** (`stage-network.yml`): writes `.network`/`.netdev` files. Nothing is stopped, started, masked, or restarted.
- **Apply** (`stage-cutover.yml`): hands ownership over from the legacy stack, restarts systemd-networkd, and ends the play because the IP changes. The play ending is the stage boundary; `stage-reachability.yml` reconnects.

There is **no automatic rollback**, by design. A dead-man timer was tried and removed: restoring an archive of `/etc/systemd/network` cannot undo a cutover, because stopping systemd-networkd leaves the bridge and VLAN netdevs it created in place and the physical NIC still enslaved. Handing that NIC back to ifupdown yields a host running both stacks at once — an IP on a bridge port, which can never receive traffic — which is harder to diagnose than an unreachable host and appears asynchronously mid-troubleshooting. Recovery is an out-of-band console job; see `docs/hypervisor-deploy-runbook.md` Phase 3 step 5.

There is exactly **one** cutover. `hypervisor-networking` stages the bridge config first, then imports networkd's `handoff.yml`, so the host goes from ifupdown straight to the final bridge topology without an intermediate state where systemd-networkd and dhcpcd both hold the NIC.

The handoff runs **on the host as one job**: `handoff.yml` launches `/usr/local/sbin/networkd-handoff` (`roles/networkd/files/networkd-handoff.sh`) with `systemd-run --on-active=5`, so it is a transient service owned by systemd and finishes whatever happens to Ansible's SSH session. It used to be a sequence of Ansible tasks, and the first step that dropped the address (`ifdown` → `dhcpcd -k`) stranded every step after it. The job:

1. installs `systemd-resolved` from the apt cache (`--no-download`; the staging run pre-downloads it) — the only step allowed to abort, and it aborts with the legacy stack untouched;
2. stops `ifup@<iface>` and `networking.service` (ifupdown's own clean teardown), disables `networking`, masks `ifup@.service`, kills any surviving dhcpcd, flushes the NIC's IPv4 addresses;
3. enables and restarts systemd-networkd;
4. logs the result (`journalctl -u networkd-handoff`) and exits non-zero if the verify interface has no address, the default route is elsewhere, or dhcpcd is alive. Nothing reverts.

`stage-reachability.yml` then reconnects and asserts the result: default route via `br0.<vlan>`, NIC enslaved to the bridge with no address of its own, no dhcpcd, `/etc/resolv.conf` managed by systemd-resolved, and name resolution working.

**DNS**: systemd-networkd does not write `resolv.conf`; it hands DHCP-learned DNS to systemd-resolved, which the cutover installs (`networkd_install_resolved`, default `true`). resolved configures nothing of its own, so "DNS comes from DHCP" still holds.

### Cleanup Behavior

`hypervisor_networking_cleanup: true` (default) removes any `/etc/systemd/network/*.network|*.netdev|*.link` files not created by the role. Backups are taken before deletion. Disable this when the host has other valid networkd configs.

## Key Design Constraints

- No real hostnames, IPs, or VLAN IDs in the public repo — operational values live only in private inventory
- The hypervisor is a Layer-2 participant only; no routing, NAT, or inter-VLAN filtering on-host
- Host IP addressing is DHCP-only on the infrastructure/server VLAN subinterface
- DNS and hostname resolution are provided externally by the upstream DHCP server (dnsmasq) — no DNS/resolver configuration is staged anywhere in this repo; the `identity` role's `system_hostname` is what gets registered
- `gather_facts: false` in every stage playbook — roles gather selectively; `networkd` pulls only the `network` subset
