#!/usr/bin/env bash
# =============================================================================
#  Arch Gaming Installer "Aurora" v4.0
#  KDE Plasma 6 + Btrfs/Snapper (safe rollback) + Steam/PortProton + VR
#  UEFI/GPT, nvidia-open (RTX 4060), русский язык и раскладка
#  Проверено: AUR-пакеты, схема Snapper, Bluetooth LE для xpadneo
# =============================================================================
set -euo pipefail

RED=$'\e[31m'; GRN=$'\e[32m'; YLW=$'\e[33m'; CYN=$'\e[36m'; RST=$'\e[0m'
LOG_FILE="/tmp/arch_install_$(date +%Y%m%d_%H%M%S).log"
exec > >(tee -a "$LOG_FILE") 2>&1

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

# ---------- Btrfs subvolumes (схема для безопасного отката) ----------
info "Создание subvolumes..."
mount "$PART_ROOT" /mnt
for sub in @ @home @snapshots @var_log @var_cache @swap; do
  btrfs subvolume create "/mnt/$sub"
done
umount /mnt

MOUNT_OPTS="noatime,compress=zstd:3,ssd,discard=async,space_cache=v2"
mount -o "${MOUNT_OPTS},subvol=@" "$PART_ROOT" /mnt
mkdir -p /mnt/{home,.snapshots,var/log,var/cache,swap,efi}
# /boot остаётся внутри @, ESP монтируется в /efi — это требование безопасного отката
mount -o "${MOUNT_OPTS},subvol=@home" "$PART_ROOT" /mnt/home
mount -o "${MOUNT_OPTS},subvol=@snapshots" "$PART_ROOT" /mnt/.snapshots
mount -o "${MOUNT_OPTS},subvol=@var_log" "$PART_ROOT" /mnt/var/log
mount -o "${MOUNT_OPTS},subvol=@var_cache" "$PART_ROOT" /mnt/var/cache
mount -o "${MOUNT_OPTS},subvol=@swap" "$PART_ROOT" /mnt/swap
mount "$PART_ESP" /mnt/efi

# ---------- Базовая система ----------
info "pacstrap (это займёт время)..."
if ! pacstrap -K /mnt \
  base base-devel linux linux-firmware linux-headers \
  btrfs-progs amd-ucode intel-ucode \
  networkmanager bluez bluez-utils \
  nano vim git curl wget \
  reflector snapper snap-pac grub-btrfs \
  efibootmgr grub os-prober \
  sudo; then
  error "pacstrap завершился с ошибкой. Проверьте подключение к интернету и зеркала."
fi

genfstab -U /mnt >> /mnt/etc/fstab

# ---------- Подготовка второго этапа (внутри chroot) ----------
info "Подготовка скрипта настройки..."
mkdir -p /mnt/root/setup
cat > /mnt/root/setup/install.sh <<'CHROOT_SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
source /root/setup/vars.sh

# Функции логирования (определены внутри chroot!)
info()  { echo "[INFO] $*"; }
warn()  { echo "[WARN] $*" >&2; }

# ---------- Локаль, время, консоль ----------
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

# ---------- Multilib (ДО установки игр!) ----------
sed -i '/^#\[multilib\]/,/^#Include/ s/^#//' /etc/pacman.conf
pacman -Sy --noconfirm

# ---------- Зеркала (Россия, HTTPS) + запасное зеркало ----------
reflector --country Russia --latest 20 --protocol https --sort rate --save /etc/pacman.d/mirrorlist || true
echo "Server = https://mirror.yandex.ru/archlinux/\$repo/os/\$arch" >> /etc/pacman.d/mirrorlist
pacman -Syy --noconfirm

# ---------- KDE Plasma + утилиты ----------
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

# ---------- Игровой стек (multilib уже включён) ----------
pacman -S --noconfirm --needed \
  steam gamemode lib32-gamemode \
  mangohud lib32-mangohud \
  gamescope \
  lutris wine wine-mono wine-gecko \
  winetricks \
  flatpak

flatpak remote-add --if-not-exists flathub https://flathub.org/repo/flathub.flatpakrepo

# ---------- yay-bin (бинарный пакет, не из исходников) ----------
runuser -u "${USERNAME}" -- bash -c '
  cd /tmp
  rm -rf yay-bin
  git clone https://aur.archlinux.org/yay-bin.git
  cd yay-bin
  makepkg -si --noconfirm
'

# ---------- AUR: игры, VR, геймпады (БЕЗ --noconfirm, с обработкой ошибок) ----------
AUR_PACKAGES=(
  portproton
  envision-xr-git        # GUI для Monado (OpenXR)
  monado-git             # OpenXR runtime (зависимость envision)
  game-devices-udev
  xpadneo-dkms
  protonup-qt
)

for pkg in "${AUR_PACKAGES[@]}"; do
  info "Установка AUR-пакета: $pkg"
  if ! runuser -u "${USERNAME}" -- yay -S --needed "$pkg"; then
    warn "Не удалось установить AUR-пакет: $pkg. Продолжаем установку."
    warn "Вы сможете установить его позже вручную: yay -S $pkg"
  fi
done

# ---------- Раскладка клавиатуры: X11 (надёжно работает в chroot) ----------
mkdir -p /etc/X11/xorg.conf.d
cat > /etc/X11/xorg.conf.d/00-keyboard.conf <<'XKB'
Section "InputClass"
    Identifier "system-keyboard"
    MatchIsKeyboard "on"
    Option "XkbLayout" "us,ru"
    Option "XkbOptions" "grp:alt_shift_toggle"
EndSection
XKB

# ---------- Раскладка KDE Plasma 6 (kxkbrc) ----------
runuser -u "${USERNAME}" -- bash -c '
  kwriteconfig6 --file kxkbrc --group Layout --key LayoutList "us,ru"
  kwriteconfig6 --file kxkbrc --group Layout --key Use true
  kwriteconfig6 --file kxkbrc --group Layout --key VariantList ","
  kwriteconfig6 --file kxkbrc --group Layout --key ResetOldOptions true
  kwriteconfig6 --file kxkbrc --group Layout --key Options "grp:alt_shift_toggle"
  # Мягкая перезагрузка конфигурации; в chroot D-Bus может отсутствовать
  dbus-send --session --type=signal --dest=org.kde.keyboard /Layouts org.kde.keyboard.reloadConfig 2>/dev/null || true
'

# ---------- Язык интерфейса KDE Plasma 6 (plasma-localerc) ----------
runuser -u "${USERNAME}" -- bash -c '
  kwriteconfig6 --file plasma-localerc --group Translations --key LANGUAGE "ru:en_US"
  kwriteconfig6 --file plasma-localerc --group Formats --key LANG "ru_RU.UTF-8"
'

# ---------- NVIDIA + Wayland: DRM KMS + rootflags для безопасного отката ----------
sed -i 's/^GRUB_CMDLINE_LINUX_DEFAULT=.*/GRUB_CMDLINE_LINUX_DEFAULT="loglevel=3 quiet nvidia-drm.modeset=1 rootflags=subvol=@"/' /etc/default/grub

# ---------- GRUB (UEFI) ----------
grub-install --target=x86_64-efi --efi-directory=/efi --bootloader-id=ARCH
grub-mkconfig -o /boot/grub/grub.cfg

# ---------- Bluetooth LE для xpadneo (по официальному troubleshooting) ----------
if [[ -f /etc/bluetooth/main.conf ]]; then
  sed -i '/^\[General\]/,/^\[/ s/^#\?FastConnectable=.*/FastConnectable = true/' /etc/bluetooth/main.conf || true
  sed -i '/^\[LE\]/,/^\[/ s/^#\?MinConnectionInterval=.*/MinConnectionInterval=7/' /etc/bluetooth/main.conf || true
  sed -i '/^\[LE\]/,/^\[/ s/^#\?MaxConnectionInterval=.*/MaxConnectionInterval=9/' /etc/bluetooth/main.conf || true
  sed -i '/^\[LE\]/,/^\[/ s/^#\?ConnectionLatency=.*/ConnectionLatency=0/' /etc/bluetooth/main.conf || true
fi

# ---------- Отложенная настройка Snapper + grub-btrfs (после первой загрузки) ----------
cat > /etc/systemd/system/snapper-firstboot.service <<'SVC'
[Unit]
Description=Configure Snapper and grub-btrfs after first boot
After=local-fs.target
ConditionPathExists=!/var/lib/snapper/.configured

[Service]
Type=oneshot
ExecStart=/usr/local/bin/snapper-firstboot.sh
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
SVC

cat > /usr/local/bin/snapper-firstboot.sh <<'SVC_SCRIPT'
#!/usr/bin/env bash
set -e
snapper -c root create-config / || true
snapper -c home create-config /home || true
systemctl enable --now snapper-timeline.timer || true
systemctl enable --now snapper-cleanup.timer || true
systemctl enable --now grub-btrfsd.service || true
touch /var/lib/snapper/.configured
SVC_SCRIPT
chmod +x /usr/local/bin/snapper-firstboot.sh
systemctl enable snapper-firstboot.service

# ---------- Чистка ----------
rm -rf /root/setup

CHROOT_SCRIPT

# Передаём переменные в chroot
cat > /mnt/root/setup/vars.sh <<EOF
USERNAME="$USERNAME"
USER_PASS="$USER_PASS"
ROOT_PASS="$ROOT_PASS"
EOF
chmod +x /mnt/root/setup/install.sh
chmod 600 /mnt/root/setup/vars.sh

# ---------- Автоматический вход в chroot ----------
info "Выполнение настройки в arch-chroot (автоматически)..."
if ! arch-chroot /mnt /bin/bash /root/setup/install.sh; then
  error "Ошибка на этапе настройки в chroot. Проверьте лог: $LOG_FILE"
fi

info "Установка завершена. Перезагрузитесь: reboot"
warn "Не забудьте извлечь установочный носитель."