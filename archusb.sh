#!/usr/bin/env bash
# =============================================================================
#  Arch Gaming Installer — KDE Plasma + Btrfs/Snapper + Steam/PortProton + VR
#  UEFI/GPT, Btrfs subvolumes, nvidia-open (RTX 4060), русский язык и раскладка
#  Запуск из Live CD Arch Linux в UEFI-режиме (CSM выключен)
# =============================================================================

set -euo pipefail

RED=$'\e[31m'; GRN=$'\e[32m'; YLW=$'\e[33m'; CYN=$'\e[36m'; RST=$'\e[0m'
info()  { echo -e "${CYN}[INFO]${RST} $*"; }
warn()  { echo -e "${YLW}[WARN]${RST} $*"; }
error() { echo -e "${RED}[ERROR]${RST} $*" >&2; exit 1; }

# ---------- Проверки окружения ----------
[[ $EUID -eq 0 ]] || error "Запустите скрипт от root (Live CD)."
[[ -d /sys/firmware/efi ]] || error "Система загружена не в UEFI. Включите UEFI, отключите CSM."
ping -c1 -W3 archlinux.org &>/dev/null || warn "Интернет не отвечает. Убедитесь, что сеть настроена (iwctl / nmcli)."

# ---------- Ввод данных ----------
echo
info "Доступные диски:"
lsblk -d -o NAME,SIZE,MODEL,TYPE | grep -E 'disk|NAME'
echo
read -rp "Диск для УДАЛЕНИЯ всех данных (например, sda или nvme0n1): " DISK
DISK="/dev/${DISK#/dev/}"
[[ -b "$DISK" ]] || error "Устройство $DISK не найдено."
warn "ВСЕ ДАННЫЕ НА $DISK БУДУТ УНИЧТОЖЕНЫ!"
read -rp "Введите YES заглавными, чтобы продолжить: " CONFIRM
[[ "$CONFIRM" == "YES" ]] || error "Отменено."

read -rp "Имя пользователя (латиница, без пробелов): " USERNAME
[[ "$USERNAME" =~ ^[a-z_][a-z0-9_-]*$ ]] || error "Некорректное имя пользователя."
read -rsp "Пароль пользователя $USERNAME: " USER_PASS; echo
read -rsp "Повторите пароль пользователя: " USER_PASS2; echo
[[ "$USER_PASS" == "$USER_PASS2" ]] || error "Пароли не совпадают."
read -rsp "Пароль root: " ROOT_PASS; echo
read -rsp "Повторите пароль root: " ROOT_PASS2; echo
[[ "$ROOT_PASS" == "$ROOT_PASS2" ]] || error "Пароли root не совпадают."

# ---------- Разметка (GPT / UEFI) ----------
info "Разметка $DISK..."
parted -s "$DISK" mklabel gpt
parted -s "$DISK" mkpart ESP fat32 1MiB 512MiB
parted -s "$DISK" set 1 esp on
parted -s "$DISK" mkpart primary btrfs 512MiB 100%

if [[ "$DISK" == *"nvme"* ]]; then
  PART_ESP="${DISK}p1"; PART_ROOT="${DISK}p2"
else
  PART_ESP="${DISK}1";  PART_ROOT="${DISK}2"
fi

info "Форматирование ESP и Btrfs..."
mkfs.fat -F32 -n ESP "$PART_ESP"
mkfs.btrfs -f -L ARCH "$PART_ROOT"

# ---------- Btrfs subvolumes ----------
info "Создание subvolumes..."
mount "$PART_ROOT" /mnt
for sub in @ @home @snapshots @var_log @var_cache @swap; do
  btrfs subvolume create "/mnt/$sub"
done
umount /mnt

MOUNT_OPTS="noatime,compress=zstd:3,ssd,discard=async,space_cache=v2"
mount -o "${MOUNT_OPTS},subvol=@" "$PART_ROOT" /mnt
mkdir -p /mnt/{home,.snapshots,var/log,var/cache,swap,efi}
mount -o "${MOUNT_OPTS},subvol=@home" "$PART_ROOT" /mnt/home
mount -o "${MOUNT_OPTS},subvol=@snapshots" "$PART_ROOT" /mnt/.snapshots
mount -o "${MOUNT_OPTS},subvol=@var_log" "$PART_ROOT" /mnt/var/log
mount -o "${MOUNT_OPTS},subvol=@var_cache" "$PART_ROOT" /mnt/var/cache
mount -o "${MOUNT_OPTS},subvol=@swap" "$PART_ROOT" /mnt/swap
mount "$PART_ESP" /mnt/efi

# ---------- Базовая система ----------
info "pacstrap..."
pacstrap -K /mnt \
  base base-devel linux linux-firmware linux-headers \
  btrfs-progs amd-ucode intel-ucode \
  networkmanager bluez bluez-utils \
  nano vim git curl wget \
  reflector snapper snap-pac \
  efibootmgr grub os-prober \
  sudo

genfstab -U /mnt >> /mnt/etc/fstab

# ---------- Передача переменных в chroot ----------
mkdir -p /mnt/tmp/install
cat > /mnt/tmp/install/vars.sh <<EOF
USERNAME="$USERNAME"
USER_PASS="$USER_PASS"
ROOT_PASS="$ROOT_PASS"
EOF
chmod 600 /mnt/tmp/install/vars.sh

# ---------- arch-chroot ----------
info "Настройка в arch-chroot..."
arch-chroot /mnt /bin/bash -euo pipefail <<'CHROOT'
source /tmp/install/vars.sh

# ---------- Часовой пояс и локаль ----------
ln -sf /usr/share/zoneinfo/Asia/Novokuznetsk /etc/localtime
hwclock --systohc

sed -i 's/^#ru_RU.UTF-8 UTF-8/ru_RU.UTF-8 UTF-8/' /etc/locale.gen
sed -i 's/^#en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen
locale-gen
echo "LANG=ru_RU.UTF-8" > /etc/locale.conf
echo "KEYMAP=ru" > /etc/vconsole.conf
echo "FONT=cyr-sun16" >> /etc/vconsole.conf

# ---------- Хост ----------
echo "arch-gaming" > /etc/hostname
cat > /etc/hosts <<'HOSTS'
127.0.0.1 localhost
::1       localhost
127.0.1.1 arch-gaming.localdomain arch-gaming
HOSTS

# ---------- Пользователи ----------
echo "root:${ROOT_PASS}" | chpasswd
useradd -m -G wheel -s /bin/bash "${USERNAME}"
echo "${USERNAME}:${USER_PASS}" | chpasswd
sed -i 's/^# %wheel ALL=(ALL:ALL) ALL/%wheel ALL=(ALL:ALL) ALL/' /etc/sudoers

# ---------- Multilib (до установки игр!) ----------
sed -i '/^#\[multilib\]/,/^#Include/ s/^#//' /etc/pacman.conf
pacman -Sy --noconfirm

# ---------- Зеркала (Россия, HTTPS, быстрые) ----------
reflector --country Russia --latest 20 --protocol https --sort rate --save /etc/pacman.d/mirrorlist
pacman -Syy --noconfirm

# ---------- KDE Plasma + базовые утилиты ----------
pacman -S --noconfirm --needed \
  plasma-meta sddm kde-applications \
  konsole dolphin \
  networkmanager plasma-nm \
  bluez bluez-utils bluedevil \
  pipewire pipewire-pulse wireplumber \
  noto-fonts noto-fonts-cjk noto-fonts-emoji

systemctl enable sddm NetworkManager bluetooth

# ---------- NVIDIA (RTX 4060 = Ada Lovelace → nvidia-open) ----------
pacman -S --noconfirm --needed \
  nvidia-open nvidia-utils lib32-nvidia-utils \
  nvidia-settings \
  mesa lib32-mesa \
  vulkan-radeon lib32-vulkan-radeon \
  vulkan-intel lib32-vulkan-intel \
  vulkan-tools

# ---------- Игровой стек (официальные репозитории) ----------
pacman -S --noconfirm --needed \
  steam gamemode lib32-gamemode \
  mangohud lib32-mangohud \
  gamescope \
  lutris wine wine-mono wine-gecko \
  winetricks \
  flatpak

flatpak remote-add --if-not-exists flathub https://flathub.org/repo/flathub.flatpakrepo

# ---------- yay (от пользователя, не от root) ----------
runuser -u "${USERNAME}" -- bash -c '
  cd /tmp
  rm -rf yay
  git clone https://aur.archlinux.org/yay.git
  cd yay
  makepkg -si --noconfirm
'

# ---------- AUR: игры, VR, геймпады ----------
runuser -u "${USERNAME}" -- yay -S --noconfirm --needed \
  portproton \
  monado \
  envision-xr-git \
  game-devices-udev \
  xpadneo-dkms \
  protonup-qt

# ---------- Snapper (снимки Btrfs) ----------
snapper -c root create-config /
snapper -c home create-config /home
systemctl enable --now snapper-timeline.timer
systemctl enable --now snapper-cleanup.timer

# ---------- Раскладка клавиатуры RU/EN в KDE ----------
# Системный уровень (X11/Wayland)
localectl set-x11-keymap "us,ru" pc105 "" grp:alt_shift_toggle
# KDE Plasma 6: добавляем русскую раскладку в настройки пользователя
runuser -u "${USERNAME}" -- bash -c '
  kwriteconfig6 --file kxkbrc --group Layout --key LayoutList "us,ru"
  kwriteconfig6 --file kxkbrc --group Layout --key Use true
  kwriteconfig6 --file kxkbrc --group Layout --key VariantList ","
  kwriteconfig6 --file kxkbrc --group Layout --key Options "grp:alt_shift_toggle"
'

# ---------- Загрузчик GRUB (UEFI) ----------
grub-install --target=x86_64-efi --efi-directory=/efi --bootloader-id=ARCH
grub-mkconfig -o /boot/grub/grub.cfg

# ---------- Чистка временных файлов ----------
rm -rf /tmp/install

CHROOT

info "Готово. Перезагрузитесь: reboot"
warn "Не забудьте извлечь установочный носитель."