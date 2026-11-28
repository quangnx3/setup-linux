#!/usr/bin/env bash
# install.sh - Cai dat Server Linux (Mang tang hinh) - Fixed Version

set -euo pipefail

RED='\e[1;31m'; GRN='\e[1;32m'; YEL='\e[1;33m'; CYN='\e[1;36m'; RST='\e[0m'
log()   { echo -e "${GRN}[+]${RST} $*"; }
warn()  { echo -e "${YEL}[!]${RST} $*"; }
err()   { echo -e "${RED}[x]${RST} $*" >&2; }
ask()   { 
    local p="$1"; local d="${2:-}"; local v
    echo -ne "${CYN}? ${p}${d:+ [$d]}: ${RST}"
    read -r v
    echo "${v:-$d}" 
}

[[ $EUID -eq 0 ]] || { err "Phai chay bang quyen root (sudo)"; exit 1; }

BACKUP_DIR="/root/relay-backup/$(date +%Y%m%d-%H%M%S)"

# Ham tinh IP bang python de tranh loi bash
ip_offset() {
    python3 -c "
import ipaddress, sys
net = ipaddress.IPv4Network(sys.argv[1], strict=False)
ip = net.network_address + int(sys.argv[2])
print(str(ip))
" "$1" "$2"
}

clear
echo -e "${CYN}=== CAI DAT SERVER RELAY ===${RST}"
warn "Backup se duoc luu tai: ${BACKUP_DIR}"
read -r -p "${YEL}Nhan ENTER de tiep tuc...${RST}" _

# 1. QUET CARD MANG
echo -e "\n${CYN}--- BUOC 1: CHON CARD MANG ---${RST}"
IFACES=($(ip -o link show | awk -F': ' '{print $2}' | grep -Ev '^(lo|tailscale.*|docker.*|veth.*|br-.*|virbr.*|tun.*|tap.*)$' | grep -v "br0"))

for i in "${!IFACES[@]}"; do
    echo "  $((i+1)). ${IFACES[$i]} (MAC: $(cat /sys/class/net/${IFACES[$i]}/address))"
done

read -p "Chon STT card INTERNET (ra ngoai): " IDX_INET
IF_INET="${IFACES[$((IDX_INET-1))]}"

REMAINING=()
for ifc in "${IFACES[@]}"; do [[ "$ifc" != "$IF_INET" ]] && REMAINING+=("$ifc"); done

echo -e "\nCac card con lai:"
for i in "${!REMAINING[@]}"; do echo "  $((i+1)). ${REMAINING[$i]}"; done

read -p "Chon STT card noi toi CLIENT (Windows): " IDX_CLI
BR_MEM1="${REMAINING[$((IDX_CLI-1))]}"

REMAINING2=()
for ifc in "${REMAINING[@]}"; do [[ "$ifc" != "$BR_MEM1" ]] && REMAINING2+=("$ifc"); done

echo -e "\nCard cuoi cung:"
for i in "${!REMAINING2[@]}"; do echo "  $((i+1)). ${REMAINING2[$i]}"; done

read -p "Chon STT card noi toi GATEWAY: " IDX_GW
BR_MEM2="${REMAINING2[$((IDX_GW-1))]}"

log "INTERNET: $IF_INET | CLIENT: $BR_MEM1 | GATEWAY: $BR_MEM2"

# 2. THONG TIN MANG (Nhap va Kiem tra tu dong)
echo -e "\n${CYN}--- BUOC 2: THONG TIN MANG ---${RST}"

# 2.1. Nhập IP và Subnet Mask của Client
CLIENT_IP=$(ask "IP cua may CLIENT (Windows)" "10.248.74.146")
CLIENT_MASK=$(ask "Subnet Mask (tu ipconfig)" "255.255.255.248")

# 2.2. Tự động tính CIDR và Prefix từ IP + Mask
eval $(python3 -c "
import ipaddress
try:
    ip = ipaddress.IPv4Address('$CLIENT_IP')
    mask = ipaddress.IPv4Address('$CLIENT_MASK')
    net = ipaddress.IPv4Network(f'{ip}/{mask}', strict=False)
    print(f'CLIENT_CIDR={net.with_prefixlen}')
    print(f'PREFIX={net.prefixlen}')
except Exception:
    print('ERROR=1')
")

if [[ "${ERROR:-0}" == "1" ]]; then
    err "IP hoac Subnet Mask khong hop le. Vui long chay lai script!"
    exit 1
fi

# 2.3. Nhập IP Server và IP Gateway (có kiểm tra chéo)
while true; do
    SERVER_IP=$(ask "IP cua may SERVER LINUX" "")
    if [[ "$SERVER_IP" == "$CLIENT_IP" ]]; then
        warn "IP Server bi trung voi IP Client! Nhap lai."
        continue
    fi
    # Check xem IP Server có nằm trong dải mạng không
    CHECK_NET=$(python3 -c "import ipaddress; print('OK' if ipaddress.IPv4Address('$SERVER_IP') in ipaddress.IPv4Network('$CLIENT_CIDR') else 'FAIL')")
    if [[ "$CHECK_NET" == "OK" ]]; then
        break
    else
        warn "IP Server ($SERVER_IP) nam NGOAI dai mang $CLIENT_CIDR. Nhap lai."
    fi
done

while true; do
    GATEWAY_IP=$(ask "IP cua GATEWAY noi bo" "")
    if [[ "$GATEWAY_IP" == "$CLIENT_IP" || "$GATEWAY_IP" == "$SERVER_IP" ]]; then
        warn "IP Gateway bi trung voi IP Client hoac Server! Nhap lai."
        continue
    fi
    # Check xem IP Gateway có nằm trong dải mạng không
    CHECK_NET=$(python3 -c "import ipaddress; print('OK' if ipaddress.IPv4Address('$GATEWAY_IP') in ipaddress.IPv4Network('$CLIENT_CIDR') else 'FAIL')")
    if [[ "$CHECK_NET" == "OK" ]]; then
        break
    else
        warn "IP Gateway ($GATEWAY_IP) nam NGOAI dai mang $CLIENT_CIDR. Nhap lai."
    fi
done

# 2.4. Nhập MAC Client và các thông số khác
CLIENT_MAC=$(ask "MAC cua Client (VD: 00:23:09:75:2C:E4)")
UPSTREAM_DNS=$(ask "IP upstream DNS noi bo" "10.30.95.34")
DOMAINS_RAW=$(ask "Domain noi bo (cach nhau phay)" "viettelpost.vn,viettel.vn,viettelgroup.viettelad.com")

# Hiển thị lại thông tin để kiểm tra
echo -e "\n${YEL}--- KIEM TRA LAI THONG TIN VUA NHAP ---${RST}"
echo "Dai mang (CIDR)  : $CLIENT_CIDR"
echo "IP Client (Win)  : $CLIENT_IP"
echo "IP Server (Lnx)  : $SERVER_IP"
echo "IP Gateway       : $GATEWAY_IP"
echo "MAC Client       : $CLIENT_MAC"
read -r -p "${YEL}Nhan ENTER de tiep tuc (hoac Ctrl+C de huy)...${RST}" _

# Backup
mkdir -p "$BACKUP_DIR"
cp /etc/resolv.conf /etc/dnsmasq.conf /etc/iptables/rules.v4 /etc/netplan/*.yaml "$BACKUP_DIR/" 2>/dev/null || true
cp -r /etc/netplan "$BACKUP_DIR/netplan-bak" 2>/dev/null || true

# 3. CAI DAT PACKAGE
echo -e "\n${CYN}--- BUOC 3: CAI DAT PACKAGE ---${RST}"
export DEBIAN_FRONTEND=noninteractive

# Tự động đồng ý lưu iptables khi cài (tránh bị treo màn hình hỏi)
echo "iptables-persistent iptables-persistent/autosave_v4 boolean true" | debconf-set-selections
echo "iptables-persistent iptables-persistent/autosave_v6 boolean true" | debconf-set-selections

apt-get update -y
apt-get install -y dnsmasq netfilter-persistent iptables-persistent curl nano iproute2 python3 bridge-utils net-tools

# 4. CAU HINH NETPLAN (BRIDGE)
echo -e "\n${CYN}--- BUOC 4: CAU HINH BRIDGE ---${RST}"
rm -f /etc/netplan/*.yaml
cat > /etc/netplan/99-relay.yaml <<EOF
network:
  version: 2
  renderer: networkd
  ethernets:
    $IF_INET:
      dhcp4: true
      dhcp4-overrides:
        use-routes: false
    $BR_MEM1:
      dhcp4: false
    $BR_MEM2:
      dhcp4: false
  bridges:
    br0:
      interfaces: [$BR_MEM1, $BR_MEM2]
      addresses: [$SERVER_IP/$PREFIX]
      routes:
        - to: default
          via: $GATEWAY_IP
      nameservers:
        addresses: [$UPSTREAM_DNS]
      parameters:
        stp: false
        forward-delay: 0
EOF
chmod 600 /etc/netplan/99-relay.yaml
netplan apply
sleep 3
log "Card br0 da co IP $SERVER_IP"

# 5. IP FORWARDING & DNS RESOLV
echo -e "\n${CYN}--- BUOC 5: CAU HINH SYSCTL & DNS ---${RST}"
cat > /etc/sysctl.d/99-forward.conf <<EOF
net.ipv4.ip_forward=1
EOF
sysctl --system >/dev/null

systemctl disable --now systemd-resolved 2>/dev/null || true
chattr -i /etc/resolv.conf 2>/dev/null || true
rm -f /etc/resolv.conf
cat > /etc/resolv.conf <<EOF
nameserver 127.0.0.1
nameserver $CLIENT_IP
nameserver 8.8.8.8
EOF
chattr +i /etc/resolv.conf 2>/dev/null || true

# 6. DNSMASQ
echo -e "\n${CYN}--- BUOC 6: CAU HINH DNSMASQ ---${RST}"
{
    echo "listen-address=$SERVER_IP"
    echo "bind-interfaces"
    IFS=',' read -ra DOMAINS <<< "$DOMAINS_RAW"
    for d in "${DOMAINS[@]}"; do echo "server=/${d// /}/$CLIENT_IP"; done
    echo "server=/10.in-addr.arpa/$CLIENT_IP"
    echo "server=1.1.1.1"
    echo "server=8.8.8.8"
    echo "log-queries"
    echo "log-facility=/var/log/dnsmasq.log"
} > /etc/dnsmasq.conf

systemctl enable dnsmasq
systemctl restart dnsmasq
sleep 1

# 7. STATIC ROUTE
echo -e "\n${CYN}--- BUOC 7: STATIC ROUTE ---${RST}"
cat > /etc/systemd/system/add-route.service <<EOF
[Unit]
Description=Route to internal network
After=network-online.target
Wants=network-online.target
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/sbin/ip route replace 10.0.0.0/8 via $CLIENT_IP dev br0 onlink
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --now add-route.service

# 8. IPTABLES (Giữ nguyên phần NAT, mày tự cấu hình INPUT)
echo -e "\n${CYN}--- BUOC 8: IPTABLES ---${RST}"
iptables -t nat -F POSTROUTING
iptables -t nat -A POSTROUTING -o br0 -j MASQUERADE

netfilter-persistent save
log "Da luu IPTABLES (Chi khoi tao NAT, khong chan SSH)"

# 9. TAILSCALE
echo -e "\n${CYN}--- BUOC 9: TAILSCALE ---${RST}"
if ! command -v tailscale >/dev/null 2>&1; then
    curl -fsSL https://tailscale.com/install.sh | sh
fi
log "Chay lenh sau de login Tailscale (neu chua):"
echo -e "${YEL}sudo tailscale up --advertise-routes=10.0.0.0/8 --accept-routes --hostname=$(hostname)${RST}"

echo -e "\n${GRN}=== HOAN TAT CAI DAT SERVER ===${RST}"
