#!/bin/bash
# create_rhel9_ha_cluster.sh
#
# Levanta 3 VMs KVM/libvirt (RHEL 9 cloud image) como targets
# para el despliegue de un cluster HA con pacemaker y corosync.
#
# Uso:
#   chmod +x create_rhel9_ha_cluster.sh
#   ./create_rhel9_ha_cluster.sh
#
# Requisitos:
#   - KVM/libvirt instalado y activo (libvirtd en marcha)
#   - virt-install >= 3.0, qemu-img, virsh disponibles
#   - Imágenes base qcow2 RHEL 9 descargadas en BASE_IMAGE_DIR
#   - Suscripción Red Hat activa (Developer Subscription) para registro

set -euo pipefail

# ------------------------------------------------------------------------------
# CARGAR CREDENCIALES -- fichero .env en el mismo directorio que el script
# ------------------------------------------------------------------------------

ENV_FILE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/.env"

if [[ ! -f "${ENV_FILE}" ]]; then
    echo "[ERROR] No se encuentra el fichero .env"
    echo "        Crea un .env en el mismo directorio que el script con:"
    echo "          export RH_USERNAME=\"tu_usuario@redhat.com\""
    echo "          export RH_PASSWORD=\"tu_password\""
    exit 1
fi

# shellcheck source=.env
source "${ENV_FILE}"

if [[ -z "${RH_USERNAME:-}" || -z "${RH_PASSWORD:-}" ]]; then
    echo "[ERROR] RH_USERNAME o RH_PASSWORD no están definidas en el fichero .env"
    exit 1
fi

# ------------------------------------------------------------------------------
# VARIABLES -- ajusta aquí los recursos y rutas antes de ejecutar
# ------------------------------------------------------------------------------

VM_NAMES=("ha-san01" "ha-san02" "ha-qdevice")

# Recursos por VM (nodos cluster)
VM_CPUS=2
VM_RAM_MB=4096
VM_DISK_OS=vda    # 20GB - Sistema RHEL 9
VM_DISK_DRBD=vdb  # 10GB - Raw DRBD, sin particionar
VM_DISK_OS_GB=20
VM_DISK_DRBD_GB=10

# Recursos qdevice (VM mínima árbitro de quorum)
QDEVICE_CPUS=2
QDEVICE_RAM_MB=2048
QDEVICE_DISK_OS_GB=10


# Directorio de imágenes base
BASE_IMAGE_DIR="/var/lib/libvirt/user-images"

# Imágenes base RHEL (qcow2)
BASE_IMAGE_RHEL9="rhel-9.7-x86_64-kvm.qcow2"

# Versión de OS para virt-install
OS_VARIANT="rhel9-unknown"

# Usuario SSH de las imágenes cloud RHEL
SSH_USER="cloud-user"
SSH_KEY="${HOME}/.ssh/id_rsa"
SSH_PUB_KEY="${HOME}/.ssh/id_rsa.pub"

# Red libvirt
LIBVIRT_NETWORK_MGMT="default"       # 192.168.122.0/24
LIBVIRT_NETWORK_CLUSTER="br-cluster" # 10.10.10.0/30

# Ruta del script -- para construir rutas relativas portables
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Inventario existente -- ruta relativa al script, portable entre usuarios
INVENTORY="${SCRIPT_DIR}/../inventory/hosts.yml"

# Directorio temporal para ficheros cloud-init
CLOUD_INIT_TMP="/tmp"

# Array asociativo para almacenar IPs del cluster
declare -A VM_IPS
declare -A VM_MACS
declare -A VM_CLUSTER_IPS

VM_IPS[ha-san01]="192.168.122.11"
VM_IPS[ha-san02]="192.168.122.12"
VM_IPS[ha-qdevice]="192.168.122.13"

VM_MACS[ha-san01]="52:54:00:00:01:11"
VM_MACS[ha-san02]="52:54:00:00:01:12"
VM_MACS[ha-qdevice]="52:54:00:00:01:13"

VM_CLUSTER_IPS[ha-san01]="10.10.10.1"
VM_CLUSTER_IPS[ha-san02]="10.10.10.2"

# ------------------------------------------------------------------------------
# COLORES
# ------------------------------------------------------------------------------

COLOR_RESET="\033[0m"
COLOR_GREEN="\033[0;32m"
COLOR_YELLOW="\033[0;33m"
COLOR_RED="\033[0;31m"
COLOR_CYAN="\033[0;36m"
COLOR_BOLD="\033[1m"

msg_info()    { echo -e "${COLOR_CYAN}${COLOR_BOLD}==> $*${COLOR_RESET}"; }
msg_ok()      { echo -e "${COLOR_GREEN}    [OK]    $*${COLOR_RESET}"; }
msg_warn()    { echo -e "${COLOR_YELLOW}    [WARN]  $*${COLOR_RESET}"; }
msg_error()   { echo -e "${COLOR_RED}    [ERROR] $*${COLOR_RESET}"; }
msg_detail()  { echo -e "    $*"; }
msg_section() { echo -e "${COLOR_BOLD}--- $* ---${COLOR_RESET}"; }

# ------------------------------------------------------------------------------
# FUNCIONES
# ------------------------------------------------------------------------------

create_cluster_network() {
    if virsh net-info "${LIBVIRT_NETWORK_CLUSTER}" &>/dev/null; then
        msg_detail "Red '${LIBVIRT_NETWORK_CLUSTER}' ya existe, omitiendo."
        return
    fi

    msg_detail "Creando red '${LIBVIRT_NETWORK_CLUSTER}'..."

    cat <<EOF > /tmp/cluster-net.xml
<network>
  <name>${LIBVIRT_NETWORK_CLUSTER}</name>
  <bridge name='virbr-cluster' stp='on' delay='0'/>
  <ip address='10.10.10.0' netmask='255.255.255.252'/>
</network>
EOF

    virsh net-define /tmp/cluster-net.xml
    virsh net-start "${LIBVIRT_NETWORK_CLUSTER}"
    virsh net-autostart "${LIBVIRT_NETWORK_CLUSTER}"

    msg_ok "Red '${LIBVIRT_NETWORK_CLUSTER}' creada y activa."
}

generate_network_config() {
    local vm="$1"
    local network_config_file="${CLOUD_INIT_TMP}/network-config-${vm}.yml"

    cat > "${network_config_file}" << EOF
version: 2
ethernets:
  eth0:
    dhcp4: true
  eth1:
    addresses: [${VM_CLUSTER_IPS[$vm]}/30]
EOF

    echo "${network_config_file}"
}

check_prerequisites() {
    msg_info "Validando requisitos previos..."

    # Comprobar imagen RHEL 9
    msg_detail "Buscando imagen RHEL 9 '${BASE_IMAGE_RHEL9}' en ${BASE_IMAGE_DIR}..."
    if [[ ! -f "${BASE_IMAGE_DIR}/${BASE_IMAGE_RHEL9}" ]]; then
        echo ""
        msg_error "No se encuentra la imagen RHEL 9 '${BASE_IMAGE_RHEL9}' en ${BASE_IMAGE_DIR}."
        echo ""
        echo "    Descárgala desde:"
        echo "      https://access.redhat.com/downloads -> Red Hat Enterprise Linux 9 -> KVM Guest Image"
        echo ""
        exit 1
    fi
    msg_ok "Imagen RHEL 9 encontrada: ${BASE_IMAGE_DIR}/${BASE_IMAGE_RHEL9}"

    # Comprobar comandos necesarios
    for cmd in virt-install qemu-img virsh ssh-keyscan; do
        if ! command -v "${cmd}" &>/dev/null; then
            msg_error "'${cmd}' no está disponible. Instala el paquete correspondiente."
            exit 1
        fi
    done

    # Comprobar red libvirt MGMT
    if ! virsh net-info "${LIBVIRT_NETWORK_MGMT}" &>/dev/null; then
        msg_error "La red libvirt '${LIBVIRT_NETWORK_MGMT}' no existe o no está activa."
        exit 1
    fi

    # Comprobar red libvirt CLUSTER
    if ! virsh net-info "${LIBVIRT_NETWORK_CLUSTER}" &>/dev/null; then
        msg_error "La red libvirt '${LIBVIRT_NETWORK_CLUSTER}' no existe o no está activa."
        exit 1
    fi

    # Comprobar que el inventario existe
    if [[ ! -f "${INVENTORY}" ]]; then
        msg_error "No se encuentra el inventario: ${INVENTORY}"
        exit 1
    fi
    msg_ok "Inventario encontrado: ${INVENTORY}"

    msg_ok "Requisitos previos OK."
}

check_ssh_key() {
    echo ""
    msg_info "Comprobando clave SSH..."

    if [[ -f "${SSH_PUB_KEY}" ]]; then
        msg_ok "Clave SSH encontrada: ${SSH_PUB_KEY}"
    else
        msg_warn "Clave SSH no encontrada. Generando ${SSH_KEY} (RSA 4096)..."
        ssh-keygen -t rsa -b 4096 -N "" -f "${SSH_KEY}"
        msg_ok "Clave generada: ${SSH_PUB_KEY}"
    fi
}

generate_cloud_init() {
    local vm="$1"
    local public_key
    public_key=$(cat "${SSH_PUB_KEY}")

    local cloud_init_file="${CLOUD_INIT_TMP}/cloud-init-${vm}.yml"

    # Pre-expandir arrays antes del heredoc (VM_NAMES es indexado, no asociativo)
    local ip_node1="${VM_IPS[ha-san01]}"
    local ip_node2="${VM_IPS[ha-san02]}"
    local ip_qdevice="${VM_IPS[ha-qdevice]}"
    local name_node1="${VM_NAMES[0]}"
    local name_node2="${VM_NAMES[1]}"
    local name_qdevice="${VM_NAMES[2]}"

    cat > "${cloud_init_file}" << EOF
#cloud-config
hostname: ${vm}
fqdn: ${vm}.lab.local
manage_etc_hosts: false

users:
  - name: ${SSH_USER}
    sudo: ALL=(ALL) NOPASSWD:ALL
    shell: /bin/bash
    ssh_authorized_keys:
      - ${public_key}

ssh_pwauth: false

write_files:
  - path: /etc/hosts
    owner: root:root
    permissions: '0644'
    content: |
      127.0.0.1   localhost localhost.localdomain
      ${ip_node1}  ${name_node1}.lab.local ${name_node1}
      ${ip_node2}  ${name_node2}.lab.local ${name_node2}
      ${ip_qdevice}  ${name_qdevice}.lab.local ${name_qdevice}

package_update: true

packages:
  - wget
  - curl
  - vim
  - bash-completion
  - net-tools
  - bind-utils

runcmd:
  - subscription-manager register --username=${RH_USERNAME} --password=${RH_PASSWORD} --auto-attach --force
  - subscription-manager repos --enable=rhel-9-for-x86_64-highavailability-rpms
  - timedatectl set-timezone Europe/Madrid
  - systemctl disable --now firewalld
  - setenforce 0
  - sed -i 's/^SELINUX=.*/SELINUX=permissive/' /etc/selinux/config
EOF

    echo "${cloud_init_file}"
}

delete_vm() {
    local vm="$1"

    if virsh dominfo "${vm}" &>/dev/null; then
        msg_detail "Eliminando VM existente: ${vm}"

        if virsh domstate "${vm}" | grep -q "running"; then
            virsh destroy "${vm}" &>/dev/null || true
        fi

        virsh undefine "${vm}" --remove-all-storage &>/dev/null || true
        msg_ok "${vm} eliminada."
    else
        msg_detail "${vm} no existe, nada que eliminar."
    fi

    # Borrado explícito del disco por si --remove-all-storage falló
    for vol in "${vm}.qcow2" "${vm}-drbd.raw"; do
        if virsh vol-info --pool default "${vol}" &>/dev/null 2>&1; then
            virsh vol-delete --pool default "${vol}" &>/dev/null || true
        fi
    done

    ssh-keygen -R "${vm}" 2>/dev/null || true
}

create_disk() {
    local vm="$1"
    local disk_size_gb="$2"
    local base_image="${BASE_IMAGE_DIR}/${BASE_IMAGE_RHEL9}"
    local disk_path="${BASE_IMAGE_DIR}/${vm}.qcow2"

    echo -e "    Creando disco COW desde $(basename "${base_image}"): ${disk_path}" >&2
    qemu-img create -f qcow2 -F qcow2 -b "${base_image}" "${disk_path}" "${disk_size_gb}G" >&2

    echo "${disk_path}"
}

create_vm() {
    local vm="$1"
    local disk_os_path="$2"
    local disk_drbd_path="$3"
    local cloud_init_file="$4"
    local cluster_network_config="$5"

    msg_detail "Lanzando ${vm}..."
    virt-install \
        --name "${vm}" \
        --memory "${VM_RAM_MB}" \
        --vcpus "${VM_CPUS}" \
        --disk "${disk_os_path}",format=qcow2 \
        --disk "${disk_drbd_path}",format=raw,size=${VM_DISK_DRBD_GB} \
        --os-variant "${OS_VARIANT}" \
        --network network="${LIBVIRT_NETWORK_MGMT}",mac="${VM_MACS[$vm]}" \
        --network network="${LIBVIRT_NETWORK_CLUSTER}" \
        --cloud-init user-data="${cloud_init_file}",network-config="${cluster_network_config}" \
        --import \
        --noautoconsole \
        --wait 0

    msg_ok "${vm} creada y arrancando."
}

create_qdevice_vm() {
    local vm="$1"
    local disk_os_path="$2"
    local cloud_init_file="$3"

    msg_detail "Lanzando ${vm}..."
    virt-install \
        --name "${vm}" \
        --memory "${QDEVICE_RAM_MB}" \
        --vcpus "${QDEVICE_CPUS}" \
        --disk "${disk_os_path}",format=qcow2 \
        --os-variant "${OS_VARIANT}" \
        --network network="${LIBVIRT_NETWORK_MGMT}",mac="${VM_MACS[$vm]}" \
        --cloud-init user-data="${cloud_init_file}" \
        --import \
        --noautoconsole \
        --wait 0

    msg_ok "${vm} creada y arrancando."
}
check_ip_available() {
    local ip="$1"
    if ping -c 1 -W 1 "${ip}" &>/dev/null; then
        msg_error "La IP ${ip} ya está en uso en la red."
        exit 1
    fi
}

reserve_ip() {
    local VM_ROLE=$1
    local MAC="${VM_MACS[$VM_ROLE]}"
    local IP="${VM_IPS[$VM_ROLE]}"

    virsh net-update "${LIBVIRT_NETWORK_MGMT}" delete ip-dhcp-host \
        "<host mac='${MAC}' ip='${IP}'/>" \
        --live --config &>/dev/null || true

    virsh net-update "${LIBVIRT_NETWORK_MGMT}" add ip-dhcp-host \
        "<host mac='${MAC}' ip='${IP}'/>" \
        --live --config
}

setup_fence_packages() {
    msg_section "Paquetes fence-virt / fence-virtd"
    if dpkg -l | grep -qE "^ii\s+fence-virt\s" && dpkg -l | grep -qE "^ii\s+fence-virtd\s"; then
        msg_ok "fence-virt y fence-virtd ya instalados -- omitiendo"
    else
        msg_info "Instalando fence-virt y fence-virtd..."
        sudo apt install -y fence-virt fence-virtd && msg_ok "Paquetes instalados" || { msg_error "Fallo al instalar paquetes fence"; exit 1; }
    fi
}

setup_fence_config() {
    local conf="/etc/fence_virt.conf"
    msg_section "Configuración fence_virtd"
    if [[ -f "$conf" ]]; then
        msg_ok "$conf ya existe -- omitiendo"
    else
        msg_info "Generando $conf..."
        sudo tee "$conf" > /dev/null <<'EOF'
backends {
    libvirt {
        uri = "qemu:///system";
    }
}
listeners {
    multicast {
        key_file = "/etc/fence_virt.key";
        interface = "virbr0";
        port = "1229";
        address = "225.0.0.12";
        family = "ipv4";
    }
}
fence_virtd {
    backend = "libvirt";
    listener = "multicast";
    module_path = "/usr/lib/x86_64-linux-gnu/fence-virt/";
}
EOF
        msg_ok "$conf generado"
    fi
    sudo systemctl restart fence_virtd
    msg_ok "fence_virtd reiniciado"
}

setup_fence_key_permissions() {
    local key="/etc/fence_virt.key"
    msg_section "Permisos clave fence_virtd"
    if [[ ! -f "$key" ]]; then
        msg_warn "$key no existe -- omitiendo"
        return
    fi
    sudo chown "${USER}:${USER}" "$key"
    msg_ok "Propietario de $key ajustado a ${USER}"
}

wait_for_ssh() {
    local vm="$1"
    local ip="${VM_IPS[${vm}]}"

    echo -ne "    ${vm} (${ip})..."
    until ssh -o ConnectTimeout=5 \
              -o StrictHostKeyChecking=no \
              -o UserKnownHostsFile=/dev/null \
              -o BatchMode=yes \
              -i "${SSH_KEY}" \
              "${SSH_USER}@${ip}" true 2>/dev/null; do
        sleep 5
        echo -n "."
    done
    echo -e " ${COLOR_GREEN}OK${COLOR_RESET}"
}

configure_ssh_config() {
    echo ""
    msg_info "Configurando ~/.ssh/config..."

    local ssh_config="${HOME}/.ssh/config"

    if [[ ! -f "${ssh_config}" ]]; then
        touch "${ssh_config}"
        chmod 600 "${ssh_config}"
    fi

    if ! grep -q "# HA Cluster-lab" "${ssh_config}"; then
        cat >> "${ssh_config}" << 'EOF'

# HA Cluster-lab
Host 192.168.122.*
    StrictHostKeyChecking no
    UserKnownHostsFile /dev/null
    IdentityFile ~/.ssh/id_rsa
EOF
        msg_ok "Bloque SSH añadido a ${ssh_config}."
    else
        msg_warn "Bloque SSH ya presente en ${ssh_config}, no se duplica."
    fi
}

update_known_hosts() {
    echo ""
    msg_info "Actualizando ~/.ssh/known_hosts..."

    for vm in "${VM_NAMES[@]}"; do
        local ip="${VM_IPS[${vm}]}"

        ssh-keygen -R "${ip}" 2>/dev/null || true
        ssh-keygen -R "${vm}" 2>/dev/null || true

        local key
        key=$(ssh-keyscan -t ed25519 "${ip}" 2>/dev/null)

        if [[ -n "${key}" ]]; then
            echo "${key}" >> "${HOME}/.ssh/known_hosts"
            echo "${key}" | sed "s/^${ip}/${vm}/" >> "${HOME}/.ssh/known_hosts"
            msg_ok "Fingerprint de ${vm} (${ip}) añadido por IP y por nombre."
        else
            msg_warn "No se pudo obtener fingerprint de ${vm} (${ip})."
        fi
    done
}

update_etc_hosts() {
    echo ""
    msg_info "Actualizando /etc/hosts..."

    for vm in "${VM_NAMES[@]}"; do
        local ip="${VM_IPS[${vm}]}"
        sudo sed -i "/${vm}/d" /etc/hosts
        echo "${ip} ${vm}" | sudo tee -a /etc/hosts > /dev/null
        msg_ok "${ip} ${vm}"
    done
}

update_inventory() {
    echo ""
    msg_info "Actualizando inventario Ansible: ${INVENTORY}"

    # Eliminar bloque anterior si existe para evitar duplicados
    if grep -q "# ha-cluster-lab" "${INVENTORY}"; then
        msg_warn "Bloque 'ha-cluster-lab' ya existe en el inventario, eliminando para regenerar..."
        sed -i '/# ha-cluster-lab/,$d' "${INVENTORY}"
    fi

    cat >> "${INVENTORY}" << EOF

# ha-cluster-lab
ha_cluster_nodes:
  vars:
    ansible_user: ${SSH_USER}
    ansible_ssh_private_key_file: ${SSH_KEY}
  hosts:
    ha-san01:
      ansible_host: ${VM_IPS[ha-san01]}
      ansible_python_interpreter: /usr/bin/python3
    ha-san02:
      ansible_host: ${VM_IPS[ha-san02]}
      ansible_python_interpreter: /usr/bin/python3

ha_cluster_qdevice:
  vars:
    ansible_user: ${SSH_USER}
    ansible_ssh_private_key_file: ${SSH_KEY}
  hosts:
    ha-qdevice:
      ansible_host: ${VM_IPS[ha-qdevice]}
      ansible_python_interpreter: /usr/bin/python3
EOF

    msg_ok "Inventario actualizado."
}
print_summary() {
    echo ""
    echo -e "${COLOR_BOLD}${COLOR_GREEN}======================================================${COLOR_RESET}"
    echo -e "${COLOR_BOLD}${COLOR_GREEN}  Lab Cluster HA listo${COLOR_RESET}"
    echo -e "${COLOR_BOLD}${COLOR_GREEN}======================================================${COLOR_RESET}"
    printf "  ${COLOR_BOLD}%-15s %-20s %s${COLOR_RESET}\n" "VM" "IP" "ROL"
    printf "  %-15s %-20s %s\n" "---------------" "---------------" "-------"
    printf "  ${COLOR_GREEN}%-15s %-20s %s${COLOR_RESET}\n" "ha-san01" "${VM_IPS[ha-san01]}" "Nodo cluster"
    printf "  ${COLOR_GREEN}%-15s %-20s %s${COLOR_RESET}\n" "ha-san02" "${VM_IPS[ha-san02]}" "Nodo cluster"
    printf "  ${COLOR_GREEN}%-15s %-20s %s${COLOR_RESET}\n" "ha-qdevice" "${VM_IPS[ha-qdevice]}" "Quorum device"
    echo ""
    echo -e "  Inventario   : ${COLOR_CYAN}${INVENTORY}${COLOR_RESET}"
    echo -e "  Usuario SSH  : ${COLOR_CYAN}${SSH_USER}${COLOR_RESET}"
    echo -e "  Grupos Ansible: ${COLOR_CYAN}ha_cluster_nodes / ha_cluster_qdevice${COLOR_RESET}"
    echo ""
    echo -e "  Registro Red Hat: ${COLOR_CYAN}automático vía cloud-init (subscription-manager)${COLOR_RESET}"
    echo -e "  Verifica en: ${COLOR_CYAN}https://access.redhat.com/management/systems${COLOR_RESET}"
    echo -e "${COLOR_BOLD}${COLOR_GREEN}======================================================${COLOR_RESET}"
    echo ""
}

# ------------------------------------------------------------------------------
# MAIN
# ------------------------------------------------------------------------------

create_cluster_network
check_prerequisites
check_ssh_key
configure_ssh_config

echo ""
msg_info "Eliminando VMs existentes del Cluster..."
for vm in "${VM_NAMES[@]}"; do
    delete_vm "${vm}"
done

echo ""
msg_info "Comprobando disponibilidad IPs..."
for vm in "${VM_NAMES[@]}"; do
    check_ip_available "${VM_IPS[$vm]}"
done

echo ""
msg_info "Reservando IPs para cada Nodo del Cluster..."
for vm in "${VM_NAMES[@]}"; do
    reserve_ip "${vm}"
    msg_ok "IP ${VM_IPS[$vm]} reservada para ${vm} (MAC: ${VM_MACS[$vm]})"
done

echo ""
msg_info "Creando los Nodos del Cluster HA..."
for vm in "${VM_NAMES[@]}"; do
    [[ "${vm}" == "ha-qdevice" ]] && continue
    echo ""
    msg_section "${vm}"
    disk_path=$(create_disk "${vm}" "${VM_DISK_OS_GB}")
    disk_drbd_path="${BASE_IMAGE_DIR}/${vm}-drbd.raw"
    cloud_init_file=$(generate_cloud_init "${vm}")
    cluster_network_config=$(generate_network_config "${vm}")
    create_vm "${vm}" "${disk_path}" "${disk_drbd_path}" "${cloud_init_file}" "${cluster_network_config}"
done

echo ""
msg_section "ha-qdevice"
disk_path=$(create_disk "ha-qdevice" "${QDEVICE_DISK_OS_GB}")
cloud_init_file=$(generate_cloud_init "ha-qdevice")
create_qdevice_vm "ha-qdevice" "${disk_path}" "${cloud_init_file}"

echo ""
msg_info "Esperando SSH en cada VM..."
for vm in "${VM_NAMES[@]}"; do
    wait_for_ssh "${vm}"
done

update_known_hosts
update_etc_hosts
update_inventory
# --- Fencing fence_xvm ---
setup_fence_packages
setup_fence_config
setup_fence_key_permissions

print_summary
