#!/usr/bin/env bash
# archusb.sh
# Ustanovka perenosnoi Arch Linux na vneshnii SSD (UEFI) s igrovym stekom.
# Btrfs + Snapper + KDE Plasma Wayland + vse GPU (64/32) + NTFS + Wi-Fi/Bluetooth
# + Steam, PortProton, gamepady, VR (OpenXR/Monado) + zashchita pitaniya + RU zerkala.

set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
LOG="/tmp/arch-install-$(date +%Y%m%d-%H%M%S).log"

info()  { echo -e "${GREEN}[INFO]${NC} $*" | tee -a "$LOG"; }
warn()  { echo -e "${YELLOW}[WARN]${NC} $*" | tee -a "$LOG"; }
error() { echo -e "${RED}[ERROR]${NC} $*" | tee -a "$LOG" >&2; exit 1; }
step()  { echo -e "\n${BLUE}=== $* ===${NC}" | tee -a "$LOG"; }

uncomment_multilib() {
    local conf="$1"
    sed -i 's/^#\[multilib\]/[multilib]/' "$conf"
    sed -i '/^\[multilib\]/{n;s/^#//}' "$conf"
}

write_ru_mirrorlist() {
    cat > /etc/pacman.d/mirrorlist <<'MIRRORLIST'
## Arch Linux repository mirrorlist
## Rossiiskie HTTPS-zerkala (bystraya zagruzka v RF)

Server = https://mirror.yandex.ru/archlinux/$repo/os/$arch
Server = https://mirror.kpfu.ru/archlinux/$repo/os/$arch
Server = https://repository.su/archlinux/$repo/os/$arch
Server = https://mirror.truenetwork.ru/archlinux/$repo/os/$arch
Server = https://mirror.nw-sys.ru/archlinux/$repo/os/$arch
MIRRORLIST
}

# ── Проверки окружения ─────────────────────────────────────────────────────
step "Proverka okruzheniya"

[[ $EUID -eq 0 ]] || error "Zapuskait ot root."
[[ -d /sys/firmware/efi ]] || error "Sistema zagruzhena ne v rezhime UEFI."

if ! ping -c1 -W3 archlinux.org &>/dev/null; then
    warn "Net dostupa v internet."
    read -rp "Prodolzhit vse ravno? (yes/no): " NET_CONFIRM
    [[ "$NET_CONFIRM" == "yes" ]] || error "Otmenno."
fi

# ── Выбор целевого диска ───────────────────────────────────────────────────
step "Dostupnye blokovye ustroistva"
lsblk -d -o NAME,SIZE,MODEL,TRAN | tee -a "$LOG"
echo
warn "VNIMANIE: vse dannye na vybrannom diske budut UNICHTOZHENY."
read -rp "Vvedite imya celevogo diska (naprimer, sdd ili nvme0n1): " DISK_NAME
DISK="/dev/${DISK_NAME}"
[[ -b "$DISK" ]] || error "Ustroistvo $DISK ne naideno."

if findmnt -rn -o SOURCE / | grep -q "^${DISK}"; then
    error "Disk $DISK yavlyaetsya kornevym dlya live-sredy."
fi

lsblk "$DISK" | tee -a "$LOG"
read -rp "Eto tochno celevoi disk? Vvedite 'yes' dlya prodolzheniya: " CONFIRM
[[ "$CONFIRM" == "yes" ]] || { info "Otmenno."; exit 0; }

# ── Параметры системы ──────────────────────────────────────────────────────
step "Parametry sistemy"

read -rp "Imya polzovatelya: " USERNAME
[[ -n "$USERNAME" ]] || error "Imya polzovatelya ne mozhet byt pustym."
read -rsp "Parol dlya $USERNAME: " USERPASS; echo
read -rsp "Parol dlya root: " ROOTPASS; echo
read -rp "Chasovoi poyas (naprimer, Europe/Moscow): " TIMEZONE
[[ -f "/usr/share/zoneinfo/$TIMEZONE" ]] || error "Chasovoi poyas $TIMEZONE ne naiden."
read -rp "Imya hosta [arch-portable]: " HOSTNAME
HOSTNAME="${HOSTNAME:-arch-portable}"

# ── Очистка перед разметкой ────────────────────────────────────────────────
step "Ochistka predydushchih montirovanii"
umount -R /mnt 2>/dev/null || true
swapoff -a 2>/dev/null || true

# ── Разметка ───────────────────────────────────────────────────────────────
step "Razmetka $DISK (GPT)"

wipefs -af "$DISK" 2>/dev/null || true
parted -s "$DISK" mklabel gpt
parted -s "$DISK" mkpart ESP fat32 1MiB 1GiB
parted -s "$DISK" set 1 esp on
parted -s "$DISK" mkpart swap linux-swap 1GiB 9GiB
parted -s "$DISK" mkpart root btrfs 9GiB 100%

partprobe "$DISK"
udevadm settle

if [[ "$DISK" == *"nvme"* ]] || [[ "$DISK" == *"mmcblk"* ]]; then
    PART_PREFIX="${DISK}p"
else
    PART_PREFIX="$DISK"
fi
EFI_PART="${PART_PREFIX}1"
SWAP_PART="${PART_PREFIX}2"
ROOT_PART="${PART_PREFIX}3"

info "EFI: $EFI_PART | Swap: $SWAP_PART | Root: $ROOT_PART"

# ── Форматирование ─────────────────────────────────────────────────────────
step "Formatirovanie razdelov"

mkfs.fat -F32 "$EFI_PART"
mkswap "$SWAP_PART"
mkfs.btrfs -f "$ROOT_PART"

# ── Создание субтомов Btrfs ────────────────────────────────────────────────
step "Sozdanie subtomov Btrfs"

mkdir -p /mnt
mount -t btrfs "$ROOT_PART" /mnt
for sv in @ @home @var @snapshots @log @pkg; do
    btrfs subvolume create "/mnt/$sv"
done
umount /mnt

# ── Монтирование с опциями энергозащиты ────────────────────────────────────
step "Montirovanie failovoi sistemy"

BTRFS_OPTS="compress=zstd,noatime,ssd,discard=async,commit=5,flushoncommit"

mount -t btrfs -o "${BTRFS_OPTS},subvol=@" "$ROOT_PART" /mnt

mkdir -p /mnt/home /mnt/var /mnt/.snapshots /mnt/boot/efi

mount -t btrfs -o "${BTRFS_OPTS},subvol=@home"      "$ROOT_PART" /mnt/home
mount -t btrfs -o "${BTRFS_OPTS},subvol=@var"       "$ROOT_PART" /mnt/var
mount -t btrfs -o "${BTRFS_OPTS},subvol=@snapshots" "$ROOT_PART" /mnt/.snapshots

# ВАЖНО: точки внутри @var создаются ТОЛЬКО после монтирования @var
mkdir -p /mnt/var/log /mnt/var/cache/pacman/pkg

mount -t btrfs -o "${BTRFS_OPTS},subvol=@log" "$ROOT_PART" /mnt/var/log
mount -t btrfs -o "${BTRFS_OPTS},subvol=@pkg" "$ROOT_PART" /mnt/var/cache/pacman/pkg

mount "$EFI_PART" /mnt/boot/efi
swapon "$SWAP_PART"

# ── Российские зеркала + multilib + ParallelDownloads ──────────────────────
step "Nastroika rossiiskih zerkal"

write_ru_mirrorlist
uncomment_multilib /etc/pacman.conf

if grep -q '^#ParallelDownloads' /etc/pacman.conf; then
    sed -i 's/^#ParallelDownloads.*/ParallelDownloads = 10/' /etc/pacman.conf
elif ! grep -q '^ParallelDownloads' /etc/pacman.conf; then
    echo 'ParallelDownloads = 10' >> /etc/pacman.conf
fi

pacman -Sy --noconfirm

# ── Установка базовой системы и игровых пакетов ────────────────────────────
step "Ustanovka paketov (eto mozhet zanyat vremya)"

pacstrap -K /mnt \
    base base-devel linux linux-headers linux-firmware \
    btrfs-progs dosfstools grub efibootmgr \
    networkmanager bluez bluez-utils \
    ntfs-3g \
    snapper snap-pac grub-btrfs inotify-tools \
    plasma-meta sddm \
    mesa vulkan-intel vulkan-radeon \
    vulkan-icd-loader lib32-vulkan-icd-loader \
    lib32-mesa lib32-vulkan-intel lib32-vulkan-radeon \
    nvidia-dkms nvidia-utils lib32-nvidia-utils \
    egl-wayland \
    intel-ucode amd-ucode \
    sudo nano vim git \
    man-db man-pages \
    hdparm \
    steam \
    gamemode lib32-gamemode \
    mangohud lib32-mangohud \
    openxr \
    joystick evtest \
    vulkan-tools \
    xdg-desktop-portal xdg-desktop-portal-kde

# ── Генерация fstab ────────────────────────────────────────────────────────
step "Generaciya /etc/fstab"

genfstab -U /mnt >> /mnt/etc/fstab
cat /mnt/etc/fstab | tee -a "$LOG"

# ── Сохранение переменных для chroot ───────────────────────────────────────
{
    echo "USERNAME=$(printf '%q' "$USERNAME")"
    echo "USERPASS=$(printf '%q' "$USERPASS")"
    echo "ROOTPASS=$(printf '%q' "$ROOTPASS")"
    echo "TIMEZONE=$(printf '%q' "$TIMEZONE")"
    echo "HOSTNAME=$(printf '%q' "$HOSTNAME")"
} > /mnt/root/install.env
chmod 600 /mnt/root/install.env

# ── Chroot-настройка ───────────────────────────────────────────────────────
step "Nastroika sistemy v chroot"

arch-chroot /mnt /bin/bash <<'CHROOT'
set -euo pipefail
source /root/install.env
rm -f /root/install.env

# Часовой пояс
ln -sf "/usr/share/zoneinfo/${TIMEZONE}" /etc/localtime
hwclock --systohc

# Локали
echo "en_US.UTF-8 UTF-8" > /etc/locale.gen
echo "ru_RU.UTF-8 UTF-8" >> /etc/locale.gen
locale-gen
echo "LANG=en_US.UTF-8" > /etc/locale.conf

# Имя хоста
echo "${HOSTNAME}" > /etc/hostname

# Пользователь и пароли
useradd -m -G wheel -s /bin/bash "${USERNAME}"
echo "${USERNAME}:${USERPASS}" | chpasswd
echo "root:${ROOTPASS}" | chpasswd

# Временный NOPASSWD для сборки AUR внутри chroot (потом удалим)
echo "%wheel ALL=(ALL:ALL) ALL" > /etc/sudoers.d/wheel
echo "%wheel ALL=(ALL:ALL) NOPASSWD: ALL" > /etc/sudoers.d/99-temp-nopasswd
chmod 440 /etc/sudoers.d/99-temp-nopasswd

# Российские зеркала внутри установленной системы
cat > /etc/pacman.d/mirrorlist <<'MIRRORLIST'
Server = https://mirror.yandex.ru/archlinux/$repo/os/$arch
Server = https://mirror.kpfu.ru/archlinux/$repo/os/$arch
Server = https://repository.su/archlinux/$repo/os/$arch
Server = https://mirror.truenetwork.ru/archlinux/$repo/os/$arch
Server = https://mirror.nw-sys.ru/archlinux/$repo/os/$arch
MIRRORLIST

# multilib + ParallelDownloads внутри системы
sed -i 's/^#\[multilib\]/[multilib]/' /etc/pacman.conf
sed -i '/^\[multilib\]/{n;s/^#//}' /etc/pacman.conf
if grep -q '^#ParallelDownloads' /etc/pacman.conf; then
    sed -i 's/^#ParallelDownloads.*/ParallelDownloads = 10/' /etc/pacman.conf
fi
pacman -Sy --noconfirm

# ── AUR: yay-bin + PortProton + геймпады + VR ──────────────────────────────
echo "[INFO] Ustanovka yay-bin..."
mkdir -p /tmp/yay-bin
git clone https://aur.archlinux.org/yay-bin.git /tmp/yay-bin
chown -R "${USERNAME}:${USERNAME}" /tmp/yay-bin
(
    cd /tmp/yay-bin
    sudo -u "${USERNAME}" makepkg -si --noconfirm
)
rm -rf /tmp/yay-bin

echo "[INFO] Ustanovka AUR paketov (PortProton, gamepady, VR)..."
AUR_FAIL="/tmp/aur_failures.log"
: > "$AUR_FAIL"

for pkg in \
    portproton \
    game-devices-udev \
    xpadneo-dkms \
    dualsensectl \
    monado-git \
    libsurvive-git
do
    echo "[INFO] AUR: $pkg"
    if ! sudo -u "${USERNAME}" yay -S --noconfirm --needed "$pkg"; then
        echo "FAILED: $pkg" | tee -a "$AUR_FAIL"
    fi
done

# Убираем временный NOPASSWD
rm -f /etc/sudoers.d/99-temp-nopasswd

# ── mkinitcpio: переносная система ─────────────────────────────────────────
sed -i '/^HOOKS=/c\HOOKS=(base udev block keyboard autodetect microcode modconf kms keymap consolefont filesystems fsck grub-btrfs-overlayfs)' /etc/mkinitcpio.conf
sed -i '/^MODULES=/c\MODULES=(usb_storage uas)' /etc/mkinitcpio.conf

# NVIDIA modeset для Wayland
echo "options nvidia_drm modeset=1" > /etc/modprobe.d/nvidia_drm.conf

mkinitcpio -P

# GRUB --removable
grub-install --target=x86_64-efi --efi-directory=/boot/efi --removable --recheck
grub-mkconfig -o /boot/grub/grub.cfg

# SDDM: Wayland greeter + предвыбор сессии Plasma Wayland
mkdir -p /etc/sddm.conf.d
cat > /etc/sddm.conf.d/10-wayland.conf <<"SDDM"
[General]
DisplayServer=wayland
SDDM

mkdir -p /var/lib/sddm
cat > /var/lib/sddm/state.conf <<STATE
[Last]
Session=/usr/share/wayland-sessions/plasmawayland.desktop
User=${USERNAME}
STATE
chown -R sddm:sddm /var/lib/sddm 2>/dev/null || true

# Службы
systemctl enable NetworkManager
systemctl enable bluetooth
systemctl enable sddm
systemctl enable snapper-timeline.timer
systemctl enable snapper-cleanup.timer
systemctl enable grub-btrfsd
systemctl enable fstrim.timer
systemctl enable btrfs-scrub.timer
systemctl enable systemd-timesyncd

# Snapper
snapper -c root create-config / || true

# sysctl против потери данных при отключении питания
cat > /etc/sysctl.d/99-dirty.conf <<"SYSCTL"
vm.dirty_expire_centisecs = 500
vm.dirty_writeback_centisecs = 100
SYSCTL

# udev: отключение кэша записи USB-дисков
cat > /etc/udev/rules.d/99-usb-nocache.rules <<"UDEV"
ACTION=="add|change", SUBSYSTEM=="block", KERNEL=="sd[a-z]", RUN+="/usr/bin/hdparm -W 0 /dev/%k"
UDEV

# Пример NTFS
cat >> /etc/fstab <<"FSTAB"

# Primer NTFS (zamenite UUID i uid):
# UUID=XXXX-XXXX /mnt/ntfs ntfs3 defaults,uid=1000,gid=1000,umask=022 0 0
FSTAB

echo "CHROOT_OK" > /tmp/chroot_status
CHROOT
info "Nastroika v chroot zavershena uspeshno."

if [[ -s /mnt/tmp/aur_failures.log ]]; then
    warn "Nekotorye AUR-pakety ne ustanovilis (sm. /tmp/aur_failures.log v sisteme):"
    cat /mnt/tmp/aur_failures.log | tee -a "$LOG"
fi

# ── Завершение ─────────────────────────────────────────────────────────────
step "Zavershenie ustanovki"

umount -R /mnt
swapoff "$SWAP_PART" 2>/dev/null || true

info "Ustanovka zavershena."
info "Perezagruzites i vyberite vneshnii SSD v UEFI-zagruzchike."
info "Secure Boot dolzhen byt OTKLYUCHEN na vseh celevyh mashinah."
info "Log: $LOG"