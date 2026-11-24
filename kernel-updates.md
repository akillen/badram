# T2 Linux Kernel Updates, DKMS & Package Pinning Guide

## 1. Incident Summary & Root Cause (Nov 16, 2026)

### What Happened
During a standard desktop update via Ubuntu's Software Updater (`aptdaemon`), the updater encountered a critical error and failed while configuring package updates:
```
Errors were encountered while processing:
 linux-image-7.3.4-3-t2-resolute
 linux-t2
Error: Sub-process /usr/bin/dpkg returned an error code (1)
```

### Root Cause Discovered in System Logs (`/var/log/apt/term.log`)
1. The update included an upgrade of Aditya Garg's T2 kernel metapackage `linux-t2` (from `7.3.3-2-resolute` to `7.3.4-3-resolute`), pulling in `linux-image-7.3.4-3-t2-resolute` and `linux-headers-7.3.4-3-t2-resolute`.
2. As part of installing the new kernel image, Ubuntu executed the kernel post-install DKMS hook (`/etc/kernel/postinst.d/dkms`).
3. DKMS attempted to auto-build an old third-party module: `snd_hda_macbookpro/0.1`.
4. The build failed immediately:
   * The source symlink `/usr/src/snd_hda_macbookpro-0.1` pointed to a nonexistent path (`/home/aaronkillen/Development/macstuff/snd_hda_macbookpro`).
   * Even if the files were present, `snd_hda_macbookpro` relies on Ubuntu's generic LTS kernel source tarball (`linux-source-*.tar.bz2`), which is not used or packaged for custom T2 kernels.
   * Modern T2 kernels already provide native audio support via `t2bce_audio` (combined with our PipeWire DSP configuration in [`audiofix/`](audiofix/)).
5. DKMS returned exit code 1, which halted `dpkg` and left the new kernel packages half-configured, triggering the GUI crash dialog.

---

## 2. Resolution & Cleanup

The orphaned DKMS registration and dead symlinks were purged, and `dpkg` finished configuring the new kernel cleanly:

```bash
# 1. Remove broken DKMS module registration and dead symlinks
sudo dkms remove snd_hda_macbookpro/0.1 --all
sudo rm -rf /usr/src/snd_hda_macbookpro-0.1 /var/lib/dkms/snd_hda_macbookpro

# 2. Complete configuration of pending packages
sudo dpkg --configure -a
sudo apt --fix-broken install
```

---

## 3. Kernel Pinning (Hold) Status

To ensure stability on this T2 Mac and prevent automated background updates from changing the kernel unexpectedly, the kernel is held.

### Why `linux-headers-t2` Was Not Found
In Aditya Garg's repository (`t2-ubuntu-repo`), there is no separate `linux-headers-t2` metapackage. Instead, the single metapackage **`linux-t2`** controls both:
```
linux-t2
├── Depends: linux-image-<version>-t2-resolute
└── Depends: linux-headers-<version>-t2-resolute
```
Holding **`linux-t2`** alone is sufficient to prevent kernel upgrades.

### Currently Held Package
* **Package:** `linux-t2`
* **Status:** `hi` (Hold Installed)
* **All other system packages:** Unheld; regular security and software updates continue normally.

---

## 4. Operational Cheat Sheet

### Check What Packages Are Held
```bash
apt-mark showhold
```
*(Should output `linux-t2`)*

### Unhold (Allow Kernel Updates Again)
```bash
sudo apt-mark unhold linux-t2
```

### Re-Hold (Lock Kernel Updates)
```bash
sudo apt-mark hold linux-t2
```

### How to Manually Upgrade the Kernel Safely
When you want to upgrade the T2 kernel on your own schedule:
```bash
# 1. Temporarily unhold the kernel
sudo apt-mark unhold linux-t2

# 2. Update package lists and upgrade only the kernel
sudo apt update
sudo apt install --only-upgrade linux-t2

# 3. Re-hold the kernel to keep it pinned at the new version
sudo apt-mark hold linux-t2
```

---

## 5. Emergency Rollback (If a New Kernel Fails to Boot)

If a future kernel upgrade ever causes boot issues or hardware regressions:

1. **Reboot into GRUB:**
   * Thanks to [`fix-graphics-and-grub.sh`](fix-graphics-and-grub.sh), GRUB displays a 5-second menu in large readable text on startup.
2. **Select Previous Kernel:**
   * Choose **Advanced options for Ubuntu**.
   * Select the previous working kernel version (e.g. `7.3.3-2-t2-resolute`).
3. **Remove the Broken Kernel:**
   ```bash
   # Remove the problematic kernel packages
   sudo apt remove linux-image-7.3.4-3-t2-resolute linux-headers-7.3.4-3-t2-resolute
   sudo update-grub
   ```
