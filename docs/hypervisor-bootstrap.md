# Hypervisor Bootstrap Procedure

## Purpose

This document describes the **manual bootstrap steps** required to prepare a
bare-metal system for Ansible-based configuration.

## Release Status

Pre-release v0.1.0 (January 26, 2026). Scope: hypervisor initial configuration.

These steps are intentionally limited in scope and are performed **once per
host**. After completion, all ongoing configuration and state enforcement is
handled by automation.

This document exists to:
- make the build process reproducible
- clearly define where automation begins
- prevent undocumented “magic” steps

---

## Scope and Intent

This procedure:
- applies only to initial host provisioning
- is expected to be executed manually
- results in a system ready for Ansible control

Once these steps are complete, no further manual configuration of the host
should be required.

---

## Prerequisites

- Physical access to the host
- A workstation capable of writing USB media
- Network connectivity providing DHCP (and DNS, via the upstream dnsmasq) on the infrastructure network
- SSH keypair for the automation user

---

## Bootstrap Workflow Overview

At a high level, the bootstrap process consists of:

1. Preparing OS installation media
2. Preparing cloud-init bootstrap media
3. Installing the base operating system
4. Installing and executing cloud-init
5. Verifying Ansible readiness

Each step is described below.

---

## Step-by-Step Procedure

### 1. Prepare Debian Installation Media

- Download the appropriate Debian ISO image
- Write the ISO to a USB drive using a raw disk copy tool

Notes:
- A direct disk copy method is used to avoid tooling-specific behavior
- Progress reporting and write synchronization are enabled to ensure integrity

This USB drive is used only to install the base operating system.

---

### 2. Prepare cloud-init Bootstrap Media

- From a macOS workstation, run `cloud-init/write-usb.sh`
- Select the target USB drive from the listed external disks and confirm
- The script formats it FAT32, labels it `CIDATA`, and copies `user-data`,
  `meta-data`, and `network-config` to its root

These files define the **temporary bootstrap configuration** used by cloud-init.

This media provides:
- initial access configuration
- temporary identity
- prerequisites for Ansible connectivity

See `docs/cloud-init-bootstrap-sop.md` for the full procedure, including how
to make sure a reused drive or host gets a genuinely clean first boot
(cloud-init's `instance-id` caching).

---

### 3. Install the Base Operating System

- Boot the system from the Debian installation USB, in **UEFI** mode. On the
  current hardware (Dell Precision T3600) press F12 during the Dell logo for
  the one-time boot menu and choose the USB under **UEFI BOOT** (listed as
  `UEFI: INT13(,0x82)`), not "USB Storage Device" under **LEGACY BOOT**,
  which would install in BIOS mode. This firmware ignores an `efibootmgr
  --bootnext` entry for the USB, so the boot menu is the reliable path.
- Over the JetKVM, keystrokes sent faster than a person types can lose Shift
  (`;` arrives as `:`, `|` as `\`, capitals as lower case). Type or paste
  console commands one at a time and check the line before pressing Enter.
- Install a minimal Debian system: in software selection, untick the desktop
  environment and tick only **SSH server** and **standard system utilities**
- Set a **deliberate, durable root password** and store it securely (e.g., a
  password manager) — this is **not** a throwaway installation-time password.
  Ansible's `security` role never locks or overwrites it, and it becomes the
  host's permanent **console-only break-glass credential**: usable only from
  physical or virtual console, never over SSH (`PermitRootLogin no` blocks
  root over SSH unconditionally regardless of this password). See
  `docs/hypervisor-design.md` §4.
- The installer also prompts for a personal (non-root) user with sudo access.
  This account is expected and does not need a memorable password — Ansible's
  `identity` role deletes it automatically on the first `site.yml` run (only
  `svc-ansible` is permitted to keep sudo/shell access). Copy anything needed
  out of its home directory before that first run; the deletion is
  irreversible.
- Configure networking using DHCP
- Partition with **Guided – use entire disk and set up LVM** → **All files in
  one partition**, using the whole volume group. One root filesystem keeps
  libvirt's storage pool (`/var/lib/libvirt/images`, see the `kvm` role) on
  the disk's full capacity; the "separate /var and /srv" scheme used before
  2026-11-29 left the pool on a 12 GB `/var` with 422 GB idle on `/srv`.
- **Pick the target disk by model and size, not by device name.** The
  installer enumerates USB drives first, so with both bootstrap USB drives
  plugged in the installer and `CIDATA` drives take `sda`/`sdb` and the system
  disk is not `sda` — and the installer pre-selects the first entry.
- Install to the intended system disk. If any disk still carries LVM from an
  earlier install, guided partitioning can stop with **"Volume group name
  already in use"**: it names the new volume group `<hostname>-vg`, and an old
  install with the same hostname already holds that name. Choose **Go Back** →
  **Manual** → **Configure the Logical Volume Manager** → **Delete volume
  group** for each old group, then **Finish** and return to guided
  partitioning. Deleting a volume group destroys every logical volume in it,
  on whichever disk it lives.

No additional software or configuration is performed during this step.

---

### 4. Install cloud-init

A minimal Debian netinst install does **not** include cloud-init by default —
it's only preinstalled on Debian's official cloud images (`generic`/
`genericcloud` variants), not the installer ISO used in Step 1. It must be
installed manually:

After the OS installation completes:

- Log in locally using the temporary root credentials
- Install the `cloud-init` package
- Confirm cloud-init is enabled to run on next boot

```bash
apt install cloud-init
systemctl is-enabled cloud-init-local cloud-init-main cloud-config cloud-final
# expect: enabled (x4)
```

The package enables its own units at install time; there is nothing to enable
by hand. Do not run `systemctl enable cloud-init`: cloud-init 24.3 renamed
`cloud-init.service` to `cloud-init-main.service`, and Debian 13 ships a later
release, so that unit does not exist and the command fails with `Unit
cloud-init.service does not exist`.

This step prepares the system to consume the bootstrap configuration provided
by the `CIDATA` media.

> Source: [Debian Cloud Images](https://cloud.debian.org/images/cloud/)
> distinguishes `generic` images ("runs in any environment using cloud-init")
> from `nocloud` images ("does not run cloud-init") — cloud-init is bundled
> per-image, not system-wide. It is not part of any base/standard tasksel task
> ([packages.debian.org/cloud-init](https://packages.debian.org/stable/cloud-init)).

---

### 5. Reboot and Execute cloud-init

- Reboot the system with the `CIDATA` USB inserted
- cloud-init executes automatically during boot
- Temporary bootstrap configuration is applied

At the conclusion of this step, the system should be reachable via SSH using
the automation user and SSH key defined in `user-data`.

---

### 5a. Reboot Again Before Running Ansible

Once cloud-init reports `done`, **reboot a second time.**

cloud-init installs `packages:` (including `openssh-server`, which pulls in
`dbus`) *during* the boot in Step 5 — well after systemd has passed the point
where it would have activated those units. The result is a running system on
which `dbus.socket` and `dbus.service` are inactive despite being installed.
Anything that talks to the system bus then fails:

```
Failed to connect to system scope bus via local transport: No such file or directory
```

`hostnamectl` is one of those things, so the `identity` role's very first task
(`Set permanent hostname`) aborts the play. A second reboot activates every
unit cloud-init installed and the run proceeds normally.

Verify before continuing:

```bash
systemctl is-active dbus            # active
hostnamectl status                  # returns without error
cloud-init status --long            # done (not error)
```

---

### 6. Verify Ansible Readiness

From a separate machine:

- Identify the system’s IP address via DHCP lease information
- Establish an SSH connection using:
  - the automation user
  - the corresponding private SSH key

Successful SSH access confirms:
- cloud-init executed correctly
- access prerequisites are in place
- the host is ready for Ansible configuration

---

## Post-Bootstrap State

After successful completion of this procedure:

- The host has a temporary bootstrap identity
- cloud-init has completed its role
- Ansible is expected to take full ownership of configuration and identity
- No further manual changes should be made to the host

Any subsequent configuration must be performed via automation.

---

## Relationship to Automation

This bootstrap procedure intentionally ends **exactly where Ansible begins**.

- cloud-init state is considered disposable
- Ansible is authoritative for all long-lived configuration
- Rebuilds follow this same procedure from the beginning

This clear handoff enforces reproducibility and prevents configuration drift.

---

## Summary

This document captures the **minimum required manual steps** to bring a
bare-metal system into an automation-ready state.

By explicitly documenting these steps, the platform avoids hidden assumptions
and ensures that future rebuilds remain predictable and repeatable.
