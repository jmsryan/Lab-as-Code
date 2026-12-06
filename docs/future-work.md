# Future Work

Ideas that are understood well enough to write down but not yet settled —
either deliberately not implemented, or implemented and awaiting validation on
real hardware. Each entry records the problem, the approach, and what still has
to be proven before it can be called done.

For how this work is sequenced against the project's larger goals, see
[roadmap.md](roadmap.md). MAC pinning below is Milestone 0 of that roadmap — its
canonical description lives here, not there.

---

## Pin the bridge MAC to the physical NIC

**Problem.** The host's IP address changes across the networking cutover. That
change is the single largest source of friction in Phase 3 of
`hypervisor-deploy-runbook.md`: the play has to end mid-run, the operator has to
find the new lease, and a failed cutover is indistinguishable from a cutover
that merely moved.

**Cause.** `systemd-networkd` assigns a randomly generated MAC when it creates
the bridge netdev. Because that MAC is explicitly set at creation, the kernel's
usual behaviour — a bridge adopting the MAC of its first enslaved port — does
not apply. `br0.<vlan>` inherits the bridge's MAC rather than the physical
NIC's, so the DHCP server sees a new client and issues a different lease.

Observed on the hypervisor before pinning: the physical NIC kept its burned-in
address, while `br0` and `br0.<vlan>` shared a different, generated one.

**Approach.** `MACAddress=` in the `[NetDev]` section of the bridge `.netdev`,
templated from the physical NIC's address, plus `ClientIdentifier=mac` in the
`[DHCPv4]` section of the VLAN `.network`.

**Payoff.** SSH survives the cutover, no inventory edit, no lease hunt — and the
play could verify in-run instead of ending and requiring a reconnect. It removes
most of the original justification for the dead-man switch that was deleted.

**Status.** Implemented in `roles/hypervisor-networking`
(`templates/bridge.netdev.j2`, `templates/vlan.network.j2`, and the MAC
resolution tasks in `tasks/main.yml`). **Validated across the 2026-11-29 cutover.**
Netdev properties are fixed when the device is created, so `networkctl reload`
will not change the MAC of an existing bridge — on a host already running the
bridge, the pin applies at the next boot. On a fresh install no bridge exists
yet, so the pin applies at the cutover itself. The 2026-09-29 rebuild is in the
second case: bridge staged, not cut over.

**Resolved since this was first written:**

- `br0.<vlan>` inherits the bridge's MAC and needs no `MACAddress=` of its own.
  It already tracks the bridge's randomly generated address today, so pinning
  the bridge propagates to the subinterface.
- The physical NIC's MAC is available at render time — the `networkd` role runs
  first as a dependency and gathers the `network` subset. A `set_fact` resolves
  it and an assert fails the run if it comes back empty, rather than staging a
  `.netdev` that systemd would refuse to load.
- `ClientIdentifier=mac` was included rather than held back as a contingency.
  networkd defaults to `ClientIdentifier=duid` and derives that DUID from
  `/etc/machine-id`, so a matching MAC on its own would still present a new
  identifier after a rebuild — precisely the Milestone 0 case this is meant to fix.

**Validated 2026-11-29.** On a fresh install the cutover moved the host from
dhcpcd on the NIC to networkd on `br0.<vlan>` and the DHCP server returned the
same lease; it held across a reboot.

---

## The handoff may drop the host's address before networkd starts

**Fixed and validated 2026-11-29.**

**Problem (as found 2026-09-30).** `networkd/tasks/handoff.yml` ran the handoff
as a sequence of Ansible tasks over SSH. Stopping `ifup@<iface>.service` runs
`ifdown`, whose DHCP teardown on Debian 13 is `dhcpcd -k`; per dhcpcd(8) `-k`
releases the lease and de-configures the interface regardless of
`persistent`. The address could vanish mid-play, and every later task —
killing dhcpcd, starting systemd-networkd — would then never run, leaving
neither stack holding the NIC.

**Fix.** The ordering was never the real problem; running a
connection-breaking sequence over the connection it breaks was. The handoff is
now one on-host script (`roles/networkd/files/networkd-handoff.sh`) launched by
`systemd-run` as a transient service, which runs "in a clean and detached
execution environment, with the service manager as its parent process"
([systemd-run(1)](https://www.freedesktop.org/software/systemd/man/latest/systemd-run.html)).
It finishes regardless of Ansible's session, so `ifdown`'s `dhcpcd -k` is just
the clean way down rather than a hazard. Ansible reconnects afterwards
(`stage-reachability.yml`) and asserts the result. This is the pattern the
Linux System Roles network role points to for changes that break Ansible's own
connection — async/fire-and-forget plus a reconnect — and, like that role,
this one has no rollback
([README](https://github.com/linux-system-roles/network)).

**Unexplained, and now moot.** Why the 2026-08-15 cutover survived the old
ordering.

**Validated 2026-11-29.** One cutover on the hypervisor, console open: the job
logged `OK`, `stage-reachability.yml` passed, and the state survived a reboot.
The ifupdown teardown (`ifdown` → `dhcpcd -k` releasing the lease) took about
50 seconds of the job's run; the reachability waits allow 300.

---

## DNS after the cutover

**Decided 2026-11-29: install systemd-resolved at the cutover.**

systemd-networkd does not write `resolv.conf`; it hands DHCP-learned DNS
servers to systemd-resolved. Without resolved, DNS would freeze at whatever
dhcpcd last wrote. resolved only consumes what DHCP offers, so the design rule
"DNS provided externally via DHCP; no local resolver configuration" still
holds. Installing Debian's package "automatically overwrites /etc/resolv.conf
and switches it to be managed by systemd-resolved"
([package description](https://packages.debian.org/trixie/systemd-resolved)).

It cannot be installed before the cutover — the stub would have no upstream
servers while dhcpcd still owns the NIC — and the network is gone during it.
So the staging run pre-downloads it (`apt-get install --download-only`) and the
handoff installs it from the cache with `--no-download`, as its first step,
before anything else is touched. Controlled by `networkd_install_resolved`.

**Validated 2026-11-29.** `/etc/resolv.conf` is resolved's stub after the cutover and name resolution works.

---

## IPv6 firewall coverage

Tracked in `ansible/roles/security/defaults/main.yml`. The `security` role has
no IPv6 rules, and the exposure is currently held closed at the other end by
`IPv6AcceptRA=no` on the server VLAN subinterface — declining connectivity
rather than securing it.

When firewall tasks are added they must cover both families (nftables
`inet`/`ip6` tables, or `ufw` with `IPV6=yes` and matching rules), and
`IPv6AcceptRA` should flip back to `yes` in the same change.
