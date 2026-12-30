#!/usr/bin/env bash
# =============================================================================
#  Arch Gaming Installer "Aurora" v8.0
#  CachyOS kernel + KDE Plasma + Btrfs/Snapper + NVIDIA + Steam/PortProton
#  WiVRn/Pico 4 + Waywallen + CUDA + DaVinci Resolve + русский язык
#  UEFI/GPT, /boot/efi, efibootmgr "Arch Linux" первым
# =============================================================================
set -euo pipefail

loadkeys ru 2>/dev/null || true
setfont cyr-sun16 2>/dev/null || true

RED=$'\e[31m'; GRN=$'\e[32m'; YLW=$'\e[33m'; CYN=$'\e[36m'; RST=$'\e[0m'
LOG_FILE="/tmp/arch_install_$(date +%Y%m%d_%H%M%S).log"
exec > >(tee -a "$LOG_FILE") 2>&1

info()  { echo -e "${CYN}[INFO]${RST} $*"; }
warn()  { echo -e "${YLW}[WARN]${RST} $*"; }
error() { echo -e "${RED}[ERROR]${RST} $*" >&2; exit 1; }

[[ $EUID -eq 0 ]] || error "Запустите от root (Live CD)."
[[ -d /sys/firmware/efi ]] || error "Нужен UEFI. Включите UEFI, отключите CSM."
ping -c1 -W3 archlinux.org &>/dev/null || warn "Интернет не отвечает (iwctl / nmcli)."

echo; info "Доступные диски:"
lsblk -d -o NAME,SIZE,MODEL,TYPE | grep -E 'disk|NAME'; echo
read -rp "Диск для УДАЛЕНИЯ (sda / nvme0n1): " DISK
DISK="/dev/${DISK#/dev/}"
[[ -b "$DISK" ]] || error "Устройство $DISK не найдено."
warn "ВСЕ ДАННЫЕ НА $DISK БУДУТ УНИЧТОЖЕНЫ!"
read -rp "Введите YES заглавными: " CONFIRM
[[ "$CONFIRM" == "YES" ]] || error "Отменено."

read -rp "Имя пользователя (латиница): " USERNAME
[[ "$USERNAME" =~ ^[a-z_][a-z0-9_-]*$ ]] || error "Некорректное имя."
read -rsp "Пароль $USERNAME: " USER_PASS; echo
read -rsp "Повторите пароль $USERNAME: " USER_PASS2; echo
[[ "$USER_PASS" == "$USER_PASS2" ]] || error "Пароли не совпадают."
read -rsp "Пароль root: " ROOT_PASS; echo
read -rsp "Повторите пароль root: " ROOT_PASS2; echo
[[ "$ROOT_PASS" == "$ROOT_PASS2" ]] || error "Пароли root не совпадают."

# --- зеркала Live CD ---
if command -v reflector &>/dev/null; then
  info "Зеркала Live CD..."
  timeout 25 reflector --country Russia --latest 15 --protocol https --sort rate \
    --save /etc/pacman.d/mirrorlist 2>/dev/null || true
  grep -q 'mirror.yandex.ru' /etc/pacman.d/mirrorlist 2>/dev/null || \
    echo "Server = https://mirror.yandex.ru/archlinux/\$repo/os/\$arch" >> /etc/pacman.d/mirrorlist
  pacman -Syy --noconfirm 2>/dev/null || true
fi

# --- разметка GPT/UEFI ---
info "Разметка $DISK..."
parted -s "$DISK" mklabel gpt
parted -s "$DISK" mkpart ESP fat32 1MiB 512MiB
parted -s "$DISK" set 1 esp on
parted -s "$DISK" mkpart primary btrfs 512MiB 100%
partprobe "$DISK" || true
udevadm settle || true

if [[ "$DISK" == *"nvme"* ]]; then
  PART_ESP="${DISK}p1"; PART_ROOT="${DISK}p2"
else
  PART_ESP="${DISK}1";  PART_ROOT="${DISK}2"
fi

mkfs.fat -F32 -n ESP "$PART_ESP"
mkfs.btrfs -f -L ARCH "$PART_ROOT"

# --- Btrfs subvolumes (без отдельного @snapshots) ---
info "Создание subvolumes..."
mount "$PART_ROOT" /mnt
for sub in @ @home @var_log @var_cache @swap; do
  btrfs subvolume create "/mnt/$sub"
done
umount /mnt

MOUNT_OPTS="noatime,compress=zstd:3,ssd,discard=async,space_cache=v2"
mount -o "${MOUNT_OPTS},subvol=@" "$PART_ROOT" /mnt
mkdir -p /mnt/{home,var/log,var/cache,swap,boot/efi}
mount -o "${MOUNT_OPTS},subvol=@home" "$PART_ROOT" /mnt/home
mount -o "${MOUNT_OPTS},subvol=@var_log" "$PART_ROOT" /mnt/var/log
mount -o "${MOUNT_OPTS},subvol=@var_cache" "$PART_ROOT" /mnt/var/cache
mount -o "${MOUNT_OPTS},subvol=@swap" "$PART_ROOT" /mnt/swap
mount "$PART_ESP" /mnt/boot/efi

# --- база (БЕЗ ядра linux — ядро позже из CachyOS) ---
info "pacstrap (база)..."
if ! pacstrap -K /mnt \
  base base-devel sudo \
  btrfs-progs \
  linux-firmware amd-ucode intel-ucode \
  networkmanager bluez bluez-utils \
  nano vim git curl wget \
  reflector snapper snap-pac grub-btrfs inotify-tools \
  efibootmgr grub os-prober; then
  error "pacstrap упал. Проверьте интернет и зеркала."
fi

genfstab -U /mnt >> /mnt/etc/fstab
sed -i 's/^#ParallelDownloads.*/ParallelDownloads = 10/' /mnt/etc/pacman.conf || true

# =============================================================================
#  /mnt/continue.sh — chroot-этап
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
  printf 'DISK=%q\n' "$DISK"
  cat <<'BODY'

# ---------- Локаль, время, консоль ----------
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
usermod -aG input "${USERNAME}" || true

# ---------- Multilib ----------
sed -i '/^#\[multilib\]/,/^#Include/ s/^#//' /etc/pacman.conf
grep -q '^\[multilib\]' /etc/pacman.conf || { echo "multilib не включён"; exit 1; }

# ---------- Зеркала: Россия + мировые резерв ----------
timeout 25 reflector --country Russia --latest 15 --protocol https --sort rate \
  --save /etc/pacman.d/mirrorlist 2>/dev/null || true
grep -q 'mirror.yandex.ru' /etc/pacman.d/mirrorlist || \
  echo "Server = https://mirror.yandex.ru/archlinux/\$repo/os/\$arch" >> /etc/pacman.d/mirrorlist
cat >> /etc/pacman.d/mirrorlist <<'WORLD'

Server = https://mirror.rackspace.com/archlinux/$repo/os/$arch
Server = https://mirrors.kernel.org/archlinux/$repo/os/$arch
WORLD
pacman -Syy --noconfirm

# ---------- Репозиторий CachyOS ----------
if ! grep -q '^\[cachyos' /etc/pacman.conf; then
  info "Подключение CachyOS repo..."
  cd /tmp
  curl -L --fail -o cachyos-repo.tar.xz https://mirror.cachyos.org/cachyos-repo.tar.xz
  tar xf cachyos-repo.tar.xz
  cd cachyos-repo
  yes | ./cachyos-repo.sh || true
  cd /
  rm -rf /tmp/cachyos-repo /tmp/cachyos-repo.tar.xz
fi
grep -q '^\[cachyos' /etc/pacman.conf || { echo "CachyOS repo не настроен"; exit 1; }
pacman -Sy --noconfirm

# ---------- Ядро CachyOS ----------
pacman -S --noconfirm --needed linux-cachyos linux-cachyos-headers
mkinitcpio -P

# ---------- NVIDIA (RTX 4060) + CUDA ----------
pacman -S --noconfirm --needed \
  nvidia-open-dkms nvidia-utils lib32-nvidia-utils \
  nvidia-settings opencl-nvidia cuda \
  mesa lib32-mesa \
  vulkan-radeon lib32-vulkan-radeon \
  vulkan-intel lib32-vulkan-intel vulkan-tools

# ---------- KDE Plasma ----------
pacman -S --noconfirm --needed \
  plasma-meta sddm kde-applications \
  konsole dolphin sddm-kcm \
  networkmanager plasma-nm \
  bluez bluez-utils bluedevil \
  avahi \
  pipewire pipewire-pulse wireplumber \
  noto-fonts noto-fonts-cjk noto-fonts-emoji

systemctl enable sddm NetworkManager bluetooth avahi-daemon

# ---------- Игровой стек ----------
pacman -S --noconfirm --needed \
  steam gamemode lib32-gamemode \
  mangohud lib32-mangohud gamescope \
  lutris wine wine-mono wine-gecko winetricks

# ---------- Приложения и утилиты ----------
pacman -S --noconfirm --needed \
  discord telegram-desktop obs-studio vlc \
  xdotool unrar sshfs gvfs-mtp python-websockets \
  libxcrypt-compat libc++ libc++abi

# ---------- CUDA env ----------
cat > /etc/profile.d/cuda.sh <<'CUDA'
export CUDA_PATH=/opt/cuda
export PATH=/opt/cuda/bin:$PATH
CUDA
chmod 644 /etc/profile.d/cuda.sh

# ---------- Клавиатура X11 ----------
mkdir -p /etc/X11/xorg.conf.d
cat > /etc/X11/xorg.conf.d/00-keyboard.conf <<'XKB'
Section "InputClass"
    Identifier "system-keyboard"
    MatchIsKeyboard "on"
    Option "XkbLayout" "us,ru"
    Option "XkbOptions" "grp:alt_shift_toggle"
EndSection
XKB

# ---------- KDE: раскладка и русский ----------
runuser -u "${USERNAME}" -- env HOME="/home/${USERNAME}" bash -c '
  kwriteconfig6 --file kxkbrc --group Layout --key LayoutList "us,ru"
  kwriteconfig6 --file kxkbrc --group Layout --key Use true
  kwriteconfig6 --file kxkbrc --group Layout --key VariantList ","
  kwriteconfig6 --file kxkbrc --group Layout --key Options "grp:alt_shift_toggle"
  kwriteconfig6 --file plasma-localerc --group Translations --key LANGUAGE "ru:en_US"
  kwriteconfig6 --file plasma-localerc --group Formats --key LANG "ru_RU.UTF-8"
'

# ---------- NVIDIA + Wayland ----------
sed -i 's/^GRUB_CMDLINE_LINUX_DEFAULT=.*/GRUB_CMDLINE_LINUX_DEFAULT="loglevel=3 quiet nvidia-drm.modeset=1"/' /etc/default/grub

# ---------- GRUB (UEFI, /boot/efi) ----------
grub-install --target=x86_64-efi --efi-directory=/boot/efi --bootloader-id=ARCH --recheck
grub-install --target=x86_64-efi --efi-directory=/boot/efi --removable
grub-mkconfig -o /boot/grub/grub.cfg

# ---------- UEFI-запись Arch Linux первой ----------
efibootmgr --create --disk "${DISK}" --part 1 --label "Arch Linux" --loader '\EFI\ARCH\grubx64.efi' || true
NEW_NUM=$(efibootmgr | sed -n 's/^Boot\([0-9A-F]\{4\}\)\* Arch Linux.*/\1/p' | head -1)
if [[ -n "${NEW_NUM}" ]]; then
  REST=$(efibootmgr | sed -n 's/^BootOrder: //p' | tr ',' '\n' | grep -v "^${NEW_NUM}$" | paste -sd, -)
  efibootmgr -o "${NEW_NUM}${REST:+,$REST}" >/dev/null || true
fi

# ---------- Bluetooth LE ----------
if [[ -f /etc/bluetooth/main.conf ]] && ! grep -q '^MinConnectionInterval=' /etc/bluetooth/main.conf; then
  sed -i '/^\[LE\]/a MinConnectionInterval=7\nMaxConnectionInterval=9\nConnectionLatency=0' /etc/bluetooth/main.conf
fi

# ---------- uinput ----------
echo 'KERNEL=="uinput", GROUP="input", MODE="0660", OPTIONS+="static_node=uinput"' > /etc/udev/rules.d/99-uinput.rules

# ---------- OpenXR (WiVRn) ----------
mkdir -p "/home/${USERNAME}/.config/openxr/1"
cat > "/home/${USERNAME}/.config/openxr/1/active_runtime.json" <<'OXR'
{
    "file_format_version": "1.0.0",
    "runtime": {
        "name": "WiVRn",
        "library_path": "/usr/lib/wivrn/libopenxr_wivrn.so"
    }
}
OXR
chown -R "${USERNAME}:${USERNAME}" "/home/${USERNAME}/.config/openxr"
mkdir -p /etc/environment.d
echo 'PRESSURE_VESSEL_IMPORT_OPENXR_1_RUNTIMES=1' > /etc/environment.d/90-wivrn-openxr.conf

# ---------- plasmashell: Vulkan backend ----------
mkdir -p "/home/${USERNAME}/.config/systemd/user/plasma-plasmashell.service.d"
cat > "/home/${USERNAME}/.config/systemd/user/plasma-plasmashell.service.d/override.conf" <<'OVR'
[Service]
Environment=QSG_RHI_BACKEND=vulkan
OVR
chown -R "${USERNAME}:${USERNAME}" "/home/${USERNAME}/.config/systemd"

# ---------- Временный NOPASSWD ----------
echo "${USERNAME} ALL=(ALL) NOPASSWD: ALL" > /etc/sudoers.d/99-install-temp
chmod 440 /etc/sudoers.d/99-install-temp

# ---------- yay-bin ----------
if ! command -v yay &>/dev/null; then
  info "Сборка yay-bin..."
  runuser -u "${USERNAME}" -- env HOME="/home/${USERNAME}" bash -c '
    cd /tmp && rm -rf yay-bin
    git clone https://aur.archlinux.org/yay-bin.git
    cd yay-bin && makepkg -si --noconfirm
  ' </dev/null || warn "yay-bin не установлен"
fi

# ---------- AUR ----------
if command -v yay &>/dev/null; then
  AUR_PACKAGES=(
    portproton
    monado-git
    envision-xr-git
    wivrn-dashboard
    wivrn-server
    waywallen
    waywallen-display
    xr-hardware
    openhmd
    libuvc
    cnmatrix
    lito
    opencomposite-git
    openxr-loader-git
    xrizer-common-git
    xrizer-git
    game-devices-udev
    xpadneo-dkms
    protonup-qt
    onlyoffice-bin
    yandex-music
    yandex-browser
    amneziavpn-bin
    python-gevent-eventemitter
    ttf-ms-fonts
    davinci-resolve
  )
  AUR_FAILED=()
  for pkg in "${AUR_PACKAGES[@]}"; do
    info "AUR: $pkg"
    if ! runuser -u "${USERNAME}" -- env HOME="/home/${USERNAME}" yay -S --noconfirm --needed "$pkg" </dev/null; then
      warn "Не удалось: $pkg"
      AUR_FAILED+=("$pkg")
    fi
  done
  [[ ${#AUR_FAILED[@]} -gt 0 ]] && warn "Не установлены: ${AUR_FAILED[*]}"
fi

rm -f /etc/sudoers.d/99-install-temp

systemctl enable AmneziaVPN.service 2>/dev/null || true

# ---------- Boot-Saviour ----------
curl -L --fail -o /usr/local/sbin/grub-auto-recovery.sh \
  https://raw.githubusercontent.com/BreachFinder777/Boot-Saviour/refs/heads/main/grub-auto-recovery.sh || true
chmod +x /usr/local/sbin/grub-auto-recovery.sh 2>/dev/null || true

# ---------- continue2.sh (первая загрузка: Snapper) ----------
{
  echo '#!/usr/bin/env bash'
  echo 'set -euo pipefail'
  echo 'info() { echo "[INFO] $*"; }'
  echo 'warn() { echo "[WARN] $*" >&2; }'
  printf 'USER_NAME=%q\n' "${USERNAME}"
  cat <<'CONT2'

# root snapshot config
if mountpoint -q /.snapshots 2>/dev/null; then umount /.snapshots || true; fi
if [ -e /.snapshots ]; then
  if btrfs subvolume show /.snapshots &>/dev/null; then
    mv /.snapshots /.snapshots_old
  else
    rm -rf /.snapshots
  fi
fi

if ! snapper list-configs 2>/dev/null | grep -q '^root[[:space:]]'; then
  snapper -c root create-config / || warn "root config"
fi
if ! snapper list-configs 2>/dev/null | grep -q '^home[[:space:]]'; then
  snapper -c home create-config /home || warn "home config"
fi

ROOT_SRC=$(findmnt -no SOURCE /)
ROOT_UUID=$(findmnt -no UUID /)
if ! grep -q ' /.snapshots ' /etc/fstab; then
  echo "UUID=${ROOT_UUID} /.snapshots btrfs rw,noatime,compress=zstd:3,ssd,discard=async,space_cache=v2,subvol=/@/.snapshots 0 0" >> /etc/fstab
  systemctl daemon-reload
fi
mkdir -p /.snapshots
mount -a 2>/dev/null || true
mountpoint -q /.snapshots || mount -o subvol=/@/.snapshots "${ROOT_SRC}" /.snapshots || true
chmod 750 /.snapshots || true

systemctl enable --now snapper-timeline.timer || true
systemctl enable --now snapper-cleanup.timer || true
systemctl enable --now grub-btrfsd.service || true

grub-mkconfig -o /boot/grub/grub.cfg || true

# DNS
systemctl enable systemd-resolved || true
ln -sf /run/systemd/resolve/stub-resolv.conf /etc/resolv.conf || true
systemctl restart systemd-resolved || true

# Boot-Saviour service
if [ -x /usr/local/sbin/grub-auto-recovery.sh ]; then
  /usr/local/sbin/grub-auto-recovery.sh --setup-service || true
fi

systemctl disable snapper-firstboot.service 2>/dev/null || true
rm -f "/home/${USER_NAME}/continue2.sh"

info "Snapper/OpenXR/DNS настроены."
CONT2
} > "/home/${USERNAME}/continue2.sh"
chmod 755 "/home/${USERNAME}/continue2.sh"
chown "${USERNAME}:${USERNAME}" "/home/${USERNAME}/continue2.sh"

cat > /etc/systemd/system/snapper-firstboot.service <<SVC
[Unit]
Description=Run continue2.sh after first boot
After=local-fs.target network-online.target
Wants=network-online.target
ConditionPathExists=/home/${USERNAME}/continue2.sh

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
#  chroot
# =============================================================================
info "Выполнение: arch-chroot /mnt /continue.sh"
if arch-chroot /mnt /continue.sh; then
  rm -f /mnt/continue.sh
  echo
  echo "=================================================="
  echo "  УСТАНОВКА AURORA v8.0 ЗАВЕРШЕНА. REBOOT"
  echo "=================================================="
  echo "  1. Извлеките Live CD"
  echo "  2. reboot"
  echo "  3. При первой загрузке continue2.sh настроит Snapper"
  echo "     и DNS; затем удалится сам."
  echo "  4. Если davinci-resolve не собрался — доустановите:"
  echo "     yay -S davinci-resolve"
  echo "=================================================="
else
  error "Сбой в /mnt/continue.sh. Отладка:
  1. cat /mnt/continue.sh
  2. arch-chroot /mnt /continue.sh
  3. После успеха: rm -f /mnt/continue.sh
  /mnt/continue.sh содержит пароли!"
fi
