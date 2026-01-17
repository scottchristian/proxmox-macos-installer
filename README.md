# Smart macOS VM Creator for Proxmox VE

A powerful shell script that automates the creation of macOS virtual machines on Proxmox VE. It detects your host hardware (Intel/AMD, AVX support) and configures the VM with the optimal settings for OpenCore.

It also simplifies complex tasks like **Intel GVT-g / GPU Passthrough** by automatically configuring the host and generating a helper script for the macOS guest.

## 🚀 Features

* **Hardware Auto-Detection:** Automatically detects Intel vs AMD and AVX support to apply the correct CPU flags and args.
* **Smart ISO Selection:** Scans your Proxmox storage for ISOs and prioritizes OpenCore and macOS Installer images.
* **Safe Hardware Passthrough:** Detects Intel iGPUs and offers to configure IOMMU/VT-d and GVT-g on the host automatically.
* **Guest Helper Tool:** Generates a custom `macos_setup_tool.command` script to run inside macOS, telling you exactly what `config.plist` edits are needed for graphics acceleration.
* **Error Checking:** Verifies VM startup status and detects network bridge issues.

## 📋 Prerequisites

1.  **Proxmox VE 7.x or 8.x**
2.  **OpenCore ISO:** A pre-made OpenCore ISO (Recommended: [OpenCore-ISO](https://github.com/LongQT-sea/OpenCore-ISO)).
3.  **macOS Installer ISO:** A standard macOS recovery or installer ISO.

## 🛠️ Usage

1.  **Download the script** to your Proxmox host (via SSH or Shell):
    ```bash
    wget [https://raw.githubusercontent.com/scottchristian/proxmox-macos-installer/main/create_macos_vm.sh](https://raw.githubusercontent.com/YOUR_USERNAME/proxmox-macos-installer/main/create_macos_vm.sh)
    chmod +x create_macos_vm.sh
    ```

2.  **Run the script:**
    ```bash
    ./create_macos_vm.sh
    ```

### Advanced Options
You can run specific parts of the setup independently if needed:

* **Setup Host Only:** (Enables IOMMU, adds kernel modules, updates GRUB)
    ```bash
    ./create_macos_vm.sh --setup-host
    ```
* **Create VM Only:** (Skips host checks, assumes system is ready)
    ```bash
    ./create_macos_vm.sh --create-vm
    ```

## 🖥️ GPU Passthrough (Intel GVT-g)

If the script detects an Intel iGPU, it will offer to enable Passthrough/GVT-g.

1.  **Host Setup:** The script will modify `/etc/default/grub` and `/etc/modules` to enable IOMMU. **A reboot is required** after this step.
2.  **VM Setup:** The script attaches the GPU to the VM (`hostpci0`).
3.  **Guest Setup:** After creating the VM, the script generates a file named `macos_setup_tool.command` in the current directory.
    * Copy this file to your macOS VM (via USB, network, or ISO).
    * Run it inside macOS to see the exact `device-id` and `AAPL,ig-platform-id` values you need to add to your OpenCore `config.plist`.

## 🤝 Credits

This script is an automation wrapper based on the excellent work and research from:
* [LongQT-sea/OpenCore-ISO](https://github.com/LongQT-sea/OpenCore-ISO) - For the optimized OpenCore configurations and ISOs.
* [Dortania Guide](https://dortania.github.io/OpenCore-Install-Guide/) - The bible of Hackintoshing.
* [Nick Sherlock](https://www.nicksherlock.com/) - For pioneering Proxmox macOS guides.
* **Google Gemini** - This project was created with the assistance of Gemini. It has, however, been tested to ensure reliability.

## ⚠️ Disclaimer

This project is for educational and research purposes only. macOS is a trademark of Apple Inc. This project is not affiliated with or endorsed by Apple. Ensure you have a valid license to use macOS.