#!/bin/bash

# ==============================================================================
# Smart macOS VM Creator for Proxmox VE (v21)
# - Modular Execution (--setup-host, --create-vm)
# - Detailed GVT-g Post-Install Instructions
# - Validated CPU Topologies & Models
# - Robust Error Handling & Wait Timers
# ==============================================================================

# Colors
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
CYAN='\033[0;36m'
NC='\033[0m'

# Execution Mode Defaults
DO_HOST_SETUP=1
DO_VM_CREATE=1

# Parse Arguments
if [[ "$1" == "--setup-host" ]]; then
    DO_VM_CREATE=0
    echo -e "${CYAN}Mode: Host Setup Only${NC}"
elif [[ "$1" == "--create-vm" ]]; then
    DO_HOST_SETUP=0
    echo -e "${CYAN}Mode: VM Creation Only${NC}"
fi

clear
echo -e "${GREEN}=== Smart macOS VM Generator v21 ===${NC}"

# ------------------------------------------------------------------------------
# 1. Host Hardware Detection
# ------------------------------------------------------------------------------
echo -e "\n${YELLOW}--- Scanning Host Hardware ---${NC}"

if ! command -v lscpu &> /dev/null; then
    echo -e "${RED}Error: 'lscpu' command not found.${NC}"
    exit 1
fi

CPU_VENDOR=$(lscpu | grep "Vendor ID:" | awk '{print $3}')
HOST_ARCH="Unknown"
REBOOT_REQUIRED=0
GVTG_ENABLED=0

if [ "$CPU_VENDOR" == "AuthenticAMD" ]; then
    HOST_ARCH="AMD"
    echo -e "Detected CPU: ${RED}AMD${NC}"
elif [ "$CPU_VENDOR" == "GenuineIntel" ]; then
    HOST_ARCH="Intel"
    echo -e "Detected CPU: ${GREEN}Intel${NC}"
else
    echo -e "Detected CPU: Unknown ($CPU_VENDOR)"
fi

if lscpu | grep -i "avx512" > /dev/null; then
    AVX_LEVEL="AVX512"
elif lscpu | grep -i "avx2" > /dev/null; then
    AVX_LEVEL="AVX2"
else
    AVX_LEVEL="Legacy"
fi
echo "Instruction Set: $AVX_LEVEL"

# CPU Generation Detection for Intel
UNSUPPORTED_IGPU=0
GVTG_SUPPORTED=0
SUGGESTED_PLAT=""
SUGGESTED_DEV=""
CPU_MODEL=$(lscpu | grep "Model name:" | cut -d: -f2 | xargs)

if [ "$HOST_ARCH" == "Intel" ]; then
    if [[ "$CPU_MODEL" =~ i[0-9]-([0-9]+) ]]; then
        MODEL_NUM="${BASH_REMATCH[1]}"
        if [ ${#MODEL_NUM} -eq 4 ]; then GEN=${MODEL_NUM:0:1}; else GEN=${MODEL_NUM:0:2}; fi
        case $GEN in
            6) SUGGESTED_PLAT="0x19160000"; SUGGESTED_DEV="0x19160000"; GVTG_SUPPORTED=1 ;; # Skylake
            7) SUGGESTED_PLAT="0x59120000"; SUGGESTED_DEV="0x59120000"; GVTG_SUPPORTED=1 ;; # Kaby Lake
            8|9) SUGGESTED_PLAT="0x3E9B0007"; SUGGESTED_DEV="0x3E9B0000"; GVTG_SUPPORTED=1 ;; # Coffee Lake
            10) SUGGESTED_PLAT="0x9BC50003"; SUGGESTED_DEV="0x9BC50000"; GVTG_SUPPORTED=1 ;; # Comet Lake
            11|12|13|14) UNSUPPORTED_IGPU=1; GVTG_SUPPORTED=0 ;; # Rocket/Alder/Raptor Lake
        esac
    fi
fi

# ------------------------------------------------------------------------------
# 2. Host Setup Logic (IOMMU / GVT-g)
# ------------------------------------------------------------------------------
if [ $DO_HOST_SETUP -eq 1 ] && [ "$HOST_ARCH" == "Intel" ]; then
    if [ $GVTG_SUPPORTED -eq 0 ]; then
        echo -e "\n${YELLOW}--- IOMMU Check (dGPU Passthrough) ---${NC}"
        echo -e "${RED}Note: Detected ${GEN}th Gen Intel CPU. GVT-g (Shared Graphics) is NOT supported.${NC}"
        echo -e "${YELLOW}Any GPU passthrough will be DIRECT (Exclusive).${NC}"
        echo -e "${YELLOW}WARNING: Passing through the primary GPU will disable the Host Display output.${NC}"
    else
        echo -e "\n${YELLOW}--- Intel GPU Passthrough (GVT-g) Check ---${NC}"
    fi
    
    CMDLINE_ENABLED=0
    if grep -q "intel_iommu=on" /proc/cmdline; then CMDLINE_ENABLED=1; fi

    IOMMU_ACTIVE=0
    if [ -d "/sys/kernel/iommu_groups" ] && [ "$(ls -A /sys/kernel/iommu_groups)" ]; then IOMMU_ACTIVE=1; fi

    if [ $IOMMU_ACTIVE -eq 1 ]; then
        echo -e "IOMMU status: ${GREEN}ACTIVE & WORKING${NC}"
        if [ $GVTG_SUPPORTED -eq 1 ]; then GVTG_ENABLED=1; fi
    else
        if [ $CMDLINE_ENABLED -eq 1 ]; then
             echo -e "IOMMU status: ${RED}ENABLED IN CONFIG BUT NOT ACTIVE${NC}"
             echo "Warning: 'intel_iommu=on' is set, but IOMMU groups are empty."
             echo "Please check your BIOS settings and ensure VT-d is ENABLED."
        else
            echo -e "IOMMU status: ${RED}DISABLED${NC}"
            echo "To share your Intel GPU (GVT-g/Passthrough), IOMMU must be enabled."
            
            while true; do
                read -p "Do you want to apply Host fixes now? [y/n]: " IGPU_CHECK
                if [[ "$IGPU_CHECK" =~ ^[Yy]$ ]]; then
                    echo -e "${GREEN}Applying IOMMU & GVT-g fixes...${NC}"
                    
                    cp /etc/default/grub /etc/default/grub.bak
                    cp /etc/modules /etc/modules.bak
                    
                    sed -i 's/GRUB_CMDLINE_LINUX_DEFAULT="/GRUB_CMDLINE_LINUX_DEFAULT="intel_iommu=on iommu=pt /' /etc/default/grub
                    update-grub

                    MODULES="vfio vfio_iommu_type1 vfio_pci vfio_virqfd"
                    if [ $GVTG_SUPPORTED -eq 1 ]; then MODULES="$MODULES kvmgt"; fi

                    for mod in $MODULES; do
                        if ! grep -q "^$mod" /etc/modules; then echo "$mod" >> /etc/modules; fi
                    done
                    
                    echo -e "${GREEN}Configuration updated.${NC}"
                    REBOOT_REQUIRED=1
                    if [ $GVTG_SUPPORTED -eq 1 ]; then GVTG_ENABLED=1; fi
                    break
                elif [[ "$IGPU_CHECK" =~ ^[Nn]$ ]]; then
                    echo "Skipping Host modifications."
                    break
                fi
            done
        fi
    fi
    
    # Exit if only setting up host
    if [ $DO_VM_CREATE -eq 0 ]; then
        if [ $REBOOT_REQUIRED -eq 1 ]; then
            echo -e "\n${RED}Reboot required for changes to take effect.${NC}"
            read -p "Reboot now? [y/n]: " RNOW
            if [[ "$RNOW" =~ ^[Yy]$ ]]; then reboot; fi
        fi
        echo "Host setup complete."
        exit 0
    fi
fi

# ------------------------------------------------------------------------------
# 3. ISO Selection
# ------------------------------------------------------------------------------
print_iso_help() {
    echo -e "${CYAN}------------------------------------------------------${NC}" >&2
    echo -e "NEED ISO FILES?" >&2
    echo -e "1. ${GREEN}OpenCore ISO:${NC} https://github.com/LongQT-sea/OpenCore-ISO/releases" >&2
    echo -e "2. ${GREEN}macOS Installer:${NC} https://github.com/LongQT-sea/macos-iso-builder" >&2
    echo -e "   (Or use the 'Create_macOS_ISO.command' inside the VM later)" >&2
}

select_iso() {
    PROMPT_MSG="$1"
    EXCLUDE_PATH="$2"
    FILTER_TERM="$3"

    echo -e "\n${CYAN}------------------------------------------------------${NC}" >&2
    echo -e "${YELLOW}$PROMPT_MSG${NC}" >&2
    echo -e "${CYAN}------------------------------------------------------${NC}" >&2

    mapfile -t ALL_FILES < <(find /var/lib/vz/template/iso /mnt/pve/*/template/iso -maxdepth 2 -type f -name "*.iso" 2>/dev/null | sort | uniq)

    CANDIDATES=()
    if [ -n "$FILTER_TERM" ]; then
        mapfile -t FILTERED < <(printf "%s\n" "${ALL_FILES[@]}" | grep -i "$FILTER_TERM" | sort -V)
        if [ ${#FILTERED[@]} -gt 0 ]; then CANDIDATES=("${FILTERED[@]}"); fi
    fi

    if [ ${#CANDIDATES[@]} -eq 0 ]; then
        if [ -n "$FILTER_TERM" ]; then echo -e "No '$FILTER_TERM' images found. Showing all ISOs..." >&2; fi
        CANDIDATES=("${ALL_FILES[@]}")
    fi

    FINAL_LIST=()
    for f in "${CANDIDATES[@]}"; do
        if [ "$f" != "$EXCLUDE_PATH" ]; then FINAL_LIST+=("$f"); fi
    done

    if [ ${#FINAL_LIST[@]} -eq 0 ]; then
        print_iso_help
        echo -e "\n${RED}No relevant ISOs found!${NC}" >&2
        read -p "Enter full path manually: " MANUAL_PATH
        echo "$MANUAL_PATH"
        return
    fi

    LAST_INDEX=${#FINAL_LIST[@]}
    for i in "${!FINAL_LIST[@]}"; do
        printf "[%d] %s\n" $((i+1)) "$(basename "${FINAL_LIST[$i]}")" >&2
    done

    DEFAULT_SEL=$LAST_INDEX
    while true; do
        read -p "Select ISO (1-$LAST_INDEX) or 's' to skip [Default: $DEFAULT_SEL]: " SELECTION
        if [ -z "$SELECTION" ]; then SELECTION=$DEFAULT_SEL; fi
        if [[ "$SELECTION" =~ ^[sS]$ ]]; then echo ""; return; fi
        if [[ "$SELECTION" =~ ^[0-9]+$ ]] && [ "$SELECTION" -ge 1 ] && [ "$SELECTION" -le "$LAST_INDEX" ]; then
            echo "${FINAL_LIST[$((SELECTION-1))]}"
            return
        fi
        echo "Invalid selection." >&2
    done
}

print_iso_help
OPENCORE_ISO=$(select_iso "STEP 1: Select OpenCore ISO" "" "OpenCore")
if [ -z "$OPENCORE_ISO" ]; then echo -e "${RED}Error: OpenCore ISO required.${NC}"; exit 1; fi
INSTALLER_ISO=$(select_iso "STEP 2: Select macOS Installer ISO" "$OPENCORE_ISO" "")
if [ -z "$INSTALLER_ISO" ]; then
    echo -e "${YELLOW}Warning: No Installer ISO selected. You will need to mount it manually later.${NC}"
else
    echo -e "${GREEN}Installer ISO selected: $(basename "$INSTALLER_ISO")${NC}"
fi

# ------------------------------------------------------------------------------
# 4. VM Configuration
# ------------------------------------------------------------------------------
echo -e "\n${YELLOW}--- VM Configuration ---${NC}"

# A. VMID
NEXT_ID=100
while qm status "$NEXT_ID" &>/dev/null; do ((NEXT_ID++)); done
read -p "Enter a desired VM ID, or press ENTER to use [$NEXT_ID]: " VMID_INPUT
VMID=${VMID_INPUT:-$NEXT_ID}

# B. Smart Name
BASE_NAME="MacVM"
DEFAULT_NAME="$BASE_NAME"
COUNTER=1
while qm list | grep -q " $DEFAULT_NAME "; do
    DEFAULT_NAME="${BASE_NAME}-${COUNTER}"
    ((COUNTER++))
done
read -p "Enter a VM Name, or press ENTER to use [$DEFAULT_NAME]: " NAME_INPUT
VMNAME=${NAME_INPUT:-$DEFAULT_NAME}

# C. Storage
mapfile -t STORAGE_LIST < <(pvesm status -content images | awk 'NR>1 {print $1}')
STORAGE_COUNT=${#STORAGE_LIST[@]}

if [ "$STORAGE_COUNT" -eq 1 ]; then
    STORAGE_ID="${STORAGE_LIST[0]}"
    echo "Using only available storage: $STORAGE_ID"
elif [ "$STORAGE_COUNT" -eq 0 ]; then
    echo -e "${RED}No storage found!${NC}"; exit 1
else
    echo -e "\nAvailable Storage:"
    for i in "${!STORAGE_LIST[@]}"; do
        FREE_SPACE=$(pvesm status -content images | grep "^${STORAGE_LIST[$i]}" | awk '{print $6/1024/1024/1024 " GB"}')
        printf "%d) %s (Free: %s)\n" $((i+1)) "${STORAGE_LIST[$i]}" "$FREE_SPACE"
    done
    while true; do
        read -p "Select Storage [1-$STORAGE_COUNT]: " STOR_SEL
        if [[ "$STOR_SEL" =~ ^[0-9]+$ ]] && [ "$STOR_SEL" -ge 1 ] && [ "$STOR_SEL" -le "$STORAGE_COUNT" ]; then
            STORAGE_ID="${STORAGE_LIST[$((STOR_SEL-1))]}"
            break
        fi
    done
fi

DEFAULT_DISK=128
read -p "Enter Disk Size in GB, or press ENTER to use [$DEFAULT_DISK]: " DISK_INPUT
DISK_SIZE=${DISK_INPUT:-$DEFAULT_DISK}

# D. Network Bridge
echo -e "\nScanning Network Bridges..."
mapfile -t BRIDGE_LIST < <(ip link show type bridge | awk -F: '/^[0-9]+: / {print $2}' | tr -d ' ' | sort)

if [ ${#BRIDGE_LIST[@]} -eq 0 ]; then
    echo -e "${RED}No network bridges found! Defaulting to 'vmbr0'.${NC}"
    NET_BRIDGE="vmbr0"
elif [ ${#BRIDGE_LIST[@]} -eq 1 ]; then
    NET_BRIDGE="${BRIDGE_LIST[0]}"
    echo "Using only available bridge: $NET_BRIDGE"
else
    echo "Available Bridges:"
    for i in "${!BRIDGE_LIST[@]}"; do
        printf "%d) %s\n" $((i+1)) "${BRIDGE_LIST[$i]}"
    done
    while true; do
        read -p "Select Bridge (1-${#BRIDGE_LIST[@]}) [Default: 1]: " BRIDGE_SEL
        if [ -z "$BRIDGE_SEL" ]; then BRIDGE_SEL=1; fi
        if [[ "$BRIDGE_SEL" =~ ^[0-9]+$ ]] && [ "$BRIDGE_SEL" -ge 1 ] && [ "$BRIDGE_SEL" -le "${#BRIDGE_LIST[@]}" ]; then
            NET_BRIDGE="${BRIDGE_LIST[$((BRIDGE_SEL-1))]}"
            break
        fi
        echo "Invalid selection."
    done
fi

# E. RAM
HOST_FREE_MB=$(free -m | awk '/^Mem:/{print $7}')
while true; do
    echo -e "\nHost Free RAM: ${HOST_FREE_MB} MB"
    read -p "Enter RAM (e.g. '8GB' or '8192' for MB), or press ENTER for [4GB]: " RAM_INPUT
    
    if [ -z "$RAM_INPUT" ]; then RAM_INPUT="4096"; fi
    RAM_CLEAN=$(echo "$RAM_INPUT" | tr '[:upper:]' '[:lower:]')
    
    if [[ "$RAM_CLEAN" =~ ([0-9]+)gb ]]; then RAM_MB=$((${BASH_REMATCH[1]} * 1024));
    elif [[ "$RAM_CLEAN" =~ ([0-9]+)g ]]; then RAM_MB=$((${BASH_REMATCH[1]} * 1024));
    elif [[ "$RAM_CLEAN" =~ ^[0-9]+$ ]]; then RAM_MB=$RAM_CLEAN;
    else echo -e "${RED}Invalid format.${NC}"; continue; fi
    
    if [ "$RAM_MB" -gt "$HOST_FREE_MB" ]; then echo -e "${RED}Error: Exceeds host RAM.${NC}";
    elif [ "$RAM_MB" -lt 2048 ]; then echo -e "${RED}Error: Min 2048 MB required.${NC}";
    else RAM_SIZE=$RAM_MB; break; fi
done

# F. Cores
HOST_CORES=$(nproc)
echo -e "\nAvailable Core Configurations (Host: $HOST_CORES):"
POSSIBLE_CORES=(1 2 4 6 8 12 16 20 24 32 64)
VALID_CORES=()

for c in "${POSSIBLE_CORES[@]}"; do
    if [ "$c" -le "$HOST_CORES" ]; then VALID_CORES+=($c); fi
done

for i in "${!VALID_CORES[@]}"; do 
    TIP=""
    case ${VALID_CORES[$i]} in
        6) TIP="(2 Cores / 3 Sockets)" ;;
        12) TIP="(4 Cores / 3 Sockets)" ;;
        20) TIP="(4 Cores / 5 Sockets)" ;;
        24) TIP="(8 Cores / 3 Sockets)" ;;
    esac
    printf "%d) %d Core(s) %s\n" $((i+1)) "${VALID_CORES[$i]}" "$TIP"
done

while true; do
    read -p "Select Core Count [1-${#VALID_CORES[@]}]: " CPU_SEL
    if [[ "$CPU_SEL" =~ ^[0-9]+$ ]] && [ "$CPU_SEL" -ge 1 ] && [ "$CPU_SEL" -le "${#VALID_CORES[@]}" ]; then
        CORE_COUNT="${VALID_CORES[$((CPU_SEL-1))]}"
        break
    fi
    echo "Invalid selection."
done

# G. GPU Selection (AMD Check)
USE_AMD_GPU=0
mapfile -t AMD_GPU_LIST < <(lspci -nn | grep -E "VGA|Display" | grep -i "AMD" | awk '{print $1}')

if [ ${#AMD_GPU_LIST[@]} -gt 0 ]; then
    echo -e "\n${YELLOW}--- GPU Selection ---${NC}"
    echo -e "${CYAN}Detected Graphics Devices:${NC}"
    lspci -nnk | grep -iA3 -E "VGA|Display|3D"
    echo -e "${CYAN}------------------------------------------------------${NC}"

    if [ ${#AMD_GPU_LIST[@]} -eq 1 ]; then
        AMD_GPU_ID="${AMD_GPU_LIST[0]}"
        echo "Detected AMD Radeon GPU: $AMD_GPU_ID"
        read -p "Do you want to use this AMD GPU for Passthrough? (y/n): " AMD_CHECK
        if [[ "$AMD_CHECK" =~ ^[Yy]$ ]]; then
            USE_AMD_GPU=1
            GVTG_ENABLED=0 # Disable Intel GVT-g if using dGPU
        fi
    else
        echo "Multiple AMD GPUs detected:"
        for i in "${!AMD_GPU_LIST[@]}"; do
            printf "%d) %s\n" $((i+1)) "$(lspci -s "${AMD_GPU_LIST[$i]}")"
        done

        while true; do
            read -p "Select GPU to use for Passthrough (1-${#AMD_GPU_LIST[@]}) or 'n' to skip: " GPU_SEL
            if [[ "$GPU_SEL" =~ ^[Nn]$ ]]; then
                break
            elif [[ "$GPU_SEL" =~ ^[0-9]+$ ]] && [ "$GPU_SEL" -ge 1 ] && [ "$GPU_SEL" -le "${#AMD_GPU_LIST[@]}" ]; then
                AMD_GPU_ID="${AMD_GPU_LIST[$((GPU_SEL-1))]}"
                USE_AMD_GPU=1
                GVTG_ENABLED=0
                echo "Selected: $AMD_GPU_ID"
                break
            fi
            echo "Invalid selection."
        done
    fi

    if [ "$USE_AMD_GPU" -eq 1 ]; then
        # Check for Resizable BAR (ReBAR) via BAR0 size
        echo "Checking for Resizable BAR status..."
        BAR0_INFO=$(lspci -v -s "$AMD_GPU_ID" | grep "Region 0:" | grep -o "size=[^]]*")
        BAR0_SIZE=$(echo "$BAR0_INFO" | cut -d= -f2)
        
        if [[ "$BAR0_SIZE" == *G ]]; then
            echo -e "${RED}WARNING: Resizable BAR detected (BAR0 size: $BAR0_SIZE).${NC}"
            echo -e "${YELLOW}macOS passthrough on q35 requires BAR0 to be 256MB.${NC}"
            echo -e "${YELLOW}Please DISABLE 'Resizable BAR' / 'Smart Access Memory' in your Host BIOS.${NC}"
            read -p "Press ENTER to acknowledge and continue..."
        elif [[ "$BAR0_SIZE" == *M ]]; then
            SIZE_VAL=${BAR0_SIZE%M}
            if [ "$SIZE_VAL" -gt 256 ]; then
                echo -e "${RED}WARNING: Large BAR0 detected ($BAR0_SIZE). ReBAR might be active.${NC}"
                echo -e "${YELLOW}macOS usually requires 256MB BAR0.${NC}"
                read -p "Press ENTER to acknowledge and continue..."
            else
                echo -e "${GREEN}Resizable BAR check passed (BAR0 size: $BAR0_SIZE).${NC}"
            fi
        fi
    fi
fi

# ------------------------------------------------------------------------------
# 5. macOS Version & Logic
# ------------------------------------------------------------------------------
echo -e "\n${YELLOW}--- Target macOS Version ---${NC}"
echo "1) macOS 13 Ventura - macOS 26 Tahoe"
echo "2) macOS 11 Big Sur - macOS 12 Monterey"
echo "3) macOS 10.15 Catalina"
echo "4) macOS 10.14 Mojave"
echo "5) macOS 10.11 - 10.13 (High Sierra/Sierra/El Capitan)"
echo "6) macOS 10.4 - 10.10 (Legacy Penryn)"
read -p "Selection [1-6]: " OS_VER_SEL

# Check for Driver Compatibility
if [ "$HOST_ARCH" == "Intel" ] && [ "$USE_AMD_GPU" -eq 0 ]; then
    if [ "$UNSUPPORTED_IGPU" -eq 1 ]; then
         echo -e "\n${RED}WARNING: Your ${GEN}th Gen Intel iGPU has NO native drivers in ANY macOS version.${NC}"
         echo "You will need a supported AMD dGPU for graphics acceleration."
         read -p "Press ENTER to acknowledge..."
    elif [ "$OS_VER_SEL" -eq 1 ] && [ -n "$GEN" ] && [ "$GEN" -le 7 ]; then
        echo -e "\n${RED}WARNING: macOS 13+ (Ventura/Sonoma) has dropped native support for ${GEN}th Gen Intel iGPUs.${NC}"
        echo "You may need 'OpenCore Legacy Patcher' (OCLP) to get graphics acceleration."
        read -p "Press ENTER to acknowledge..."
    fi
fi

IS_TAHOE="No"
if [ "$OS_VER_SEL" -eq 1 ]; then
    read -p "Is this for macOS 26 Tahoe? (y/n): " TAHOE_CHECK
    if [[ "$TAHOE_CHECK" =~ ^[Yy]$ ]]; then IS_TAHOE="Yes"; fi
fi

MACHINE="q35"
BIOS="ovmf"
OS_TYPE="l26"
TABLET_FLAG=1 
SOCKETS=1
CORES=$CORE_COUNT

case $CORE_COUNT in
    6)  CORES=2; SOCKETS=3 ;;
    12) CORES=4; SOCKETS=3 ;;
    20) CORES=4; SOCKETS=5 ;;
    24) CORES=8; SOCKETS=3 ;;
esac

case $OS_VER_SEL in
    1|2) NET="virtio"; BUS="sata" ;;
    3|4) NET="vmxnet3"; BUS="sata" ;;
    5)   NET="vmxnet3"; BUS="sata" ;;
    6)   NET="e1000";   BUS="sata" ;;
    *)   NET="virtio";  BUS="sata" ;;
esac

if [ "$OS_VER_SEL" -eq 6 ]; then 
    CPU_TYPE="Penryn"
else
    if [ "$AVX_LEVEL" == "AVX512" ]; then 
        CPU_TYPE="Skylake-Server-v4"
    else 
        CPU_TYPE="Skylake-Client-v4"
    fi
fi

CUSTOM_ARGS=""
if [ "$HOST_ARCH" == "AMD" ] && [ "$OS_VER_SEL" -eq 1 ]; then
    CUSTOM_ARGS="-cpu $CPU_TYPE,vendor=GenuineIntel"
fi
if [ "$IS_TAHOE" == "Yes" ]; then
    TABLET_FLAG=0
    CUSTOM_ARGS="$CUSTOM_ARGS -device virtio-tablet"
fi
if [ "$USE_AMD_GPU" -eq 1 ]; then
    # Required for PCIe passthrough on q35 to prevent boot failure
    CUSTOM_ARGS="$CUSTOM_ARGS -global ICH9-LPC.acpi-pci-hotplug-with-bridge-support=off"
fi
if [ "$OS_VER_SEL" -eq 6 ]; then
    # Fix for macOS 10.4 Tiger no-keyboard issue
    CUSTOM_ARGS="$CUSTOM_ARGS -device usb-kbd"
fi
CUSTOM_ARGS="${CUSTOM_ARGS## }"

# ------------------------------------------------------------------------------
# 6. Build VM
# ------------------------------------------------------------------------------
echo -e "\n${GREEN}Building VM $VMID ($VMNAME)...${NC}"

# Construct qm create command using array to handle quoting safely and avoid repeated calls
VM_ARGS=(qm create "$VMID"
  --name "$VMNAME"
  --memory "$RAM_SIZE"
  --balloon 0
  --tablet "$TABLET_FLAG"
  --ostype "$OS_TYPE"
  --machine "$MACHINE"
  --bios "$BIOS"
  --cores "$CORES" --sockets "$SOCKETS"
  --net0 "$NET,bridge=$NET_BRIDGE"
  --scsihw virtio-scsi-pci
  --efidisk0 "$STORAGE_ID:0,efitype=4m"
  --sata0 "$STORAGE_ID:${DISK_SIZE},ssd=1,discard=on"
  --ide2 "$OPENCORE_ISO,media=cdrom"
  --boot "order=ide2;sata0;net0"
)

echo "Attaching OpenCore ISO: $(basename "$OPENCORE_ISO")"

if [ -n "$INSTALLER_ISO" ]; then
    echo "Attaching Installer ISO: $(basename "$INSTALLER_ISO")"
    VM_ARGS+=(--ide0 "$INSTALLER_ISO,media=cdrom")
else
    echo -e "${YELLOW}No Installer ISO to attach.${NC}"
fi

# Agent & CPU Settings
if [ "$OS_VER_SEL" -le 4 ]; then VM_ARGS+=(--agent 1); else VM_ARGS+=(--agent 0); fi

FINAL_CPU="$CPU_TYPE"
if [ "$HOST_ARCH" == "AMD" ] && [ "$OS_VER_SEL" -ge 2 ] && [ "$OS_VER_SEL" -le 6 ]; then
    FINAL_CPU="$CPU_TYPE,flags=-pcid;-spec-ctrl"
fi
VM_ARGS+=(--cpu "$FINAL_CPU")

if [ -n "$CUSTOM_ARGS" ]; then VM_ARGS+=(--args "$CUSTOM_ARGS"); fi

# Execute
"${VM_ARGS[@]}"

# ------------------------------------------------------------------------------
# 7. Wait for VM Creation
# ------------------------------------------------------------------------------
echo -e "\n${YELLOW}Waiting for VM to register...${NC}"
MAX_RETRIES=30
COUNT=0
VM_READY=0

while [ $COUNT -lt $MAX_RETRIES ]; do
    STATUS=$(qm status $VMID 2>/dev/null)
    if [[ "$STATUS" == *"status: stopped"* ]]; then
        VM_READY=1
        break
    fi
    sleep 1
    ((COUNT++))
    echo -n "."
done
echo ""

# ------------------------------------------------------------------------------
# 8. Summary & Launch
# ------------------------------------------------------------------------------
echo -e "\n${CYAN}======================================================${NC}"
echo -e "${GREEN}       VM CREATION COMPLETE: $VMNAME ($VMID)         ${NC}"
echo -e "${CYAN}======================================================${NC}"
printf "%-20s : %s\n" "Host CPU" "$HOST_ARCH ($AVX_LEVEL)"
printf "%-20s : %s\n" "Network Bridge" "$NET_BRIDGE"
printf "%-20s : %s\n" "macOS Target" "Option $OS_VER_SEL"
printf "%-20s : %s\n" "CPU Model" "$CPU_TYPE"
printf "%-20s : %s (%s)\n" "RAM / Disk" "${RAM_SIZE}MB" "${DISK_SIZE}GB"
echo -e "${CYAN}------------------------------------------------------${NC}"

if [ -n "$CUSTOM_ARGS" ]; then
    echo -e "${YELLOW}Applied Patches:${NC} $CUSTOM_ARGS"
fi

CONFIG_FILE="/etc/pve/qemu-server/${VMID}.conf"
if [ -f "$CONFIG_FILE" ] && grep -q "^efidisk0:.*efitype=4m" "$CONFIG_FILE"; then
    echo -e "\n${YELLOW}IMPORTANT NOTE ON SECURE BOOT:${NC}"
    echo -e "Secure Boot capability detected (efitype=4m)."
    echo -e "Secure Boot must be disabled. This is a ${GREEN}VIRTUAL VM SETTING${NC}, NOT your physical host BIOS."
    echo -e "1. Go to Proxmox GUI > VM $VMID > Options."
    echo -e "2. Look for 'Secure Boot' (uncheck if present)."
    echo -e "3. If not in options, you must disable it inside the VM BIOS (Press ESC during VM boot)."
fi

echo -e "\n${CYAN}=== INSTALLATION NEXT STEPS ===${NC}"
echo "1. Start the VM (Console > Start Now)."
if [ $USE_AMD_GPU -eq 1 ]; then
    echo "2. Connect a monitor to your AMD GPU (Proxmox Console will be blank)."
else
    echo "2. Open the 'Console' tab in Proxmox."
fi
echo "3. Use Disk Utility to format your disk as 'APFS' with 'GUID Partition Map'."
echo "4. Install macOS."

# --- GPU Passthrough Configuration ---
if [ $USE_AMD_GPU -eq 1 ]; then
    echo -e "\n${YELLOW}=== AMD GPU PASSTHROUGH SETUP ===${NC}"
    echo "Adding AMD GPU ($AMD_GPU_ID) to VM configuration..."
    qm set $VMID -hostpci0 "$AMD_GPU_ID,x-vga=1"
    echo -e "${YELLOW}NOTE: Ensure Resizable BAR (Smart Access Memory) is DISABLED in Host BIOS.${NC}"
    echo -e "${GREEN}AMD GPU added to VM $VMID.${NC}"
    
    echo -e "\n${YELLOW}--- POST-INSTALL NOTES ---${NC}"
    echo "1. The AMD GPU is passed through as the primary display (x-vga=1)."
    echo "2. You may lose host display output upon VM start."
    echo "3. Ensure 'Lilu' and 'WhateverGreen' kexts are present (standard in OpenCore)."
elif [ $GVTG_ENABLED -eq 1 ]; then
    echo -e "\n${YELLOW}=== INTEL GPU PASSTHROUGH SETUP ===${NC}"

    IGPU_ID=$(lspci -nn | grep -E "VGA|Display" | grep "Intel" | awk '{print $1}' | head -n 1)
    if [ -n "$IGPU_ID" ]; then
        echo "Detected Intel iGPU at: $IGPU_ID"
        echo "Adding PCI device to VM configuration..."
        qm set $VMID -hostpci0 "$IGPU_ID"
        echo -e "${GREEN}iGPU added to VM $VMID.${NC}"
    fi

    echo -e "\n${YELLOW}--- POST-INSTALL GPU CONFIGURATION ---${NC}"
    echo "The Intel iGPU has been attached. To enable full acceleration:"
    echo "1. Complete the macOS installation (Graphics will be slow initially)."
    echo "2. Inside macOS, download 'OpenCore Configurator' or mount EFI manually."
    echo "3. Open /EFI/OC/config.plist."
    echo "4. Navigate to: DeviceProperties -> Add -> PciRoot(0x0)/Pci(0x2,0x0)."
    if [[ "$IGPU_ID" != *"02.0" ]]; then
        echo "   (Note: Your Host iGPU is at $IGPU_ID. You may need to adjust 'Pci(0x2,0x0)' to match)."
    fi

    echo "5. Inject the correct 'AAPL,ig-platform-id' and 'device-id' for your CPU."
    if [ -n "$SUGGESTED_PLAT" ]; then
        echo -e "   ${GREEN}Detected ${GEN}th Gen Intel CPU ($CPU_MODEL).${NC}"
        echo -e "   ${CYAN}Suggested Values:${NC}"
        echo "   - AAPL,ig-platform-id: $SUGGESTED_PLAT"
        echo "   - device-id:           $SUGGESTED_DEV"
    else
        echo "   (Refer to the 'WhateverGreen' Intel HD Manual for your specific generation)."
    fi
    echo "6. Save and Reboot."
fi

if [ $UNSUPPORTED_IGPU -eq 1 ] && [ $USE_AMD_GPU -eq 0 ]; then
    echo -e "\n${YELLOW}=== GPU CONFIGURATION NOTE ===${NC}"
    echo -e "${RED}Detected ${GEN}th Gen Intel CPU ($CPU_MODEL).${NC}"
    echo -e "${RED}WARNING: Intel iGPUs from 11th Gen+ are NOT supported in macOS.${NC}"
    echo "You will need a supported AMD Radeon dGPU for hardware acceleration."
fi

echo ""

# --- Post-Creation Reboot Logic ---
if [ $REBOOT_REQUIRED -eq 1 ]; then
    echo -e "${RED}!!! PENDING IOMMU CHANGES DETECTED !!!${NC}"
    echo "You applied IOMMU fixes but chose not to reboot immediately."
    echo "The VM has been created, but GPU passthrough will NOT work until you reboot the host."
    
    while true; do
        read -p "Do you want to reboot the Host NOW? [y/n]: " REBOOT_FINAL
        if [[ "$REBOOT_FINAL" =~ ^[Yy]$ ]]; then
            echo "Rebooting host..."
            reboot
            exit 0
        elif [[ "$REBOOT_FINAL" =~ ^[Nn]$ ]]; then
            echo -e "${YELLOW}Warning: Starting VM without reboot may cause graphics errors.${NC}"
            break
        fi
    done
fi

# --- VM Start Logic ---
while true; do
    read -p "Start the VM now? (y/n): " START_CHECK
    if [[ "$START_CHECK" =~ ^[Yy]$ ]]; then
        if [ $VM_READY -eq 1 ]; then
            echo -e "${GREEN}Starting VM $VMID...${NC}"
            
            START_OUTPUT=$(qm start $VMID 2>&1)
            START_CODE=$?
            
            if [ $START_CODE -eq 0 ]; then
                echo -e "${GREEN}VM Started Successfully.${NC}"
                if [ $USE_AMD_GPU -eq 1 ]; then
                    echo "Please check the monitor connected to your AMD GPU."
                else
                    echo "Please open the Console in the Proxmox Web UI."
                fi
            else
                echo -e "${RED}Error: Failed to start VM $VMID${NC}"
                echo "Output: $START_OUTPUT"
                echo -e "\n${YELLOW}Troubleshooting Tip:${NC}"
                if [[ "$START_OUTPUT" == *"bridge failed"* ]]; then
                    echo "The network bridge '$NET_BRIDGE' seems to be failing."
                    echo "Please check 'Network' in Proxmox node settings to ensure '$NET_BRIDGE' is active."
                fi
            fi
        else
            echo -e "${RED}VM state uncertain. Please start manually from GUI.${NC}"
        fi
        break
    elif [[ "$START_CHECK" =~ ^[Nn]$ ]]; then
        echo "VM ready. Start it manually via Proxmox GUI."
        break
    fi
done