#!/bin/sh
# Hand a host's networking from ifupdown/dhcpcd (or NetworkManager) to
# systemd-networkd, as ONE job on the host.
#
# Managed by Ansible (roles/networkd). Staged to /usr/local/sbin and launched by
# tasks/handoff.yml with systemd-run, so it runs as a transient service whose
# parent is the service manager, not Ansible's SSH session. The handoff drops
# the address that session runs over; run step by step over SSH, the first
# step that did so stranded every step after it, leaving a host with neither
# stack holding the NIC. Run here, the job finishes no matter what happens to
# the connection that started it.
#
# Usage: networkd-handoff <primary-iface> <verify-iface> <install-resolved yes|no>
#   primary-iface  the NIC the legacy stack manages today
#   verify-iface   where the address should appear afterwards (the NIC itself,
#                  or the bridge VLAN subinterface on a hypervisor)
#
# There is no automatic rollback, by design: recovery is a console job (see
# docs/hypervisor-deploy-runbook.md). The script only logs what happened; read
# it with `journalctl -u networkd-handoff`.
#
# The precondition, enforced by the caller, is that the final .network/.netdev
# files are already staged in /etc/systemd/network.

set -u

log() { echo "networkd-handoff: $*"; }

[ $# -eq 3 ] || { log "usage: $0 <primary-iface> <verify-iface> <yes|no>"; exit 2; }
primary=$1
verify=$2
install_resolved=$3

# --- Phase 1: everything that can fail without touching the network --------
# Any failure here exits with the legacy stack untouched.

if [ "$install_resolved" = yes ] &&
   ! dpkg-query -W -f='${Status}' systemd-resolved 2>/dev/null | grep -q 'install ok installed'; then
  # Installed from the cache the staging run filled (--no-download), because
  # the network is about to go away. systemd-networkd does not write
  # resolv.conf; it hands DHCP DNS servers to systemd-resolved, and Debian's
  # package switches /etc/resolv.conf over to it on install.
  log "installing systemd-resolved from the local apt cache"
  if ! DEBIAN_FRONTEND=noninteractive apt-get install -y --no-download systemd-resolved; then
    log "FAILED to install systemd-resolved; legacy stack untouched"
    exit 1
  fi
fi

# --- Phase 2: the cutover. No early exits from here on. --------------------
# Each step is best effort; the goal is that systemd-networkd ends up running
# whatever happens, because a half-finished handoff is the worst outcome.

log "taking $primary from the legacy stack"

if systemctl is-active --quiet NetworkManager; then
  systemctl stop NetworkManager
  systemctl disable NetworkManager
fi

# ifupdown's own teardown: ifdown runs `dhcpcd -k`, which releases the lease
# and deconfigures the interface. That used to be the blocker (the address
# vanished mid-play, over SSH); run here it is just the clean way down.
systemctl stop "ifup@${primary}.service" networking.service
systemctl disable networking.service
# Masking the template stops udev re-running ifup on the NIC. A console
# recovery has to `systemctl unmask ifup@.service` to hand it back.
systemctl mask ifup@.service

# dhcpcd has no systemd unit on Debian 13; make sure none survived ifdown, or
# the host ends up with two DHCP clients and two default routes.
pkill -x dhcpcd 2>/dev/null
sleep 1
if pgrep -x dhcpcd >/dev/null; then
  log "dhcpcd survived SIGTERM; sending SIGKILL"
  pkill -9 -x dhcpcd 2>/dev/null
fi

# Whatever ifdown left on the NIC must go: an address on a port that is about
# to be enslaved to a bridge can never receive traffic.
ip -4 addr flush dev "$primary" 2>/dev/null

log "starting systemd-networkd"
systemctl enable systemd-networkd.service
systemctl restart systemd-networkd.service

# --- Phase 3: report. Exit status is the job's verdict, nothing reverts. ---
addr=""
i=0
while [ $i -lt 60 ]; do
  addr=$(ip -4 -o addr show dev "$verify" scope global 2>/dev/null | awk '{print $4; exit}')
  [ -n "$addr" ] && break
  i=$((i + 1))
  sleep 1
done

route_dev=$(ip -4 route show default 2>/dev/null | awk '{print $5; exit}')
log "verify-iface=$verify address=${addr:-none} default-route-dev=${route_dev:-none}"
log "resolv.conf -> $(readlink /etc/resolv.conf || echo 'regular file')"

if [ -n "$addr" ] && [ "$route_dev" = "$verify" ] && ! pgrep -x dhcpcd >/dev/null; then
  log "OK: systemd-networkd owns networking"
  exit 0
fi
log "FAILED: networking did not come up as expected; recover from the console"
exit 1
