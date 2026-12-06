#!/bin/sh
# Thin sequencer over the ADR-0001 stages (docs/adr/0001-staged-deployment.md).
#
# Throwaway by design: a CI pipeline replaces it one stage per job. Keep it a
# sequencer. Gates belong in the playbooks or in assert-no-changes.py, where a
# pipeline calls them exactly as this script does. The cutover prompt is the
# only logic here, and a pipeline replaces it with a protected environment.
#
# Usage:
#   scripts/deploy.sh [ansible-playbook args...]          stages 1-4
#   scripts/deploy.sh cutover [ansible-playbook args...]  stages 1-4, then the
#                                                         gated cutover
# Extra args are passed to every stage, e.g. -e ansible_host=<bootstrap-fqdn>
# on a fresh host.
#
# Each stage runs once to converge, then again through assert-no-changes.py,
# which fails unless the second run changes nothing. Stops on the first error.

set -eu

here=$(cd "$(dirname "$0")" && pwd)
cd "$here/../ansible"

mode=converge
if [ "${1:-}" = cutover ]; then
  mode=cutover
  shift
fi

stage() {
  printf '\n==> %s\n' "$1"
  ansible-playbook "$@"
  "$here/assert-no-changes.py" "$@"
}

stage stage-base.yml "$@"
stage stage-network.yml "$@"
stage stage-virtualization.yml "$@"
stage stage-services.yml "$@"

[ "$mode" = cutover ] || exit 0

cat <<'EOF'

==> Network cutover
This hands the NIC to systemd-networkd and can make the host unreachable.
There is no automatic rollback; recovery is from the console.
EOF
printf 'Is out-of-band console access open and logged in? Type "cutover" to proceed: '
read -r answer
[ "$answer" = cutover ] || { echo "Aborted."; exit 1; }

ansible-playbook stage-cutover.yml -e hypervisor_cutover_confirmed=true "$@"
ansible-playbook stage-reachability.yml "$@"

# Prove the earlier stages are still no-ops on the migrated host.
for p in stage-base.yml stage-network.yml stage-virtualization.yml stage-services.yml; do
  "$here/assert-no-changes.py" "$p" "$@"
done
