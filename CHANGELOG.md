## v0.3.0 - 2026-12-06 (pre-release)

Scope: the hypervisor layer, complete. A wiped disk becomes a hardened Debian
13 hypervisor on a VLAN-aware bridge through six ADR-0001 stages, each gated
by a zero-change rerun, validated end to end on real hardware on 2026-11-29.

What this release does not do yet: create VMs (Terraform, roadmap
Milestone 3), configure guests, run anything but static checks in CI, or
secure IPv6 beyond declining router advertisements. See `docs/roadmap.md`.

- Docs brought up to date for a pause point. The root README now describes
  what is built, how it runs, the design decisions behind it, and what is not
  built, and drops the "docker applications" claim that
  `docs/hypervisor-design.md` §2 scopes out. The `docs/README.md` status table
  marks the `networkd` migration, the bridge, and MAC pinning as validated (all
  three were, at the 2026-11-29 cutover). `docs/roadmap.md` marks Milestones 0
  and 1 done, and its stages are renamed *milestones* everywhere so they no
  longer collide with the ADR-0001 deployment stages; earlier changelog
  entries keep the old wording.
- `firewall` role: the reconnect proof after loading a new ruleset now lives in
  `tasks/reconnect.yml` behind a gated `include_tasks`. `meta:
  reset_connection` ignores `when`, so it used to drop the connection on every
  run and warn.

- Adds stage 4, `ansible/stage-services.yml`, with three roles that were
  applied to the hypervisor on 2026-11-29 but lost before they were committed.
  Rebuilt from the host's journal and the files they deployed:
  `updates` (unattended-upgrades, Debian security plus the Tailscale repo),
  `tailscale` (client install; joining stays a manual login), and `firewall`
  (nftables default-deny inbound, SSH from `firewall_ssh_allowed_cidrs` and
  `tailscale0`). One deliberate change from the lost version: automatic
  reboots after updates are now off by default
  (`updates_automatic_reboot: false`), since they take every guest down.
  Cutover and reachability are now stages 5 and 6; `site.yml` and
  `scripts/deploy.sh` run stages 1-4.

- Cutover fix: the networkd handoff now runs on the host as one transient
  service (`systemd-run`, `roles/networkd/files/networkd-handoff.sh`) instead
  of a sequence of Ansible tasks over the SSH connection it breaks, which
  removes the `ifdown` → `dhcpcd -k` blocker. The cutover installs
  systemd-resolved from a pre-downloaded package so DNS follows DHCP after
  networkd takes over. `stage-reachability.yml` now asserts the post-cutover
  state. Still no automatic rollback. Validated on the hypervisor 2026-11-29:
  the host kept its address on `br0.<vlan>`, and the bridge survived a reboot.

- Implements ADR-0001 (staged deployment). The run is split into
  `ansible/stage-base.yml`, `stage-network.yml`, `stage-virtualization.yml`,
  `stage-cutover.yml`, and `stage-reachability.yml`; `site.yml` now only
  imports stages 1-3 and behaves as before. `scripts/deploy.sh` runs the
  stages in order, and `scripts/assert-no-changes.py` reruns each stage and
  fails unless it reports zero changes. The cutover is no longer reachable
  with `-e hypervisor_networking_apply=true`: `stage-network.yml` refuses it,
  and `stage-cutover.yml` requires `-e hypervisor_cutover_confirmed=true`. CI
  syntax-checks every stage. ADR-0001 gains an amendment recording that
  virtualization now runs before the cutover.
- Validates ADR-0001 from a wiped disk (2026-11-29): Debian 13.6 reinstalled
  over the JetKVM, then `scripts/deploy.sh` converged base, network, and
  virtualization, each passing the zero-change rerun, first via the lease IP
  and again via the permanent FQDN after the DNS-registration reboot. The
  system disk is now one LVM root (was separate `/var` and `/srv`), so the
  libvirt pool at `/var/lib/libvirt/images` has the full disk. The bootstrap
  procedure documents choosing the target disk by model (the installer names
  USB drives first), booting the installer in UEFI mode on the Dell, and the
  JetKVM dropping Shift on fast typing.

- Docs audited against the code and the live host (2026-09-30; `site.yml
  --check` reported `changed=0`). Corrected: the `net_*` inventory variables
  are required on every run, not only for the cutover; networking is gated by
  `hypervisor_networking_apply`, not by `--tags networking`; libvirt health is
  checked on `libvirtd.socket`; lease renewal on Debian 13 is `dhcpcd -n`;
  `br0` is not a prerequisite for the `kvm` role; design §7's overlay client is
  marked unimplemented. Removed real MAC addresses and a VLAN ID from
  `docs/future-work.md`.
- `docs/future-work.md` records two blockers for the next cutover: the
  handoff stops `ifup@<iface>`, whose `ifdown` runs `dhcpcd -k` and may drop
  the address before systemd-networkd starts; and nothing keeps DNS in step
  with DHCP once networkd owns the NIC. Corrected the `handoff.yml` comment
  that said `dhcpcd -x` releases the lease.

- Validates the MVP path from a wiped disk (2026-09-29): a fresh install taken
  through every runbook gate, Phases 0-2.5, converged with no failures on the
  first `site.yml` run and reported `changed=0` on the second, and again after
  the DNS-registration reboot. Console-only root break-glass confirmed: root
  refused over SSH, accepted at the console. Closes roadmap Stage 0 step 1 for the default
  run (networking staged, not cut over).
- `security` role: renders the whole `sshd_config` from a template, validated
  with `sshd -t`, in place of patching the file. On a fresh host cloud-init
  leaves a one-line `sshd_config` behind, so sshd had no sftp subsystem and
  Ansible fell back to piped file transfer. See `docs/implementation-notes.md`.
- Docs: the runbook drops the `--check` dry run on a fresh host (check mode
  cannot install `python3-apt`); the bootstrap procedure no longer tells you
  to `systemctl enable cloud-init` (the unit was renamed in cloud-init 24.3)
  and covers the installer's "Volume group name already in use" stop.

## v0.2.0 - 2026-08-13 (pre-release)

Scope: MVP hypervisor host. Hostname/DHCP-DNS registration, svc-ansible-only
sudo, console-only root break-glass, and a working KVM/libvirt stack —
confirmed working end-to-end on real hardware (`docs/hypervisor-deploy-runbook.md`
Phases 0-2.5).

What this release does:
- Confirms the MVP path (bootstrap → base convergence → DNS registration
  checkpoint) working end-to-end on real hardware, for the first time.
- `identity` role: ensures dhclient advertises the current hostname via DHCP
  (option 12), and removes any local human-range account other than
  `svc-ansible` (`identity_prune_human_users`, default `true`) — deletes the
  personal sudo user the Debian installer creates alongside root, so
  `svc-ansible` is the only account with sudo/shell access.
- `security` role: `security_lock_root` now defaults to `false`, preserving
  root's console password as an Ansible-unmanaged, console-only break-glass
  credential; `PermitRootLogin no` continues to block root over SSH
  unconditionally regardless of this setting.
- `kvm` role: fixes `kvm_admin_users`, which relied on the `ansible_user`
  magic variable — undefined in this repo's setup, since the connection user
  comes from `ansible.cfg`'s `remote_user`, not an inventory-level
  `ansible_user` — and failed the play. Now hardcodes `svc-ansible`.
- Adds `docs/hypervisor-deploy-runbook.md`: a top-level, end-to-end rebuild
  runbook restructured around the confirmed MVP path (Phases 0-2.5), with a
  new Phase 2.5 DNS registration checkpoint. Reframes the bridge/VLAN
  migration (Phases 3-4) as optional, deferred, and not yet validated on
  real hardware, and documents that a fresh host commonly needs two
  `site.yml` passes to fully converge, and that DHCP hostname propagation
  can take up to ~24h without a manual renewal/reboot.
- Updates `docs/hypervisor-design.md`, `docs/automation-boundaries.md`,
  `docs/hypervisor-bootstrap.md`, and `docs/ansible-inventory.md`/`.example.yml`
  to describe the break-glass/sudo model and a permanent-FQDN +
  `-e ansible_host=<bootstrap-fqdn>` override pattern for inventory — no
  static or DHCP-lease IP, and no mid-rebuild inventory edits.

What this release does not do yet:
- Configure the hypervisor bridge/VLAN networking (implemented, gated behind
  `--tags networking`, not yet validated on real hardware) or any host
  firewall rules.
- Provide guest VM networking — libvirt's default NAT network is disabled by
  default and the bridge meant to replace it is deferred, so a VM needing
  network access has no path yet.
- Manage VM lifecycles (Terraform, a later release).
- Install or configure an overlay networking client for remote management.
- Define automated update/maintenance policy or reboot coordination.
- Provide secrets management beyond the sample key.

## v0.1.0 - 2026-01-26 (pre-release)

Scope: hypervisor initial configuration.

What this release does:
- Documents the hypervisor architecture, networking model, automation boundaries, bootstrap steps, and implementation notes.
- Establishes a baseline Ansible role with core packages, SSH server, and time synchronization.
- Establishes an identity Ansible role with a permanent hostname, the `svc-ansible` automation user, and passwordless sudo.
- Establishes a security Ansible role that hardens SSH, enforces an allowlist for SSH users, and locks the root account by default.

What this release does not do yet:
- Configure the hypervisor bridge/VLAN networking or any host firewall rules.
- Install or configure the virtualization stack (KVM/libvirt) or manage VM lifecycles.
- Install or configure an overlay networking client for remote management.
- Define automated update/maintenance policy or reboot coordination.
- Provide secrets management, inventory conventions, or environment-specific values beyond the sample key.
