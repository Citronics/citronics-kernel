#!/bin/bash
set -e

if [ -z "${1:-}" ]; then
  echo "ERROR: Phone argument required" >&2
  echo "Usage: $0 <phone> [kernel-name-filter]" >&2
  exit 1
fi
PHONE="$1"

CONFIG_LOCALVERSION="-citronics-lime-${PHONE}"

ROOT_DIR=$(pwd)

# RELEASE_TAG is the tag CI just created: with several tags on one commit,
# git describe may pick another one and the packages get its version
TAG=${RELEASE_TAG:-$(git describe --tags --exact-match 2>/dev/null)} || TAG=""
if [ -n "$TAG" ]; then
  PKG_VERSION=${TAG#v}
  # Release candidates: v3.2-rc1 -> 3.2~rc1 so dpkg sorts the RC before the final 3.2
  PKG_VERSION=${PKG_VERSION//-rc/\~rc}
else
  PKG_VERSION=$(git describe --tags --always 2>/dev/null || echo "0.0")
  PKG_VERSION=${PKG_VERSION#v}
  echo "WARNING: No exact git tag on current commit. Using version: $PKG_VERSION" >&2
  echo "         For releases, tag first, above the latest tag (git describe --tags --abbrev=0)" >&2
fi

CONFIGS_DIR="$ROOT_DIR/configs"
SOURCES_DIR="$ROOT_DIR/sources"
OUTPUT_BASE="$ROOT_DIR/output"
BUILD_BASE="$ROOT_DIR/build"
KERNELS_CONF="$ROOT_DIR/kernels.conf"

if [ ! -f "$KERNELS_CONF" ]; then
  echo "ERROR: kernels.conf not found" >&2
  exit 1
fi

# Allow building a single kernel: ./build-all-kernels.sh <phone> msm8x74-6.12-rc
FILTER="${2:-}"

mkdir -p "$SOURCES_DIR"

# Collect available kernel names for validation
AVAILABLE_KERNELS=()
while IFS= read -r line; do
  [[ "$line" =~ ^[[:space:]]*# ]] && continue
  [[ -z "${line// /}" ]] && continue
  PHONE_COL=$(echo "$line" | awk '{print $1}')
  [ "$PHONE_COL" = "$PHONE" ] && AVAILABLE_KERNELS+=("$(echo "$line" | awk '{print $2}')")
done < "$KERNELS_CONF"

# Validate filter against available kernels
if [ -n "$FILTER" ]; then
  FOUND=0
  for k in "${AVAILABLE_KERNELS[@]}"; do
    [ "$k" = "$FILTER" ] && FOUND=1 && break
  done
  if [ "$FOUND" -eq 0 ]; then
    echo "ERROR: Unknown kernel '$FILTER'" >&2
    echo "Available kernels:" >&2
    for k in "${AVAILABLE_KERNELS[@]}"; do
      echo "  - $k" >&2
    done
    exit 1
  fi
fi

BUILD_COUNT=0

while IFS= read -r line; do
  # Skip comments and empty lines
  [[ "$line" =~ ^[[:space:]]*# ]] && continue
  [[ -z "${line// /}" ]] && continue

  LINE_PHONE=$(echo "$line" | awk '{print $1}')
  NAME=$(echo "$line" | awk '{print $2}')
  REPO_URL=$(echo "$line" | awk '{print $3}')
  BRANCH=$(echo "$line" | awk '{print $4}')
  KERN_ARCH=$(echo "$line" | awk '{print $5}')
  KERN_ARCH="${KERN_ARCH:-arm}"
  COMPONENT=$(echo "$line" | awk '{print $6}')
  COMPONENT="${COMPONENT:-main}"
  FLAGS=$(echo "$line" | awk '{print $7}')
  
  if [ "$KERN_ARCH" = "arm64" ]; then
    ARCH="arm64"
    CROSS_COMPILE="aarch64-linux-gnu-"
  else
    ARCH="arm"
    CROSS_COMPILE="arm-linux-gnueabihf-"
  fi
  
  if [ "$LINE_PHONE" != "$PHONE" ]; then continue; fi

  # If filter is set, skip non-matching kernels
  if [ -n "$FILTER" ] && [ "$NAME" != "$FILTER" ]; then
    continue
  fi

  # Restrict to a set of kernel names (set by release.sh from
  # changed-kernels.sh, so unchanged kernels are not rebuilt).
  if [ -n "${ONLY_KERNELS:-}" ]; then
    case " $ONLY_KERNELS " in
      *" $NAME "*) ;;
      *) echo "   skipping $NAME (unchanged)"; continue ;;
    esac
  fi

  # Optional component filtering, for local builds. Both unset (as in CI):
  # build everything.
  if [ -n "${ONLY_COMPONENT:-}" ] && [ "$COMPONENT" != "$ONLY_COMPONENT" ]; then
    continue
  fi
  if [ -n "${SKIP_COMPONENT:-}" ] && [ "$COMPONENT" = "$SKIP_COMPONENT" ]; then
    continue
  fi

  # The kernel release string ends with the package version, so each build
  # has its own package name, /lib/modules directory and /usr/lib DTBs: a
  # device that falls back to its previous boot set boots that kernel with
  # its own modules. An rc kernel also carries -rc, so its packages never
  # share a name with the release kernel of the same version. Package names
  # allow no "~" (3.2~rc3.19).
  LOCALVERSION_SUFFIX="$CONFIG_LOCALVERSION"
  if [ "$COMPONENT" = "rc" ]; then
    LOCALVERSION_SUFFIX="${CONFIG_LOCALVERSION}-rc"
  fi
  LOCALVERSION_SUFFIX="${LOCALVERSION_SUFFIX}-$(printf '%s' "$PKG_VERSION" | tr '~' '-')"
  if [ "$FLAGS" = "meta" ] && [ "$COMPONENT" != "main" ]; then
    echo "ERROR: $NAME is a $COMPONENT kernel; only a main kernel may provide the meta-package" >&2
    exit 1
  fi

  CONFIG_FILE="${CONFIGS_DIR}/${NAME}.config"
  SOURCE_DIR="${SOURCES_DIR}/${NAME}"
  OUTPUT_DIR="${OUTPUT_BASE}/${NAME}"
  BUILD_DIR="${BUILD_BASE}/${NAME}"

  rm -rf "$OUTPUT_DIR"

  if [ ! -f "$CONFIG_FILE" ]; then
    echo "ERROR: Config file not found: $CONFIG_FILE" >&2
    exit 1
  fi

  echo "🔁 Building kernel: $NAME"
  echo "   Repo:   $REPO_URL (branch: $BRANCH)"
  echo "   Config: $CONFIG_FILE"
  echo "   Component: $COMPONENT"

  # Clone or fetch the kernel source
  if [ -d "$SOURCE_DIR/.git" ]; then
    echo "   Fetching updates..."
    git -C "$SOURCE_DIR" fetch origin "$BRANCH"
    # reset --hard, not "checkout FETCH_HEAD -- .": the latter updates the
    # working tree but leaves HEAD where it was, so scripts/setlocalversion
    # stamps the package with the *previous* commit while the source is new.
    # CI always takes the clone path below, so this only ever bit local rebuilds
    # - which is exactly where a wrong -g<sha> suffix is hardest to notice.
    git -C "$SOURCE_DIR" reset --hard FETCH_HEAD
  else
    echo "   Cloning..."
    rm -rf "$SOURCE_DIR"
    git clone --depth 1 --single-branch --branch "$BRANCH" "$REPO_URL" "$SOURCE_DIR"
  fi

  # Clean up any previous build dir
  rm -rf "$BUILD_DIR"
  mkdir -p "$BUILD_DIR"

  # Copy source to build dir (avoid polluting the cached clone)
  cp -a "$SOURCE_DIR/." "$BUILD_DIR/"

  cd "$BUILD_DIR"

  # Setup build environment
  export ARCH="$ARCH"
  export CROSS_COMPILE="$CROSS_COMPILE"
  export DEBEMAIL="info@citronics.eu"
  export DEBFULLNAME="Citronics"

  # Copy config and build
  cp "$CONFIG_FILE" .config
  make olddefconfig

  echo "🚧 Building kernel .deb packages for $NAME"
  # DPKG_FLAGS=-d: older kbuild (<= 6.15) generates cross-unfriendly
  # Build-Depends (unannotated libssl-dev resolves to the host arch), so
  # dpkg-checkbuilddeps fails on a cross runner even with all real deps
  # installed. 6.18+ annotates :native correctly; -d is a no-op there.
  # bindeb-pkg, not deb-pkg: only the binary debs are released, and the
  # source package kbuild would also build is "3.0 (quilt)", which dpkg-source
  # >= 1.23 rejects for a version without a Debian revision (3.2~rc3.19).
  make -j$(nproc) \
       LOCALVERSION="$LOCALVERSION_SUFFIX" \
       KDEB_PKGVERSION="$PKG_VERSION" \
       DPKG_FLAGS="-d" \
       bindeb-pkg

  # Move packages to output
  mkdir -p "$OUTPUT_DIR"
  cd "$BUILD_DIR/.."
  mv ./*.deb "$OUTPUT_DIR/" 2>/dev/null || true

  # Also check build dir parent for debs (different kernel versions place them differently)
  cd "$BUILD_DIR"
  mv ../*.deb "$OUTPUT_DIR/" 2>/dev/null || true

  rm -f "$OUTPUT_DIR"/*-dbg_*.deb "$OUTPUT_DIR"/linux-libc-dev_*.deb

  # The phone's default kernel ("meta" in kernels.conf) also gets the
  # linux-image-citronics-lime-<phone> meta-package: it depends on this exact
  # kernel package, so installing a newer meta upgrades devices to the kernel
  # of this release.
  if [ "$FLAGS" = "meta" ]; then
    KREL=$(make -s -C "$BUILD_DIR" LOCALVERSION="$LOCALVERSION_SUFFIX" kernelrelease)
    if [ "$KERN_ARCH" = "arm64" ]; then DEB_ARCH=arm64; else DEB_ARCH=armhf; fi
    META="linux-image-citronics-lime-${PHONE}"
    META_DIR=$(mktemp -d)
    chmod 0755 "$META_DIR"
    mkdir -p "$META_DIR/DEBIAN" "$META_DIR/usr/share/doc/$META"
    cat > "$META_DIR/DEBIAN/control" <<CONTROL
Package: $META
Version: $PKG_VERSION
Architecture: $DEB_ARCH
Maintainer: Citronics <info@citronics.eu>
Depends: linux-image-$KREL (= $PKG_VERSION)
Section: kernel
Priority: optional
Description: Citronics Lime kernel for ${PHONE} (meta-package)
 Depends on the current Citronics Lime kernel for ${PHONE}, $KREL, built
 from $NAME. Upgrading this package upgrades the kernel.
CONTROL
    printf 'This meta-package contains no files of its own; the kernel it depends on\nis licensed under GPL-2.0 (see the linux-image-%s package).\n' "$KREL" \
      > "$META_DIR/usr/share/doc/$META/copyright"
    dpkg-deb --root-owner-group --build "$META_DIR" "$OUTPUT_DIR/${META}_${PKG_VERSION}_${DEB_ARCH}.deb"
    rm -rf "$META_DIR"
  fi

  BUILD_COUNT=$((BUILD_COUNT + 1))
  echo "✅ Done: $OUTPUT_DIR"
  cd "$ROOT_DIR"
done < "$KERNELS_CONF"

if [ "$BUILD_COUNT" -eq 0 ]; then
  echo "ERROR: No kernels were built." >&2
  exit 1
fi

echo ""
echo "🎉 $BUILD_COUNT kernel(s) built successfully."
echo "Output:"
ls -la "$OUTPUT_BASE"/*/
