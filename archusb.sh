#!/usr/bin/env bash
# ==============================================================================
#  Arch Linux Gaming Installer (Universal / Portable)
#  UEFI + GPT + Btrfs + Snapper + KDE + NVIDIA + Pico 4 + Xbox
#  Работает на любом ПК и с любого USB-порта (внешний SSD)
# ==============================================================================
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
info()  { echo -e "${GREEN}[INFO]${NC} $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC} $*"; }
error() { echo -e "${RED}[ERROR]${NC} $*"; exit 1; }

if [ ! -d /sys/firmware/efi ]; then
    error "Система загружена не в режиме UEFI. Установка невозможна."
fi

setfont cyr-sun16 2>/dev/null || true
loadkeys ru 2>/dev/null || true

for cmd in pacstrap genfstab arch-chroot sgdisk mkfs.btrfs lspci lsusb; do
    command -v "$cmd" >/dev/null || error "Не найдена утилита: $cmd"
done

# --- 1. ВЫБОР ДИСКА ---
info "Доступные диски:"
lsblk -d -o NAME,SIZE,MODEL
echo
read -rp "Введите имя диска для установки (например, sda или nvme0n1): " DISK_NAME
DISK="/dev/${DISK_NAME}"
[ -b "$DISK" ] || error "Диск $DISK не найден."

read -rp "Все данные на $DISK будут УНИЧТОЖЕНЫ. Продолжить? (y/N): " CONFIRM
[[ "$CONFIRM" =~ ^[Yy]$ ]] || { info "Отмена."; exit 0; }

# --- 2. ВВОД ИМЕНИ ПОЛЬЗОВАТЕЛЯ И ПАРОЛЕЙ ---
read -rp "Имя пользователя (строчные буквы, без пробелов): " USERNAME
[[ "$USERNAME" =~ ^[a-z_][a-z0-9_-]*$ ]] || error "Некорректное имя пользователя."

read -rsp "Пароль пользователя $USERNAME: " USER_PASS; echo
read -rsp "Повторите пароль пользователя: " USER_PASS2; echo
[ "$USER_PASS" = "$USER_PASS2" ] || error "Пароли не совпадают."

read -rsp "Пароль root: " ROOT_PASS; echo
read -rsp "Повторите пароль root: " ROOT_PASS2; echo
[ "$ROOT_PASS" = "$ROOT_PASS2" ] || error "Пароли root не совпадают."

# --- 3. РАЗМЕТКА ДИСКА (GPT + UEFI) ---
info "Разметка диска $DISK (GPT)..."
sgdisk --zap-all "$DISK"
sgdisk --clear \
    --new=1:0:+512M --typecode=1:EF00 --change-name=1:"EFI" \
    --new=2:0:0     --typecode=2:8300 --change-name=2:"Arch Linux" \
    "$DISK"
partprobe "$DISK" 2>/dev/null || true

if [[ "$DISK_NAME" == nvme* ]]; then
    EFI_PART="${DISK}p1"; ROOT_PART="${DISK}p2"
else
    EFI_PART="${DISK}1"; ROOT_PART="${DISK}2"
fi

# --- 4. ФОРМАТИРОВАНИЕ ---
info "Форматирование EFI-раздела..."
mkfs.fat -F32 "$EFI_PART"

info "Форматирование корневого раздела в Btrfs..."
mkfs.btrfs -f "$ROOT_PART"

# --- 5. СОЗДАНИЕ САБВОЛЮМОВ BTRFS ---
info "Монтирование Btrfs и создание сабволюмов..."
mount "$ROOT_PART" /mnt
btrfs subvolume create /mnt/@
btrfs subvolume create /mnt/@home
btrfs subvolume create /mnt/@snapshots
btrfs subvolume create /mnt/@var_log
btrfs subvolume create /mnt/@var_cache_pacman
umount /mnt

# --- 6. МОНТИРОВАНИЕ С ПАРАМЕТРАМИ ---
info "Монтирование сабволюмов..."
mount -o noatime,compress=zstd,ssd,space_cache=v2,subvol=@ "$ROOT_PART" /mnt
mkdir -p /mnt/{home,.snapshots,var/log,var/cache/pacman/pkg,efi}
mount -o noatime,compress=zstd,ssd,space_cache=v2,subvol=@home "$ROOT_PART" /mnt/home
mount -o noatime,compress=zstd,ssd,space_cache=v2,subvol=@snapshots "$ROOT_PART" /mnt/.snapshots
mount -o noatime,compress=zstd,ssd,space_cache=v2,subvol=@var_log "$ROOT_PART" /mnt/var/log
mount -o noatime,compress=zstd,ssd,space_cache=v2,subvol=@var_cache_pacman "$ROOT_PART" /mnt/var/cache/pacman/pkg
mount "$EFI_PART" /mnt/efi

# --- 7. ЗЕРКАЛА (РОССИЯ) ---
info "Настройка быстрых зеркал (Россия)..."
cat > /etc/pacman.d/mirrorlist <<'EOF'
Server = https://mirror.yandex.ru/archlinux/$repo/os/$arch
Server = https://mirror.cachy-arch.ru/archlinux/$repo/os/$arch
Server = https://mirror.kpfu.ru/archlinux/$repo/os/$arch
Server = https://ru.mirrors.cicku.me/archlinux/$repo/os/$arch
Server = https://repository.su/archlinux/$repo/os/$arch
EOF

# --- 8. УСТАНОВКА БАЗОВОЙ СИСТЕМЫ ---
info "Установка базовой системы (pacstrap)..."
pacstrap -K /mnt \
    base base-devel linux linux-firmware linux-headers \
    btrfs-progs snapper snap-pac grub-btrfs inotify-tools \
    sudo nano vim networkmanager iwd bluez bluez-utils \
    amd-ucode intel-ucode \
    mesa vulkan-radeon vulkan-intel nvidia-open-dkms nvidia-utils nvidia-settings \
    pipewire pipewire-pulse wireplumber \
    plasma-meta kde-applications-meta sddm dolphin konsole \
    noto-fonts noto-fonts-cjk ttf-liberation \
    firefox git reflector pciutils usbutils \
    vulkan-icd-loader vulkan-tools \
    gamemode mangohud lutris wine winetricks gamescope

# --- 9. ГЕНЕРАЦИЯ FSTAB ---
info "Генерация fstab (UUID)..."
genfstab -U /mnt > /mnt/etc/fstab

# --- 10. НАСТРОЙКА ВНУТРИ CHROOT ---
info "Вход в arch-chroot и настройка системы..."
arch-chroot /mnt /bin/bash <<CHROOT_EOF
set -euo pipefail

# Часовой пояс
ln -sf /usr/share/zoneinfo/Asia/Novokuznetsk /etc/localtime
hwclock --systohc

# Локали
echo "en_US.UTF-8 UTF-8" >> /etc/locale.gen
echo "ru_RU.UTF-8 UTF-8" >> /etc/locale.gen
locale-gen
echo "LANG=ru_RU.UTF-8" > /etc/locale.conf
echo "KEYMAP=ru" > /etc/vconsole.conf
echo "FONT=cyr-sun16" >> /etc/vconsole.conf

# Имя хоста
echo "arch-gaming" > /etc/hostname

# Пользователь и пароли
useradd -m -G wheel,audio,video,optical,storage,gamemode -s /bin/bash "${USERNAME}"
echo "${USERNAME}:${USER_PASS}" | chpasswd
echo "root:${ROOT_PASS}" | chpasswd
echo "%wheel ALL=(ALL:ALL) ALL" > /etc/sudoers.d/10-wheel
echo "${USERNAME} ALL=(ALL) NOPASSWD: ALL" > /etc/sudoers.d/10-install

# Включение multilib
sed -i '/\[multilib\]/,/Include/ s/^#//' /etc/pacman.conf
pacman -Syy

# 32-битные и игровые пакеты
pacman -S --noconfirm \
    steam \
    lib32-nvidia-utils \
    lib32-gamemode \
    lib32-mangohud \
    lib32-vulkan-icd-loader \
    lib32-pipewire \
    lib32-pipewire-pulse

# --- УНИВЕРСАЛЬНЫЙ INITRAMFS (загрузка на разном железе и с любого USB) ---
# Перемещаем block и keyboard ПЕРЕД autodetect, чтобы в initramfs попали
# все модули блок-устройств и клавиатур, а не только текущего ПК.
sed -i 's/^HOOKS=.*/HOOKS=(base udev block keyboard autodetect modconf kms keyboard keymap consolefont block filesystems fsck)/' /etc/mkinitcpio.conf
mkinitcpio -P

# Настройка Snapper
snapper -c root create-config /
snapper -c home create-config /home
systemctl enable snapper-timeline.timer snapper-cleanup.timer

# --- GRUB С ФЛАГОМ --removable (загрузка с любого ПК/порта) ---
grub-install --target=x86_64-efi --efi-directory=/efi --bootloader-id=GRUB --removable
grub-mkconfig -o /boot/grub/grub.cfg

# Включение служб
systemctl enable NetworkManager
systemctl enable bluetooth
systemctl enable sddm

# Reflector для российских зеркал
reflector --country Russia --latest 10 --protocol https --sort rate --save /etc/pacman.d/mirrorlist

# --- РАСКЛАДКА КЛАВИАТУРЫ В KDE (us,ru / Alt+Shift) ---
mkdir -p /home/${USERNAME}/.config
cat > /home/${USERNAME}/.config/kxkbrc <<'KXKB'
[Layout]
LayoutList=us,ru
Use=true
Options=grp:alt_shift_toggle
KXKB
chown -R ${USERNAME}:${USERNAME} /home/${USERNAME}/.config

localectl set-keymap ru
localectl set-x11-keymap us,ru pc105 grp:alt_shift_toggle

# --- BLUETOOTH ДЛЯ XBOX-ГЕЙМПАДА ---
sed -i '/^\[LE\]/,/^\[/ s/^#ConnectionLatency.*/ConnectionLatency=0/' /etc/bluetooth/main.conf
grep -q '^ConnectionLatency=0' /etc/bluetooth/main.conf || sed -i '/^\[LE\]/a ConnectionLatency=0' /etc/bluetooth/main.conf

# --- YAY И AUR-ПАКЕТЫ ---
runuser -u ${USERNAME} -- bash -c '
cd /home/${USERNAME}
git clone https://aur.archlinux.org/yay.git
cd yay
makepkg -si --noconfirm
'

runuser -u ${USERNAME} -- yay -S --noconfirm \
    chwd-arch-git \
    wivrn-server \
    wivrn-dashboard \
    xpadneo-dkms \
    xone-dlundqvist-dkms-git \
    xrizer-git \
    portproton \
    protontricks \
    goverlay

# --- АВТОПОДБОР ДРАЙВЕРОВ GPU (chwd) ---
# Определяет видеокарту и устанавливает/настраивает нужный драйвер.
runuser -u ${USERNAME} -- sudo chwd -a || warn "chwd -a завершился с ошибкой, проверьте драйверы вручную."

# Удаляем временный sudoers-файл
rm -f /etc/sudoers.d/10-install

# Очистка кэша pacman
pacman -Scc --noconfirm
CHROOT_EOF

# --- 11. ЗАВЕРШЕНИЕ ---
info "Установка завершена! Размонтирование и перезагрузка..."
umount -R /mnt
echo -e "${GREEN}Готово. Извлеките установочный носитель и перезагрузитесь.${NC}"
echo -e "${GREEN}Система настроена для загрузки на любом ПК и с любого USB-порта.${NC}"