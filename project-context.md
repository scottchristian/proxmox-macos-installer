# Project Context: Proxmox macOS VM Automation

**Filename:** `project-context.md`  
**Last Updated:** 2026/01/16
**Repository:** [proxmox-macos-installer](https://github.com/scottchristian/proxmox-macos-installer)

---

## 1. Project Goal
To create a robust, user-friendly Bash script (`create_macos_vm.sh`) that automates the creation of macOS virtual machines on a Proxmox VE host. The script must handle hardware detection, ISO selection, VM configuration (RAM, CPU, Storage), and advanced features like Intel GVT-g (iGPU passthrough) and specific fixes for "macOS 26 Tahoe".

## 2. Target Environment
* **Host OS:** Proxmox VE (Debian-based).
* **Guest OS:** macOS (Legacy 10.4 through Modern macOS 13+ and fictional "macOS 26 Tahoe").
* **Hardware:** Intel and AMD CPUs, with specific support for Intel iGPU passthrough (GVT-g).

## 3. Core Requirements & Logic

### A. Hardware Detection
* **CPU Vendor:** Detect if Host is Intel (`GenuineIntel`) or AMD (`AuthenticAMD`).
* **Instruction Set:** Detect AVX-512 vs AVX2 vs Legacy using `lscpu`.
    * *Rule:* If AVX-512 is present, use `Skylake-Server-v4`. Otherwise, use `Skylake-Client-v4`. Legacy OS uses `Penryn`.
* **Bridge Detection:** Scan for available network bridges (e.g., `vmbr0`, `vmbr1`) and prompt user selection if multiple exist.

### B. ISO Selection
* **Scanning:** Automatically scan `/var/lib/vz/template/iso` and `/mnt/pve/*/template/iso` for `.iso` files.
* **Smart Defaults:**
    * **OpenCore:** Prioritize files containing "OpenCore" and sort by version (v0.10 > v0.9).
    * **Installer:** Exclude the selected OpenCore ISO from the macOS Installer list.
    * If only one valid ISO option exists for a step, select it automatically.

### C. VM Configuration
* **VMID:** Auto-suggest the next available ID (starting at 100).
* **Name:** Auto-handle duplicates (e.g., suggest `MacVM-1` if `MacVM` exists).
* **RAM:** Accept natural language input (e.g., "16GB", "8192") and validate against host free memory.
* **Cores:** Validate requested cores against host capabilities. Enforce specific topologies based on the [LongQT Guide](https://github.com/LongQT-sea/OpenCore-ISO):
    * 6 Cores → 2 Cores / 3 Sockets
    * 12 Cores → 4 Cores / 3 Sockets
    * 20 Cores → 4 Cores / 5 Sockets
    * 24 Cores → 8 Cores / 3 Sockets

### D. Specific OS Fixes
* **AMD Host:**
    * macOS 13+: Force `-cpu ...,vendor=GenuineIntel`.
    * macOS 12 and older: Disable flags `-pcid;-spec-ctrl`.
* **macOS Tahoe:** If user confirms "Tahoe" install:
    * Disable USB tablet pointer (`tablet: 0`).
    * Inject `-device virtio-tablet` args to fix cursor freezing.

### E. Intel GVT-g / Passthrough
* **Host Setup:** Check if `intel_iommu=on` is active in `/proc/cmdline` and if `/sys/kernel/iommu_groups` is populated.
    * *Action:* If inactive, offer to edit `/etc/default/grub` & `/etc/modules`, then prompt for immediate reboot.
* **VM Setup:** If Intel iGPU is found via `lspci`, offer to add it (`-hostpci0`) to the VM.
* **Guest Helper:** Generate a script named `macos_setup_tool.command` in the current directory.
    * *Function:* This script runs inside the macOS VM to mount the EFI partition and provides the specific `platform-id` and `device-id` values needed for `config.plist`.

## 4. Script Capabilities (v22)

The current script (`create_macos_vm.sh`) supports modular execution:
* `./create_macos_vm.sh`: Full interactive wizard.
* `./create_macos_vm.sh --setup-host`: Runs only the IOMMU/GVT-g configuration checks.
* `./create_macos_vm.sh --create-vm`: Skips host checks and proceeds to VM creation.

It includes safety checks:
* Verifies `qm start` success/failure codes.
* Waits for VM registration ("stopped" status) before attempting start.
* Prevents `sed` quoting errors by using native Bash string manipulation.

## 5. Development History & Prompts

* **Refinement 1:** Converted Readme to Script; added auto-detection for Intel/AMD.
* **Refinement 2:** Added specific fixes for "macOS Tahoe" cursor issues.
* **Refinement 3:** Improved usability (Smart defaults for VMID, Name, RAM inputs).
* **Refinement 4:** Implemented "Smart ISO" logic (Version sort, auto-select single options).
* **Refinement 5:** Added robust error handling for `qm start` (detecting bridge failures).
* **Refinement 6:** Implemented GVT-g logic: Host IOMMU checks, GRUB editing, and Guest helper script generation.
* **Refinement 7:** Fixed syntax errors involving `sed` and `awk` quoting.

## 6. Instructions for AI Maintenance

When modifying this project, any AI agent must:
1.  **Preserve Topology Rules:** Do not alter the core/socket math for 6/12/20/24 cores.
2.  **Preserve Smart ISO Logic:** Ensure OpenCore ISOs are filtered correctly and not listed twice.
3.  **Check Safety:** Ensure all `qm` commands check for exit codes or wait for locks to clear.
4.  **Maintain Modularity:** Keep the `--setup-host` and `--create-vm` flags functional.