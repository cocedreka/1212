#!/bin/bash

echo "Script for installing Amnezia-WG and optimizing TCP (+BBR) and UDP performance on a Linux server running Debian or Ubuntu"

# Check for root privileges
if [[ $EUID -ne 0 ]]; then
   echo -e "\e[31mThis script must be run as root\e[0m"
   exit 1
fi

# Install sudo if not already installed
if ! command -v sudo &> /dev/null; then
    apt update
    apt install -y sudo
fi

# Install bc if not already installed
if ! command -v bc &> /dev/null; then
    apt update
    apt install -y bc
fi

# Create directories for logs and backups
sudo mkdir -p /etc/amnezia/amneziawg/logs
sudo mkdir -p /etc/amnezia/amneziawg/backups

log() {
    local log_file="/etc/amnezia/amneziawg/logs/$(date +'%d.%m.%Y').log"
    echo "$(date +'%Y-%m-%d %H:%M:%S') - $1" >> $log_file
}

progress_bar() {
    local duration=$1
    local interval=0.1
    local total_intervals=$(echo "$duration / $interval" | bc)
    local completed_intervals=0
    while ((completed_intervals <= total_intervals)); do
        local percent=$((completed_intervals * 100 / total_intervals))
        echo -ne "\r\e[32mProgress : ["
        for ((i = 0; i < percent / 2; i++)); do
            echo -n "="
        done
        echo -n ">"
        for ((i = percent / 2; i < 50; i++)); do
            echo -n " "
        done
        echo -ne "] ${percent}%\e[0m"
        completed_intervals=$((completed_intervals + 1))
        sleep $interval
    done
    echo -e "\r\e[32mProgress : [==================================================] 100%\e[0m"
}

# Function to backup all configurations
backup_configurations() {
    local backup_file="/etc/amnezia/amneziawg/backups/$(date +'%d.%m.%Y')-backup.tar"
    sudo tar --exclude="${backup_file}" -cvf "${backup_file}" -C /etc/amnezia/amneziawg . > /dev/null 2>&1
    log "Configurations backed up to ${backup_file}."

    # Keep only the latest 4 backups
    local backup_count=$(ls -1 /etc/amnezia/amneziawg/backups/*.tar | wc -l)
    if [ $backup_count -gt 4 ]; then
        local oldest_backup=$(ls -t /etc/amnezia/amneziawg/backups/*.tar | tail -1)
        rm $oldest_backup
        log "Deleted oldest backup: $oldest_backup"
    fi
}

# Update and upgrade the system
log "Updating and upgrading the system..."
progress_bar 60 &
apt update && apt upgrade -y > /dev/null 2>&1
wait

# Function to remove all existing settings in the /etc/security/limits.conf file
remove_existing_settings() {
    local file="$1"
    shift
    for setting in "$@"; do
        sudo sed -i "/^$setting/d" "$file"
    done
}

# Function to safely add settings to the /etc/sysctl.conf file if they do not already exist
add_or_update_setting() {
    local file="$1"
    local setting="$2"
    local key=$(echo "$setting" | cut -d '=' -f 1) # Extract key from setting
    local value=$(echo "$setting" | cut -d '=' -f 2-)

    # Check if the key exists in the file
    if grep -qE "^$key\s*=" "$file"; then
        # Update value if key is found
        sudo sed -i "s/^$key\s*=.*/$setting/" "$file"
        echo "Updated: $key"
    else
        # Add setting if key does not exist
        echo "$setting" | sudo tee -a "$file"
        echo "Added: $setting"
    fi
}

echo "Updating /etc/security/limits.conf..."

# Remove all existing settings
remove_existing_settings /etc/security/limits.conf "* soft nofile" "* hard nofile" "root soft nofile" "root hard nofile"

add_or_update_setting /etc/security/limits.conf "* soft nofile 51200" # Set soft limit for number of open files
add_or_update_setting /etc/security/limits.conf "* hard nofile 51200" # Set hard limit for number of open files
add_or_update_setting /etc/security/limits.conf "root soft nofile 51200" # Soft limit for root
add_or_update_setting /etc/security/limits.conf "root hard nofile 51200" # Hard limit for root

echo "Setting open files limit..."
ulimit -n 51200

echo "Adding TCP and UDP settings to /etc/sysctl.conf..."
settings=(
    "fs.file-max = 51200" # Maximum number of open files for the entire system
    "net.core.rmem_max = 67108864" # Maximum receive buffer size for all sockets
    "net.core.wmem_max = 67108864" # Maximum send buffer size for all sockets
    "net.core.netdev_max_backlog = 10000" # Maximum number of packets in the interface queue before processing
    "net.core.somaxconn = 4096" # Limit of the size of the connection establishment queue
    "net.core.default_qdisc = fq" # Default queue scheduler used for congestion management
    "net.ipv4.tcp_syncookies = 1" # Enable SYN cookies to protect against SYN flood attacks
    "net.ipv4.tcp_tw_reuse = 1" # Allows reuse of TIME-WAIT sockets for new connections
    "net.ipv4.tcp_fin_timeout = 30" # Timeout for closing the connection on the side that sent the FIN
    "net.ipv4.tcp_keepalive_time = 1200" # Time in seconds before starting to send keepalive packets
    "net.ipv4.tcp_keepalive_probes = 5" # Number of keepalive probes before considering the connection broken
    "net.ipv4.tcp_keepalive_intvl = 30" # Interval between keepalive probes
    "net.ipv4.tcp_max_syn_backlog = 8192" # Maximum number of connections in the establishment queue
    "net.ipv4.ip_local_port_range = 10000 65000" # Range of ports used for outgoing connections
    "net.ipv4.tcp_slow_start_after_idle = 0" # Disables slow start after an idle connection state
    "net.ipv4.tcp_max_tw_buckets = 5000" # Maximum number of sockets in TIME-WAIT state
    "net.ipv4.tcp_fastopen = 3" # Enable TCP Fast Open on client and server sides
    "net.ipv4.udp_mem = 25600 51200 102400" # UDP memory parameters: min., pressure, max.
    "net.ipv4.tcp_mem = 25600 51200 102400" # TCP memory parameters: min., pressure, max.
    "net.ipv4.tcp_rmem = 4096 87380 67108864" # TCP receive buffer sizes: min., default, max.
    "net.ipv4.tcp_wmem = 4096 65536 67108864" # TCP send buffer sizes: min., default, max.
    "net.ipv4.tcp_mtu_probing = 1" # Enable MTU probing to avoid packet fragmentation
    "net.ipv4.tcp_congestion_control = bbr" # Enable BBR as congestion control algorithm
    "net.ipv4.tcp_window_scaling=1"
    "net.core.rmem_default=26214400"
    "net.core.wmem_default=26214400"
    "net.ipv4.udp_rmem_min=16384"
    "net.ipv4.udp_wmem_min=16384"
)

for setting in "${settings[@]}"; do
    add_or_update_setting /etc/sysctl.conf "$setting"
done

echo "Applying changes..."
progress_bar 30 &
sudo sysctl -p
wait

# Install necessary packages
log "Installing necessary packages..."
progress_bar 30 &
apt install -y irqbalance ethtool > /dev/null 2>&1
wait

# Enable and start irqbalance
log "Enabling and starting irqbalance..."
systemctl enable irqbalance > /dev/null 2>&1
systemctl start irqbalance > /dev/null 2>&1
wait

# Enable hardware offloading
log "Enabling hardware offloading..."
progress_bar 10 &
ethtool -K $(ip route | grep '^default' | awk '{print $5}') gro on > /dev/null 2>&1
ethtool -K $(ip route | grep '^default' | awk '{print $5}') tso on > /dev/null 2>&1
wait

# Install necessary packages
log "Updating and installing necessary packages..."
progress_bar 60 &
sudo apt update > /dev/null 2>&1
sudo apt install -y iptables software-properties-common python3-launchpadlib gnupg2 linux-headers-$(uname -r) qrencode bc > /dev/null 2>&1
wait
log "Necessary packages installed."

sudo apt-key adv --keyserver keyserver.ubuntu.com --recv-keys 57290828 > /dev/null 2>&1
echo "deb https://ppa.launchpadcontent.net/amnezia/ppa/ubuntu focal main" | sudo tee -a /etc/apt/sources.list > /dev/null
echo "deb-src https://ppa.launchpadcontent.net/amnezia/ppa/ubuntu focal main" | sudo tee -a /etc/apt/sources.list > /dev/null
log "Repository added."
progress_bar 30 &
sudo apt-get update > /dev/null 2>&1
sudo apt-get install -y amneziawg > /dev/null 2>&1
wait
log "Amnezia-WG installed."

# Generate server keys
log "Generating server keys..."
mkdir -p /etc/amnezia/amneziawg/
awg genkey | tee /etc/amnezia/amneziawg/privatekey | awg pubkey | tee /etc/amnezia/amneziawg/publickey
awg genpsk | tee /etc/amnezia/amneziawg/presharedkey
log "Server keys generated."

# Get external IP
EXTERNAL_IP=$(curl -s http://checkip.amazonaws.com)

# Generate random ListenPort
LISTEN_PORT=$(shuf -i 1000-52030 -n 1)

# Generate random subnet
OCTET2=$(shuf -i 16-31 -n 1)
OCTET3=$(shuf -i 0-255 -n 1)

# Create Amnezia-WG configuration file
log "Creating Amnezia-WG configuration..."
sudo bash -c "cat > /etc/amnezia/amneziawg/awg0.conf << EOF
[Interface]
PrivateKey = $(cat /etc/amnezia/amneziawg/privatekey)
Address = 172.${OCTET2}.${OCTET3}.1/24
ListenPort = ${LISTEN_PORT}
PostUp = iptables -t nat -A POSTROUTING -o \$(ip route | awk '/default/ {print \$5; exit}') -j MASQUERADE
PostUp = ip rule add from \$(ip addr show \$(ip route | awk '/default/ { print \$5 }') | grep 'inet' | grep -v 'inet6' | head -n 1 | awk '/inet/ {print \$2}' | awk -F/ '{print \$1}') table main
PostDown = iptables -t nat -D POSTROUTING -o \$(ip route | awk '/default/ {print \$5; exit}') -j MASQUERADE
PostDown = ip rule del from \$(ip addr show \$(ip route | awk '/default/ { print \$5 }') | grep 'inet' | grep -v 'inet6' | head -n 1 | awk '/inet/ {print \$2}' | awk -F/ '{print \$1}') table main
##
Jc = 120
Jmin = 23
Jmax = 911
S1 = 0
S2 = 0
H1 = 1
H2 = 2
H3 = 3
H4 = 4
EOF"
log "Amnezia-WG configuration created."

# Create client management utility
log "Creating awgen utility..."
sudo tee /usr/local/bin/awgen > /dev/null << 'EOM'
#!/bin/bash

log() {
    mkdir -p /etc/amnezia/amneziawg/logs
    echo "$(date +'%Y-%m-%d %H:%M:%S') - $1" >> /etc/amnezia/amneziawg/logs/$(date +'%d.%m.%Y').log
}

format_bytes() {
    local bytes=$1
    local unit="bytes"
    if [[ $bytes -ge 1073741824 ]]; then
        bytes=$(echo "scale=2; $bytes / 1073741824" | bc)
        unit="GB"
    elif [[ $bytes -ge 1048576 ]]; then
        bytes=$(echo "scale=2; $bytes / 1048576" | bc)
        unit="MB"
    elif [[ $bytes -ge 1024 ]]; then
        bytes=$(echo "scale=2; $bytes / 1024" | bc)
        unit="KB"
    fi
    echo "$bytes $unit"
}

add_client() {
    CLIENT_NAME=$1
    CLIENT_DIR="/etc/amnezia/amneziawg/clients/${CLIENT_NAME}"
    CLIENT_PRIVATEKEY="${CLIENT_DIR}/${CLIENT_NAME}.privatekey"
    CLIENT_PUBLICKEY="${CLIENT_DIR}/${CLIENT_NAME}.publickey"
    CLIENT_CONF="${CLIENT_DIR}/${CLIENT_NAME}.conf"
    mkdir -p "${CLIENT_DIR}"
    awg genkey | tee "${CLIENT_PRIVATEKEY}" | awg pubkey | tee "${CLIENT_PUBLICKEY}"
    SERVER_PUBLICKEY=$(cat /etc/amnezia/amneziawg/publickey)
    PRESHARED_KEY=$(cat /etc/amnezia/amneziawg/presharedkey)
    BASE_SUBNET=$(grep -o '172\.[0-9]*\.[0-9]*' /etc/amnezia/amneziawg/awg0.conf | head -1)
    LAST_OCTET=$(grep -o "${BASE_SUBNET}\.[0-9]*" /etc/amnezia/amneziawg/awg0.conf | awk -F. '{print $4}' | sort -n | tail -n 1)
    if [ -z "${LAST_OCTET}" ]; then
        LAST_OCTET=1
    fi
    CLIENT_IP="${BASE_SUBNET}.$((LAST_OCTET + 1))"
    tee -a /etc/amnezia/amneziawg/awg0.conf > /dev/null << EOC
#${CLIENT_NAME}
[Peer]
PublicKey = $(cat ${CLIENT_PUBLICKEY})
PresharedKey = ${PRESHARED_KEY}
AllowedIPs = ${CLIENT_IP}/32
EOC
    EXTERNAL_IP=$(curl -s http://checkip.amazonaws.com)
    LISTEN_PORT=$(grep "ListenPort" /etc/amnezia/amneziawg/awg0.conf | cut -d ' ' -f 3)
    tee "${CLIENT_CONF}" > /dev/null << EOC
[Interface]
PrivateKey = $(cat ${CLIENT_PRIVATEKEY})
Address = ${CLIENT_IP}/24
DNS = 1.1.1.1, 1.0.0.1
##
Jc = 120
Jmin = 23
Jmax = 911
S1 = 0
S2 = 0
H1 = 1
H2 = 2
H3 = 3
H4 = 4

[Peer]
PublicKey = $(cat /etc/amnezia/amneziawg/publickey)
PresharedKey = $(cat /etc/amnezia/amneziawg/presharedkey)
Endpoint = ${EXTERNAL_IP}:${LISTEN_PORT}
AllowedIPs = 0.0.0.0/0
PersistentKeepAlive = 30
EOC
    systemctl restart awg-quick@awg0
    qrencode -t ansiutf8 < "${CLIENT_CONF}" > "${CLIENT_DIR}/qrcode.txt"
    echo -e "\e[32mClient configuration ${CLIENT_NAME}:\e[0m"
    cat "${CLIENT_CONF}"
    echo -e "\e[32mQR code for client ${CLIENT_NAME}:\e[0m"
    cat "${CLIENT_DIR}/qrcode.txt"
    log "Client ${CLIENT_NAME} added."
}

stop_client() {
    CLIENT_NAME=$1
    CLIENT_PUBLICKEY=$(cat /etc/amnezia/amneziawg/clients/${CLIENT_NAME}/${CLIENT_NAME}.publickey)
    if grep -q "${CLIENT_PUBLICKEY}" /etc/amnezia/amneziawg/awg0.conf; then
        sed -i "/#${CLIENT_NAME}/,+4d" /etc/amnezia/amneziawg/awg0.conf
        echo "Client ${CLIENT_NAME} stopped."
        systemctl restart awg-quick@awg0
        log "Client ${CLIENT_NAME} stopped."
    else
        echo "Client ${CLIENT_NAME} is not active."
    fi
}

start_client() {
    CLIENT_NAME=$1
    CLIENT_PUBLICKEY=$(cat /etc/amnezia/amneziawg/clients/${CLIENT_NAME}/${CLIENT_NAME}.publickey)
    CLIENT_CONF="/etc/amnezia/amneziawg/clients/${CLIENT_NAME}/${CLIENT_NAME}.conf"
    CLIENT_IP=$(grep "Address" ${CLIENT_CONF} | awk '{print $3}' | cut -d/ -f1)
    PRESHARED_KEY=$(cat /etc/amnezia/amneziawg/presharedkey)
    if ! grep -q "${CLIENT_PUBLICKEY}" /etc/amnezia/amneziawg/awg0.conf; then
        tee -a /etc/amnezia/amneziawg/awg0.conf > /dev/null << EOC
#${CLIENT_NAME}
[Peer]
PublicKey = ${CLIENT_PUBLICKEY}
PresharedKey = ${PRESHARED_KEY}
AllowedIPs = ${CLIENT_IP}/32
EOC
        echo "Client ${CLIENT_NAME} started."
        systemctl restart awg-quick@awg0
        log "Client ${CLIENT_NAME} started."
    else
        echo "Client ${CLIENT_NAME} is already active."
    fi
}

delete_client() {
    CLIENT_NAME=$1
    CLIENT_PUBLICKEY=$(cat /etc/amnezia/amneziawg/clients/${CLIENT_NAME}/${CLIENT_NAME}.publickey)
    sed -i "/#${CLIENT_NAME}/,+4d" /etc/amnezia/amneziawg/awg0.conf
    rm -rf /etc/amnezia/amneziawg/clients/${CLIENT_NAME}
    echo "Client ${CLIENT_NAME} deleted."
    systemctl restart awg-quick@awg0 || true
    log "Client ${CLIENT_NAME} deleted."
}

show_client() {
    CLIENT_NAME=$1
    CLIENT_CONF="/etc/amnezia/amneziawg/clients/${CLIENT_NAME}/${CLIENT_NAME}.conf"
    if [ -f "${CLIENT_CONF}" ]; then
        echo -e "\e[32mClient configuration ${CLIENT_NAME}:\e[0m"
        cat "${CLIENT_CONF}"
        echo -e "\e[32mQR code for client ${CLIENT_NAME}:\e[0m"
        qrencode -t ansiutf8 < "${CLIENT_CONF}"
    else
        echo "Configuration for client ${CLIENT_NAME} not found."
    fi
}

show_clients() {
    client_count=1
    for client_dir in /etc/amnezia/amneziawg/clients/*; do
        if [ -d "$client_dir" ]; then
            client_name=$(basename "$client_dir")
            endpoint=$(awg show awg0 endpoints | grep "$(cat "$client_dir/$client_name.publickey")" | awk '{print $2}')
            allowed_ips=$(awg show awg0 allowed-ips | grep "$(cat "$client_dir/$client_name.publickey")" | awk '{print $2}')
            last_handshake=$(awg show awg0 latest-handshakes | grep "$(cat "$client_dir/$client_name.publickey")" | awk '{print $2}')
            transfer_rx=$(awg show awg0 transfer | grep "$(cat "$client_dir/$client_name.publickey")" | awk '{print $2}')
            transfer_tx=$(awg show awg0 transfer | grep "$(cat "$client_dir/$client_name.publickey")" | awk '{print $3}')
            formatted_rx=$(format_bytes ${transfer_rx})
            formatted_tx=$(format_bytes ${transfer_tx})
            echo -e "\e[32mClient ${client_count}: ${client_name}\e[0m"
            echo "External IP: ${endpoint:-none}"
            echo "Internal IP: ${allowed_ips:-none}"
            if [ -n "$last_handshake" ] && [ "$last_handshake" != "0" ]; then
                echo "Last handshake: $(date -d @$last_handshake +'%d-%m-%Y %H:%M:%S')"
            else
                echo "Last handshake: not yet"
            fi
            echo "Traffic RX: ${formatted_rx}"
            echo "Traffic TX: ${formatted_tx}"
            echo ""
            client_count=$((client_count + 1))
        fi
    done
}

generate_vpn_url() {
    CLIENT_NAME=$1
    CLIENT_CONF="/etc/amnezia/amneziawg/clients/${CLIENT_NAME}/${CLIENT_NAME}.conf"
    CLIENT_VPN="/etc/amnezia/amneziawg/clients/${CLIENT_NAME}/${CLIENT_NAME}.vpn"

    if [ ! -f "$CLIENT_CONF" ]; then
        echo "Configuration file for client ${CLIENT_NAME} not found."
        return
    fi

    if [ ! -f "/usr/local/bin/awgdecoder.jar" ]; then
        echo "awgdecoder.jar not found. Please install it in /usr/local/bin."
        return
    fi

    java -jar /usr/local/bin/awgdecoder.jar encode -i $CLIENT_CONF -d 1.1.1.1:1.0.0.1 -of conf > $CLIENT_VPN

    if [ ! -f "$CLIENT_VPN" ]; then
        echo "Error creating .vpn file for client ${CLIENT_NAME}."
        return
    fi

    VPN_URL=$(cat $CLIENT_VPN)

    echo -e "\e[32mVPN URL for client ${CLIENT_NAME}:\e[0m"
    echo $VPN_URL
    log "VPN URL generated for client ${CLIENT_NAME}."
}

backup_configurations() {
    local backup_file="/etc/amnezia/amneziawg/backups/$(date +'%d.%m.%Y')-backup.tar"
    mkdir -p /etc/amnezia/amneziawg/backups
    tar --exclude="${backup_file}" -cvf "${backup_file}" -C /etc/amnezia/amneziawg .
    log "Configurations backed up to ${backup_file}."

    # Keep only the latest 4 backups
    local backup_count=$(ls -1 /etc/amnezia/amneziawg/backups/*.tar | wc -l)
    if [ $backup_count -gt 4 ]; then
        local oldest_backup=$(ls -t /etc/amnezia/amneziawg/backups/*.tar | tail -1)
        rm $oldest_backup
        log "Deleted oldest backup: $oldest_backup"
    fi
}

restore_from_backup() {
    local backup_file
    backup_file=$(ls /root/*.tar | grep -E 'backup.*\.tar$' | head -n 1)

    if [[ -f "$backup_file" ]]; then
        log "Restoring from backup: $backup_file"
        progress_bar 20 &
        
        # Remove the current configuration
        sudo rm -rf /etc/amnezia/amneziawg
        
        # Create necessary directories
        mkdir -p /etc/amnezia/amneziawg/clients
        mkdir -p /etc/amnezia/amneziawg/logs
        mkdir -p /etc/amnezia/amneziawg/backups
        
        # Extract backup
        tar -xvf "$backup_file" -C /etc/amnezia/amneziawg --strip-components=1 > /dev/null 2>&1
        wait
        
        log "Backup restored from $backup_file"
        
        # Restart tunnel
        log "Restarting awg0 interface..."
        awg-quick down awg0
        awg-quick up awg0
        wait
        
        log "awg0 interface restarted"
        echo -e "\e[32mRestoration complete. Amnezia-WG has been restored from backup.\e[0m"
    else
        echo -e "\e[31mNo valid backup file found in /root directory.\e[0m"
        log "No valid backup file found in /root directory."
    fi
}

uninstall_server() {
    log "Stopping and removing the awg0 interface..."
    progress_bar 10 &
    awg-quick down awg0
    ip link delete awg0
    wait

    log "Removing Amnezia-WG package..."
    progress_bar 30 &
    sudo apt-get remove --purge -y amneziawg > /dev/null 2>&1
    wait

    log "Removing additional packages..."
    progress_bar 30 &
    sudo apt-get remove --purge -y software-properties-common python3-launchpadlib gnupg2 linux-headers-$(uname -r) qrencode bc openjdk-17-jre-headless > /dev/null 2>&1
    sudo apt-get autoremove -y > /dev/null 2>&1
    wait

    log "Removing configuration and log files..."
    progress_bar 20 &
    sudo rm -rf /etc/amnezia/amneziawg
    wait

    log "Removing awgen and awdecode utilities..."
    progress_bar 10 &
    sudo rm -f /usr/local/bin/awgen /usr/local/bin/awdecode /usr/local/bin/awgdecoder.jar
    wait

    log "Removing systemd service..."
    progress_bar 10 &
    sudo systemctl disable awg-quick@awg0 > /dev/null 2>&1
    sudo rm -f /etc/systemd/system/awg-quick@awg0.service
    sudo systemctl daemon-reload
    wait

    log "Removing cron jobs..."
    progress_bar 10 &
    (crontab -l -u root 2>/dev/null | grep -v 'find /etc/amnezia/amneziawg/logs/' | crontab -u root -)
    (crontab -l -u root 2>/dev/null | grep -v 'ls -t /etc/amnezia/amneziawg/backups/' | crontab -u root -)
    wait

    echo -e "\e[32mUninstallation complete. Amnezia-WG and related components have been removed.\e[0m"
    log "Uninstallation complete."
}

progress_bar() {
    local duration=$1
    local interval=0.1
    local total_intervals=$(echo "$duration / $interval" | bc)
    local completed_intervals=0
    while ((completed_intervals <= total_intervals)); do
        local percent=$((completed_intervals * 100 / total_intervals))
        echo -ne "\r\e[32mProgress : ["
        for ((i = 0; i < percent / 2; i++)); do
            echo -n "="
        done
        echo -n ">"
        for ((i = percent / 2; i < 50; i++)); do
            echo -n " "
        done
        echo -ne "] ${percent}%\e[0m"
        completed_intervals=$((completed_intervals + 1))
        sleep $interval
    done
    echo -e "\r\e[32mProgress : [==================================================] 100%\e[0m"
}

(crontab -l ; echo "0 0 * * 0 find /etc/amnezia/amneziawg/logs/ -type f -mtime +14 -exec rm {} \;") | crontab -
(crontab -l ; echo "0 0 * * 1 ls -t /etc/amnezia/amneziawg/backups/*.tar | tail -n +5 | xargs rm --") | crontab -

if [ "$1" == "add" ]; then
    if [ -z "$2" ]; then
        echo "Usage: $0 add <client_name>"
        exit 1
    fi
    shift
    for client in "$@"; do
        add_client "$client"
    done
    exit 0
fi

if [ "$1" == "stop" ]; then
    if [ -z "$2" ];then
        echo "Usage: $0 stop <client_name>"
        exit 1
    fi
    shift
    for client in "$@"; do
        stop_client "$client"
    done
    exit 0
fi

if [ "$1" == "start" ]; then
    if [ -z "$2" ];then
        echo "Usage: $0 start <client_name>"
        exit 1
    fi
    shift
    for client in "$@"; do
        start_client "$client"
    done
    exit 0
fi

if [ "$1" == "delete" ]; then
    if [ -z "$2" ];then
        echo "Usage: $0 delete <client_name>"
        exit 1
    fi
    shift
    for client in "$@"; do
        delete_client "$client"
    done
    exit 0
fi

if [ "$1" == "show" ]; then
    if [ -z "$2" ];then
        echo "Usage: $0 show <client_name>"
        exit 1
    fi
    shift
    for client in "$@"; do
        show_client "$client"
    done
    exit 0
fi

if [ "$1" == "clients" ]; then
    show_clients
    exit 0
fi

if [ "$1" == "awdecode" ]; then
    if [ -z "$2" ];then
        echo "Usage: $0 awdecode <client_name>"
        exit 1
    fi
    shift
    for client in "$@"; do
        generate_vpn_url "$client"
    done
    exit 0
fi

if [ "$1" == "backup" ]; then
    backup_configurations
    exit 0
fi

if [ "$1" == "restore" ]; then
    restore_from_backup
    exit 0
fi

if [ "$1" == "uninstall" ]; then
    uninstall_server
    exit 0
fi

echo -e "\e[32mAmnezia-WG Management Utility\e[0m"
echo "1. Add client(s)"
echo "2. Stop client(s)"
echo "3. Start client(s)"
echo "4. Delete client(s)"
echo "5. Show client(s)"
echo "6. Show statistics"
echo "7. Generate VPN URL"
echo "8. Backup"
echo "9. Restore from backup"
echo "10. Server uninstall"
echo "11. Exit"
echo -n "Enter your choice (1-11): "
read -r option

case $option in
    1)
        echo -n "Enter client names separated by space: "
        read -r clients
        for client in $clients; do
            add_client "$client"
        done
        ;;
    2)
        echo "Available clients:"
        client_count=1
        for client_dir in /etc/amnezia/amneziawg/clients/*; do
            if [ -d "$client_dir" ]; then
                client_name=$(basename "$client_dir")
                echo "${client_count}. ${client_name}"
                client_count=$((client_count + 1))
            fi
        done
        echo -n "Enter client names separated by space: "
        read -r clients
        for client in $clients; do
            stop_client "$client"
        done
        ;;
    3)
        echo "Available clients:"
        client_count=1
        for client_dir in /etc/amnezia/amneziawg/clients/*; do
            if [ -d "$client_dir" ];then
                client_name=$(basename "$client_dir")
                echo "${client_count}. ${client_name}"
                client_count=$((client_count + 1))
            fi
        done
        echo -n "Enter client names separated by space: "
        read -r clients
        for client in $clients; do
            start_client "$client"
        done
        ;;
    4)
        echo "Available clients:"
        client_count=1
        for client_dir in /etc/amnezia/amneziawg/clients/*; do
            if [ -d "$client_dir" ];then
                client_name=$(basename "$client_dir")
                echo "${client_count}. ${client_name}"
                client_count=$((client_count + 1))
            fi
        done
        echo -n "Enter client names separated by space: "
        read -r clients
        for client in $clients; do
            delete_client "$client"
        done
        ;;
    5)
        echo "Available clients:"
        client_count=1
        for client_dir in /etc/amnezia/amneziawg/clients/*; do
            if [ -d "$client_dir" ];then
                client_name=$(basename "$client_dir")
                echo "${client_count}. ${client_name}"
                client_count=$((client_count + 1))
            fi
        done
        echo -n "Enter client names separated by space: "
        read -r clients
        for client in $clients; do
            show_client "$client"
        done
        ;;
    6)
        show_clients
        ;;
    7)
        echo "Available clients:"
        client_count=1
        for client_dir in /etc/amnezia/amneziawg/clients/*; do
            if [ -d "$client_dir" ];then
                client_name=$(basename "$client_dir")
                echo "${client_count}. ${client_name}"
                client_count=$((client_count + 1))
            fi
        done
        echo -n "Enter client names separated by space: "
        read -r clients
        for client in $clients; do
            generate_vpn_url "$client"
        done
        ;;
    8)
        backup_configurations
        ;;
    9)
        restore_from_backup
        ;;
    10)
        uninstall_server
        ;;
    11)
        echo "Exiting..."
        exit 0
        ;;
    *)
        echo "Invalid choice. Please try again."
        ;;
esac
EOM

# Make the utility executable
sudo chmod +x /usr/local/bin/awgen

# Add /usr/local/bin to PATH if not already there
if [[ ":$PATH:" != *":/usr/local/bin:"* ]]; then
    echo "export PATH=\$PATH:/usr/local/bin" >> ~/.bashrc
    source ~/.bashrc
    echo "awgen added to PATH."
else
    echo "awgen already in PATH."
fi

# Check if awgen is in PATH
if ! command -v awgen &> /dev/null; then
    echo "awgen not found in PATH. Please check the installation."
    exit 1
fi

# Stop and remove the old interface if it exists
progress_bar 10 &
awg-quick down awg0
ip link delete awg0

# Start Amnezia-WG
progress_bar 10 &
awg-quick up awg0

# Create systemd unit for awg-quick
sudo tee /etc/systemd/system/awg-quick@awg0.service > /dev/null << EOM
[Unit]
Description=Amnezia WireGuard Interface
After=network.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/bin/awg-quick up awg0
ExecStop=/usr/bin/awg-quick down awg0

[Install]
WantedBy=multi-user.target
EOM

# Reload systemd and enable awg-quick at startup
sudo systemctl daemon-reload
sudo systemctl enable awg-quick@awg0

# Install JRE version 17
log "Installing JRE version 17..."
progress_bar 60 &
sudo apt update > /dev/null 2>&1
sudo apt install -y openjdk-17-jre-headless > /dev/null 2>&1
wait
log "JRE version 17 installed."

# Download awgdecoder
log "Downloading awgdecoder..."
progress_bar 30 &
wget https://github.com/rakodin/awgdecoder/releases/latest/download/awgdecoder-1.0-SNAPSHOT-run.jar -O /usr/local/bin/awgdecoder.jar > /dev/null 2>&1
wait
log "awgdecoder downloaded."

# Create awdecode utility
sudo tee /usr/local/bin/awdecode > /dev/null << 'EOF'
#!/bin/bash

log() {
    echo "$(date +'%Y-%m-%d %H:%M:%S') - $1" >> /etc/amnezia/amneziawg/logs/$(date +'%d.%m.%Y').log
}

# Check argument
if [ -z "$1" ]; then
    echo "Usage: $0 <client_name>"
    exit 1
fi

CLIENT_NAME=$1
CLIENT_CONF="/etc/amnezia/amneziawg/clients/${CLIENT_NAME}/${CLIENT_NAME}.conf"
CLIENT_VPN="/etc/amnezia/amneziawg/clients/${CLIENT_NAME}/${CLIENT_NAME}.vpn"

# Check if client configuration file exists
if [ ! -f "$CLIENT_CONF" ]; then
    echo "Configuration file for client ${CLIENT_NAME} not found."
    exit 1
fi

# Check if awgdecoder.jar exists
if [ ! -f "/usr/local/bin/awgdecoder.jar" ]; then
    echo "awgdecoder.jar not found. Please install it in /usr/local/bin."
    exit 1
fi

# Generate .vpn file from client configuration
sudo java -jar /usr/local/bin/awgdecoder.jar encode -i $CLIENT_CONF -d 1.1.1.1:1.0.0.1 -of conf > $CLIENT_VPN

# Check if .vpn file generation was successful
if [ ! -f "$CLIENT_VPN" ]; then
    echo "Error creating .vpn file for client ${CLIENT_NAME}."
    exit 1
fi

# Generate vpn:// URL from .vpn file
VPN_URL=$(cat $CLIENT_VPN)

echo -e "\e[32mVPN URL for client ${CLIENT_NAME}:\e[0m"
echo $VPN_URL
log "VPN URL generated for client ${CLIENT_NAME}."
EOF

# Make the utility executable
chmod +x /usr/local/bin/awdecode

echo "awdecode utility installed and ready to use."

# Create cron jobs for root
(crontab -l -u root 2>/dev/null; echo "0 0 * * 0 find /etc/amnezia/amneziawg/logs/ -type f -mtime +14 -exec rm {} \;") | crontab -u root -
(crontab -l -u root 2>/dev/null; echo "0 0 * * 1 ls -t /etc/amnezia/amneziawg/backups/*.tar | tail -n +5 | xargs rm --") | crontab -u root -

# Reboot the server
sleep 5
reboot