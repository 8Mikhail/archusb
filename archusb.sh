#!/usr/bin/env bash
# =============================================================================
#  Arch Gaming Installer "Aurora" v7.2
#  KDE Plasma + Btrfs/Snapper + Steam/PortProton + VR + CUDA + русский
#  Пакеты: krita, onlyoffice-bin, yandex-music, obs-studio, vlc, discord,
#          telegram-desktop, cuda, wivrn-dashboard, monado, portproton и др.
#  Запуск из Live CD Arch Linux в UEFI-режиме (CSM выключен)
# =============================================================================
set -euo pipefail

# ---------- Немедленная русификация консоли ----------
loadkeys ru 2>/dev/null || true
setfont cyr-sun16 2>/dev/null || true

RED=$'\e[31m'; GRN=$'\e[32m'; YLW=$'\e[33m'; CYN=$'\e[36m'; RST=$'\e[0m'
LOG_FILE="/tmp/arch_install_$(date +%Y%m%d_%H%M%S).log"
exec > >(tee -a "$LOG_FILE") 2>&1

info()  { echo -e "${CYN}[INFO]${RST} $*"; }
warn()  { echo -e "${YLW}[WARN]${RST} $*"; }
error() { echo -e "${RED}[ERROR]${RST} $*" >&2; exit 1; }

# ---------- Проверки окружения ----------
[[ $EUID -eq 0 ]] || error "Запустите скрипт от root (Live CD)."
[[ -d /sys/firmware/efi ]] || error "Система загружена не в UEFI. Включите UEFI, отключите CSM."
ping -c1 -W3 archlinux.org &>/dev/null || warn "Интернет не отвечает. Проверьте сеть (iwctl / nmcli)."

# ---------- Ввод данных ----------
echo
info "Доступные диски:"
lsblk -d -o NAME,SIZE,MODEL,TYPE | grep -E 'disk|NAME'
echo
read -rp "Диск для УДАЛЕНИЯ всех данных (sda / nvme0n1): " DISK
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

# ---------- Оптимизация зеркал Live CD ----------
if command -v reflector &>/dev/null; then
  info "Оптимизация зеркал Live CD (до 20 сек)..."
  timeout 20 reflector --country Russia --latest 15 --protocol https --sort rate \
    --save /etc/pacman.d/mirrorlist 2>/dev/null || true
  grep -q 'mirror.yandex.ru' /etc/pacman.d/mirrorlist 2>/dev/null || \
    echo "Server = https://mirror.yandex.ru/archlinux/\$repo/os/\$arch" >> /etc/pacman.d/mirrorlist
  pacman -Syy --noconfirm 2>/dev/null || true
fi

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
info "pacstrap (может занять 5–15 минут)..."
if ! pacstrap -K /mnt \
  base base-devel linux linux-firmware linux-headers \
  btrfs-progs amd-ucode intel-ucode \
  networkmanager bluez bluez-utils \
  nano vim git curl wget \
  reflector snapper snap-pac grub-btrfs \
  efibootmgr grub os-prober \
  sudo; then
  error "pacstrap завершился с ошибкой. Проверьте интернет и зеркала."
fi

genfstab -U /mnt >> /mnt/etc/fstab

# ---------- Ускорение загрузки пакетов ----------
sed -i 's/^#ParallelDownloads.*/ParallelDownloads = 10/' /mnt/etc/pacman.conf || true

# =============================================================================
#  ГЕНЕРАЦИЯ /mnt/continue.sh (chroot-этап)
# =============================================================================
info "Генерация /mnt/continue.sh..."
{
  echo '#!/usr/bin/env bash'
  echo 'set -euo pipefail'
  echo 'info()  { echo "[INFO] $*"; }'
  echo 'warn()  { echo "[WARN] $*" >&2; }'
  printf 'USERNAME=%q\n' "$USERNAME"
  printf 'USER_PASS=%q\n' "$USER_PASS"
  printf 'ROOT_PASS=%q\n' "$ROOT_PASS"
  cat <<'BODY'

# ---------- Локаль, время, консоль (РУССКИЙ) ----------
ln -sf /usr/share/zoneinfo/Asia/Novokuznetsk /etc/localtime
hwclock --systohc
sed -i 's/^#ru_RU.UTF-8 UTF-8/ru_RU.UTF-8 UTF-8/' /etc/locale.gen
sed -i 's/^#en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen
locale-gen
echo "LANG=ru_RU.UTF-8" > /etc/locale.conf
cat > /etc/vconsole.conf <<'VCON'
KEYMAP=ru
FONT=cyr-sun16
VCON
mkinitcpio -P

# ---------- Хост ----------
echo "arch-gaming" > /etc/hostname
cat > /etc/hosts <<'HOSTS'
127.0.0.1 localhost
::1       localhost
127.0.1.1 arch-gaming.localdomain arch-gaming
HOSTS

# ---------- Пользователи ----------
echo "root:${ROOT_PASS}" | chpasswd
if ! id -u "${USERNAME}" &>/dev/null; then
  useradd -m -G wheel -s /bin/bash "${USERNAME}"
fi
echo "${USERNAME}:${USER_PASS}" | chpasswd
sed -i 's/^# %wheel ALL=(ALL:ALL) ALL/%wheel ALL=(ALL:ALL) ALL/' /etc/sudoers

# ---------- Multilib ----------
sed -i '/^#\[multilib\]/,/^#Include/ s/^#//' /etc/pacman.conf
grep -q '^\[multilib\]' /etc/pacman.conf || { echo "multilib не включён"; exit 1; }

# ---------- Зеркала: Россия + мировые резерв ----------
timeout 25 reflector --country Russia --latest 15 --protocol https --sort rate \
  --save /etc/pacman.d/mirrorlist 2>/dev/null || {
  echo "reflector не сработал — записываю fallback"
  cat > /etc/pacman.d/mirrorlist <<'FALLBACK'
Server = https://mirror.yandex.ru/archlinux/$repo/os/$arch
FALLBACK
}
grep -q 'mirror.yandex.ru' /etc/pacman.d/mirrorlist || \
  echo "Server = https://mirror.yandex.ru/archlinux/\$repo/os/\$arch" >> /etc/pacman.d/mirrorlist
cat >> /etc/pacman.d/mirrorlist <<'WORLD'

# --- Мировые зеркала (резерв) ---
Server = https://mirror.rackspace.com/archlinux/$repo/os/$arch
Server = https://mirrors.kernel.org/archlinux/$repo/os/$arch
WORLD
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

# ---------- NVIDIA RTX 4060 (Ada → nvidia-open) ----------
pacman -S --noconfirm --needed \
  nvidia-open nvidia-utils lib32-nvidia-utils \
  nvidia-settings \
  mesa lib32-mesa \
  vulkan-radeon lib32-vulkan-radeon \
  vulkan-intel lib32-vulkan-intel \
  vulkan-tools

# ---------- Игровой стек ----------
pacman -S --noconfirm --needed \
  steam gamemode lib32-gamemode \
  mangohud lib32-mangohud \
  gamescope \
  lutris wine wine-mono wine-gecko \
  winetricks \
  flatpak

flatpak remote-add --if-not-exists flathub https://flathub.org/repo/flathub.flatpakrepo

# ---------- Медиа, связь, графика, CUDA ----------
pacman -S --noconfirm --needed \
  obs-studio vlc discord telegram-desktop cuda krita

# ---------- Инструменты бэкапов и SDDM ----------
pacman -S --noconfirm --needed \
  inotify-tools sddm-kcm

# ---------- Настройка окружения CUDA ----------
cat > /etc/profile.d/cuda.sh <<'CUDA'
export CUDA_PATH=/opt/cuda
export PATH=/opt/cuda/bin:$PATH
CUDA
chmod 644 /etc/profile.d/cuda.sh

# ---------- Временный NOPASSWD для сборки AUR ----------
echo "${USERNAME} ALL=(ALL) NOPASSWD: ALL" > /etc/sudoers.d/99-install-temp
chmod 440 /etc/sudoers.d/99-install-temp

# ---------- yay-bin ----------
if ! command -v yay &>/dev/null; then
  info "Сборка yay-bin..."
  if ! runuser -u "${USERNAME}" -- bash -c '
    cd /tmp && rm -rf yay-bin
    git clone https://aur.archlinux.org/yay-bin.git
    cd yay-bin && makepkg -si --noconfirm
  ' </dev/null; then
    warn "yay-bin не установлен — AUR-пакеты пропущены"
  fi
fi

# ---------- AUR-пакеты ----------
if command -v yay &>/dev/null; then
  AUR_PACKAGES=(
    portproton
    monado
    envision-xr-git
    wivrn-dashboard
    game-devices-udev
    xpadneo-dkms
    protonup-qt
    onlyoffice-bin
    yandex-music
  )
  AUR_FAILED=()
  for pkg in "${AUR_PACKAGES[@]}"; do
    info "AUR: $pkg"
    if ! runuser -u "${USERNAME}" -- yay -S --noconfirm --needed "$pkg" </dev/null; then
      warn "Не удалось: $pkg (доустановить: yay -S $pkg)"
      AUR_FAILED+=("$pkg")
    fi
  done
  [[ ${#AUR_FAILED[@]} -gt 0 ]] && warn "Не установлены: ${AUR_FAILED[*]}"
fi

rm -f /etc/sudoers.d/99-install-temp

# ---------- Клавиатура X11 (RU/EN) ----------
mkdir -p /etc/X11/xorg.conf.d
cat > /etc/X11/xorg.conf.d/00-keyboard.conf <<'XKB'
Section "InputClass"
    Identifier "system-keyboard"
    MatchIsKeyboard "on"
    Option "XkbLayout" "us,ru"
    Option "XkbOptions" "grp:alt_shift_toggle"
EndSection
XKB

# ---------- KDE: раскладка + русский интерфейс ----------
runuser -u "${USERNAME}" -- bash -c '
  kwriteconfig6 --file kxkbrc --group Layout --key LayoutList "us,ru"
  kwriteconfig6 --file kxkbrc --group Layout --key Use true
  kwriteconfig6 --file kxkbrc --group Layout --key VariantList ","
  kwriteconfig6 --file kxkbrc --group Layout --key Options "grp:alt_shift_toggle"
  kwriteconfig6 --file plasma-localerc --group Translations --key LANGUAGE "ru:en_US"
  kwriteconfig6 --file plasma-localerc --group Formats --key LANG "ru_RU.UTF-8"
'

# ---------- NVIDIA + Wayland: DRM KMS ----------
sed -i 's/^GRUB_CMDLINE_LINUX_DEFAULT=.*/GRUB_CMDLINE_LINUX_DEFAULT="loglevel=3 quiet nvidia-drm.modeset=1"/' /etc/default/grub

# ---------- GRUB (UEFI) ----------
grub-install --target=x86_64-efi --efi-directory=/efi --bootloader-id=ARCH
grub-mkconfig -o /boot/grub/grub.cfg

# ---------- Bluetooth LE (геймпады) ----------
if [[ -f /etc/bluetooth/main.conf ]]; then
  sed -i '/^\[LE\]/,/^\[/ s/^#\?MinConnectionInterval=.*/MinConnectionInterval=7/' /etc/bluetooth/main.conf || true
  sed -i '/^\[LE\]/,/^\[/ s/^#\?MaxConnectionInterval=.*/MaxConnectionInterval=9/' /etc/bluetooth/main.conf || true
  sed -i '/^\[LE\]/,/^\[/ s/^#\?ConnectionLatency=.*/ConnectionLatency=0/' /etc/bluetooth/main.conf || true
fi

# ---------- continue2.sh (настройка Snapper после 1-й загрузки) ----------
{
  echo '#!/usr/bin/env bash'
  echo 'set -euo pipefail'
  echo 'info() { echo "[INFO] $*"; }'
  echo 'warn() { echo "[WARN] $*" >&2; }'
  printf 'USER_NAME=%q\n' "${USERNAME}"
  cat <<'CONTINUE2'

# Проверяем и создаём конфиг root (безопасно для уже смонтированного @snapshots)
if ! snapper list-configs 2>/dev/null | grep -q '^root[[:space:]]'; then
  info "Создание конфигурации Snapper для root..."
  umount /.snapshots 2>/dev/null || true
  rmdir /.snapshots 2>/dev/null || true
  snapper -c root create-config / || true
  btrfs subvolume delete /.snapshots 2>/dev/null || true
  mkdir -p /.snapshots
  mount -a || true
else
  info "Конфигурация Snapper для root уже существует."
fi

# Проверяем и создаём конфиг home
if ! snapper list-configs 2>/dev/null | grep -q '^home[[:space:]]'; then
  info "Создание конфигурации Snapper для home..."
  snapper -c home create-config /home || true
else
  info "Конфигурация Snapper для home уже существует."
fi

chmod 750 /.snapshots 2>/dev/null || true

systemctl enable --now snapper-timeline.timer || true
systemctl enable --now snapper-cleanup.timer || true
systemctl enable --now grub-btrfsd.service || true

mkdir -p /var/lib/snapper
touch /var/lib/snapper/.configured

# Обновляем меню GRUB, чтобы появились снапшоты
grub-mkconfig -o /boot/grub/grub.cfg || true

# Отключаем временный сервис и удаляем этот скрипт
systemctl disable snapper-firstboot.service 2>/dev/null || true
rm -f "/home/${USER_NAME}/continue2.sh"

info "Snapper настроен. Снапшоты добавлены в меню GRUB."
CONTINUE2
} > "/home/${USERNAME}/continue2.sh"

chmod 755 "/home/${USERNAME}/continue2.sh"
chown "${USERNAME}:${USERNAME}" "/home/${USERNAME}/continue2.sh"

# ---------- systemd-сервис для автозапуска continue2.sh ----------
cat > /etc/systemd/system/snapper-firstboot.service <<SVC
[Unit]
Description=Run continue2.sh (Snapper setup) after first boot
After=local-fs.target
ConditionPathExists=/home/${USERNAME}/continue2.sh
ConditionPathExists=!/var/lib/snapper/.configured

[Service]
Type=oneshot
ExecStart=/home/${USERNAME}/continue2.sh
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
SVC

systemctl enable snapper-firstboot.service

echo ""
echo "=========================================="
echo "  CHROOT-ЭТАП ЗАВЕРШЁН УСПЕШНО"
echo "=========================================="
BODY
} > /mnt/continue.sh

chmod 700 /mnt/continue.sh

# =============================================================================
#  ЗАПУСК CHROOT
# =============================================================================
info "Выполнение: arch-chroot /mnt /continue.sh"
if arch-chroot /mnt /continue.sh; then
  rm -f /mnt/continue.sh
  echo
  echo "=================================================="
  echo "  УСТАНОВКА AURORA ЗАВЕРШЕНА. ПЕРЕЗАГРУЗИТЕСЬ"
  echo "=================================================="
  echo "  1. Извлеките Live CD / флешку"
  echo "  2. Введите: reboot"
  echo "  3. При первой загрузке Snapper настроится"
  echo "     автоматически (continue2.sh)."
  echo "=================================================="
else
  error "Сбой в /mnt/continue.sh.
  Отладка:
    1. cat /mnt/continue.sh
    2. arch-chroot /mnt /continue.sh
    3. После успеха: rm -f /mnt/continue.sh
  Напоминание: /mnt/continue.sh содержит пароли!"
fi