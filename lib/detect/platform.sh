# shellcheck shell=bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Detector: TPM 2.0, IOMMU, and the kernel state of the running boot.

detect_platform() {
    local area=platform major cpu groups types g passthrough=0

    major=$(sys_first_line /sys/class/tpm/tpm0/tpm_version_major || true)
    if [ "$major" = 2 ]; then
        add_finding ok "$area" tpm.2 "TPM 2.0"
        if [ -d "$(sysfile /sys/class/tpm/tpm0/pcr-sha256)" ]; then
            add_finding ok "$area" tpm.sha256 "SHA-256 PCR bank active"
        else
            add_finding change "$area" tpm.no-sha256 "SHA-256 PCR bank not active" \
                "Enable the SHA-256 PCR bank in the firmware TPM settings (part of the firmware visit)."
        fi
    elif [ -z "$major" ]; then
        add_finding blocker "$area" tpm.missing "No TPM found" \
            "Enable the firmware TPM (AMD fTPM / Intel PTT) and run check again."
    else
        add_finding blocker "$area" tpm.old "TPM $major.x found, EAC needs TPM 2.0"
    fi

    cpu=$(sys_cat /proc/cpuinfo 2>/dev/null | sed -n 's/^vendor_id[[:space:]]*:[[:space:]]*//p' | head -n1 || true)
    groups=0
    for g in "$(sysfile /sys/kernel/iommu_groups)"/*; do
        if [ -d "$g" ]; then
            groups=$((groups + 1))
            if [ -f "$g/type" ]; then
                types=$(cat -- "$g/type")
                if [ "$types" = identity ]; then
                    passthrough=1
                fi
            fi
        fi
    done
    if [ "$groups" -gt 0 ]; then
        add_finding ok "$area" iommu.on "IOMMU active ($groups groups)"
        if [ "$passthrough" -eq 1 ]; then
            add_finding info "$area" iommu.passthrough "IOMMU is in passthrough mode in this boot" \
                "The EAC boot entry adds iommu.passthrough=0."
        fi
    elif [ "$cpu" = GenuineIntel ]; then
        add_finding info "$area" iommu.off-intel "IOMMU not active in this boot" \
            "The EAC boot entry adds intel_iommu=on; make sure VT-d is enabled in the firmware."
    else
        add_finding change "$area" iommu.off "IOMMU not active" \
            "Enable IOMMU (AMD-Vi / SVM + IOMMU) in the firmware (part of the firmware visit)."
    fi
}
