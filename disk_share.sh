#!/bin/bash

# ╔════════════════════════════════════════════════════════════╗
# ║           Linux Disk Mount Helper                          ║
# ║           Supports: Ubuntu, Debian, Raspberry Pi, DietPi   ║
# ║           Author: BarışY                                   ║
# ╚════════════════════════════════════════════════════════════╝

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

# ─── Root check ───
if [ "$EUID" -ne 0 ]; then
    echo -e "${RED}This script requires root privileges. Please run with 'sudo'.${NC}"
    exit 1
fi

# ─── Detect package manager ───
if command -v apt-get &>/dev/null; then
    PKG_INSTALL="apt-get install -y"
    PKG_UPDATE="apt-get update -qq"
elif command -v apt &>/dev/null; then
    PKG_INSTALL="apt install -y"
    PKG_UPDATE="apt update -qq"
else
    echo -e "${RED}Unsupported package manager. Only apt-based distros are supported.${NC}"
    exit 1
fi

# ─── Get current sudo user ───
CURRENT_USER="${SUDO_USER:-$(whoami)}"

echo ""
echo -e "${CYAN}${BOLD}╔══════════════════════════════════════════════════════╗${NC}"
echo -e "${CYAN}${BOLD}║           Linux Disk Mount Helper                    ║${NC}"
echo -e "${CYAN}${BOLD}║   Ubuntu · Debian · Raspberry Pi · DietPi            ║${NC}"
echo -e "${CYAN}${BOLD}║           Author: BarışY                             ║${NC}"
echo -e "${CYAN}${BOLD}╚══════════════════════════════════════════════════════╝${NC}"
echo ""

# ─── Scan unmounted partitions and raw disks ───
echo -e "${BOLD}Scanning disks...${NC}"
echo ""

# Get list of all physical disks and partitions
mapfile -t ALL_DEVS < <(lsblk -rno NAME,TYPE,SIZE,MOUNTPOINT,FSTYPE | awk '$1 !~ /loop/ {print $0}')

declare -A PART_INFO
i=1
echo -e "${BOLD}Available Disks & Partitions:${NC}"
echo ""
printf "  %-5s %-12s %-10s %-15s %-20s\n" "No" "Device" "Size" "Type/FS" "Status"
echo "  ─────────────────────────────────────────────────────────────────"

# Process devices
# We want to show:
# 1. Unmounted partitions
# 2. Whole disks that have no partitions (RAW DISKS)

# First, find all disks (TYPE=disk)
for LINE in "${ALL_DEVS[@]}"; do
    read -r NAME TYPE SIZE MOUNT FSTYPE <<< "$LINE"
    
    if [ "$TYPE" == "disk" ]; then
        # Check if this disk has partitions
        HAS_PARTS=$(lsblk -rn "/dev/$NAME" | grep -c "part")
        
        if [ "$HAS_PARTS" -eq 0 ]; then
             # This is a RAW DISK (no partitions)
             # Check if it has a filesystem directly on the disk (rare but possible)
             if [ -n "$MOUNT" ]; then
                 STATUS="Mounted ($MOUNT)"
             else
                 STATUS="RAW DISK (Unallocated)"
             fi
             
             [ -z "$FSTYPE" ] && FSTYPE="(none)"
             
             printf "  %-5s %-12s %-10s %-15s %-20s\n" "[$i]" "$NAME" "$SIZE" "$FSTYPE" "$STATUS"
             PART_INFO[$i]="$NAME|$SIZE|$FSTYPE|DISK"
             ((i++))
        fi
    elif [ "$TYPE" == "part" ]; then
        # This is a PARTITION
        if [ -z "$MOUNT" ]; then
             # Unmounted partition
             STATUS="Unmounted"
             # Check usage if possible
             TMPDIR=$(mktemp -d)
             if [ -n "$FSTYPE" ]; then
                if mount -o ro "/dev/$NAME" "$TMPDIR" 2>/dev/null; then
                    STATUS=$(df -h "$TMPDIR" 2>/dev/null | awk 'NR==2{print $3"/"$2}')
                    umount "$TMPDIR" 2>/dev/null
                fi
             fi
             rmdir "$TMPDIR" 2>/dev/null
             
             [ -z "$FSTYPE" ] && FSTYPE="(none)"
             
             printf "  %-5s %-12s %-10s %-15s %-20s\n" "[$i]" "$NAME" "$SIZE" "$FSTYPE" "$STATUS"
             PART_INFO[$i]="$NAME|$SIZE|$FSTYPE|PART"
             ((i++))
        fi
    fi
done

if [ ${#PART_INFO[@]} -eq 0 ]; then
    echo -e "${YELLOW}No available unmounted disks or partitions found.${NC}"
    exit 0
fi

echo ""
echo -n -e "${BOLD}Select a device to mount (enter number): ${NC}"
read -r CHOICE

if ! [[ "$CHOICE" =~ ^[0-9]+$ ]] || [ -z "${PART_INFO[$CHOICE]}" ]; then
    echo -e "${RED}Invalid selection.${NC}"
    exit 1
fi

IFS='|' read -r SEL_NAME SEL_SIZE SEL_FSTYPE SEL_TYPE <<< "${PART_INFO[$CHOICE]}"
SEL_DEV="/dev/$SEL_NAME"

echo ""
echo -e "${GREEN}Selected: ${BOLD}$SEL_DEV${NC} (${SEL_SIZE}, ${SEL_TYPE})"

# ─── Handle RAW DISK (Partitioning) ───
if [ "$SEL_TYPE" == "DISK" ]; then
    echo ""
    echo -e "${YELLOW}${BOLD}⚠ You selected a RAW DISK ($SEL_DEV) with no partitions.${NC}"
    echo -e "To use this disk, we must create a partition table and a new partition."
    echo -e "${RED}ALL DATA on $SEL_DEV will be lost!${NC}"
    echo ""
    echo -n -e "${BOLD}Initialize and partition this disk? (y/N): ${NC}"
    read -r DO_PART
    
    if [[ ! "$DO_PART" =~ ^[Yy]$ ]]; then
        echo -e "${YELLOW}Operation cancelled.${NC}"
        exit 0
    fi
    
    # Check for parted
    if ! command -v parted &>/dev/null; then
        echo -e "${YELLOW}Installing parted...${NC}"
        $PKG_UPDATE && $PKG_INSTALL parted
    fi
    
    echo -e "${BOLD}Creating GPT partition table on $SEL_DEV...${NC}"
    parted -s "$SEL_DEV" mklabel gpt
    
    echo -e "${BOLD}Creating primary partition (100%)...${NC}"
    parted -s "$SEL_DEV" mkpart primary 0% 100%
    
    # Wait for kernel to update partition table
    partprobe "$SEL_DEV" 2>/dev/null
    sleep 2
    
    # The new partition should be SEL_DEV + "1" (e.g. /dev/sdb1), but for NVMe it might be p1
    if [[ "$SEL_DEV" =~ "nvme" ]] || [[ "$SEL_DEV" =~ "mmcblk" ]]; then
        SEL_DEV="${SEL_DEV}p1"
    else
        SEL_DEV="${SEL_DEV}1"
    fi
    
    SEL_FSTYPE="(none)"
    echo -e "${GREEN}✔ Partition created: $SEL_DEV${NC}"
fi

echo ""

# ─── Format recommendation ───
echo -e "${BOLD}━━━ Format Recommendation ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"

if [ "$SEL_FSTYPE" != "(none)" ] && [ -n "$SEL_FSTYPE" ]; then
    echo -e "  Current filesystem : ${CYAN}${SEL_FSTYPE}${NC}"
    echo -e "  ${GREEN}✔ Already formatted. Reformatting is optional.${NC}"
else
    echo -e "  ${YELLOW}⚠ No filesystem detected. Formatting required.${NC}"
fi

echo ""
echo -e "  Format options by use case:"
echo -e "  ${YELLOW}ext4${NC}    → Best Performance & Reliability (Linux Native)  ${BOLD}(Recommended for Network Share)${NC}"
echo -e "           ${CYAN}• Best for:${NC} Permanent installation, Raspberry Pi, Home Server"
echo -e "           ${CYAN}• Note:${NC} Cannot be read directly if plugged into a Windows PC (via USB)."
echo ""
echo -e "  ${YELLOW}ntfs${NC}    → Windows Compatible (Portable)                  ${BOLD}(Recommended for USB Drives)${NC}"
echo -e "           ${CYAN}• Best for:${NC} External USB drives you move between Linux and Windows PCs."
echo -e "           ${CYAN}• Note:${NC} Slightly slower over network than ext4."
echo ""
echo -e "  ${YELLOW}exfat${NC}   → Simple Cross-platform (No Permissions)"
echo -e "  ${YELLOW}xfs${NC}     → High Performance for Large Files"
echo -e "  ${YELLOW}btrfs${NC}   → Advanced (Snapshots, RAID)"
echo ""
echo -n -e "${BOLD}Reformat this disk? (y/N): ${NC}"
read -r DO_FORMAT

if [[ "$DO_FORMAT" =~ ^[Yy]$ ]]; then
    echo ""
    echo -n -e "${BOLD}  Format type (ext4 / ntfs / exfat / xfs / btrfs) [default: ext4]: ${NC}"
    read -r FORMAT_TYPE
    [ -z "$FORMAT_TYPE" ] && FORMAT_TYPE="ext4"

    echo ""
    echo -e "${RED}${BOLD}⚠ WARNING: ALL DATA on $SEL_DEV will be permanently erased!${NC}"
    echo -n -e "${BOLD}Type 'yes' to confirm: ${NC}"
    read -r CONFIRM

    if [ "$CONFIRM" != "yes" ]; then
        echo -e "${YELLOW}Formatting cancelled.${NC}"
        exit 0
    fi

    echo ""
    echo -e "${BOLD}Formatting $SEL_DEV as $FORMAT_TYPE...${NC}"

    case "$FORMAT_TYPE" in
        ext4)  mkfs.ext4 -F "$SEL_DEV" ;;
        ntfs)
            if ! command -v mkfs.ntfs &>/dev/null; then
                echo -e "${YELLOW}Installing ntfs-3g...${NC}"
                $PKG_UPDATE && $PKG_INSTALL ntfs-3g
            fi
            mkfs.ntfs -f "$SEL_DEV" ;;
        exfat)
            if ! command -v mkfs.exfat &>/dev/null; then
                echo -e "${YELLOW}Installing exfatprogs...${NC}"
                $PKG_UPDATE && $PKG_INSTALL exfatprogs
            fi
            mkfs.exfat "$SEL_DEV" ;;
        xfs)
            if ! command -v mkfs.xfs &>/dev/null; then
                echo -e "${YELLOW}Installing xfsprogs...${NC}"
                $PKG_UPDATE && $PKG_INSTALL xfsprogs
            fi
            mkfs.xfs -f "$SEL_DEV" ;;
        btrfs)
            if ! command -v mkfs.btrfs &>/dev/null; then
                echo -e "${YELLOW}Installing btrfs-progs...${NC}"
                $PKG_UPDATE && $PKG_INSTALL btrfs-progs
            fi
            mkfs.btrfs -f "$SEL_DEV" ;;
        *)
            echo -e "${RED}Invalid format type.${NC}"
            exit 1 ;;
    esac

    SEL_FSTYPE="$FORMAT_TYPE"
    echo -e "${GREEN}✔ Formatting complete.${NC}"
fi

# ─── Mount point ───
echo ""
echo -e "${BOLD}━━━ Mount Settings ━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
echo -n -e "${BOLD}Mount point name (e.g. backup, data, storage): ${NC}"
read -r MOUNT_NAME

[ -z "$MOUNT_NAME" ] && { echo -e "${RED}Name cannot be empty.${NC}"; exit 1; }

MOUNT_POINT="/mnt/$MOUNT_NAME"

if [ -d "$MOUNT_POINT" ]; then
    echo -e "${YELLOW}⚠ $MOUNT_POINT already exists, will be used.${NC}"
else
    mkdir -p "$MOUNT_POINT"
    echo -e "${GREEN}✔ Created $MOUNT_POINT${NC}"
fi

mount "$SEL_DEV" "$MOUNT_POINT"
echo -e "${GREEN}✔ Mounted $SEL_DEV → $MOUNT_POINT${NC}"

# ─── Auto mount (fstab) ───
echo ""
echo -n -e "${BOLD}Enable auto-mount on boot? (Y/n): ${NC}"
read -r DO_FSTAB

FSTAB_ADDED=false
if [[ ! "$DO_FSTAB" =~ ^[Nn]$ ]]; then
    # Backup fstab before modification
    if [ ! -f /etc/fstab.bak ]; then
        cp /etc/fstab /etc/fstab.bak
        echo -e "${GREEN}✔ Backup created: /etc/fstab.bak${NC}"
    fi

    UUID=$(blkid -s UUID -o value "$SEL_DEV")

    if [ -z "$UUID" ]; then
        echo -e "${RED}Could not retrieve UUID. fstab not updated.${NC}"
    elif grep -q "$UUID" /etc/fstab; then
        echo -e "${YELLOW}⚠ This disk is already in fstab.${NC}"
        FSTAB_ADDED=true
    else
        PASS=2
        [ "$SEL_FSTYPE" = "exfat" ] || [ "$SEL_FSTYPE" = "ntfs" ] && PASS=0
        
        # Use defaults,nofail for robustness
        echo "UUID=$UUID $MOUNT_POINT $SEL_FSTYPE defaults,nofail 0 $PASS" >> /etc/fstab
        echo -e "${GREEN}✔ Added to /etc/fstab${NC}"

        # Test fstab
        if mount -a 2>/dev/null; then
             echo -e "${GREEN}✔ fstab test passed.${NC}"
             FSTAB_ADDED=true
        else
             echo -e "${RED}⚠ fstab test failed! Check 'dmesg' or '/etc/fstab'.${NC}"
        fi
    fi
fi

# ─── Samba ───
echo ""
echo -n -e "${BOLD}Share this disk via Samba (Windows Share)? (Y/n): ${NC}"
read -r DO_SAMBA

SAMBA_ADDED=false
SAMBA_PATH=""

if [[ ! "$DO_SAMBA" =~ ^[Nn]$ ]]; then
    if ! command -v smbd &>/dev/null; then
        echo -e "${YELLOW}Samba not found. Installing...${NC}"
        $PKG_UPDATE && $PKG_INSTALL samba
    fi

    SAMBA_CONF="/etc/samba/smb.conf"

    # Backup Samba config before modification
    if [ -f "$SAMBA_CONF" ] && [ ! -f "$SAMBA_CONF.bak" ]; then
        cp "$SAMBA_CONF" "$SAMBA_CONF.bak"
        echo -e "${GREEN}✔ Backup created: $SAMBA_CONF.bak${NC}"
    fi

    # ─── WSDD (Windows Service Discovery) ───
    # Makes the Linux machine appear in Windows Network Explorer
    if ! command -v wsdd &>/dev/null; then
         echo -e "${YELLOW}Installing wsdd (for Windows Network Discovery)...${NC}"
         $PKG_INSTALL wsdd 2>/dev/null || echo -e "${RED}wsdd package not found (skipping discovery agent).${NC}"
    fi

    # ─── Firewall (UFW) ───
    if command -v ufw &>/dev/null && ufw status | grep -q "Status: active"; then
        echo -e "${YELLOW}Firewall (UFW) is active. Allowing Samba...${NC}"
        ufw allow samba >/dev/null
        echo -e "${GREEN}✔ Allowed Samba ports in UFW.${NC}"
    fi

    # ─── Ensure global config exists with recommended settings ───
    if ! grep -q "\[global\]" "$SAMBA_CONF" 2>/dev/null; then
        echo -e "${YELLOW}No Samba config found. Creating default config...${NC}"
        cat > "$SAMBA_CONF" << 'EOF'
[global]
    workgroup = WORKGROUP
    server string = Samba Server
    security = user
    log file = /var/log/samba/log.%m
    max log size = 1000
    client min protocol = SMB2
    server min protocol = SMB2
    ntlm auth = ntlmv2-only
    # Optimization for performance
    socket options = TCP_NODELAY IPTOS_LOWDELAY
EOF
        echo -e "${GREEN}✔ Default Samba global config written.${NC}"
    else
        # Ensure recommended global keys are present
        declare -A REQUIRED_GLOBALS=(
            ["client min protocol"]="SMB2"
            ["server min protocol"]="SMB2"
            ["ntlm auth"]="ntlmv2-only"
            ["security"]="user"
        )
        GLOBAL_UPDATED=false
        for KEY in "${!REQUIRED_GLOBALS[@]}"; do
            if ! grep -qE "^\s*${KEY}\s*=" "$SAMBA_CONF"; then
                sed -i "/\[global\]/a\\    $KEY = ${REQUIRED_GLOBALS[$KEY]}" "$SAMBA_CONF"
                GLOBAL_UPDATED=true
            fi
        done
        [ "$GLOBAL_UPDATED" = true ] && echo -e "${GREEN}✔ Missing global Samba settings added.${NC}"
    fi

    echo ""
    echo -e "  ${CYAN}Detected current user: ${BOLD}$CURRENT_USER${NC}"
    echo -e "  ${CYAN}This user will be used for Samba authentication.${NC}"
    echo -n -e "${BOLD}Samba username [default: $CURRENT_USER]: ${NC}"
    read -r SAMBA_USER
    [ -z "$SAMBA_USER" ] && SAMBA_USER="$CURRENT_USER"

    # Check if user exists on system
    if ! id "$SAMBA_USER" &>/dev/null; then
        echo -e "${YELLOW}⚠ User '$SAMBA_USER' does not exist on this system.${NC}"
        echo -n -e "${BOLD}Create system user '$SAMBA_USER'? (Y/n): ${NC}"
        read -r CREATE_USER
        if [[ ! "$CREATE_USER" =~ ^[Nn]$ ]]; then
            useradd -m "$SAMBA_USER"
            echo -e "${GREEN}✔ System user '$SAMBA_USER' created.${NC}"
        else
            echo -e "${YELLOW}Skipping Samba setup.${NC}"
            DO_SAMBA="n"
        fi
    fi

    if [[ ! "$DO_SAMBA" =~ ^[Nn]$ ]]; then
        echo ""
        echo -e "${BOLD}Set Samba password for '$SAMBA_USER':${NC}"
        smbpasswd -a "$SAMBA_USER"

        if grep -q "\[$MOUNT_NAME\]" "$SAMBA_CONF"; then
            echo -e "${YELLOW}⚠ [$MOUNT_NAME] share already exists in Samba config.${NC}"
        else
            # Improved share definition
            cat >> "$SAMBA_CONF" << EOF

[$MOUNT_NAME]
    path = $MOUNT_POINT
    valid users = $SAMBA_USER
    read only = no
    browseable = yes
    create mask = 0664
    directory mask = 0775
    # Force user to be the owner (avoids permission issues)
    force user = $SAMBA_USER
EOF
            echo -e "${GREEN}✔ Samba share [$MOUNT_NAME] added.${NC}"
        fi

        # Fix ownership
        chown -R "$SAMBA_USER":"$SAMBA_USER" "$MOUNT_POINT" 2>/dev/null
        chmod -R 775 "$MOUNT_POINT" 2>/dev/null

        systemctl enable smbd &>/dev/null
        systemctl restart smbd
        echo -e "${GREEN}✔ Samba restarted.${NC}"

        SERVER_IP=$(hostname -I | awk '{print $1}')
        SAMBA_PATH="\\\\$SERVER_IP\\$MOUNT_NAME"
        SAMBA_ADDED=true
    fi
fi

# ─── Summary ───
echo ""
echo -e "${CYAN}${BOLD}╔══════════════════════════════════════════════════════╗${NC}"
echo -e "${CYAN}${BOLD}║                      SUMMARY                         ║${NC}"
echo -e "${CYAN}${BOLD}╚══════════════════════════════════════════════════════╝${NC}"
echo ""
echo -e "  Device      : ${BOLD}$SEL_DEV${NC}"
echo -e "  Filesystem  : ${BOLD}$SEL_FSTYPE${NC}"
echo -e "  Mount point : ${BOLD}$MOUNT_POINT${NC}"

if [ "$FSTAB_ADDED" = true ]; then
    echo -e "  Auto-mount  : ${GREEN}✔ Enabled${NC}"
else
    echo -e "  Auto-mount  : ${YELLOW}✘ Disabled${NC}"
fi

if [ "$SAMBA_ADDED" = true ]; then
    echo -e "  Samba share : ${GREEN}✔ $SAMBA_PATH${NC}"
    echo -e "  Windows Tip : ${CYAN}Press Win+R and type the path above to connect.${NC}"
else
    echo -e "  Samba share : ${YELLOW}✘ Not configured${NC}"
fi

echo ""
echo -e "${GREEN}${BOLD}Done!${NC}"
echo ""
