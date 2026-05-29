# HA Cluster Lab — Active/Passive HA Cluster on RHEL 9 with KVM and Ansible

###### By Juan Manuel Payán / jpaybar

st4rt.fr0m.scr4tch@gmail.com

---

## 📌 Overview

This project provides a fully automated lab to deploy a two-node active/passive High Availability cluster on RHEL 9 virtual machines running on KVM.

It includes VM provisioning via a shell script and full cluster configuration automated with Ansible, covering Pacemaker, Corosync, DRBD, NFS, a floating VIP, quorum device (qdevice), and STONITH fencing via `fence_xvm`.

The goal is to deliver a reproducible, production-like HA environment for learning, testing, and experimentation — with zero manual steps after the initial setup.

---

## 🧪 Environment

The lab has been tested with the following setup:

### 🖥️ Host System

- OS: Ubuntu 24.04
- CPU: AMD Ryzen 5 3600 (6 cores)
- RAM: 32 GB
- Storage: NVMe SSD

### ⚙️ Virtualization

- Hypervisor: KVM (libvirt)
- Networks: `default` (192.168.122.0/24) for management + `br-cluster` (10.10.10.0/30) for Corosync ring0 and DRBD replication

### 💻 Virtual Machines

| VM         | Role                   | vCPU | RAM  | Disks                             | mgmt IP        | cluster IP |
| ---------- | ---------------------- | ---- | ---- | --------------------------------- | -------------- | ---------- |
| ha-san01   | Primary cluster node   | 2    | 4 GB | vda 20 GB (OS) + vdb 10 GB (DRBD) | 192.168.122.11 | 10.10.10.1 |
| ha-san02   | Secondary cluster node | 2    | 4 GB | vda 20 GB (OS) + vdb 10 GB (DRBD) | 192.168.122.12 | 10.10.10.2 |
| ha-qdevice | Quorum arbiter         | 2    | 2 GB | vda 10 GB (OS)                    | 192.168.122.13 | —          |

- **Floating VIP:** 192.168.122.10
- **OS:** RHEL 9.7 (KVM cloud image)
- **SSH user:** `cloud-user`

### 🔧 Automation

| Tool         | Version |
| ------------ | ------- |
| ansible-core | 2.16.3  |
| Python       | 3.12    |

---

## 🏗️ Architecture

```
                        KVM Host — Ubuntu 24.04
                        ========================

          libvirt default (192.168.122.0/24) — Management + VIP
          ┌──────────────────────────────────────────────────┐
          │                                                  │
    ha-san01                  ha-san02             ha-qdevice
  192.168.122.11            192.168.122.12        192.168.122.13
  (primary node)            (secondary node)      (quorum arbiter)
          │                       │
          └───────────────────────┘
          br-cluster (10.10.10.0/30) — Corosync ring0 + DRBD replication
            10.10.10.1          10.10.10.2

  Floating VIP: 192.168.122.10 (moves between nodes on failover)

  DRBD:  /dev/vdb (raw) → /dev/drbd0 → xfs → /srv/nfs  (protocol C, sync)
  NFS:   /srv/nfs exported → 192.168.122.0/24
  Fencing: fence_xvm via multicast (225.0.0.12:1229) → fence_virtd on KVM host
```

---

## ⚙️ Deployment Workflow

The deployment is split into two phases:

### Phase 1 — VM Provisioning (`create_rhel9_ha_cluster.sh`)

1. Creates the `br-cluster` libvirt network if it does not exist
2. Validates prerequisites (image, tools, networks, inventory)
3. Destroys and recreates all three VMs from the RHEL 9 KVM base image (COW)
4. Generates per-VM cloud-init (hostname, SSH key, `/etc/hosts`, RHSM registration, HA repo)
5. Generates per-node network-config (static IP on `eth1` for cluster ring)
6. Reserves static DHCP leases in dnsmasq (MAC → IP binding)
7. Waits for SSH readiness on all VMs
8. Updates `~/.ssh/known_hosts`, `/etc/hosts`, and the Ansible inventory
9. Installs and configures `fence_virt` / `fence_virtd` on the KVM host

![Despliegue de nodos](pics/nodes_deployment.png)

### Phase 2 — Cluster Configuration (`ansible-playbook site.yml`)

Executed by the `jpaybar.ha_cluster` role in this order:

1. **repos** — Enable RHSM HA + ResilientStorage repos; add ELRepo for `kmod-drbd9x`
2. **packages** — Install Pacemaker, Corosync, PCS, fence-agents, DRBD, NFS utils
3. **firewall** — Open required ports (Corosync, Pacemaker, DRBD, NFS, qdevice)
4. **corosync** — Deploy `corosync.conf` (knet transport, ring0, token/consensus timeouts)
5. **cluster_init** — `pcs auth`, `pcs cluster setup`, `pcs cluster start --all`
6. **fencing_xvm** — Copy fencing key, configure and enable STONITH resource
7. **drbd** — Deploy global config + resource `r0`, initialize metadata, primary/secondary setup
8. **pacemaker** — Set global properties, create resources (VIP, DRBD, filesystem, NFS) and constraints
9. **nfs** — Deploy `/etc/exports` and add NFS Pacemaker resource

![Despliegue del cluster](pics/cluster_deployment.png)

---

## 🚀 Quick Start

### 1. Clone the repository

```bash
git clone https://github.com/jpaybar/ha-cluster-lab.git
cd ha-cluster-lab
```

### 2. Configure credentials

```bash
cp deploy/.env.example deploy/.env
# Edit deploy/.env and set RH_USERNAME and RH_PASSWORD
export RH_USERNAME=""
export RH_PASSWORD=""
```

### 3. Place the RHEL 9 KVM base image

Download the RHEL 9 KVM Guest Image from:
https://access.redhat.com/downloads → Red Hat Enterprise Linux 9 → KVM Guest Image

```bash
# Default path used in this lab:
/var/lib/libvirt/user-images/rhel-9.7-x86_64-kvm.qcow2
```

### 4. Install host prerequisites

```bash
sudo apt install fence-virt fence-virtd
```

> Required for STONITH fencing via `fence_xvm` (multicast, no SSH).

### 5. Install Ansible control node dependency

```bash
pip install passlib
# or: sudo apt install python3-passlib
```

### 6. Deploy the VMs

```bash
cd deploy
chmod +x create_rhel9_ha_cluster.sh
./create_rhel9_ha_cluster.sh
```

### 7. Run the Ansible playbook

```bash
cd ..
ansible-playbook site.yml
```

![Estado del cluster](pics/cluster_OK.png)

![pcsd Web UI](pics/cluster_OK_web.png)

---

## 📂 Project Structure

```
ha-cluster-lab/
├── ansible.cfg                         # Ansible config: inventory, roles_path, SSH args
├── deploy/
│   ├── create_rhel9_ha_cluster.sh      # VM provisioning script (KVM/libvirt + cloud-init)
│   ├── .env                            # Red Hat credentials (git-ignored)
│   └── .env.example                    # Credentials template
├── inventory/
│   ├── group_vars/
│   │   └── all.yml                     # Shared variables (cluster user, KVM host user)
│   └── hosts.yml                       # Ansible inventory (ha_cluster_nodes + ha_cluster_qdevice)
├── roles/
│   └── jpaybar.ha_cluster/             # Main HA cluster role
│       ├── defaults/
│       │   └── main.yml                # All role variables with default values
│       ├── files/                      # Static files (currently empty)
│       ├── handlers/
│       │   └── main.yml                # Service reload/restart handlers
│       ├── meta/
│       │   └── main.yml                # Role metadata (author, platforms, Galaxy)
│       ├── tasks/
│       │   ├── main.yml                # Orchestrates task file execution order
│       │   ├── repos.yml               # RHSM + ELRepo repository setup
│       │   ├── packages.yml            # HA package installation
│       │   ├── firewall.yml            # Firewalld rules for cluster services
│       │   ├── corosync.yml            # Corosync configuration and service
│       │   ├── cluster_init.yml        # pcs auth, cluster setup and start
│       │   ├── fencing_xvm.yml         # fence_xvm STONITH resource setup
│       │   ├── drbd.yml                # DRBD resource init and synchronization
│       │   ├── pacemaker.yml           # Cluster resources, VIP, constraints
│       │   └── nfs.yml                 # NFS export and Pacemaker NFS resource
│       ├── templates/
│       │   ├── corosync.conf.j2        # Corosync config (knet, ring0, qdevice, timeouts)
│       │   ├── drbd_global_common.conf.j2  # DRBD global/common parameters
│       │   ├── drbd_r0.res.j2          # DRBD resource r0 (nodes, disk, protocol C)
│       │   └── exports.j2              # /etc/exports (NFS export of DRBD mount point)
│       └── vars/
│           └── main.yml                # Internal role constants (higher precedence)
├── site.yml                            # Main playbook entry point
├── README_es.md
└── README.md
```

---

## ⚠️ Important Notes (Before You Start)

- **Red Hat Developer Subscription required**  
  The VMs register automatically via cloud-init using `subscription-manager`. A free Developer Subscription at https://developers.redhat.com is sufficient.

- **RHSM HA repository**  
  The `rhel-9-for-x86_64-highavailability-rpms` repo is enabled automatically. It requires an active subscription — Developer Subscription includes it.

- **ELRepo for DRBD kernel module**  
  `kmod-drbd9x` is not in the standard RHEL repos. The role adds ELRepo automatically.

- **`fence_virtd` must be running on the KVM host before running the playbook**  
  The provisioning script handles this. Verify with:
  
  ```bash
  sudo systemctl status fence_virtd
  ```

- **SELinux is set to `permissive` in this lab**  
  Enforcing mode requires additional policy work for DRBD + NFS + Pacemaker. Recommended for a controlled lab environment only.

- **Image path**  
  The base RHEL 9 KVM image is expected at:
  
  ```
  /var/lib/libvirt/user-images/rhel-9.7-x86_64-kvm.qcow2
  ```

---

## 📚 References

- 🔗 [Red Hat — Configuring and managing high availability clusters](https://access.redhat.com/documentation/en-us/red_hat_enterprise_linux/9/html/configuring_and_managing_high_availability_clusters)
- 🔗 [DRBD User's Guide](https://linbit.com/drbd-user-guide/drbd-guide-9_0-en/)
- 🔗 [ELRepo — kmod-drbd9x](https://elrepo.org/linux/elrepo/el9/x86_64/RPMS/)
- 🔗 [Pacemaker Documentation](https://clusterlabs.org/pacemaker/doc/)

---

## Author Information

Juan Manuel Payán Barea  
Systems Administrator | SysOps | IT Infrastructure

st4rt.fr0m.scr4tch@gmail.com

GitHub: https://github.com/jpaybar  
LinkedIn: https://es.linkedin.com/in/juanmanuelpayan
