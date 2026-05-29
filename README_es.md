# HA Cluster Lab — Cluster HA Activo/Pasivo sobre RHEL 9 con KVM y Ansible

###### By Juan Manuel Payán / jpaybar

st4rt.fr0m.scr4tch@gmail.com

---

## 📌 Descripción General

Este proyecto proporciona un laboratorio completamente automatizado para desplegar un cluster de Alta Disponibilidad activo/pasivo de dos nodos sobre máquinas virtuales RHEL 9 ejecutadas en KVM.

Incluye el aprovisionamiento de VMs mediante un script shell y la configuración completa del cluster automatizada con Ansible, cubriendo Pacemaker, Corosync, DRBD, NFS, una VIP flotante, dispositivo de quórum (qdevice) y fencing STONITH mediante `fence_xvm`.

El objetivo es ofrecer un entorno HA reproducible y similar a producción para aprendizaje, pruebas y experimentación — sin pasos manuales tras la configuración inicial.

---

## 🧪 Entorno

El lab ha sido probado con la siguiente configuración:

### 🖥️ Sistema Host

- OS: Ubuntu 24.04
- CPU: AMD Ryzen 5 3600 (6 cores)
- RAM: 32 GB
- Almacenamiento: NVMe SSD

### ⚙️ Virtualización

- Hipervisor: KVM (libvirt)
- Redes: `default` (192.168.122.0/24) para gestión + `br-cluster` (10.10.10.0/30) para Corosync ring0 y replicación DRBD

### 💻 Máquinas Virtuales

| VM         | Rol                     | vCPU | RAM  | Discos                            | IP mgmt        | IP cluster |
| ---------- | ----------------------- | ---- | ---- | --------------------------------- | -------------- | ---------- |
| ha-san01   | Nodo cluster primario   | 2    | 4 GB | vda 20 GB (OS) + vdb 10 GB (DRBD) | 192.168.122.11 | 10.10.10.1 |
| ha-san02   | Nodo cluster secundario | 2    | 4 GB | vda 20 GB (OS) + vdb 10 GB (DRBD) | 192.168.122.12 | 10.10.10.2 |
| ha-qdevice | Árbitro de quórum       | 2    | 2 GB | vda 10 GB (OS)                    | 192.168.122.13 | —          |

- **VIP flotante:** 192.168.122.10
- **OS:** RHEL 9.7 (KVM cloud image)
- **Usuario SSH:** `cloud-user`

### 🔧 Automatización

| Herramienta  | Versión |
| ------------ | ------- |
| ansible-core | 2.16.3  |
| Python       | 3.12    |

---

## 🏗️ Arquitectura

```
                        KVM Host — Ubuntu 24.04
                        ========================

          libvirt default (192.168.122.0/24) — Gestión + VIP
          ┌──────────────────────────────────────────────────┐
          │                                                  │
    ha-san01                  ha-san02             ha-qdevice
  192.168.122.11            192.168.122.12        192.168.122.13
  (nodo primario)           (nodo secundario)     (árbitro quórum)
          │                       │
          └───────────────────────┘
          br-cluster (10.10.10.0/30) — Corosync ring0 + replicación DRBD
            10.10.10.1          10.10.10.2

  VIP flotante: 192.168.122.10 (se mueve entre nodos en caso de fallo)

  DRBD:  /dev/vdb (raw) → /dev/drbd0 → xfs → /srv/nfs  (protocolo C, síncrono)
  NFS:   /srv/nfs exportado → 192.168.122.0/24
  Fencing: fence_xvm vía multicast (225.0.0.12:1229) → fence_virtd en host KVM
```

---

## ⚙️ Flujo de Despliegue

El despliegue se divide en dos fases:

### Fase 1 — Aprovisionamiento de VMs (`create_rhel9_ha_cluster.sh`)

1. Crea la red libvirt `br-cluster` si no existe
2. Valida los prerrequisitos (imagen, herramientas, redes, inventario)
3. Destruye y recrea las tres VMs desde la imagen base RHEL 9 KVM (COW)
4. Genera cloud-init por VM (hostname, clave SSH, `/etc/hosts`, registro RHSM, repo HA)
5. Genera network-config por nodo (IP estática en `eth1` para el ring del cluster)
6. Reserva leases DHCP estáticos en dnsmasq (enlace MAC → IP)
7. Espera a que SSH esté disponible en todas las VMs
8. Actualiza `~/.ssh/known_hosts`, `/etc/hosts` y el inventario Ansible
9. Instala y configura `fence_virt` / `fence_virtd` en el host KVM

![Despliegue de nodos](pics/nodes_deployment.png)

### Fase 2 — Configuración del Cluster (`ansible-playbook site.yml`)

Ejecutada por el role `jpaybar.ha_cluster` en este orden:

1. **repos** — Habilita repos RHSM HA + ResilientStorage; añade ELRepo para `kmod-drbd9x`
2. **packages** — Instala Pacemaker, Corosync, PCS, fence-agents, DRBD, NFS utils
3. **firewall** — Abre los puertos necesarios (Corosync, Pacemaker, DRBD, NFS, qdevice)
4. **corosync** — Despliega `corosync.conf` (transporte knet, ring0, timeouts token/consensus)
5. **cluster_init** — `pcs auth`, `pcs cluster setup`, `pcs cluster start --all`
6. **fencing_xvm** — Copia la clave de fencing, configura y habilita el recurso STONITH
7. **drbd** — Despliega configuración global + recurso `r0`, inicializa metadatos, setup primario/secundario
8. **pacemaker** — Propiedades globales del cluster, recursos (VIP, DRBD, filesystem, NFS) y constraints
9. **nfs** — Despliega `/etc/exports` y añade el recurso NFS en Pacemaker

![Despliegue del cluster](pics/cluster_deployment.png)

---

## 🚀 Inicio Rápido

### 1. Clonar el repositorio

```bash
git clone https://github.com/jpaybar/ha-cluster-lab.git
cd ha-cluster-lab
```

### 2. Configurar credenciales

```bash
cp deploy/.env.example deploy/.env
# Editar deploy/.env y establecer RH_USERNAME y RH_PASSWORD
export RH_USERNAME=""
export RH_PASSWORD=""
```

### 3. Colocar la imagen base RHEL 9 KVM

Descargar la KVM Guest Image de RHEL 9 desde:
https://access.redhat.com/downloads → Red Hat Enterprise Linux 9 → KVM Guest Image

```bash
# Ruta esperada en este lab:
/var/lib/libvirt/user-images/rhel-9.7-x86_64-kvm.qcow2
```

### 4. Instalar prerrequisitos en el host

```bash
sudo apt install fence-virt fence-virtd
```

> Necesario para el fencing STONITH mediante `fence_xvm` (multicast, sin SSH).

### 5. Instalar dependencia en el nodo de control Ansible

```bash
pip install passlib
# o: sudo apt install python3-passlib
```

### 6. Desplegar las VMs

```bash
cd deploy
chmod +x create_rhel9_ha_cluster.sh
./create_rhel9_ha_cluster.sh
```

### 7. Ejecutar el playbook Ansible

```bash
cd ..
ansible-playbook site.yml
```

![Estado del cluster](pics/cluster_OK.png)

![pcsd Web UI](pics/cluster_OK_web.png)

---

## 📂 Estructura del Proyecto

```
ha-cluster-lab/
├── ansible.cfg                         # Config Ansible: inventory, roles_path, SSH args
├── deploy/
│   ├── create_rhel9_ha_cluster.sh      # Script de aprovisionamiento VMs (KVM/libvirt + cloud-init)
│   ├── .env                            # Credenciales Red Hat (ignorado por git)
│   └── .env.example                    # Plantilla de credenciales
├── inventory/
│   ├── group_vars/
│   │   └── all.yml                     # Variables compartidas (usuario cluster, usuario KVM host)
│   └── hosts.yml                       # Inventario Ansible (ha_cluster_nodes + ha_cluster_qdevice)
├── roles/
│   └── jpaybar.ha_cluster/             # Role principal del cluster HA
│       ├── defaults/
│       │   └── main.yml                # Todas las variables del role con valores por defecto
│       ├── files/                      # Ficheros estáticos (actualmente vacío)
│       ├── handlers/
│       │   └── main.yml                # Handlers: recarga/reinicio de servicios
│       ├── meta/
│       │   └── main.yml                # Metadatos del role (autor, plataformas, Galaxy)
│       ├── tasks/
│       │   ├── main.yml                # Orquesta el orden de ejecución de los task files
│       │   ├── repos.yml               # Configuración de repos RHSM + ELRepo
│       │   ├── packages.yml            # Instalación de paquetes HA
│       │   ├── firewall.yml            # Reglas firewalld para servicios del cluster
│       │   ├── corosync.yml            # Configuración y servicio Corosync
│       │   ├── cluster_init.yml        # pcs auth, cluster setup y arranque
│       │   ├── fencing_xvm.yml         # Configuración del recurso STONITH fence_xvm
│       │   ├── drbd.yml                # Inicialización y sincronización del recurso DRBD
│       │   ├── pacemaker.yml           # Recursos del cluster, VIP y constraints
│       │   └── nfs.yml                 # Exportación NFS y recurso NFS en Pacemaker
│       ├── templates/
│       │   ├── corosync.conf.j2        # Plantilla corosync.conf (knet, ring0, qdevice, timeouts)
│       │   ├── drbd_global_common.conf.j2  # Parámetros globales DRBD
│       │   ├── drbd_r0.res.j2          # Recurso DRBD r0 (nodos, disco, protocolo C)
│       │   └── exports.j2              # /etc/exports (exportación NFS del mount point DRBD)
│       └── vars/
│           └── main.yml                # Constantes internas del role (mayor precedencia)
├── site.yml                            # Punto de entrada del playbook principal
├── README.md                           # Documentación en inglés
└── README_es.md                        # Documentación en español
```

---

## ⚠️ Notas Importantes (Antes de Empezar)

- **Se requiere suscripción Red Hat Developer**  
  Las VMs se registran automáticamente vía cloud-init usando `subscription-manager`. Una suscripción Developer gratuita en https://developers.redhat.com es suficiente.

- **Repositorio RHSM HA**  
  El repo `rhel-9-for-x86_64-highavailability-rpms` se habilita automáticamente. Requiere una suscripción activa — la Developer Subscription lo incluye.

- **ELRepo para el módulo kernel DRBD**  
  `kmod-drbd9x` no está en los repos estándar de RHEL. El role añade ELRepo automáticamente.

- **`fence_virtd` debe estar en ejecución en el host KVM antes de lanzar el playbook**  
  El script de aprovisionamiento lo gestiona. Verificar con:
  
  ```bash
  sudo systemctl status fence_virtd
  ```

- **SELinux en modo `permissive` en este lab**  
  El modo enforcing requiere trabajo adicional de política para DRBD + NFS + Pacemaker. Recomendado solo para entornos de laboratorio controlados.

- **Ruta de la imagen**  
  La imagen base KVM de RHEL 9 debe estar en:
  
  ```
  /var/lib/libvirt/user-images/rhel-9.7-x86_64-kvm.qcow2
  ```

---

## 📚 Referencias

- 🔗 [Red Hat — Configuración y gestión de clusters de alta disponibilidad](https://access.redhat.com/documentation/en-us/red_hat_enterprise_linux/9/html/configuring_and_managing_high_availability_clusters)
- 🔗 [DRBD User's Guide](https://linbit.com/drbd-user-guide/drbd-guide-9_0-en/)
- 🔗 [ELRepo — kmod-drbd9x](https://elrepo.org/linux/elrepo/el9/x86_64/RPMS/)
- 🔗 [Documentación Pacemaker](https://clusterlabs.org/pacemaker/doc/)

---

## Información del Autor

Juan Manuel Payán Barea  
Administrador de Sistemas | SysOps | Infraestructura IT

st4rt.fr0m.scr4tch@gmail.com

GitHub: https://github.com/jpaybar  
LinkedIn: https://es.linkedin.com/in/juanmanuelpayan
