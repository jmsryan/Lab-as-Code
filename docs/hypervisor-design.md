# Hypervisor Architecture & Configuration Requirements

## Purpose

This document defines the **intended architecture, constraints, and operational model** for a KVM-based hypervisor designed to be:

- secure by default  
- low maintenance  
- automation-owned  
- cloud-parallel in concept  

## Release Status

Pre-release v0.1.0 (January 26, 2026). Scope: hypervisor initial configuration.

This specification is **implementation-agnostic** and intentionally omits environment-specific secrets. It describes *design intent*, not live configuration.

---

## 1. Design Principles

- **Automation First**  
  All configuration is declarative and reproducible. Manual changes are considered configuration drift.

- **Minimal Attack Surface**  
  The hypervisor runs only the software required for virtualization and secure access.

- **Stability Over Features**  
  The system is designed to remain unchanged for long periods, except for security updates.

- **Rebuild, Don’t Repair**  
  Host failures are resolved by redeployment from code, not manual troubleshooting.

- **Cloud-Parallel Thinking**  
  Concepts and tooling mirror public cloud patterns where possible.

---

## 2. Platform Scope

### In Scope
- Bare-metal hypervisor
- Virtual machine hosting
- Secure management access
- VLAN-aware networking

### Out of Scope
- Application workloads
- Container orchestration
- Routing or firewall services
- UI-driven management tools

---

## 3. Operating System Baseline

- Minimal Linux distribution (stable release)
- No graphical environment
- LVM-backed root filesystem to allow future disk expansion
- Predictable network interface naming
- Standard system time synchronization

---

## 4. Identity & Access Model

- **User Model**
  - Single automation user
  - No long-lived human accounts — any other local human-range account is
    actively removed on every convergence, not merely never created

- **Authentication**
  - SSH key–only access
  - Password authentication disabled
  - Root login disabled **over SSH, unconditionally**
  - A root **console** password remains available as an out-of-band,
    break-glass credential: set once by hand at install time, never known to
    or managed by any tool in this platform, and usable only from physical
    or virtual console — never over the network

- **Access Domains**
  - Trusted internal infrastructure network
  - Secure overlay network for remote management

---

## 5. Networking Architecture

### 5.1 Physical Network Model

- Hypervisor connects to a trunked switch port
- One **primary infrastructure VLAN** provides:
  - host connectivity
  - default guest VM connectivity
- Additional VLANs exist for **workload isolation**, not host management

> VLAN identifiers and addressing are abstracted intentionally.

---

### 5.2 Host Network Configuration

- Single Linux bridge configured with VLAN awareness
- Physical NIC attached to bridge
- Host IP address assigned only within the infrastructure VLAN
- No host-level routing or NAT between VLANs
- DNS and hostname resolution provided externally via DHCP; no local resolver configuration

---

### 5.3 Guest Virtual Machine Networking

- **Default VM behavior**
  - Guest NIC attached to bridge
  - Untagged traffic placed on infrastructure VLAN
  - Full east–west communication permitted within that VLAN

- **Isolated workloads**
  - Guest NIC may be VLAN-tagged at the hypervisor layer
  - VLAN awareness handled by virtualization tooling
  - Guest OS remains unaware of VLAN tagging

---

### 5.4 Inter-VLAN Policy

- Hypervisor acts strictly as a layer-2 participant
- No inter-VLAN routing or filtering performed on host
- Network security boundaries enforced externally (router or firewall appliance)

---

## 6. Virtualization Stack

- **Core Components**
  - KVM
  - libvirt

- **Configuration**
  - `libvirtd` enabled and managed as a system service
  - Automation user granted virtualization permissions

- **Lifecycle Management**
  - Virtual machine lifecycle defined declaratively
  - No manual VM creation or UI-driven changes

---

## 7. Secure Remote Access

> **Status:** implemented by the `tailscale` role (stage 4). Joining the
> tailnet is a one-time manual login; see `docs/README.md`.

- Overlay networking client installed on hypervisor
- Used exclusively for management access
- No application traffic exposed via overlay by default

---

## 8. Host Security Controls

> **Status:** implemented. The `firewall` role (stage 4) loads an nftables
> default-deny inbound policy; SSH is allowed from the inventory allowlist and
> over Tailscale. The `security` role covers SSH hardening and root account
> policy. See `docs/README.md` for the remaining IPv6 gap.

- Host firewall configured with:
  - default deny inbound policy
  - explicit allow rules for management access
- No unnecessary services listening on external interfaces
- Continuous reduction of attack surface

---

## 9. Update & Maintenance Strategy

> **Status:** implemented by the `updates` role (stage 4). "Controlled reboot
> policy" is read as no automatic reboot: a reboot after a kernel update is an
> operator decision, because it takes every guest down.

- Automatic installation of security updates only
- No unattended feature upgrades
- Controlled reboot policy
- Long-lived host with minimal operational touchpoints

---

## 10. Configuration Ownership

| Tool        | Responsibility                                      |
|-------------|-----------------------------------------------------|
| cloud-init  | First-boot identity and access bootstrapping        |
| Ansible     | Ongoing host configuration and compliance           |
| Terraform   | Virtual machine lifecycle management                |

No tool overlaps responsibilities.

---

## 11. Non-Goals

This system is **not** intended to:

- Host application workloads directly
- Provide network perimeter security
- Be interactively administered
- Accumulate ad-hoc configuration changes

---

## Summary

This hypervisor is designed as an **immutable, automation-owned substrate** with explicit trust boundaries and cloud-aligned operational patterns. The focus is on predictability, security, and long-term maintainability rather than feature breadth or convenience tooling.
