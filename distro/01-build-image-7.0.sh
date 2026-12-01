#!/bin/bash
# 01-build-image-7.0.sh — Cria rootfs Arch + initramfs para kernel 7.0 Strawberry Baikal
#
# Uso:
#   sudo ./01-build-image-7.0.sh <TAG>                  # build limpo (rm -rf do BUILD_ROOT)
#   sudo ./01-build-image-7.0.sh <TAG> --incremental    # reutiliza o rootfs já construído
#
# --incremental existe porque a maioria do desenvolvimento é de kernel/drivers:
# quando só o bzImage muda, o rootfs não precisa ser recriado do zero (pula
# rm -rf + pacstrap e vai direto para configuração + mkinitcpio + tarball).
# Exige um rootfs válido em $ROOTFS_DIR (falha alta se não existir).
set -euo pipefail

[ "$EUID" -eq 0 ] || { echo "Execute com sudo"; exit 1; }

# GUARD: este script depende de pacstrap/pacman/arch-chroot (ferramentas Arch).
# Em hosts sem Arch (Debian, Ubuntu, etc.) o pacman não existe e o build morre
# depois de baixar centenas de MB. Use o wrapper Docker:
#   ./scripts/build-image-docker.sh <TAG>
command -v pacman >/dev/null 2>&1 || {
  echo "❌ ERRO FATAL: 'pacman' não encontrado no host."
  echo ""
  echo "  Este script requer um host Arch Linux (pacstrap, pacman, arch-chroot)."
  echo "  Em hosts sem Arch (Debian, Ubuntu, etc.) use o wrapper Docker:"
  echo ""
  echo "      cd distro && ./scripts/build-image-docker.sh <TAG>"
  echo ""
  echo "  Ou instale Arch e rode diretamente:"
  echo "      sudo $0 <TAG>"
  echo ""
  exit 1
}

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_ROOT="${PS4_BUILD_ROOT:-/mnt/hdauxiliar/temp/arch_build_7.0}"
# Artefatos de boot (bzImage/config/bootargs/initramfs) são produzidos pelo build da
# FRENTE 1 (kernel/00-build-kernel-7.0.sh) mas gravados AQUI, em distro/boot_referencia/
# — pasta única, nunca duplicada. Sobrescreva com PS4_BOOT_REF=... para apontar
# para outro conjunto de artefatos.
BOOT_DIR="${PS4_BOOT_REF:-$SCRIPT_DIR/boot_referencia}"

ROOTFS_DIR="$BUILD_ROOT/rootfs"

# TAG: a mesma tag do build do kernel. Todo artefato é lido/gravado POR TAG
# (contrato que deploy-boot-7.0.sh e promote-release.sh exigem: 4 arquivos
# bzImage-7.0-<TAG>, config-7.0-<TAG>, bootargs-7.0-<TAG>.txt,
# initramfs-7.0-<TAG>.cpio.gz). Sem TAG, autodetecta apenas se houver
# exatamente uma tag disponível — nunca escolhe no escuro.
TAG="${1:-}"
shift 2>/dev/null || true
DESKTOP=0
if [ -z "$TAG" ]; then
  mapfile -t _TAGS < <(cd "$BOOT_DIR" 2>/dev/null && ls -1 bzImage-7.0-* 2>/dev/null | sed 's/^bzImage-7\.0-//')
  case "${#_TAGS[@]}" in
    0)
      echo "ERRO: nenhuma tag em $BOOT_DIR (nenhum bzImage-7.0-*) e nenhum TAG informado."
      echo "      Rode antes: sudo ../kernel/00-build-kernel-7.0.sh <TAG>"
      exit 1 ;;
    1)
      TAG="${_TAGS[0]}"
      echo "=== TAG autodetectada: $TAG ===" ;;
    *)
      echo "ERRO: há ${#_TAGS[@]} tags em $BOOT_DIR — diga qual usar:"
      printf '  %s\n' "${_TAGS[@]}"
      echo "Uso: sudo $0 <TAG> [--incremental] [--desktop]"
      exit 1 ;;
  esac
fi

INCREMENTAL=0
for arg in "$@"; do
  case "$arg" in
    --incremental) INCREMENTAL=1 ;;
    --desktop)     DESKTOP=1 ;;
    *)             echo "AVISO: argumento desconhecido ignorado: $arg" ;;
  esac
done

BZIMAGE="$BOOT_DIR/bzImage-7.0-$TAG"
CONFIG="$BOOT_DIR/config-7.0-$TAG"
BOOTARGS_OUT="$BOOT_DIR/bootargs-7.0-$TAG.txt"
INITRAMFS_OUT="$BOOT_DIR/initramfs-7.0-$TAG.cpio.gz"

[ -f "$BZIMAGE" ] || { echo "ERRO: $BZIMAGE não encontrado"; exit 1; }
[ -f "$CONFIG" ]  || { echo "ERRO: $CONFIG não encontrado"; exit 1; }

# Verifique se o BUILD_ROOT suporta chroot/mount.
case "$BUILD_ROOT" in
  /mnt/t|/mnt/t/*)
    echo "AVISO: BUILD_ROOT em $BUILD_ROOT — verifique se suporta chroot/mount."
    ;;
esac

# Robust cleanup function - handles "device or resource busy" by unmounting first
cleanup() {
  set +e
  if [ -d "$BUILD_ROOT" ]; then
    # Unmount all mounts under BUILD_ROOT recursively (deepest first)
    findmnt -R "$BUILD_ROOT" -n -o TARGET 2>/dev/null | sort -r | while read -r mp; do
      mountpoint -q "$mp" && umount -l "$mp" 2>/dev/null || true
    done
  fi
  # Also clean standard chroot mounts
  for mp in proc sys dev run; do
    mountpoint -q "$ROOTFS_DIR/$mp" 2>/dev/null && umount -R "$ROOTFS_DIR/$mp" 2>/dev/null || true
  done
  # Unmount pacman cache
  mountpoint -q "$ROOTFS_DIR/var/cache/pacman/pkg" 2>/dev/null && umount -l "$ROOTFS_DIR/var/cache/pacman/pkg" 2>/dev/null || true
  sleep 0.5
  set -e
}
trap cleanup EXIT INT TERM

# Determinar versão do kernel 7.0 (UTS_RELEASE real)
# O UTS_RELEASE é a string exata usada por modules_install e mkinitcpio
KERNEL_BUILD_DIR="$SCRIPT_DIR/../kernel/kernel_build_7.0"
UTS_RELEASE_FILE="$KERNEL_BUILD_DIR/include/generated/utsrelease.h"
if [ -f "$UTS_RELEASE_FILE" ]; then
  KVER_FULL=$(grep -oP '"\K[^"]+' "$UTS_RELEASE_FILE")
elif [ -f "$CONFIG" ]; then
  KVER=$(grep "^KERNEL_VERSION" "$CONFIG" | cut -d= -f2 2>/dev/null || echo "7.0.8")
  LOCALVERSION=$(grep "^CONFIG_LOCALVERSION=" "$CONFIG" | sed 's/^CONFIG_LOCALVERSION="//' | sed 's/"$//' 2>/dev/null)
  KVER_FULL="${KVER}${LOCALVERSION}"
else
  echo "ERRO: Não foi possível determinar versão do kernel 7.0"
  exit 1
fi

echo "=== Kernel version: $KVER_FULL ==="

MODULES_DIR="$ROOTFS_DIR/lib/modules/$KVER_FULL"
OUTPUT_TAR="$SCRIPT_DIR/arch_minimal_v2-7.0.tar"

echo "=== Preparando diretórios ==="
cleanup
if [ "$INCREMENTAL" = "1" ]; then
  echo "=== Modo incremental: reutilizando rootfs existente em $ROOTFS_DIR ==="
  # Falha alta: incremental sem rootfs válido não pode "seguir como se nada"
  # (fallback silencioso em ferramenta de build é armadilha).
  if [ ! -x "$ROOTFS_DIR/usr/bin/pacman" ]; then
    echo "ERRO: modo incremental exige um rootfs já construído em $ROOTFS_DIR"
    echo "      (não encontrei $ROOTFS_DIR/usr/bin/pacman)."
    echo "      Rode uma vez SEM --incremental para criar o rootfs do zero."
    exit 1
  fi
  mkdir -p "$ROOTFS_DIR" "$BOOT_DIR"
else
  rm -rf "$BUILD_ROOT"
  mkdir -p "$ROOTFS_DIR" "$BOOT_DIR"

  echo "=== Bootstrap Arch Linux base ==="
  pacstrap -c "$ROOTFS_DIR" base linux-api-headers --noconfirm
fi

# Montar cache do pacman no chroot
mkdir -p "$ROOTFS_DIR/var/cache/pacman/pkg"
mount --bind /var/cache/pacman/pkg "$ROOTFS_DIR/var/cache/pacman/pkg"

echo "=== Configurando pacman.conf (systemd 258 pin, DisableSandbox) ==="
cat > "$ROOTFS_DIR/etc/pacman.conf" << 'PACMANEOF'
[options]
HoldPkg     = pacman glibc
Architecture = auto
Color
CheckSpace
ParallelDownloads = 5
DisableSandbox
SigLevel    = Required DatabaseOptional
LocalFileSigLevel = Optional
IgnorePkg   = linux linux-headers mesa lib32-mesa vulkan-radeon lib32-vulkan-radeon

[core]
Include = /etc/pacman.d/mirrorlist

[extra]
Include = /etc/pacman.d/mirrorlist

[multilib]
Include = /etc/pacman.d/mirrorlist
PACMANEOF

echo "=== Instalando pacotes essenciais ==="
# Graphical session: ps4-session.service (distro/desktop/) logs ps4 into X + Openbox on tty7 at boot.
# It is wanted by multi-user.target, which stays the default target (the bootargs force it too).
# The desktop packages come from distro/desktop/packages.txt (appended to PKGS below).
PKGS=(
  base
  linux-firmware
  openssh
  sudo
  vim
  nano
  htop
  iotop
  iftop
  nethogs
  net-tools
  iproute2
  dhcpcd
  wpa_supplicant
  wireless-regdb
  iw
  bluez
  bluez-utils
  usbutils
  pciutils
  lsof
  strace
  perf
  # cpupower: validação de cpufreq (amd_pstate falha; CONFIG_X86_ACPI_CPUFREQ=y no kernel)
  cpupower
  dmidecode
  smartmontools
  pacman-contrib
  nvme-cli
  mdadm
  lvm2
  cryptsetup
  sleuthkit
  btrfs-progs
  dosfstools
  e2fsprogs
  xfsprogs
  f2fs-tools
  ntfs-3g
  exfatprogs
  samba
  nfs-utils
  cronie
  systemd-sysvcompat
  python3
  python-pip
  git
  curl
  wget
  rsync
  unzip
  tar
  gzip
  xz
  zstd
  zram-generator
  chrony
  jq
  alsa-utils
  ccache
  distcc
  meson
  ninja
  pkgconf
  mkinitcpio
  mesa
  lib32-mesa
  vulkan-radeon
  lib32-vulkan-radeon
  vulkan-tools
  mesa-utils
  xorg-server
  qemu-base
  virt-manager
  xorg-xinit
  xf86-video-amdgpu
  openbox
)
mapfile -t DESKTOP_PKGS < <(grep -Ev '^[[:space:]]*(#|$)' "$SCRIPT_DIR/desktop/packages.txt")
[ "${#DESKTOP_PKGS[@]}" -gt 0 ] || { echo "ERRO: distro/desktop/packages.txt vazio" >&2; exit 1; }
PKGS+=("${DESKTOP_PKGS[@]}")

# Instalar usando pacman do host (evita problema de mountpoint no chroot)
HOST_PACMAN_CONF="$ROOTFS_DIR/etc/pacman.conf"
HOST_PACMAN_CACHE="/var/cache/pacman/pkg"
mkdir -p "$ROOTFS_DIR/var/lib/pacman/sync"

# Montar /proc necessário para hooks pós-transação do pacman (systemd-tmpfiles etc.)
mount -t proc proc "$ROOTFS_DIR/proc"

pacman --root "$ROOTFS_DIR" --config "$HOST_PACMAN_CONF" --cachedir "$HOST_PACMAN_CACHE" -Sy --noconfirm "${PKGS[@]}"

umount "$ROOTFS_DIR/proc"

# Pacotes adicionais para desktop (Cinnamon) — só com --desktop
if [ "$DESKTOP" = "1" ]; then
  echo "=== Instalando pacotes desktop (Cinnamon) ==="
  PKGS_DESKTOP=(
    cinnamon
    remmina
    xf86-video-amdgpu
  )
  mount -t proc proc "$ROOTFS_DIR/proc"
  pacman --root "$ROOTFS_DIR" --config "$HOST_PACMAN_CONF" --cachedir "$HOST_PACMAN_CACHE" -Sy --noconfirm "${PKGS_DESKTOP[@]}"
  umount "$ROOTFS_DIR/proc"
fi

echo "=== Configurando sistema ==="

# Timezone
ln -sf /usr/share/zoneinfo/America/Sao_Paulo "$ROOTFS_DIR/etc/localtime"

# Locale (paridade com o rootfs 5.4 - en_US + pt_BR)
sed -i 's/^#en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' "$ROOTFS_DIR/etc/locale.gen"
sed -i 's/^#pt_BR.UTF-8 UTF-8/pt_BR.UTF-8 UTF-8/' "$ROOTFS_DIR/etc/locale.gen"
arch-chroot "$ROOTFS_DIR" locale-gen
echo "LANG=pt_BR.UTF-8" > "$ROOTFS_DIR/etc/locale.conf"
echo "KEYMAP=br-abnt2" > "$ROOTFS_DIR/etc/vconsole.conf"

# Hostname
echo "ps4-baikal" > "$ROOTFS_DIR/etc/hostname"

# Hosts
cat > "$ROOTFS_DIR/etc/hosts" << 'HOSTSEOF'
127.0.0.1   localhost
::1         localhost
127.0.1.1   ps4-baikal.localdomain ps4-baikal
HOSTSEOF

# eth0 pega IP por DHCP, como um PC comum (systemd-networkd).
# O wlan0 continua com o dhcpcd. Antes: 192.168.0.2/24 estático.
mkdir -p "$ROOTFS_DIR/etc/systemd/network"
cat > "$ROOTFS_DIR/etc/systemd/network/20-ethernet.network" << 'NETEOF'
[Match]
Name=eth0

[Network]
DHCP=ipv4
NETEOF

# Driver Ethernet Baikal: `mtsx` é O driver (Fases A-C do PLAN_ETH0_BAIKAL.md).
# Ele adota o MAC/PHY como o firmware Orbis deixou e foi validado ao vivo em
# 2026-11-17 (link up, 100 MB RX e TX com SHA-256 conferido). NÃO tem
# MODULE_DEVICE_TABLE de propósito, então o carregamento no boot é explícito via
# modules-load.d. O driver legado `mts` disputa o mesmo device PCI e precisa
# ficar bloqueado — sem o blacklist ele ganha o probe e o eth0 sobe sem link.
#
# O .ko vem do build oficial (kernel/00-build-kernel-7.0.sh → modules_install).
# Este script NÃO copia binário pré-compilado nenhum: era exatamente o override
# de drivers_mts/build/mts.ko que colocava módulo velho no rootfs.
# ENABLE_MTSX=0 desliga o auto-carregamento (só para depuração).
mkdir -p "$ROOTFS_DIR/etc/modprobe.d" "$ROOTFS_DIR/etc/modules-load.d"
echo "options mts stage=4" > "$ROOTFS_DIR/etc/modprobe.d/mts.conf"
cat > "$ROOTFS_DIR/etc/modprobe.d/ps4-gbe.conf" << 'GBEEOF'
# Gerado por distro/01-build-image-7.0.sh
# O driver da GBE Baikal é o `mtsx` (adota o estado deixado pelo firmware Orbis).
# O `mts` legado faz cold init e disputa o mesmo device PCI (104d:90d8).
blacklist mts
GBEEOF
if [ "${ENABLE_MTSX:-1}" = "1" ]; then
    echo "mtsx" > "$ROOTFS_DIR/etc/modules-load.d/mtsx.conf"
    echo "[info] mtsx.ko SERA carregado no boot (ENABLE_MTSX=1, padrão)."
else
    rm -f "$ROOTFS_DIR/etc/modules-load.d/mtsx.conf"
    echo "[info] mtsx.ko NAO sera carregado no boot (ENABLE_MTSX=0)."
fi

# SPM Baikal & RTC via ICC: auto-carregamento no boot
mkdir -p "$ROOTFS_DIR/etc/modules-load.d"
echo "baikal-memory" > "$ROOTFS_DIR/etc/modules-load.d/baikal-memory.conf"
echo "rtc-ps4-icc" > "$ROOTFS_DIR/etc/modules-load.d/rtc.conf"

# SSH (config permissiva, paridade com o rootfs 5.4 que funciona).
# Idempotente: usa um drop-in em sshd_config.d/ em vez de reescrever o sshd_config
# a cada build (o modelo antigo fazia `mv` + prepend, o que DUPLICAVA o bloco a cada
# execução — em 2026-11-12 o PS4 tinha o bloco duas vezes).
#
# ⚠️ PermitEmptyPasswords NUNCA pode ser "yes": o sshd tenta autenticar com senha
# vazia em TODA conexão; o pam_unix falha e o pam_faillock conta 1 falha por conexão
# (`pam_faillock(sshd:auth): authentication failure` antes do `Accepted publickey`).
# Com deny=3 (padrão do Arch) a conta trava depois de 3 logins — foi exatamente o
# que aconteceu em 2026-11-12 (banner "account is locked due to 3 failed logins").
SSHD_ETC="$ROOTFS_DIR/etc/ssh"
if [ -f "$SSHD_ETC/sshd_config" ]; then
  mkdir -p "$SSHD_ETC/sshd_config.d"
  cat > "$SSHD_ETC/sshd_config.d/00-ps4-baikal.conf" << 'SSHEOF'
# Gerado por distro/01-build-image-7.0.sh
PermitRootLogin yes
PasswordAuthentication yes
PermitEmptyPasswords no
StrictModes no
SSHEOF
  # Garante que o sshd_config inclua o diretório de drop-ins (Arch já inclui)
  if ! grep -qE '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/' "$SSHD_ETC/sshd_config"; then
    printf '\nInclude /etc/ssh/sshd_config.d/*.conf\n' >> "$SSHD_ETC/sshd_config"
  fi
  # Remove resíduo de builds antigos (bloco duplicado com PermitEmptyPasswords yes)
  if grep -q '^PermitEmptyPasswords' "$SSHD_ETC/sshd_config"; then
    sed -i '/^PermitRootLogin /d;/^PasswordAuthentication /d;/^PermitEmptyPasswords /d;/^StrictModes /d' "$SSHD_ETC/sshd_config"
    echo "[info] removido bloco SSH legado do topo do sshd_config (agora via drop-in)."
  fi
fi
arch-chroot "$ROOTFS_DIR" ssh-keygen -A
ln -sf /usr/lib/systemd/system/sshd.service "$ROOTFS_DIR/etc/systemd/system/multi-user.target.wants/sshd.service"

# Garantir que o boot padrão é multi-user.target (console text mode puro, sem interface gráfica)
echo "=== Configurando boot padrão para multi-user.target (TTY console) ==="
arch-chroot "$ROOTFS_DIR" systemctl set-default multi-user.target
echo "Boot padrão definido para multi-user.target (console text mode TTY)"

# SSH automático: nesta arquitetura o rootfs JÁ É o sistema rodando
# (root=LABEL=psxitarch no bootargs), então basta habilitar o sshd normal
# (feito acima, com sshd.service em multi-user.target.wants).
#
# NÃO copiamos mais o "ssh-startup.sh" + ssh-auto-startup.service: eles eram
# da arquitetura antiga (rootfs em /dev/sdb2, montado RO e chroot para rodar
# o sshd). Hoje esse /dev/sdb2 não existe (USB = sda, HD interno = sdb) e o
# serviço só produzia uma falha no journal e um chroot inútil.
echo "=== SSH: sshd.service habilitado (sem o chroot legado) ==="

# NOTA: NÃO precisa de serviço de netconsole aqui. CONFIG_NETCONSOLE=y é
# builtin no kernel 7.0 (não módulo) e se ativa sozinho lendo o parâmetro
# netconsole= do cmdline no early boot - não depende de systemd/userspace.
# (Um serviço rodando "nc -u -l -p 6666" DENTRO do PS4 não tem efeito algum
# sobre o netconsole do kernel - foi removido daqui por ser um resquício sem
# função, mantido só como nota para não recriarmos o mesmo engano.)

# Reduzir ruído de log (paridade com o rootfs 5.4 que funciona)
mkdir -p "$ROOTFS_DIR/etc/sysctl.d"
echo "kernel.printk = 3 4 1 7" > "$ROOTFS_DIR/etc/sysctl.d/30-loglevel.conf"
grep -q "^Audit=" "$ROOTFS_DIR/etc/systemd/journald.conf" 2>/dev/null \
  || sed -i '/^\[Journal\]/a Audit=no' "$ROOTFS_DIR/etc/systemd/journald.conf"

# Senha root
echo "root:ps4" | arch-chroot "$ROOTFS_DIR" chpasswd

# Usuario ps4 (paridade com o rootfs 5.4 que funciona)
arch-chroot "$ROOTFS_DIR" useradd -m -G wheel -s /bin/bash ps4 2>/dev/null || true
echo "ps4:ps4" | arch-chroot "$ROOTFS_DIR" chpasswd

# --- Usuário adicional de desenvolvimento (opcional, via .localdev) ---
# Para persistir um usuário não-root no build, use a pasta .localdev/ (gitignored):
#   cp .localdev/user_config.env.example .localdev/user_config.env
#   edite .localdev/user_config.env e depois rode o build com:
#   source .localdev/user_config.env && sudo -E ./distro/01-build-image-7.0.sh <TAG>
#
# O script abaixo só roda se LOCAL_USER estiver definido (não-versionado).
if [ -n "${LOCAL_USER:-}" ] && [ -n "${LOCAL_UID:-}" ]; then
  echo "[info] Criando usuário de desenvolvimento local: $LOCAL_USER (uid $LOCAL_UID)"
  arch-chroot "$ROOTFS_DIR" useradd -m -u "$LOCAL_UID" -G wheel -s /bin/bash "$LOCAL_USER" 2>/dev/null || true
  echo "$LOCAL_USER:$(openssl rand -base64 32)" | arch-chroot "$ROOTFS_DIR" chpasswd  # senha aleatória, login só por chave
  mkdir -p "$ROOTFS_DIR/home/$LOCAL_USER/.ssh"
  chmod 700 "$ROOTFS_DIR/home/$LOCAL_USER/.ssh"

  LOCAL_KEY=""
  if [ -n "${LOCAL_SSH_PUBKEY:-}" ]; then
    LOCAL_KEY="$LOCAL_SSH_PUBKEY"
    echo "[info] Usando chave SSH da variável de ambiente LOCAL_SSH_PUBKEY"
  elif [ -n "${LOCAL_SSH_PUBKEY_FILE:-}" ] && [ -f "$LOCAL_SSH_PUBKEY_FILE" ]; then
    LOCAL_KEY="$(cat "$LOCAL_SSH_PUBKEY_FILE")"
    echo "[info] Usando chave SSH de $LOCAL_SSH_PUBKEY_FILE"
  fi

  if [ -n "$LOCAL_KEY" ]; then
    echo "$LOCAL_KEY" > "$ROOTFS_DIR/home/$LOCAL_USER/.ssh/authorized_keys"
    echo "[info] Chave pública instalada para $LOCAL_USER"
  else
    touch "$ROOTFS_DIR/home/$LOCAL_USER/.ssh/authorized_keys"
    echo "[aviso] Nenhuma chave SSH fornecida — authorized_keys vazio para $LOCAL_USER"
  fi
  chmod 600 "$ROOTFS_DIR/home/$LOCAL_USER/.ssh/authorized_keys"
  arch-chroot "$ROOTFS_DIR" chown -R "$LOCAL_USER:$LOCAL_USER" "/home/$LOCAL_USER/.ssh"

  # Sudo NOPASSWD para o usuário local
  echo "$LOCAL_USER ALL=(ALL:ALL) NOPASSWD: ALL" > "$ROOTFS_DIR/etc/sudoers.d/zz-$LOCAL_USER"
  chmod 440 "$ROOTFS_DIR/etc/sudoers.d/zz-$LOCAL_USER"

  # .bashrc do usuário local
  cat > "$ROOTFS_DIR/home/$LOCAL_USER/.bashrc" << 'BASHRC_EOF'
# ~/.bashrc
[[ $- != *i* ]] && return

# Aliases úteis
alias ls='ls --color=auto'
alias ll='ls -la'
alias grep='grep --color=auto'

# PS1
PS1='[\u@\h \W]\$ '

# History
HISTSIZE=10000
HISTFILESIZE=20000
BASHRC_EOF

  # .xinitrc: inicia Cinnamon com Mesa patcheado quando --desktop
  if [ "$DESKTOP" = "1" ]; then
    cat > "$ROOTFS_DIR/home/$LOCAL_USER/.xinitrc" << 'XINITEOF'
#!/bin/sh
export XDG_CURRENT_DESKTOP=X-Cinnamon
export XDG_MENU_PREFIX=cinnamon-
export DESKTOP_SESSION=cinnamon
export LD_LIBRARY_PATH="/opt/mesa-ps4-patched/lib:${LD_LIBRARY_PATH:-}"
export LIBGL_DRIVERS_PATH="/opt/mesa-ps4-patched/lib/dri:${LIBGL_DRIVERS_PATH:-}"
export GBM_BACKENDS_PATH="/opt/mesa-ps4-patched/lib/gbm"
exec cinnamon-session
XINITEOF
    chmod +x "$ROOTFS_DIR/home/$LOCAL_USER/.xinitrc"
    arch-chroot "$ROOTFS_DIR" chown "$LOCAL_USER:$LOCAL_USER" "/home/$LOCAL_USER/.xinitrc"
    echo "=== .xinitrc de $LOCAL_USER configurado para iniciar Cinnamon (--desktop) ==="
  fi
fi

# Sudo sem senha para root
echo "root ALL=(ALL) NOPASSWD: ALL" > "$ROOTFS_DIR/etc/sudoers.d/root-nopasswd"
chmod 440 "$ROOTFS_DIR/etc/sudoers.d/root-nopasswd"

mkdir -p "$ROOTFS_DIR/etc/sudoers.d"
echo "%wheel ALL=(ALL:ALL) ALL" > "$ROOTFS_DIR/etc/sudoers.d/wheel"
chmod 440 "$ROOTFS_DIR/etc/sudoers.d/wheel"

# smartd — monitora o HDD interno do PS4 (sda, SATA). O SSD USB de boot (sdb)
# NAO entra: o bridge USB nao expoe SMART e o smartd saia com status 16.
cat > "$ROOTFS_DIR/etc/smartd.conf" << 'SMARTEOF'
/dev/sda -a -m root
SMARTEOF
arch-chroot "$ROOTFS_DIR" systemctl enable smartd.service

# NTP — chrony com servidores do NTP.br. O systemd-timesyncd NAO sincroniza aqui:
# o wlan0 e gerido pelo dhcpcd, entao o networkd marca ONLINE_STATE=offline e o
# timesyncd nunca consulta ninguem. O chrony independe do networkd. makestep -1
# porque o RTC e semeado pelo relogio do sistema e o boot pode sair dias errado;
# rtcsync mantem o /dev/rtc0 (rtc-ps4-icc) atualizado pelo kernel.
cat > "$ROOTFS_DIR/etc/chrony.conf" << 'CHRONYEOF'
server a.st1.ntp.br iburst
server b.st1.ntp.br iburst
server c.st1.ntp.br iburst
server d.st1.ntp.br iburst
pool br.pool.ntp.org iburst maxsources 2
driftfile /var/lib/chrony/drift
makestep 1.0 -1
rtcsync
CHRONYEOF
arch-chroot "$ROOTFS_DIR" systemctl disable systemd-timesyncd.service 2>/dev/null || true
arch-chroot "$ROOTFS_DIR" systemctl enable chronyd.service
# Graphical session (replaces lightdm): auto-login of ps4 into X + Openbox, tint2, wallpaper,
# Bluetooth on by default. Single source: distro/desktop/ (also used to update a live console).
"$SCRIPT_DIR/desktop/install-desktop.sh" "$ROOTFS_DIR"
# libvirt: daemon do virt-manager. Grupo libvirt/kvm para o usuário da sessão gráfica.
arch-chroot "$ROOTFS_DIR" systemctl enable libvirtd.service

# paccache.timer — limpar cache do pacman (767 MB / 413 pacotes num SSD de 120 GB falhando)
arch-chroot "$ROOTFS_DIR" systemctl enable paccache.timer

# zram-generator — swap em zram (zstd) para evitar OOM em builds; zswap desabilitado
cat > "$ROOTFS_DIR/etc/systemd/zram-generator.conf" << 'ZRAMEOF'
[zram0]
zram-size = ram / 2
compression-algorithm = zstd
swap-priority = 100
ZRAMEOF

# archlinux-keyring-wkd-sync.timer — evitar rodar no boot (2min13s)
mkdir -p "$ROOTFS_DIR/etc/systemd/system/archlinux-keyring-wkd-sync.timer.d"
cat > "$ROOTFS_DIR/etc/systemd/system/archlinux-keyring-wkd-sync.timer.d/override.conf" << 'TIMEREOF'
[Timer]
OnBootSec=10min
Persistent=false
RandomizedDelaySec=30min
TIMEREOF

# WiFi: SSID/password never go into git. They come from WIFI_SSID/WIFI_PSK in the environment
# or from .localdev/wifi.env (gitignored). Without them the image boots with no Wi-Fi network set.
echo "=== Configurando wpa_supplicant para WiFi ==="
WIFI_ENV="$SCRIPT_DIR/../.localdev/wifi.env"
if [ -z "${WIFI_SSID:-}" ] && [ -f "$WIFI_ENV" ]; then
  # shellcheck disable=SC1090
  . "$WIFI_ENV"
fi
mkdir -p "$ROOTFS_DIR/etc/wpa_supplicant"
{
  printf 'ctrl_interface=DIR=/var/run/wpa_supplicant GROUP=wheel\nupdate_config=1\ncountry=BR\n'
  if [ -n "${WIFI_SSID:-}" ] && [ -n "${WIFI_PSK:-}" ]; then
    printf '\nnetwork={\n\tssid="%s"\n\tpsk="%s"\n}\n' "$WIFI_SSID" "$WIFI_PSK"
  fi
} > "$ROOTFS_DIR/etc/wpa_supplicant/wpa_supplicant-wlan0.conf"
[ -n "${WIFI_SSID:-}" ] || echo "AVISO: sem WIFI_SSID/WIFI_PSK (.localdev/wifi.env): imagem sem rede Wi-Fi configurada"
chmod 600 "$ROOTFS_DIR/etc/wpa_supplicant/wpa_supplicant-wlan0.conf"
mkdir -p "$ROOTFS_DIR/etc/systemd/system/multi-user.target.wants"
ln -sf /usr/lib/systemd/system/wpa_supplicant@.service \
  "$ROOTFS_DIR/etc/systemd/system/multi-user.target.wants/wpa_supplicant@wlan0.service"
mkdir -p "$ROOTFS_DIR/etc/systemd/system/multi-user.target.wants"
ln -sf /usr/lib/systemd/system/dhcpcd.service \
  "$ROOTFS_DIR/etc/systemd/system/multi-user.target.wants/dhcpcd.service"
# eth0 é configurada pelo systemd-networkd (20-ethernet.network acima, DHCP) -
# dhcpcd só deve gerenciar wlan0, senão os dois disputam a interface eth0
# Append idempotente: evita linhas duplicadas de denyinterfaces eth0
# (o modelo antigo fazia echo >> sem checar, gerando duplicatas a cada rebuild).
if ! grep -q '^denyinterfaces eth0' "$ROOTFS_DIR/etc/dhcpcd.conf"; then
  echo "denyinterfaces eth0" >> "$ROOTFS_DIR/etc/dhcpcd.conf"
fi

# CORREÇÃO 2026-07-23: Habilitar systemd-networkd para carregar config de rede estática (eth0)
mkdir -p "$ROOTFS_DIR/etc/systemd/system/multi-user.target.wants"
ln -sf /usr/lib/systemd/system/systemd-networkd.service \
  "$ROOTFS_DIR/etc/systemd/system/multi-user.target.wants/systemd-networkd.service"

# (Opcional) Habilitar systemd-resolved para DNS via systemd-networkd
ln -sf /usr/lib/systemd/system/systemd-resolved.service \
  "$ROOTFS_DIR/etc/systemd/system/multi-user.target.wants/systemd-resolved.service"

echo "=== Instalando módulos do kernel 7.0 ==="
# Delegar para script dedicado que faz modules_install + strip BTF + módulos PS4-specific
INSTALL_MODULES_SCRIPT="$SCRIPT_DIR/scripts/install-modules-7.0.sh"
if [ -f "$INSTALL_MODULES_SCRIPT" ] && [ -d "$KERNEL_BUILD_DIR" ]; then
    echo "Chamando $INSTALL_MODULES_SCRIPT..."
    "$INSTALL_MODULES_SCRIPT" "$ROOTFS_DIR" "$KERNEL_BUILD_DIR" "$KVER_FULL"
else
    echo "AVISO: Script de instalação de módulos não encontrado ou kernel build dir ausente. Fallback para modules_install básico."
    if [ -d "$KERNEL_BUILD_DIR" ]; then
        make -C "$KERNEL_BUILD_DIR" INSTALL_MOD_PATH="$ROOTFS_DIR" INSTALL_MOD_STRIP=1 modules_install
        arch-chroot "$ROOTFS_DIR" depmod -a "$KVER_FULL"
    else
        echo "AVISO: Diretório de build do kernel não encontrado. Módulos não instalados."
    fi
fi

# Garantia de que o rootfs tem o mtsx.ko gerado por ESTE build.
# Falha ALTA de propósito: um rootfs sem o driver validado (ou com um .ko velho)
# já passou despercebido em 2026-11-17 e custou um power cycle por nada.
if [ -d "$KERNEL_BUILD_DIR" ]; then
  MTSX_KO="$MODULES_DIR/kernel/drivers/net/ethernet/sony/mtsx.ko"
  if [ ! -f "$MTSX_KO" ]; then
    echo "ERRO FATAL: $MTSX_KO ausente no rootfs." >&2
    echo "  O kernel build precisa ter CONFIG_MTSX=m (scripts/config --module CONFIG_MTSX" >&2
    echo "  no kernel/00-build-kernel-7.0.sh) e install-modules-7.0.sh precisa ter rodado." >&2
    exit 1
  fi
  echo "✓ mtsx.ko presente no rootfs: $(stat -c '%s bytes, %y' "$MTSX_KO")"
  echo "✓ blacklist do mts legado: $(grep -c '^blacklist mts$' "$ROOTFS_DIR/etc/modprobe.d/ps4-gbe.conf" || true) regra(s)"
fi

# --- Mesa patchado PS4 Gladius/Liverpool (correção de corrupção visual) ----
# O pacote "mesa" instalado via pacman acima (linha ~153) é o binário oficial
# do Arch, que NÃO reconhece CHIP_GLADIUS/CHIP_LIVERPOOL (ver
# consolidado/MESA_GLADIUS_LIVERPOOL_FIX.md) -- causa a corrupção visual em
# qualquer coisa renderizada via OpenGL/radeonsi (Xorg+Cinnamon, jogos, etc).
# Em vez de sobrescrever os arquivos do pacote pacman (frágil: nomes de
# arquivo dependem do sufixo de versão "-archX.Y" do build oficial, e
# "pacman -Syu" reverteria a troca), instalamos o Mesa patchado num prefixo
# próprio e apontamos o sistema pra ele via /etc/environment -- exatamente o
# método validado ao vivo em 2026-07-24 (glxinfo confirmou "gladius", sem
# AMD_DEBUG=notiling).
MESA_PATCHED_TAR="$SCRIPT_DIR/mesa/mesa-ps4-gladius-liverpool-latest.tar.xz"
# 2026-11-26: OBRIGATÓRIO (antes era opcional, com fallback silencioso para o Mesa do Arch). Inclui F-N1 (defeito B,
# trava em Neo), F-N2 (defeito A, fast clear de CMASK em Neo) e F-N3 (HTILE em Neo, 2026-11-27: artefatos de
# profundidade no Overwatch); sem ele a GPU trava em Neo.
echo "=== Instalando Mesa patchado PS4 Gladius/Liverpool (obrigatório) ==="
if [ ! -f "$MESA_PATCHED_TAR" ]; then
  echo "❌ ERRO FATAL: $MESA_PATCHED_TAR não encontrado. Rode distro/mesa/01-build-mesa.sh antes desta imagem."
  exit 1
fi
if [ -f "$MESA_PATCHED_TAR" ]; then
  MESA_DEST="$ROOTFS_DIR/opt/mesa-ps4-patched"
  rm -rf "$MESA_DEST"   # --incremental: não misturar com arquivos de um pacote anterior
  mkdir -p "$MESA_DEST"
  tar xJf "$MESA_PATCHED_TAR" -C "$MESA_DEST"
  for f in lib/libgallium-*.so lib/libvulkan_radeon.so lib/gbm/dri_gbm.so lib/libEGL_mesa.so.0 lib/libGLX_mesa.so.0; do
    if ! compgen -G "$MESA_DEST/$f" >/dev/null; then
      echo "❌ ERRO FATAL: o pacote do Mesa patchado não tem $f"
      exit 1
    fi
  done
  MESA_TAR_SHA=$(sha256sum "$MESA_PATCHED_TAR" | cut -d" " -f1)
  printf "pacote=%s\nsha256=%s\nimagem=%s\n" "$(basename "$MESA_PATCHED_TAR")" "$MESA_TAR_SHA" "$TAG" > "$MESA_DEST/MESA_ORIGEM.txt"
  echo "Mesa patchado extraido para /opt/mesa-ps4-patched no rootfs (sha256 do pacote ${MESA_TAR_SHA:0:12})."

  # Persistir via /etc/environment (lido por pam_env em todo login, inclusive
  # sessoes X/Wayland -- confirmado funcionando ao vivo 2026-07-24).
  ENV_FILE="$ROOTFS_DIR/etc/environment"
  touch "$ENV_FILE"
  grep -q '^LD_LIBRARY_PATH=' "$ENV_FILE" || \
    echo 'LD_LIBRARY_PATH=/opt/mesa-ps4-patched/lib' >> "$ENV_FILE"
  grep -q '^LIBGL_DRIVERS_PATH=' "$ENV_FILE" || \
    echo 'LIBGL_DRIVERS_PATH=/opt/mesa-ps4-patched/lib/dri' >> "$ENV_FILE"
  # GBM: o libgbm do patch tem o caminho de backends gravado como
  # /usr/local/lib/gbm (prefixo do build). Sem esta variavel o Mesa nao acha o
  # dri_gbm.so, gbm_create_device() retorna NULL, o glamor nao sobe e o Xorg
  # cai em DRISWRAST (software). Validado ao vivo em 2026-11-13: com
  # GBM_BACKENDS_PATH o glamor sobe com "radeonsi, gladius" e o Cinnamon abre.
  # (O nome correto e GBM_BACKENDS_PATH; GBM_DRIVERS_PATH NAO tem efeito.)
  grep -q '^GBM_BACKENDS_PATH=' "$ENV_FILE" || \
    echo 'GBM_BACKENDS_PATH=/opt/mesa-ps4-patched/lib/gbm' >> "$ENV_FILE"
  echo "Variaveis LD_LIBRARY_PATH/LIBGL_DRIVERS_PATH/GBM_BACKENDS_PATH persistidas em /etc/environment."
else
  echo "AVISO: $MESA_PATCHED_TAR nao encontrado -- rode mesa/01-build-mesa.sh antes"
  echo "       desta imagem pra incluir a correcao. Prosseguindo SEM o Mesa"
  echo "       patchado (fica valendo o mesa oficial do Arch, com o bug de"
  echo "       corrupção visual conhecido em CHIP_GLADIUS/CHIP_LIVERPOOL)."
fi


# Verificar módulos essenciais para Baikal
# Formato: "nome_modulo:config_option"
# O script verifica se existe como .ko OU se está built-in (=y) no .config
# NOTA: a Ethernet do Baikal é o driver MTS (CONFIG_MTS_GBE), NÃO sky2 — o
# sky2 é do Marvell Yukon (Aeolia/Belize) e forçá-lo a sondar a GBE Baikal
# já congelou o PCIe e o vídeo (patch sky2-baikal-gbe.patch, banido em
# 2026-07-22). Aqui o sky2 aparece só como built-in inofensivo: o ID do
# dispositivo Baikal (104d:90d8) não casa com a tabela do sky2.
REQUIRED_MODULES=(
  "mt76-sdio:CONFIG_MT76_SDIO"
  "btmtksdio:CONFIG_BT_MTKSDIO"
  "amdgpu:CONFIG_DRM_AMDGPU"
  "snd-hda-intel:CONFIG_SND_HDA_INTEL"
  "mts:CONFIG_MTS_GBE"
)
# Drivers built-in (=y) no kernel 7.0 - não precisam de .ko no initramfs
BUILTIN_DRIVERS=(
  "CONFIG_SKY2"
  "CONFIG_MT76_SDIO"
  "CONFIG_USB_XHCI_HCD"
  "CONFIG_USB_XHCI_AEOLIA"
  "CONFIG_SATA_AHCI"
  "CONFIG_MMC_SDHCI"
  "CONFIG_MMC_SDHCI_PCI"
)

KERNEL_CONFIG="$KERNEL_BUILD_DIR/.config"
echo "=== Verificando módulos essenciais ==="
for entry in "${REQUIRED_MODULES[@]}"; do
  mod="${entry%%:*}"
  cfg="${entry##*:}"
  mod_file=$(find "$MODULES_DIR" -name "${mod}.ko*" 2>/dev/null | head -1 || true)
  cfg_val=$(grep "^${cfg}=" "$KERNEL_CONFIG" 2>/dev/null | head -1 || true)
  if [ -n "$mod_file" ]; then
    echo "  OK (modulo): $mod -> $(basename "$mod_file")"
  elif [ -n "$cfg_val" ]; then
    echo "  OK (built-in): $mod -> $cfg_val"
  else
    echo "  FALTANDO: $mod"
  fi
done
echo "=== Verificando drivers built-in ==="
for cfg in "${BUILTIN_DRIVERS[@]}"; do
  cfg_val=$(grep "^${cfg}=" "$KERNEL_CONFIG" 2>/dev/null | head -1 || true)
  if [ -n "$cfg_val" ]; then
    echo "  OK (built-in): $cfg_val"
  else
    echo "  FALTANDO: $cfg"
  fi
done

echo "=== Criando initramfs (mkinitcpio) ==="
# Configurar mkinitcpio para kernel 7.0 (sem autodetect para evitar remover módulos no chroot)
cat > "$ROOTFS_DIR/etc/mkinitcpio.conf" << 'MKEOF'
MODULES=(ext4 ahci sd_mod btmtksdio amdgpu snd-hda-intel usbhid uas usb_storage)
BINARIES=(dmsetup)
FILES=(/lib/firmware/edid/ps4_tv_edid.bin)
HOOKS=(base udev modconf block ps4-internal-root filesystems keyboard fsck)
COMPRESSION="gzip"
MKEOF

# Copiar EDID firmware
mkdir -p "$ROOTFS_DIR/lib/firmware/edid"
cp "$SCRIPT_DIR/ps4_tv_edid.bin" "$ROOTFS_DIR/lib/firmware/edid/ps4_tv_edid.bin"

# Copiar firmwares genuínos Gladius GPU (AMD PS4 Pro)
echo "=== Copiando firmwares genuínos AMD Gladius GPU ==="
mkdir -p "$ROOTFS_DIR/lib/firmware/amdgpu"
if [ -d "$SCRIPT_DIR/firmware_gpu/amdgpu" ]; then
  cp -v "$SCRIPT_DIR/firmware_gpu/amdgpu"/gladius_*.bin "$ROOTFS_DIR/lib/firmware/amdgpu/" || true
fi

# Copiar firmwares MediaTek MT7668 (WiFi/BT Baikal)
echo "=== Copiando firmwares MediaTek MT7668 (WiFi/BT) ==="
mkdir -p "$ROOTFS_DIR/lib/firmware/mediatek"
if [ -d "$SCRIPT_DIR/firmware_wifi/mediatek" ]; then
  cp -v "$SCRIPT_DIR/firmware_wifi/mediatek"/* "$ROOTFS_DIR/lib/firmware/mediatek/" || true
fi
if [ -f "$KERNEL_BUILD_DIR/extra_firmware/WIFI_RAM_CODE_MT7668.bin" ]; then
  cp -v "$KERNEL_BUILD_DIR/extra_firmware/WIFI_RAM_CODE_MT7668.bin" "$ROOTFS_DIR/lib/firmware/mediatek/" || true
fi

# Copiar scripts de montagem nativa do HD interno PS4 (/dev/sda)
echo "=== Copiando scripts de montagem nativa do HD interno ==="
mkdir -p "$ROOTFS_DIR/usr/local/bin"
if [ -f "$SCRIPT_DIR/monta_particao.sh" ]; then
  cp -v "$SCRIPT_DIR/monta_particao.sh" "$ROOTFS_DIR/usr/local/bin/monta_particao.sh"
  cp -v "$SCRIPT_DIR/desmonta_particao.sh" "$ROOTFS_DIR/usr/local/bin/desmonta_particao.sh"
  cp -v "$SCRIPT_DIR/desmonta_todas.sh" "$ROOTFS_DIR/usr/local/bin/desmonta_todas.sh"
  cp -v "$SCRIPT_DIR/automount.sh" "$ROOTFS_DIR/usr/local/bin/automount.sh"
  chmod +x "$ROOTFS_DIR/usr/local/bin/monta_particao.sh" "$ROOTFS_DIR/usr/local/bin/desmonta_particao.sh" "$ROOTFS_DIR/usr/local/bin/desmonta_todas.sh" "$ROOTFS_DIR/usr/local/bin/automount.sh"
fi

# Pasta canônica da chave EAP do HD interno (usuário final).
# Não contém nenhum segredo no build: o usuário coloca a chave dumpada dele.
echo "=== Criando /etc/ps4-keys (chave EAP do usuário) ==="
install -d -m 700 -o root -g root "$ROOTFS_DIR/etc/ps4-keys"
cat > "$ROOTFS_DIR/etc/ps4-keys/LEIA-ME.txt" << 'KEYEOF'
Chave EAP do HD interno do PS4
==============================

O HD interno do PS4 é cifrado (dm-crypt / AES-XTS). Para o Linux montar as
partições do console (jogos, saves, dados), coloque aqui a chave EAP que VOCÊ
dumpou do SEU console:

    /etc/ps4-keys/eap_hdd_key.bin      (dono root, modo 600)

Formatos aceitos (o automount detecta):
  - binário cru de 32 bytes (saída do EAPDumper)   <- recomendado
  - arquivo de texto com 64 caracteres hex
  - a saída .txt do payload (o hex é extraído do texto)

Como instalar, a partir do PC (com SSH no PS4 ligado):

    distro/scripts/provisiona-chave.sh <arquivo> --ssh root@192.168.6.128

Ou direto no PS4:

    sudo install -d -m 700 /etc/ps4-keys
    sudo install -m 600 <arquivo> /etc/ps4-keys/eap_hdd_key.bin
    sudo systemctl restart ps4-automount.service

Conferir / montar:

    monta_particao.sh --check-key     # mostra QUAL arquivo de chave será usado
    ls -l /mnt/ps4_internal/          # sda27 (user), sda29 (eap_user), sda25 (update)
    desmonta_todas.sh                 # desmonta tudo e remove os mappers

Sem a chave o boot continua normal — o serviço ps4-automount só não monta nada
e avisa no log (journalctl -u ps4-automount).

A chave é um segredo: nunca comite, nunca deixe modo 644, nunca compartilhe.
KEYEOF
chmod 600 "$ROOTFS_DIR/etc/ps4-keys/LEIA-ME.txt"

if [ -f "$SCRIPT_DIR/scripts/provisiona-chave.sh" ]; then
  cp -v "$SCRIPT_DIR/scripts/provisiona-chave.sh" "$ROOTFS_DIR/usr/local/bin/provisiona-chave.sh"
  chmod +x "$ROOTFS_DIR/usr/local/bin/provisiona-chave.sh"
fi

# Diagnóstico do esquema de IV (iv_offset) — o monta_particao.sh já imprime
# dmsetup table/blkid/magic em caso de falha; não há script de tweak separado.

# pkg_pfs_tool é ferramenta de HOST para inspecionar PKG/PFS no PC. O binário do build
# é compilado com -march=native (CPU do PC), então NÃO deve ir para o PS4 (Jaguar/btver2;
# um build btver2 nunca foi testado). A partição sda27 (UFS2) monta nativamente
# no kernel do PS4 — não precisa desta ferramenta para montar/ler a partição.
# Mantido no repo apenas para uso offline no PC; NÃO é copiado para o rootfs.

# Configurar permissões full NOPASSWD e diretórios de montagem para usuário ps4
echo "=== Configurando permissões do usuário ps4 para o HD interno ==="
mkdir -p "$ROOTFS_DIR/mnt/ps4_internal"
chmod 777 "$ROOTFS_DIR/mnt/ps4_internal"
mkdir -p "$ROOTFS_DIR/etc/sudoers.d"
echo "ps4 ALL=(ALL:ALL) NOPASSWD: ALL" > "$ROOTFS_DIR/etc/sudoers.d/ps4-hdd"
chmod 440 "$ROOTFS_DIR/etc/sudoers.d/ps4-hdd"

# Regra udev para acesso direto aos dispositivos sda, mapper e dm-* sem sudo
mkdir -p "$ROOTFS_DIR/etc/udev/rules.d"
cat > "$ROOTFS_DIR/etc/udev/rules.d/99-ps4-disk-permissions.rules" << 'UDEVEOF'
KERNEL=="sda*", GROUP="disk", MODE="0666"
KERNEL=="dm-*", GROUP="disk", MODE="0666"
ENV{DM_NAME}=="ps4_*", GROUP="disk", MODE="0666"
UDEVEOF

cat > "$ROOTFS_DIR/etc/udev/rules.d/99-ps4-media.rules" << 'UDEVEOF'
# Partições do HD interno acessíveis com a chave EAP (validadas ao vivo 2026-11-13).
# sda13 NÃO entra: é o swap antigo (swapfs, chave versioned_key + OpenPsId),
# não é UFS2 e não é decifrável com a chave EAP.
ENV{DM_NAME}=="ps4_sda27", ENV{ID_FS_LABEL}="PS4_HDD_Games", ENV{ID_FS_TYPE}="ufs2", ENV{UDISKS_CAN_MOUNT}="1", ENV{UDISKS_SYSTEM}="0", ENV{UDISKS_NAME}="PS4 Internal HDD (user)"
ENV{DM_NAME}=="ps4_sda29", ENV{ID_FS_LABEL}="PS4_HDD_EapUser", ENV{ID_FS_TYPE}="ufs2", ENV{UDISKS_CAN_MOUNT}="1", ENV{UDISKS_SYSTEM}="0", ENV{UDISKS_NAME}="PS4 Internal HDD (eap_user)"
ENV{DM_NAME}=="ps4_sda25", ENV{ID_FS_LABEL}="PS4_HDD_Update", ENV{ID_FS_TYPE}="vfat", ENV{UDISKS_CAN_MOUNT}="1", ENV{UDISKS_SYSTEM}="0", ENV{UDISKS_NAME}="PS4 Internal HDD (update)"
UDEVEOF

# Serviço systemd de montagem automática no boot
cat > "$ROOTFS_DIR/etc/systemd/system/ps4-automount.service" << 'SERVICEEOF'
[Unit]
Description=PS4 Internal HDD Automatic Partition Mapper and FUSE Mount
After=local-fs.target
ConditionKernelCommandLine=!ps4root=internal
ConditionKernelCommandLine=!ps4root=internal-ro

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/bin/automount.sh
# MOUNT-07: desmonta TODAS as partições montadas em /mnt/ps4_internal e remove
# todos os mappers ps4_* — não só sda27 com caminho fixo (o HD interno pode ser
# /dev/sdb quando o HD USB de boot ocupa /dev/sda).
ExecStop=/usr/local/bin/desmonta_todas.sh

[Install]
WantedBy=multi-user.target
SERVICEEOF

ln -sf /etc/systemd/system/ps4-automount.service "$ROOTFS_DIR/etc/systemd/system/multi-user.target.wants/ps4-automount.service"

# Hook custom para time= do payload
mkdir -p "$ROOTFS_DIR/etc/initcpio/install"
cat > "$ROOTFS_DIR/etc/initcpio/install/set-time-from-cmdline" << 'HOOKEOF'
#!/bin/bash
build() {
  # The mkinitcpio busybox has no date applet (2026-11-30: "/init: line 8: date: not found").
  add_binary date
  add_runscript
}
HOOKEOF

cat > "$ROOTFS_DIR/etc/initcpio/hooks/set-time-from-cmdline" << 'HOOKEOF'
#!/bin/bash
run_hook() {
  for param in $(cat /proc/cmdline); do
    case "${param}" in
      time=*)
        TIMESTAMP="${param#time=}"
        if [ -n "${TIMESTAMP}" ] && [ "${TIMESTAMP}" -gt 0 ] 2>/dev/null; then
          # No hwclock: the PS4 has no RTC that Linux can read or write.
          if date -s "@${TIMESTAMP}" >/dev/null 2>&1; then
            echo "set-time-from-cmdline: clock set to @${TIMESTAMP}" > /dev/kmsg 2>/dev/null
          else
            echo "set-time-from-cmdline: date -s @${TIMESTAMP} FAILED" > /dev/kmsg 2>/dev/null
          fi
        fi
        ;;
    esac
  done
}
HOOKEOF

chmod +x "$ROOTFS_DIR/etc/initcpio/hooks/set-time-from-cmdline"

# Adicionar hook no mkinitcpio.conf
sed -i 's/HOOKS=(base /HOOKS=(base set-time-from-cmdline /' "$ROOTFS_DIR/etc/mkinitcpio.conf"

# Hook ps4-internal-root (internal rootfs via dm-linear on UFS2)
install -Dm755 "$SCRIPT_DIR/initcpio/hooks/ps4-internal-root"   "$ROOTFS_DIR/etc/initcpio/hooks/ps4-internal-root"
install -Dm644 "$SCRIPT_DIR/initcpio/install/ps4-internal-root" "$ROOTFS_DIR/etc/initcpio/install/ps4-internal-root"
# O hook já está no HOOKS via mkinitcpio.conf acima (after block)

# Gerar initramfs
cp "$BZIMAGE" "$ROOTFS_DIR/boot/vmlinuz-$KVER_FULL"
arch-chroot "$ROOTFS_DIR" mkinitcpio -k "$KVER_FULL" -g "/boot/initramfs-$KVER_FULL.img"

echo "=== Usando initramfs recem-gerado (mkinitcpio, reflete o rootfs desta build) ==="
cp "$ROOTFS_DIR/boot/initramfs-$KVER_FULL.img" "$INITRAMFS_OUT"
# O mkinitcpio cria a imagem com umask 077 (modo 600). Os others artefatos da
# tag ficam 644 — deixar o initramfs 600 quebra promote-release.sh e qualquer
# conferência manual feita por usuário normal (sem sudo).
chmod 644 "$INITRAMFS_OUT"

echo "=== Criando bootargs-7.0-$TAG.txt ==="
# UART (earlycon+console=uart8250,mmio32,0xC890E000 + console=tty0) e rootwait
# (nao rootdelay) sao obrigatorios aqui. Sem UART o log de boot fica cego; rootdelay=N
# dorme os N segundos completos mesmo com o disco pronto (rootwait mede ~10.5s
# mais rapido, validado 2026-07-28). Incidente 2026-07-30: este heredoc ainda
# tinha console=tty0 sem UART e rootdelay=10 -- 02-burn-image-7.0.sh grava
# esse bootargs.txt direto, sem passar pela tag validada em boot_referencia/.
# tsc=reliable (2026-11-27): without it the clocksource watchdog drops the TSC at
# ~1.8 s of boot and the kernel falls back to refined-jiffies (4 ms clock steps).
# Measured TSC is correct.
# 2026-11-30: aligned with the production bootargs (release 20261127-enxuto):
# keep_bootcon (UART log past ~0.64 s), module_blacklist=mts
# (mtsx replaces mts) and systemd.unit=multi-user.target. ps4root=internal and
# bootsrc=internal are NOT here on purpose: deploy-boot-ftp-7.0.sh appends them, and
# ps4root=internal only together with the key-bearing initramfs (--internal-root).
cat > "$BOOTARGS_OUT" << 'CMDLINEEOF'
panic=0 clocksource=tsc tsc=reliable consoleblank=0 net.ifnames=0 radeon.dpm=0 amdgpu.dpm=0 earlycon=uart8250,mmio32,0xC890E000 console=uart8250,mmio32,0xC890E000 console=tty0 keep_bootcon root=LABEL=psxitarch rw rootwait amdgpu.audio=1 usbcore.autosuspend=-1 video=HDMI-A-1:1920x1080@60 log_buf_len=4M module_blacklist=mts systemd.unit=multi-user.target
CMDLINEEOF

echo "=== Gerando /etc/fstab ==="
# Root entry: noatime (less writing) and errors=remount-ro.
# 2026-11-30: the CIFS share of the developer's PC is no longer part of the image
# (it is development-only; without the credentials the mount failed and left systemd
# "degraded"). It now comes from the private, unversioned .localdev/user_config.env,
# like the development user and the EAP key: LOCAL_CIFS_SHARE,
# LOCAL_CIFS_CREDENTIALS_FILE and optionally LOCAL_CIFS_MOUNTPOINT (default
# /mnt/hdauxiliar). See .localdev/user_config.env.example.
cat > "$ROOTFS_DIR/etc/fstab" << 'FSTABEOF'
LABEL=psxitarch  /               ext4  rw,noatime,errors=remount-ro  0 1
FSTABEOF
if [ -n "${LOCAL_CIFS_SHARE:-}" ]; then
  CIFS_MNT="${LOCAL_CIFS_MOUNTPOINT:-/mnt/hdauxiliar}"
  CIFS_CRED="${LOCAL_CIFS_CREDENTIALS_FILE:-}"
  if [ -z "$CIFS_CRED" ] || [ ! -s "$CIFS_CRED" ]; then
    echo "❌ ERRO FATAL: LOCAL_CIFS_SHARE is set but LOCAL_CIFS_CREDENTIALS_FILE ('$CIFS_CRED') is missing or empty."
    echo "   Without the credentials the mount fails on every boot. Create the file (username=/password= lines) or unset LOCAL_CIFS_SHARE."
    exit 1
  fi
  install -D -m 600 -o root -g root "$CIFS_CRED" "$ROOTFS_DIR/etc/samba/credentials"
  CIFS_ID="${LOCAL_UID:-0}"
  printf '%s  %s  cifs  credentials=/etc/samba/credentials,uid=%s,gid=%s,forceuid,forcegid,vers=3.0,iocharset=utf8,file_mode=0644,dir_mode=0755,_netdev,nofail,x-systemd.automount,x-systemd.mount-timeout=10s  0 0\n' \
    "$LOCAL_CIFS_SHARE" "$CIFS_MNT" "$CIFS_ID" "$CIFS_ID" >> "$ROOTFS_DIR/etc/fstab"
  mkdir -p "$ROOTFS_DIR$CIFS_MNT"
  echo "[info] Development CIFS mount (from .localdev): $LOCAL_CIFS_SHARE -> $CIFS_MNT (uid $CIFS_ID)"
else
  # --incremental: never carry a credential from an earlier build into the image tarball.
  rm -f "$ROOTFS_DIR/etc/samba/credentials"
  rmdir "$ROOTFS_DIR/mnt/hdauxiliar" 2>/dev/null || true
fi

echo "=== Copiando vram.txt ==="
if [ ! -f "$BOOT_DIR/vram.txt" ]; then
  echo "1024" > "$BOOT_DIR/vram.txt"
fi

echo "=== Criando tarball do rootfs ==="
tar -C "$ROOTFS_DIR" -cf "$OUTPUT_TAR" .

echo "=== Resumo ==="
echo "TAG: $TAG"
echo "Kernel version: $KVER_FULL"
echo "Rootfs tarball: $OUTPUT_TAR"
echo "Initramfs: $INITRAMFS_OUT"
echo "Bootargs: $BOOTARGS_OUT"
echo "Config: $CONFIG"
echo "bzImage: $BZIMAGE"
if [ -f "$MESA_PATCHED_TAR" ]; then
  echo "Mesa patchado (Gladius/Liverpool): INCLUIDO em /opt/mesa-ps4-patched + /etc/environment"
else
  echo "Mesa patchado (Gladius/Liverpool): NAO incluido (rode mesa/01-build-mesa.sh antes)"
fi
echo ""
echo "Próximos passos:"
echo "  sudo ./02-burn-image-7.0.sh /dev/sdX $TAG    (grava tudo, refaz o HD)"
echo "  sudo ./deploy-boot-7.0.sh $TAG               (só o boot, mantém o rootfs)"

# Sentinela de conclusão — evita ambiguidade sobre status do build
COMPLETE_MARKER="$BOOT_DIR/.build-complete-$TAG"
touch "$COMPLETE_MARKER"
echo "=== BUILD COMPLETO: $TAG ==="
echo "Sentinela criada: $COMPLETE_MARKER"
