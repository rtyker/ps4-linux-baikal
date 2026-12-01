#!/bin/bash
# 01-build-mesa.sh — Build do Mesa customizado para o GPU do PS4 (Liverpool/Gladius)
#
# Baixa o Mesa (versão compatível com o sistema instalado por padrão, ou a mais
# recente com --latest), aplica o patch PS4 Gladius/Liverpool
# (ps4-gladius-liverpool-patch/), compila nativamente (radeonsi + RADV) e
# empacota os artefatos prontos pra deploy via LD_LIBRARY_PATH no PS4.
#
# Uso:
#   ./01-build-mesa.sh                  # versão compatível com o mesa já instalado neste host
#   MESA_VERSION=26.1.5 ./01-build-mesa.sh   # versão específica
#   ./01-build-mesa.sh --latest         # última release estável do Mesa upstream
#
# Requisito de compatibilidade: o build é NATIVO (não cross-compile) — só faz
# sentido rodar num host x86_64 com glibc/libdrm na mesma versão (ou compatível)
# do PS4 alvo. Confirmado em 2026-07-24: host e PS4 rodavam exatamente a mesma
# versão de glibc (2.43+r37) e libdrm (2.4.134), então os .so resultantes
# funcionam por ABI sem cross-compile. Se o PS4 estiver em versão bem diferente,
# builde direto nele (mais lento) ou monte um chroot/container com a mesma libc.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_ROOT="/mnt/hdauxiliar/temp/mesa_build"
TARBALL_DIR="/mnt/hdauxiliar/temp/sourceballs"
PATCH_DIR="$SCRIPT_DIR/ps4-gladius-liverpool-patch"
PATCH_FILE="$PATCH_DIR/mesa-26.1.5-ps4-gladius-liverpool.patch"
ARTIFACTS_DIR="$SCRIPT_DIR/build_artifacts"

# --- Seleção de versão --------------------------------------------------
resolve_version() {
	if [ -n "${MESA_VERSION:-}" ]; then
		echo "$MESA_VERSION"
		return
	fi
	if [ "${1:-}" = "--latest" ]; then
		# Última tag "mesa-X.Y.Z" do repositório oficial (sem pre-releases rc/beta)
		curl -sL "https://gitlab.freedesktop.org/api/v4/projects/176/repository/tags?order_by=updated&per_page=20" |
			grep -oE '"name":"mesa-[0-9]+\.[0-9]+\.[0-9]+"' |
			grep -voE 'rc|beta' |
			head -1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' && return
		echo "ERRO: nao consegui consultar a API do GitLab pra achar a ultima versao" >&2
		exit 1
	fi
	# Padrão: versão do Mesa já instalado neste host (== compatibilidade
	# garantida por ABI com o PS4, que roda a mesma base Arch rolling).
	pacman -Q mesa 2>/dev/null | awk '{print $2}' | sed -E 's/^[0-9]+://; s/-[0-9]+$//'
}

MESA_VERSION="$(resolve_version "${1:-}")"
if [ -z "$MESA_VERSION" ]; then
	echo "ERRO: nao foi possivel determinar a versao do Mesa a compilar." >&2
	echo "       Defina MESA_VERSION=X.Y.Z manualmente ou use --latest." >&2
	exit 1
fi

echo "=== Mesa version selecionada: $MESA_VERSION ==="

MESA_SRC_DIR="$BUILD_ROOT/mesa-$MESA_VERSION"
BUILD_DIR="$MESA_SRC_DIR/build"

# MESA_DEBUG=1: build de diagnóstico (asserts ligados + símbolos) para capturar
# hangs da GPU. Usa diretório de build,
# artefatos e tarball PRÓPRIOS e NUNCA grava o pacote "latest" consumido pela
# imagem. Instalar no PS4 em /opt/mesa-ps4-debug (não sobrescreve o patched).
MESA_DEBUG="${MESA_DEBUG:-0}"
if [ "$MESA_DEBUG" = "1" ]; then
	BUILD_DIR="$MESA_SRC_DIR/build-debug"
	ARTIFACTS_DIR="$SCRIPT_DIR/build_artifacts_debug"
	MESON_BUILDTYPE="debugoptimized"
	MESON_NDEBUG="false"
	PKG_SUFFIX="-debug"
else
	MESON_BUILDTYPE="release"
	MESON_NDEBUG="true"
	PKG_SUFFIX=""
fi
echo "=== Build type: $MESON_BUILDTYPE (b_ndebug=$MESON_NDEBUG) ==="
MESA_TAR="$TARBALL_DIR/mesa-$MESA_VERSION.tar.xz"

mkdir -p "$BUILD_ROOT" "$TARBALL_DIR" "$ARTIFACTS_DIR"

# --- Dependências de build (host) ---------------------------------------
echo "=== Conferindo dependencias de build ==="
pacman -S --needed --noconfirm \
	base-devel meson ninja git pkgconf python python-mako \
	llvm clang libdrm wayland libglvnd libunwind libxml2 libxkbcommon \
	glslang 2>&1 | tail -5

# --- Download (automático se não existir em cache) ----------------------
if [ ! -f "$MESA_TAR" ]; then
	echo "=== Baixando mesa-$MESA_VERSION.tar.xz de archive.mesa3d.org ==="
	curl -fL "https://archive.mesa3d.org/mesa-$MESA_VERSION.tar.xz" -o "$MESA_TAR.tmp"
	mv "$MESA_TAR.tmp" "$MESA_TAR"
else
	echo "=== Usando tarball em cache: $MESA_TAR ==="
fi

# --- Extração -------------------------------------------------------------
if [ ! -d "$MESA_SRC_DIR" ]; then
	echo "=== Extraindo mesa-$MESA_VERSION.tar.xz ==="
	mkdir -p "$MESA_SRC_DIR"
	tar -xf "$MESA_TAR" -C "$BUILD_ROOT"
fi

# --- Aplicação do patch PS4 (idempotente) --------------------------------
echo "=== Aplicando patch PS4 Gladius/Liverpool ==="
cd "$MESA_SRC_DIR"
if patch -p1 --dry-run -R -s < "$PATCH_FILE" >/dev/null 2>&1; then
	echo "  (patch ja aplicado, pulando)"
else
	patch -p1 --verbose < "$PATCH_FILE"
fi

# --- Patch do ACO: GFX7 usa MUBUF-addr64 em vez de FLAT (idempotente) -------
# O flat_store/flat_load trava o anel gfx do PS4.
ACO_PATCH_FILE="$PATCH_DIR/mesa-26.2.7-aco-gfx7-mubuf-addr64.patch"
if [ -f "$ACO_PATCH_FILE" ]; then
	echo "=== Aplicando patch ACO GFX7 MUBUF-addr64 ==="
	if patch -p1 --dry-run -R -s < "$ACO_PATCH_FILE" >/dev/null 2>&1; then
		echo "  (patch ja aplicado, pulando)"
	elif patch -p1 --dry-run -s < "$ACO_PATCH_FILE" >/dev/null 2>&1; then
		patch -p1 --verbose < "$ACO_PATCH_FILE"
	else
		echo "ERRO: patch ACO nao aplica nem reverte limpo nesta versao do Mesa ($MESA_VERSION)" >&2
		exit 1
	fi
fi

# --- Patch F-P1: FCE sem predicação no GFX7 do PS4 (Gladius/Liverpool) ------
# O SET_PREDICATION BOOL64 do fast-clear-eliminate trava o PFP (firmware feature 21).
# Sem o predicado, o FCE roda incondicionalmente (correto mas mais lento).
F_P1_PATCH_FILE="$PATCH_DIR/mesa-26.2.7-radv-gfx7-ps4-no-bool64-predication.patch"
if [ -f "$F_P1_PATCH_FILE" ]; then
	echo "=== Aplicando patch F-P1 (FCE sem predicação no GFX7 do PS4) ==="
	if patch -p1 --dry-run -R -s < "$F_P1_PATCH_FILE" >/dev/null 2>&1; then
		echo "  (patch ja aplicado, pulando)"
	elif patch -p1 --dry-run -s < "$F_P1_PATCH_FILE" >/dev/null 2>&1; then
		patch -p1 --verbose < "$F_P1_PATCH_FILE"
	else
		echo "ERRO: patch F-P1 nao aplica nem reverte limpo nesta versao do Mesa ($MESA_VERSION)" >&2
		exit 1
	fi
fi

# --- Patch F-C1: sem encadeamento de IB nas filas de compute do PS4 (o MEC busca o IB encadeado com o VMID do
# pacote, que o RADV deixa em 0, e trava).
F_C1_PATCH_FILE="$PATCH_DIR/mesa-26.2.7-radv-gfx7-ps4-no-compute-ib-chaining.patch"
if [ -f "$F_C1_PATCH_FILE" ]; then
	echo "=== Aplicando patch F-C1 (sem encadeamento de IB em compute no PS4) ==="
	if patch -p1 --dry-run -R -s < "$F_C1_PATCH_FILE" >/dev/null 2>&1; then
		echo "  (patch ja aplicado, pulando)"
	elif patch -p1 --dry-run -s < "$F_C1_PATCH_FILE" >/dev/null 2>&1; then
		patch -p1 --verbose < "$F_C1_PATCH_FILE"
	else
		echo "ERRO: patch F-C1 nao aplica nem reverte limpo nesta versao do Mesa ($MESA_VERSION)" >&2
		exit 1
	fi
fi

# --- Patch F-N1: PS4 Pro (Gladius) em Neo — IA_MULTI_VGT_PARAM na copia do uconfig (0xc258), como a Gnm da Sony
# (libSceGnmDriverForNeoMode.sprx). Sem ele, qualquer draw com > 5 primitivas por instancia trava a GPU em Neo
# (GL, Vulkan, Weston, X).
F_N1_PATCH_FILE="$PATCH_DIR/mesa-26.2.7-ps4-gladius-neo-ia-multi-vgt-param-uconfig.patch"
if [ -f "$F_N1_PATCH_FILE" ]; then
	echo "=== Aplicando patch F-N1 (Gladius Neo: IA_MULTI_VGT_PARAM no uconfig) ==="
	if patch -p1 --dry-run -R -s < "$F_N1_PATCH_FILE" >/dev/null 2>&1; then
		echo "  (patch ja aplicado, pulando)"
	elif patch -p1 --dry-run -s < "$F_N1_PATCH_FILE" >/dev/null 2>&1; then
		patch -p1 --verbose < "$F_N1_PATCH_FILE"
	else
		echo "ERRO: patch F-N1 nao aplica nem reverte limpo nesta versao do Mesa ($MESA_VERSION)" >&2
		exit 1
	fi
fi

# --- Patch F-N2: PS4 Pro (Gladius) em Neo (max_se == 4) — sem fast clear de CMASK (radeonsi + RADV, como o
# RADV_DEBUG=nofastclears). Em Neo o CB enderaça o CMASK de outro jeito e metade dos blocos 8x8 se perde em alvos
# > 512 px (artefatos no Steam/Overwatch).
F_N2_PATCH_FILE="$PATCH_DIR/mesa-26.2.7-ps4-gladius-neo-no-cmask-fast-clear.patch"
if [ -f "$F_N2_PATCH_FILE" ]; then
	echo "=== Aplicando patch F-N2 (Gladius Neo: sem fast clear de CMASK) ==="
	if patch -p1 --dry-run -R -s < "$F_N2_PATCH_FILE" >/dev/null 2>&1; then
		echo "  (patch ja aplicado, pulando)"
	elif patch -p1 --dry-run -s < "$F_N2_PATCH_FILE" >/dev/null 2>&1; then
		patch -p1 --verbose < "$F_N2_PATCH_FILE"
	else
		echo "ERRO: patch F-N2 nao aplica nem reverte limpo nesta versao do Mesa ($MESA_VERSION)" >&2
		exit 1
	fi
fi

# --- Patch F-N3: PS4 Pro (Gladius) em Neo (max_se == 4) — sem HTILE (RADV use_hiz=false, radeonsi NO_HTILE, como o
# RADV_DEBUG=nohiz). Em Neo o DB enderaça o HTILE de outro jeito e blocos do depth buffer perdem a profundidade
# (geometria escondida aparece: artefatos do Overwatch no fundo e no rosto do herói).
F_N3_PATCH_FILE="$PATCH_DIR/mesa-26.2.7-ps4-gladius-neo-no-htile.patch"
if [ -f "$F_N3_PATCH_FILE" ]; then
	echo "=== Aplicando patch F-N3 (Gladius Neo: sem HTILE) ==="
	if patch -p1 --dry-run -R -s < "$F_N3_PATCH_FILE" >/dev/null 2>&1; then
		echo "  (patch ja aplicado, pulando)"
	elif patch -p1 --dry-run -s < "$F_N3_PATCH_FILE" >/dev/null 2>&1; then
		patch -p1 --verbose < "$F_N3_PATCH_FILE"
	else
		echo "ERRO: patch F-N3 nao aplica nem reverte limpo nesta versao do Mesa ($MESA_VERSION)" >&2
		exit 1
	fi
fi

# --- Instrumentacao de diagnostico (so builds MESA_DEBUG=1): marcadores PFP/ME antes/depois dos COPY_DATA de
# clear metadata no GFX7, lidos pelo HANGDIAG do kernel no timeout.
HD_PATCH_FILE="$PATCH_DIR/mesa-26.2.7-radv-hangdiag-markers.patch"
if [ "$MESA_DEBUG" = "1" ] && [ -f "$HD_PATCH_FILE" ]; then
	echo "=== Aplicando instrumentacao RADV hangdiag-markers ==="
	if patch -p1 --dry-run -R -s < "$HD_PATCH_FILE" >/dev/null 2>&1; then
		echo "  (patch ja aplicado, pulando)"
	elif patch -p1 --dry-run -s < "$HD_PATCH_FILE" >/dev/null 2>&1; then
		patch -p1 --verbose < "$HD_PATCH_FILE"
	else
		echo "ERRO: patch hangdiag-markers nao aplica nem reverte limpo ($MESA_VERSION)" >&2
		exit 1
	fi
fi

# --- Configuração via Meson ----------------------------------------------
# gallium-drivers=radeonsi e vulkan-drivers=amd sao os unicos drivers
# necessarios para o GPU real do PS4/PS4 Pro (Liverpool/Gladius, familia GCN
# "Sea Islands"/GFX7). NAO usar swrast/virgl/lima/etnaviv/kmsro aqui -- essas
# sao para GPUs ARM embarcadas ou renderizacao por software, irrelevantes pro
# nosso hardware (isso era um bug da versao anterior deste script: sem
# "radeonsi" na lista, o build nem gerava o radeonsi_dri.so).
echo "=== Configurando build com Meson ==="
if [ ! -d "$BUILD_DIR" ]; then
	meson setup "$BUILD_DIR" \
		-Dgallium-drivers=radeonsi \
		-Dvulkan-drivers=amd \
		-Dplatforms=x11 \
		-Dgles1=disabled \
		-Dgles2=enabled \
		-Dglx=dri \
		-Degl=enabled \
		-Dgbm=enabled \
		-Dgallium-va=enabled \
		-Dvideo-codecs=all \
		-Dllvm=enabled \
		-Dvalgrind=disabled \
		-Dbuildtype="$MESON_BUILDTYPE" \
		-Db_ndebug="$MESON_NDEBUG"
else
	# Reconhecer opções de meson que mudaram e reconfigurar
	meson configure "$BUILD_DIR" \
		-Dgallium-drivers=radeonsi \
		-Dvulkan-drivers=amd \
		-Dplatforms=x11 \
		-Dgles1=disabled \
		-Dgles2=enabled \
		-Dglx=dri \
		-Degl=enabled \
		-Dgbm=enabled \
		-Dgallium-va=enabled \
		-Dvideo-codecs=all \
		-Dllvm=enabled \
		-Dvalgrind=disabled \
		-Dbuildtype="$MESON_BUILDTYPE" \
		-Db_ndebug="$MESON_NDEBUG"
fi

# --- Compilação -----------------------------------------------------------
echo "=== Compilando com ninja ==="
ninja -C "$BUILD_DIR" -j"$(nproc)"

# --- Empacotamento dos artefatos -------------------------------------------
echo "=== Instalando artefatos para $ARTIFACTS_DIR ==="
rm -rf "$ARTIFACTS_DIR"
meson install -C "$BUILD_DIR" --destdir "$ARTIFACTS_DIR"

# Achar o prefixo real dentro do destdir (varia com --prefix do meson, default /usr/local)
INSTALL_ROOT="$(find "$ARTIFACTS_DIR" -maxdepth 3 -iname lib -type d | head -1 | xargs dirname)"

echo ""
echo "=== Resumo do build ==="
echo "Mesa $MESA_VERSION, patch PS4 Gladius/Liverpool aplicado."
find "$INSTALL_ROOT" \( -iname "radeonsi_dri.so" -o -iname "libvulkan_radeon.so" -o -iname "libGLX_mesa.so*" -o -iname "libEGL_mesa.so*" -o -iname "libgbm.so*" \) -exec ls -lh {} \;

# Tarball final pronto pra copiar/testar no PS4 via LD_LIBRARY_PATH, e um
# "latest" estavel (copia, nao symlink -- symlink quebraria se alguem mover a
# pasta mesa/ inteira) para o pipeline de imagem (01-build-image-7.0.sh)
# consumir sem precisar saber a versao exata compilada.
TARBALL_OUT="$SCRIPT_DIR/mesa-$MESA_VERSION-ps4-gladius-liverpool$PKG_SUFFIX.tar.xz"
TARBALL_LATEST="$SCRIPT_DIR/mesa-ps4-gladius-liverpool-latest.tar.xz"
tar -cJf "$TARBALL_OUT" -C "$INSTALL_ROOT" .
if [ "$MESA_DEBUG" = "1" ]; then
	echo "MESA_DEBUG=1: pacote 'latest' NÃO foi alterado."
	echo "Instalar no PS4: tar xJf $(basename "$TARBALL_OUT") -C /opt/mesa-ps4-debug"
	exit 0
fi
cp -f "$TARBALL_OUT" "$TARBALL_LATEST"
echo ""
echo "=== Build concluido ==="
echo "Artefatos: $INSTALL_ROOT"
echo "Pacote:    $TARBALL_OUT"
echo "Latest:    $TARBALL_LATEST  (consumido automaticamente por 01-build-image-7.0.sh)"
echo ""
echo "Para testar manualmente no PS4 (sem sobrescrever o Mesa do sistema):"
echo "  scp \"$TARBALL_OUT\" root@<ip-ps4>:/opt/"
echo "  ssh root@<ip-ps4> 'mkdir -p /opt/mesa-ps4-patched && tar xJf /opt/$(basename "$TARBALL_OUT") -C /opt/mesa-ps4-patched'"
echo "  # depois, como o usuario da sessao grafica:"
echo "  export LIBGL_DRIVERS_PATH=/opt/mesa-ps4-patched/lib/dri"
echo "  export LD_LIBRARY_PATH=/opt/mesa-ps4-patched/lib:\$LD_LIBRARY_PATH"
echo "  glxinfo | grep renderer   # deve mostrar 'gladius', nao 'kaveri'"
echo ""
echo "Este pacote 'latest' ja e incorporado automaticamente pelo pipeline de"
echo "imagem (distro/01-build-image-7.0.sh), que extrai ele"
echo "para /opt/mesa-ps4-patched dentro do rootfs e persiste as variaveis de"
echo "ambiente via /etc/environment -- nao precisa fazer deploy manual pra"
echo "isso valer na proxima imagem gravada."
