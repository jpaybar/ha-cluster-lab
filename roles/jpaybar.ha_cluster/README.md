# 🛡️ jpaybar.ha_cluster

Ansible role para desplegar un cluster HA activo/pasivo de 2 nodos sobre RHEL 9.
Stack completo: **Pacemaker + Corosync + DRBD + NFS + VIP flotante + qdevice + fencing con fence_xvm**.

---

## 🧪 Probado con:

| Tool         | Version |
| ------------ | ------- |
| ansible-core | 2.16.3  |
| Python       | 3.12    |

## 📋 Descripción

El role automatiza el despliegue completo de un cluster de alta disponibilidad:

- Cluster Pacemaker/Corosync con transporte `knet`
- Replicación de datos en tiempo real con DRBD (protocolo C — síncrono)
- Exportación NFS sobre el filesystem DRBD
- VIP flotante que migra automáticamente entre nodos
- Quorum con qdevice externo (árbitro — sin voto en recursos)
- Fencing con `fence_xvm` (multicast, sin SSH) para entornos KVM/libvirt

---

## 🖥️ Infraestructura de referencia

| VM         | IP mgmt        | IP cluster | Rol                     |
| ---------- | -------------- | ---------- | ----------------------- |
| ha-san01   | 192.168.122.11 | 10.10.10.1 | Nodo cluster primario   |
| ha-san02   | 192.168.122.12 | 10.10.10.2 | Nodo cluster secundario |
| ha-qdevice | 192.168.122.13 | —          | Árbitro quorum          |

- **VIP flotante:** 192.168.122.10
- **Red mgmt:** libvirt `default` (192.168.122.0/24)
- **Red cluster:** libvirt `br-cluster` (10.10.10.0/30) — Corosync ring0 + replicación DRBD
- **Disco OS:** `vda` 20GB
- **Disco DRBD:** `vdb` 10GB raw sin particionar
- **Host KVM:** Ubuntu 24.04

---

## ⚙️ Requisitos

### Máquina de control (Ansible)

```bash
sudo apt install python3-passlib
```

### Host KVM (Ubuntu 24.04)

```bash
sudo apt install fence-virt fence-virtd
```

`fence_virtd` genera automáticamente `/etc/fence_virt.key` al arrancar por primera vez.
El script `deploy/create_rhel9_ha_cluster.sh` gestiona la instalación, configuración y permisos automáticamente.

### Nodos RHEL 9

- Red Hat Developer Subscription activa (o RHEL con repos HA habilitados)
- Usuario `cloud-user` con acceso sudo sin contraseña
- Disco secundario `/dev/vdb` disponible y sin particionar

---

## 📁 Estructura del role

```
jpaybar.ha_cluster/
├── defaults
│   └── main.yml          # Variables del rol con valores por defecto (IPs, paquetes, DRBD, fencing, NFS...)
├── files                 # Ficheros estáticos para copiar a nodos (actualmente vacío)
├── handlers
│   └── main.yml          # Handlers: recargan/reinician servicios tras cambios (corosync, pacemaker, nfs...)
├── meta
│   └── main.yml          # Metadatos del rol: autor, licencia, plataformas, dependencias Galaxy
├── README.md             # Documentación del rol
├── tasks
│   ├── cluster_init.yml  # Autenticación pcs, setup del cluster y arranque (pcs cluster setup/start)
│   ├── corosync.yml      # Despliega corosync.conf desde plantilla y configura el transporte knet
│   ├── drbd.yml          # Instala DRBD, despliega recursos r0, inicializa y sincroniza el dispositivo
│   ├── fencing_xvm.yml   # Configura el agente fence_xvm (clave multicast, recurso stonith en pacemaker)
│   ├── firewall.yml      # Abre puertos necesarios: corosync, pacemaker, DRBD, NFS, qdevice
│   ├── main.yml          # Punto de entrada: orquesta el orden de ejecución de todos los task files
│   ├── nfs.yml           # Configura nfs-server, despliega /etc/exports y recurso NFS en pacemaker
│   ├── pacemaker.yml     # Propiedades globales del cluster, recursos VIP, DRBD, filesystem y constraints
│   ├── packages.yml      # Instala paquetes HA (pacemaker, corosync, pcs, fence-agents, drbd...)
│   └── repos.yml         # Habilita repos RHSM HA + ReslientStorage y añade ELRepo para kmod-drbd9x
├── templates
│   ├── corosync.conf.j2          # Plantilla corosync.conf: ring0, knet, qdevice, timeouts
│   ├── drbd_global_common.conf.j2 # Plantilla /etc/drbd.d/global_common.conf: parámetros globales DRBD
│   ├── drbd_r0.res.j2            # Plantilla recurso DRBD r0: dispositivo, disco, nodos y protocolo C
│   └── exports.j2                # Plantilla /etc/exports: exportación NFS del mount point DRBD
└── vars
    └── main.yml          # Variables internas de mayor precedencia 
```

---

## 🔧 Variables principales (`defaults/main.yml`)

### Cluster

| Variable               | Default      | Descripción                                   |
| ---------------------- | ------------ | --------------------------------------------- |
| `cluster_name`         | `ha-cluster` | Nombre del cluster                            |
| `cluster_user`         | `hacluster`  | Usuario PCS                                   |
| `cluster_user_pass`    | `hacluster`  | Password hacluster — usar Vault en producción |
| `cluster_primary_node` | `ha-san01`   | Nodo donde se ejecuta `pcs cluster setup`     |

### Red

| Variable              | Default          | Descripción                 |
| --------------------- | ---------------- | --------------------------- |
| `cluster_vip`         | `192.168.122.10` | VIP flotante                |
| `cluster_vip_cidr`    | `24`             | Prefijo de red de la VIP    |
| `cluster_vip_nic`     | `eth0`           | NIC donde se levanta la VIP |
| `ha_node1_cluster_ip` | `10.10.10.1`     | IP red cluster nodo 1       |
| `ha_node2_cluster_ip` | `10.10.10.2`     | IP red cluster nodo 2       |
| `qdevice_host`        | `192.168.122.13` | IP del árbitro qdevice      |

### Fencing

| Variable                      | Default               | Descripción                                 |
| ----------------------------- | --------------------- | ------------------------------------------- |
| `fence_agent`                 | `fence_xvm`           | Agente de fencing                           |
| `fence_xvm_key_file`          | `/etc/fence_virt.key` | Clave compartida generada por `fence_virtd` |
| `fence_xvm_multicast_address` | `225.0.0.12`          | Dirección multicast                         |
| `fence_xvm_port`              | `1229`                | Puerto multicast                            |
| `fence_xvm_node1`             | `ha-san01`            | Nombre dominio libvirt nodo 1               |
| `fence_xvm_node2`             | `ha-san02`            | Nombre dominio libvirt nodo 2               |

### DRBD

| Variable             | Default      | Descripción                    |
| -------------------- | ------------ | ------------------------------ |
| `drbd_resource_name` | `r0`         | Nombre del recurso DRBD        |
| `drbd_device`        | `/dev/drbd0` | Dispositivo DRBD               |
| `drbd_disk_node1/2`  | `/dev/vdb`   | Disco raw sin particionar      |
| `drbd_protocol`      | `C`          | Protocolo síncrono             |
| `drbd_port`          | `7789`       | Puerto replicación DRBD        |
| `drbd_fs_type`       | `xfs`        | Sistema de ficheros sobre DRBD |
| `drbd_mount_point`   | `/srv/nfs`   | Punto de montaje               |

### NFS

| Variable             | Default                                    | Descripción               |
| -------------------- | ------------------------------------------ | ------------------------- |
| `nfs_export_path`    | `/srv/nfs`                                 | Ruta exportada            |
| `nfs_export_clients` | `192.168.122.0/24(rw,sync,all_squash,...)` | Clientes y opciones       |
| `nfs_port`           | `2049`                                     | Puerto NFS (NFSv4)        |
| `nfs_anon_uid`       | `1000`                                     | UID para mapeo all_squash |
| `nfs_anon_gid`       | `1000`                                     | GID para mapeo all_squash |

---

## 🚀 Uso

### Inventario requerido

```yaml
# ha-cluster-lab
ha_cluster_nodes:
  vars:
    ansible_user: cloud-user
    ansible_ssh_private_key_file: /home/juanma/.ssh/id_rsa
  hosts:
    ha-san01:
      ansible_host: 192.168.122.11
      ansible_python_interpreter: /usr/bin/python3
    ha-san02:
      ansible_host: 192.168.122.12
      ansible_python_interpreter: /usr/bin/python3

ha_cluster_qdevice:
  vars:
    ansible_user: cloud-user
    ansible_ssh_private_key_file: /home/juanma/.ssh/id_rsa
  hosts:
    ha-qdevice:
      ansible_host: 192.168.122.13
      ansible_python_interpreter: /usr/bin/python3
```

### Playbook

```yaml
# site.yml
- name: Desplegar cluster HA
  hosts: all
  become: true
  roles:
    - jpaybar.ha_cluster
```

### Ejecución

```bash
# Despliegue completo
ansible-playbook site.yml

# Por fases
ansible-playbook site.yml --tags repos
ansible-playbook site.yml --tags packages
ansible-playbook site.yml --tags fencing_xvm
ansible-playbook site.yml --tags drbd
ansible-playbook site.yml --tags corosync
ansible-playbook site.yml --tags pacemaker
ansible-playbook site.yml --tags firewall
ansible-playbook site.yml --tags nfs
ansible-playbook site.yml --tags cluster_init

# Sobre un grupo específico
ansible-playbook site.yml --tags pacemaker --limit ha-qdevice
```

---

## 🔍 Verificación post-despliegue

```bash
# Estado del cluster
ssh cloud-user@192.168.122.10 "sudo pcs status"

# Estado DRBD
ssh cloud-user@192.168.122.11 "sudo drbdadm status r0"

# Verificar fencing desde nodo
ssh cloud-user@192.168.122.11 "sudo fence_xvm -o list -k /etc/fence_virt.key"

# Montar NFS desde cliente
sudo mount -t nfs 192.168.122.10:/srv/nfs /mnt
```

---

## ⚡ Prueba de failover

```bash
# Simular caída del nodo primario
sudo virsh destroy ha-san01

# Monitorizar migración de recursos
watch -n2 "ssh cloud-user@192.168.122.12 'sudo pcs status'"

# Reintegrar nodo
sudo virsh start ha-san01
```

---

## 🗒️ Notas técnicas

- `fence_virtd` en el host KVM genera `/etc/fence_virt.key` automáticamente al arrancar. El role distribuye esta clave a los nodos.
- El puerto 7789 (DRBD) debe estar abierto en el firewall de los nodos — **no está incluido** en el servicio `high-availability` de firewalld.
- `corosync-qnetd-certutil -i` inicializa la NSS DB en el qdevice antes de arrancar `corosync-qnetd`.
- El `resource-stickiness=100` evita el failback automático al recuperar el nodo primario.
- La configuración de quorum usa `ffsplit` como algoritmo en el qdevice — tie-breaker simple para clusters de 2 nodos.

---

## 👤 Autor

Juan Manuel Payán Barea (Systems Administrator | SysOps | IT Infrastructure) [st4rt.fr0m.scr4tch@gmail.com](mailto:st4rt.fr0m.scr4tch@gmail.com) [jpaybar (Juan M. Payán Barea) · GitHub](https://github.com/jpaybar) [LinkedIn](https://es.linkedin.com/in/juanmanuelpayan)
