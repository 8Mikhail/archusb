#!/usr/bin/env bash
# install-arch-portable.sh
# Установка Arch Linux на внешний SSD (UEFI) для переносного использования.
# Btrfs + субтомы + Snapper + KDE Plasma Wayland + все GPU + NTFS + Wi-Fi/Bluetooth.
# + Защита от аварийного отключения питания (commit=5, flushoncommit, sysctl, udev).
# Запускать из live-среды Arch Linux в режиме UEFI (Secure Boot отключён).

set -euo pipefail

# ── Цвета и логирование ────────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
LOG="/tmp/arch-install-$(date +%Y%m%d-%H%M%S).log"

info()  { echo -e "${GREEN}[INFO]${NC} $*" | tee -a "$LOG"; }
warn()  { echo -e "${YELLOW}[WARN]${NC} $*" | tee -a "$LOG"; }
error() { echo -e "${RED}[ERROR]${NC} $*" | tee -a "$LOG" >&2; exit 1; }
step()  { echo -e "\n${BLUE}━━━ $* ━━━${NC}" | tee -a "$LOG"; }

# ── Проверки окружения ─────────────────────────────────────────────────────
step "Проверка окружения"

[[ $EUID -eq 0 ]] || error "Скрипт нужно запускать от root."
[[ -d /sys/firmware/efi ]] || error "Система загружена не в режиме UEFI. Переносная система требует UEFI."
[[ -d /run/archiso ]] || warn "Не обнаружена live-среда Arch (/run/archiso отсутствует). Продолжаем, но будьте осторожны."

if ! ping -c1 -W3 archlinux.org &>/dev/null; then
    warn "Нет доступа в интернет. Установка пакетов может не удаться."
    read -rp "Продолжить всё равно? (yes/no): " NET_CONFIRM
    [[ "$NET_CONFIRM" == "yes" ]] || error "Отменено пользователем."
fi

# ── Выбор целевого диска ───────────────────────────────────────────────────
step "Доступные блочные устройства"
lsblk -d -o NAME,SIZE,MODEL,TRAN | tee -a "$LOG"
echo
warn "ВНИМАНИЕ: все данные на выбранном диске будут УНИЧТОЖЕНЫ."
read -rp "Введите имя целевого диска (например, sdb или nvme0n1): " DISK_NAME
DISK="/dev/${DISK_NAME}"
[[ -b "$DISK" ]] || error "Устройство $DISK не найдено."

# Проверка, что диск не является корневым
if findmnt -rn -o SOURCE / | grep -q "^${DISK}"; then
    error "Диск $DISK является корневым для текущей live-среды. Выберите другой."
fi

# Показываем ещё раз для подтверждения
lsblk "$DISK" | tee -a "$LOG"
read -rp "Это точно целевой диск? Введите 'yes' для продолжения: " CONFIRM
[[ "$CONFIRM" == "yes" ]] || { info "Отменено."; exit 0; }

# ── Ввод параметров системы ────────────────────────────────────────────────
step "Параметры системы"

read -rp "Имя пользователя: " USERNAME
[[ -n "$USERNAME" ]] || error "Имя пользователя не может быть пустым."
read -rsp "Пароль для $USERNAME: " USERPASS; echo
read -rsp "Пароль для root: " ROOTPASS; echo
read -rp "Часовой пояс (например, Europe/Moscow): " TIMEZONE
[[ -f "/usr/share/zoneinfo/$TIMEZONE" ]] || error "Часовой пояс $TIMEZONE не найден."
read -rp "Имя хоста [arch-portable]: " HOSTNAME
HOSTNAME="${HOSTNAME:-arch-portable}"

export USERNAME USERPASS ROOTPASS TIMEZONE HOSTNAME

# ── Разметка диска ─────────────────────────────────────────────────────────
step "Разметка $DISK (GPT)"

parted -s "$DISK" mklabel gpt
parted -s "$DISK" mkpart ESP fat32 1MiB 1GiB
parted -s "$DISK" set 1 esp on
parted -s "$DISK" mkpart swap linux-swap 1GiB 9GiB
parted -s "$DISK" mkpart root btrfs 9GiB 100%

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
step "Форматирование разделов"

mkfs.fat -F32 "$EFI_PART"
mkswap "$SWAP_PART"
mkfs.btrfs -f "$ROOT_PART"

# ── Создание субтомов Btrfs ────────────────────────────────────────────────
step "Создание субтомов Btrfs"

mount "$ROOT_PART" /mnt
for sv in @ @home @var @snapshots @log @pkg; do
    btrfs subvolume create "/mnt/$sv"
done
umount /mnt

# ── Монтирование с опциями энергозащиты ────────────────────────────────────
step "Монтирование файловых систем"

# commit=5 — фиксировать транзакцию каждые 5 секунд (по умолчанию 30)
# flushoncommit — при каждом commit сбрасывать ВСЕ данные, а не только метаданные
BTRFS_OPTS="compress=zstd,noatime,ssd,discard=async,commit=5,flushoncommit"

mount -o "${BTRFS_OPTS},subvol=@" "$ROOT_PART" /mnt
mkdir -p /mnt/{home,var,.snapshots,var/log,var/cache/pacman/pkg,boot/efi}
mount -o "${BTRFS_OPTS},subvol=@home"      "$ROOT_PART" /mnt/home
mount -o "${BTRFS_OPTS},subvol=@var"       "$ROOT_PART" /mnt/var
mount -o "${BTRFS_OPTS},subvol=@snapshots" "$ROOT_PART" /mnt/.snapshots
mount -o "${BTRFS_OPTS},subvol=@log"       "$ROOT_PART" /mnt/var/log
mount -o "${BTRFS_OPTS},subvol=@pkg"       "$ROOT_PART" /mnt/var/cache/pacman/pkg
mount "$EFI_PART" /mnt/boot/efi
swapon "$SWAP_PART"

# ── Установка базовой системы ──────────────────────────────────────────────
step "Установка пакетов (это может занять время)"

reflector --latest 20 --sort rate --save /etc/pacman.d/mirrorlist 2>/dev/null || warn "reflector не сработал, используются текущие зеркала."

pacstrap -K /mnt \
    base base-devel linux linux-headers linux-firmware \
    btrfs-progs dosfstools grub efibootmgr \
    networkmanager bluez bluez-utils \
    ntfs-3g \
    snapper snap-pac grub-btrfs inotify-tools \
    plasma-meta sddm \
    mesa vulkan-intel vulkan-radeon \
    nvidia-dkms nvidia-utils lib32-nvidia-utils \
    egl-wayland \
    intel-ucode amd-ucode \
    sudo nano vim git reflector \
    man-db man-pages \
    hdparm

# ── Генерация fstab с опциями энергозащиты ─────────────────────────────────
step "Генерация /etc/fstab"

genfstab -U /mnt >> /mnt/etc/fstab

# Добавляем commit=5 и flushoncommit ко всем btrfs-строкам
sed -i '/btrfs/s/compress=zstd/compress=zstd,commit=5,flushoncommit/' /mnt/etc/fstab

cat /mnt/etc/fstab | tee -a "$LOG"

# ── Chroot-настройка ───────────────────────────────────────────────────────
step "Настройка системы в chroot"

arch-chroot /mnt /bin/bash -c '
set -euo pipefail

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
echo "%wheel ALL=(ALL:ALL) ALL" > /etc/sudoers.d/wheel

# ── mkinitcpio: критически важно для переносной системы ────────────────────
sed -i "/^HOOKS=/c\HOOKS=(base udev block keyboard autodetect microcode modconf kms keymap consolefont filesystems fsck grub-btrfs-overlayfs)" /etc/mkinitcpio.conf
sed -i "/^MODULES=/c\MODULES=(usb_storage uas)" /etc/mkinitcpio.conf

# NVIDIA: modeset для Wayland
echo "options nvidia_drm modeset=1" > /etc/modprobe.d/nvidia_drm.conf

mkinitcpio -P

# ── GRUB: --removable для загрузки на любом UEFI ───────────────────────────
grub-install --target=x86_64-efi --efi-directory=/boot/efi --removable --recheck
grub-mkconfig -o /boot/grub/grub.cfg

# ── SDDM: сессия Wayland по умолчанию ──────────────────────────────────────
mkdir -p /etc/sddm.conf.d
cat > /etc/sddm.conf.d/wayland.conf <<"SDDM"
[Autologin]
Session=plasmawayland
SDDM

# ── Службы ─────────────────────────────────────────────────────────────────
systemctl enable NetworkManager
systemctl enable bluetooth
systemctl enable sddm
systemctl enable snapper-timeline.timer
systemctl enable snapper-cleanup.timer
systemctl enable grub-btrfsd
systemctl enable fstrim.timer
systemctl enable btrfs-scrub.timer
systemctl enable systemd-timesyncd

# ── Snapper: конфигурация для корня ────────────────────────────────────────
snapper -c root create-config /

# ── ЗАЩИТА ОТ АВАРИЙНОГО ОТКЛЮЧЕНИЯ ПИТАНИЯ: sysctl ────────────────────────
# Уменьшаем время жизни "грязных" страниц в кэше ядра и интервал пробуждения
# flusher-потоков. Данные быстрее попадают на диск.
cat > /etc/sysctl.d/99-dirty.conf <<"SYSCTL"
vm.dirty_expire_centisecs = 500
vm.dirty_writeback_centisecs = 100
SYSCTL

# ── ЗАЩИТА ОТ АВАРИЙНОГО ОТКЛЮЧЕНИЯ ПИТАНИЯ: udev ──────────────────────────
# Отключаем кэш записи на USB-дисках (если контроллер моста это поддерживает).
# Правило срабатывает при добавлении/изменении устройства sd[a-z].
cat > /etc/udev/rules.d/99-usb-nocache.rules <<"UDEV"
ACTION=="add|change", SUBSYSTEM=="block", KERNEL=="sd[a-z]", RUN+="/usr/bin/hdparm -W 0 /dev/%k"
UDEV

# ── NTFS: комментарий для будущего монтирования ────────────────────────────
cat >> /etc/fstab <<"FSTAB"

# Пример монтирования NTFS-раздела (замените UUID и путь):
# UUID=XXXX-XXXX /mnt/ntfs ntfs3 defaults,uid=1000,gid=1000,umask=022 0 0
FSTAB

echo "CHROOT_OK" > /tmp/chroot_status
' && info "Chroot-настройка завершена успешно." || error "Ошибка в chroot. Проверьте лог: $LOG"

# ── Завершение ─────────────────────────────────────────────────────────────
step "Завершение установки"

info "Размонтирование файловых систем..."
umount -R /mnt
swapoff "$SWAP_PART" 2>/dev/null || true

info "✅ Установка завершена."
info "Перезагрузитесь, выберите внешний SSD в UEFI-загрузчике."
info "Secure Boot на всех целевых машинах должен быть ОТКЛЮЧЁН."
info "Лог установки: $LOG"