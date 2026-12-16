#!/bin/bash
# Build the standalone Soloist service and its isolated ARMhf Debian runtime.
# Run as root in a Debian Trixie build container. No Soloist binary is fetched or
# included here: armhf dependency packages are resolved and downloaded by apt.

set -eu

here=$1
version=$2
out=$3

PKG=openframe-spotify-soloist
RUNTIME_PKG=openframe-spotify-soloist-armhf-runtime
QEMU_PKG=openframe-spotify-soloist-qemu-arm
QEMU_VERSION=1:10.0.13+ds-0+deb13u1
QEMU_SHA256=ac72cb41df4f296756b227dbf31158f4acd30993b348431f6e96fbf72630cc1c
SHIM_VERSION=0.2.13
SHIM_REVISION=f0924e7a8702c34e12a625908bf1dbfbc3687461
SHIM_SHA256=c24f3851a097892fddb18171ae7c3201925e339d0827fb45589a02c33944d554
SHIM_ELF_SHA256=89512519b91bb08503b3c884f808be460524f667cfe3e70982cda8c8d6d30be4
SHIM_ARCHIVE=soloist-shim-${SHIM_VERSION}-armhf.tar.gz
SHIM_URL=https://github.com/foonerd/alsa_soloist_connect/releases/download/shim-v${SHIM_VERSION}/$SHIM_ARCHIVE

export DEBIAN_FRONTEND=noninteractive
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
runtime_source=$work/runtime
mkdir -p "$runtime_source" "$work/debs" "$work/qemu-debs"

if [ -z "${OF_SOLOIST_RUNTIME_ROOT:-}" ] || [ -z "${OF_SOLOIST_QEMU_ROOT:-}" ]; then
	apt-get -qq --error-on=any update
	apt-get -qq install -y --no-install-recommends ca-certificates dpkg-dev \
		apt-utils curl coreutils gcc-arm-linux-gnueabihf \
		libc6-dev-armhf-cross >/dev/null
	[ -n "${OF_SOLOIST_RUNTIME_ROOT:-}" ] || dpkg --add-architecture armhf
	[ -n "${OF_SOLOIST_QEMU_ROOT:-}" ] || dpkg --add-architecture i386
	apt-get -qq --error-on=any update
fi

if [ -n "${OF_SOLOIST_RUNTIME_ROOT:-}" ]; then
	cp -R "$OF_SOLOIST_RUNTIME_ROOT"/. "$runtime_source/"
	printf 'fixture runtime\ntree: %s\n' "$OF_SOLOIST_RUNTIME_ROOT" > "$work/runtime.packages"
else
	apt-get -y --download-only --no-install-recommends \
		-o Dir::Cache::archives="$work/debs" \
		-o APT::Keep-Downloaded-Packages=true \
		install libasound2t64:armhf libc6:armhf libgcc-s1:armhf \
		libatomic1:armhf >/dev/null
	: > "$work/runtime.packages"
	for deb in "$work/debs"/*.deb; do
		[ -e "$deb" ] || { echo "apt downloaded no ARMhf runtime packages" >&2; exit 1; }
		printf '%s %s %s\n' \
			"$(dpkg-deb -f "$deb" Package)" \
			"$(dpkg-deb -f "$deb" Version)" \
			"$(dpkg-deb -f "$deb" Architecture)" >> "$work/runtime.packages"
		dpkg-deb -x "$deb" "$runtime_source"
		name=$(dpkg-deb -f "$deb" Package)
		copyright_file=$runtime_source/usr/share/doc/$name/copyright
		if [ -f "$copyright_file" ]; then
			install -D -m 0644 "$copyright_file" \
				"$work/runtime-copyrights/$name"
		fi
	done
	(cd "$work/debs" && sha256sum ./*.deb) > "$work/runtime.sha256"
fi

qemu_source=$work/qemu
if [ -n "${OF_SOLOIST_QEMU_ROOT:-}" ]; then
	cp -R "$OF_SOLOIST_QEMU_ROOT"/. "$qemu_source/"
	printf '%s\n' \
		'Binary package: qemu-user fixture (i386)' \
		'Source package: qemu fixture' \
		'Source: local test fixture' > "$work/qemu.package"
	: > "$work/qemu.sha256"
else
	apt-get -y --download-only --no-install-recommends \
		-o Dir::Cache::archives="$work/qemu-debs" \
		-o APT::Keep-Downloaded-Packages=true \
		install "qemu-user:i386=$QEMU_VERSION" >/dev/null
	qemu_deb=
	for deb in "$work/qemu-debs"/*.deb; do
		[ -e "$deb" ] || continue
		[ "$(dpkg-deb -f "$deb" Package)" = qemu-user ] || continue
		[ "$(dpkg-deb -f "$deb" Architecture)" = i386 ] || continue
		qemu_deb=$deb
		break
	done
	[ -n "$qemu_deb" ] ||
		{ echo "apt downloaded no i386 qemu-user package" >&2; exit 1; }
	printf '%s  %s\n' "$QEMU_SHA256" "$qemu_deb" | sha256sum -c - >/dev/null ||
		{ echo "Debian qemu-user archive checksum changed" >&2; exit 1; }
	mkdir -p "$qemu_source"
	dpkg-deb -x "$qemu_deb" "$qemu_source"
	{
		printf 'Binary package: qemu-user %s (i386)\n' \
			"$(dpkg-deb -f "$qemu_deb" Version)"
		printf 'Source package: %s\n' "$(dpkg-deb -f "$qemu_deb" Source)"
		printf 'Source: https://sources.debian.org/src/qemu/%s/\n' \
			"$(dpkg-deb -f "$qemu_deb" Version | sed 's/:/%3A/g;s/+/%2B/g')"
		printf 'Built-Using: %s\n' "$(dpkg-deb -f "$qemu_deb" Built-Using)"
	} > "$work/qemu.package"
	(cd "$work/qemu-debs" && sha256sum "${qemu_deb##*/}") > "$work/qemu.sha256"
fi
qemu_binary=$qemu_source/usr/bin/qemu-arm
[ -x "$qemu_binary" ] ||
	{ echo "Debian qemu-user archive has no /usr/bin/qemu-arm" >&2; exit 1; }
if [ -z "${OF_SOLOIST_QEMU_ROOT:-}" ]; then
	[ "$(od -An -tx1 -N4 "$qemu_binary" | tr -d '[:space:]')" = 7f454c46 ] &&
		[ "$(od -An -tx1 -j4 -N1 "$qemu_binary" | tr -d '[:space:]')" = 01 ] &&
		[ "$(od -An -tx1 -j5 -N1 "$qemu_binary" | tr -d '[:space:]')" = 01 ] &&
		[ "$(od -An -tx1 -j18 -N2 "$qemu_binary" | tr -d '[:space:]')" = 0300 ] ||
		{ echo "private qemu-arm is not a little-endian i386 ELF" >&2; exit 1; }
	! readelf -d "$qemu_binary" 2>/dev/null | grep -q '(NEEDED)' ||
		{ echo "private qemu-arm has dynamic host-library dependencies" >&2; exit 1; }
fi

qemu_root=$work/qemu-package
qemu_prefix=/usr/lib/openframe-spotify-soloist/qemu
install -d "$qemu_root/DEBIAN" "$qemu_root$qemu_prefix" \
	"$qemu_root/usr/share/doc/$QEMU_PKG"
install -m 0755 "$qemu_binary" "$qemu_root$qemu_prefix/qemu-arm"
cp "$work/qemu.package" "$qemu_root/usr/share/doc/$QEMU_PKG/debian-package"
cp "$work/qemu.sha256" \
	"$qemu_root/usr/share/doc/$QEMU_PKG/debian-package.sha256"
install -m 0644 "$here/qemu-copyright" \
	"$qemu_root/usr/share/doc/$QEMU_PKG/copyright"
if [ -f "$qemu_source/usr/share/doc/qemu-user/copyright" ]; then
	install -m 0644 "$qemu_source/usr/share/doc/qemu-user/copyright" \
		"$qemu_root/usr/share/doc/$QEMU_PKG/debian-copyright"
fi
qemu_size=$(du -sk --apparent-size "$qemu_root" | cut -f1)
[ "$qemu_size" -le 40960 ] ||
	{ echo "private qemu-arm package exceeds 40 MiB installed ($qemu_size KiB)" >&2; exit 1; }
cat > "$qemu_root/DEBIAN/control" <<CONTROL
Package: $QEMU_PKG
Version: $version
Architecture: i386
Section: sound
Priority: optional
Maintainer: OpenFrame <andy@dvsn.net>
Installed-Size: $qemu_size
Breaks: qemu-user-binfmt
Source: qemu
Homepage: https://www.qemu.org/
Description: Private ARM user-mode emulator for OpenFrame Spotify Soloist
 Exact qemu-arm binary from Debian Trixie's i386 qemu-user package. Only the
 ARM user-mode target is installed, rather than every QEMU user-mode target.
 Package provenance, archive checksum and Debian copyright data are retained.
CONTROL

# Keep only the foreign architecture's libraries and loader. Debian package
# metadata is retained for provenance; apt did all dependency resolution.
runtime_root=$work/runtime-package
runtime_prefix=/usr/lib/openframe-spotify-soloist/armhf
install -d "$runtime_root/DEBIAN" "$runtime_root$runtime_prefix/lib" \
	"$runtime_root$runtime_prefix/usr/lib"
if [ -d "$runtime_source/usr/lib/arm-linux-gnueabihf" ]; then
	cp -a "$runtime_source/usr/lib/arm-linux-gnueabihf" \
		"$runtime_root$runtime_prefix/usr/lib/"
fi
if [ -d "$runtime_source/lib/arm-linux-gnueabihf" ]; then
	cp -a "$runtime_source/lib/arm-linux-gnueabihf" \
		"$runtime_root$runtime_prefix/usr/lib/"
fi
# The initial loader is explicit. Soloist is passed directly to that ARM loader
# under QEMU; retain Debian's standard /lib layout for the loader's sysroot.
expected_loader=$runtime_root$runtime_prefix/lib/ld-linux-armhf.so.3
if [ ! -f "$expected_loader" ]; then
	for candidate in \
		"$runtime_source/usr/lib/arm-linux-gnueabihf/ld-linux-armhf.so.3" \
		"$runtime_source/usr/lib/ld-linux-armhf.so.3" \
		"$runtime_source/lib/ld-linux-armhf.so.3"; do
		[ -e "$candidate" ] || [ -L "$candidate" ] || continue
		install -d "${expected_loader%/*}"
		link=$(readlink "$candidate" 2>/dev/null || true)
		case "$link" in
			/*) source=$runtime_source$link ;;
			?*) source=${candidate%/*}/$link ;;
			*) source=$candidate ;;
		esac
		cp "$source" "$expected_loader"
		[ -f "$expected_loader" ] && break
	done
fi
test -r "$expected_loader" ||
	{ echo "ARMhf libc6 archive has no ld-linux-armhf.so.3" >&2; exit 1; }
install -d "$runtime_root/usr/share/doc/$RUNTIME_PKG"
cp "$work/runtime.packages" "$runtime_root/usr/share/doc/$RUNTIME_PKG/debian-packages"
[ -f "$work/runtime.sha256" ] &&
	cp "$work/runtime.sha256" "$runtime_root/usr/share/doc/$RUNTIME_PKG/debian-packages.sha256"
cp "$here/runtime-copyright" "$runtime_root/usr/share/doc/$RUNTIME_PKG/copyright"
[ ! -d "$work/runtime-copyrights" ] ||
	cp -R "$work/runtime-copyrights" "$runtime_root/usr/share/doc/$RUNTIME_PKG/debian-copyright"

runtime_size=$(du -sk --apparent-size "$runtime_root" | cut -f1)
cat > "$runtime_root/DEBIAN/control" <<CONTROL
Package: $RUNTIME_PKG
Version: $version
Architecture: all
Section: sound
Priority: optional
Maintainer: OpenFrame <andy@dvsn.net>
Installed-Size: $runtime_size
Description: Isolated Debian ARMhf runtime for OpenFrame Spotify Soloist
 Debian Trixie's ARMhf ALSA, glibc and compiler runtime libraries, resolved
 from normal Debian packages and installed below this package's private
 sysroot. They are used only by qemu-arm for Spotify Soloist and its shim.
CONTROL

pkg=$work/package
install -d "$pkg/DEBIAN" "$pkg/usr/lib/$PKG" \
	"$pkg/usr/lib/systemd/system" "$pkg/usr/local/sbin" \
	"$pkg/etc/openframe-spotify-soloist" "$pkg/usr/share/doc/$PKG"
install -m 0755 "$here/soloist-qemu" "$pkg/usr/lib/$PKG/soloist-qemu"
install -m 0755 "$here/soloist-acquire" "$pkg/usr/lib/$PKG/soloist-acquire"
install -m 0755 "$here/soloist-preferences" "$pkg/usr/lib/$PKG/soloist-preferences"
install -m 0755 "$here/spotify-soloist-service" "$pkg/usr/lib/$PKG/spotify-soloist-service"
arm-linux-gnueabihf-gcc -Os -s -shared -fPIC -Wall -Wextra -Werror \
	-o "$work/libsoloist-credential.so.0" "$here/soloist-credential.c" -ldl
install -m 0644 "$here/openframe-spotify-soloist.service" \
	"$pkg/usr/lib/systemd/system/openframe-spotify-soloist.service"
install -m 0755 "$here/of-spotify-soloist" "$pkg/usr/local/sbin/of-spotify-soloist"
install -m 0600 /dev/null "$pkg/etc/openframe-spotify-soloist/api-key"
printf '%s\n' 'OF_SOLOIST_VERBOSE=0' 'OF_SOLOIST_QUALITY=low' \
	> "$pkg/etc/openframe-spotify-soloist/service.env"
chmod 0600 "$pkg/etc/openframe-spotify-soloist/service.env"
install -m 0644 "$here/README.md" "$pkg/usr/share/doc/$PKG/README.md"
install -m 0644 "$here/copyright" "$pkg/usr/share/doc/$PKG/copyright"

shim_archive=${OF_SOLOIST_SHIM_ARCHIVE:-$work/$SHIM_ARCHIVE}
# The unit test sets SHIM_TEST_FIXTURE with a generated local archive so that
# its package checks stay network-free. Release builds never set this variable
# and always verify the published archive, ELF hash and source revision.
if [ -z "${OF_SOLOIST_SHIM_TEST_FIXTURE:-}" ] && [ "$shim_archive" = "$work/$SHIM_ARCHIVE" ]; then
	curl --proto '=https' --tlsv1.2 -fsSL "$SHIM_URL" -o "$shim_archive"
fi
shim=$work/shim
mkdir -p "$shim"
[ -f "$shim_archive" ] || { echo "shim archive is unavailable: $shim_archive" >&2; exit 1; }
tar -xzf "$shim_archive" -C "$shim"
if [ -z "${OF_SOLOIST_SHIM_TEST_FIXTURE:-}" ]; then
	printf '%s  %s\n' "$SHIM_SHA256" "$shim_archive" | sha256sum -c - >/dev/null
	test "$(tr -d '[:space:]' < "$shim/SOURCE_REVISION")" = "$SHIM_REVISION" ||
		{ echo "ARMhf shim source revision changed" >&2; exit 1; }
	test "$(sha256sum "$shim/libpulse.so.0" | awk '{print $1}')" = "$SHIM_ELF_SHA256" ||
		{ echo "ARMhf shim ELF checksum changed" >&2; exit 1; }
fi
[ "$(od -An -tx1 -N4 "$shim/libpulse.so.0" | tr -d '[:space:]')" = 7f454c46 ] &&
[ "$(od -An -tx1 -j4 -N1 "$shim/libpulse.so.0" | tr -d '[:space:]')" = 01 ] &&
[ "$(od -An -tx1 -j5 -N1 "$shim/libpulse.so.0" | tr -d '[:space:]')" = 01 ] &&
[ "$(od -An -tx1 -j18 -N2 "$shim/libpulse.so.0" | tr -d '[:space:]')" = 2800 ] &&
[ $(( $(od -An -tu4 -j36 -N4 "$shim/libpulse.so.0" | tr -d '[:space:]') & 1024 )) -ne 0 ] ||
	{ echo "pinned shim is not little-endian ARMhf (hard-float ARM32)" >&2; exit 1; }
install -d "$pkg/usr/lib/$PKG/shim"
install -m 0755 "$shim/libpulse.so.0" "$pkg/usr/lib/$PKG/shim/libpulse.so.0"
install -m 0755 "$work/libsoloist-credential.so.0" \
	"$pkg/usr/lib/$PKG/shim/libsoloist-credential.so.0"
install -m 0644 "$shim/LICENSE" "$shim/SOURCE_REVISION" \
	"$pkg/usr/lib/$PKG/shim/"
install -m 0755 "$here/postinst" "$pkg/DEBIAN/postinst"
install -m 0755 "$here/prerm" "$pkg/DEBIAN/prerm"
install -m 0755 "$here/postrm" "$pkg/DEBIAN/postrm"
printf '%s\n' \
	/etc/openframe-spotify-soloist/api-key \
	/etc/openframe-spotify-soloist/service.env > "$pkg/DEBIAN/conffiles"

size=$(du -sk --apparent-size "$pkg" | cut -f1)
cat > "$pkg/DEBIAN/control" <<CONTROL
Package: $PKG
Version: $version
Architecture: i386
Section: sound
Priority: optional
Maintainer: OpenFrame <andy@dvsn.net>
Installed-Size: $size
Depends: $RUNTIME_PKG (= $version), $QEMU_PKG (= $version), curl, ca-certificates, tar, alsa-utils
Breaks: qemu-user-binfmt
Homepage: https://github.com/foonerd/alsa_soloist_connect
Description: Spotify Connect directly on OpenFrame ALSA audio
 Acquires and runs one official ARM32 Spotify Soloist executable through
 qemu-arm with a pinned ARMhf libpulse-to-ALSA shim. Output goes through
 OpenFrame's existing ALSA default. No PulseAudio, PipeWire, Lyrion, ffmpeg
 or relay runs.
CONTROL

mkdir -p "$out"
dpkg-deb --build --root-owner-group "$qemu_root" \
	"$out/${QEMU_PKG}_${version}_i386.deb" >/dev/null
dpkg-deb --build --root-owner-group "$runtime_root" \
	"$out/${RUNTIME_PKG}_${version}_all.deb" >/dev/null
dpkg-deb --build --root-owner-group "$pkg" \
	"$out/${PKG}_${version}_i386.deb" >/dev/null
ls -l "$out/${QEMU_PKG}_${version}_i386.deb" \
	"$out/${RUNTIME_PKG}_${version}_all.deb" \
	"$out/${PKG}_${version}_i386.deb"
