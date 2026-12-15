#!/bin/bash
# Focused tests for the standalone OpenFrame Spotify Soloist package.

set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
bad() { echo "spotify-soloist: $*" >&2; exit 1; }

for script in \
	"$root/spotify-soloist/soloist-qemu" \
	"$root/spotify-soloist/spotify-soloist-service" \
	"$root/spotify-soloist/of-spotify-soloist" \
	"$root/spotify-soloist/build.sh" \
	"$root/spotify-soloist/postinst" "$root/spotify-soloist/prerm" \
	"$root/spotify-soloist/postrm"; do
	bash -n "$script"
done

# ARM32 wrapper: exact guest loader, pinned shim preload, ALSA default and argv.
runtime=$work/armhf
archlib=$runtime/usr/lib/arm-linux-gnueabihf
loader=$runtime/lib/ld-linux-armhf.so.3
mkdir -p "$archlib" "${loader%/*}"
: > "$loader"
chmod 0755 "$loader"
armelf() {
	printf '\177ELF\001\001\001\000\000\000\000\000\000\000\000\000\000\000\002\000\050\000' > "$1"
	dd if=/dev/zero bs=1 count=16 >> "$1" 2>/dev/null
	printf '\000\004\000\005' >> "$1"
	chmod 0755 "$1"
}
armelf "$work/soloist"
armelf "$work/libpulse.so.0"
armelf "$work/soloist-launcher"
cat > "$work/qemu" <<'QEMU'
#!/bin/sh
printf 'LD_PRELOAD=%s\nLD_LIBRARY_PATH=%s\nAPULSE_PLAYBACK_DEVICE=%s\n' \
	"${LD_PRELOAD-unset}" "${LD_LIBRARY_PATH-unset}" \
	"${APULSE_PLAYBACK_DEVICE-unset}" > "$OF_SOLOIST_QEMU_ENV"
: > "$OF_SOLOIST_QEMU_ARGS"
for arg; do printf '%s\n' "$arg" >> "$OF_SOLOIST_QEMU_ARGS"; done
QEMU
chmod 0755 "$work/qemu"
OF_SOLOIST_HOST_ARCH=i386 \
	OF_SOLOIST_QEMU_BIN="$work/qemu" \
	OF_SOLOIST_SYSROOT="$runtime" \
	OF_SOLOIST_SHIM="$work/libpulse.so.0" \
	OF_SOLOIST_LAUNCHER="$work/soloist-launcher" \
	OF_SOLOIST_BINARY="$work/soloist" \
	OF_SOLOIST_QEMU_ENV="$work/qemu.env" \
	OF_SOLOIST_QEMU_ARGS="$work/qemu.args" \
	LD_PRELOAD=/host/secret.so LD_LIBRARY_PATH=/host/secret \
	"$root/spotify-soloist/soloist-qemu" \
		--device-name 'Open Frame' --data-dir '/state/a space' --ws 127.0.0.1:9878

grep -qx 'LD_PRELOAD=unset' "$work/qemu.env" &&
	grep -qx 'LD_LIBRARY_PATH=unset' "$work/qemu.env" &&
	grep -qx 'APULSE_PLAYBACK_DEVICE=default' "$work/qemu.env" ||
	bad "wrapper environment did not isolate the guest loader and select ALSA default"
grep -qx -- '-L' "$work/qemu.args" &&
	grep -qx "$runtime" "$work/qemu.args" &&
grep -qx "$loader" "$work/qemu.args" &&
	grep -qx -- '-E' "$work/qemu.args" &&
	grep -qx "LD_PRELOAD=$work/libpulse.so.0" "$work/qemu.args" &&
grep -qx "LD_LIBRARY_PATH=$archlib" "$work/qemu.args" &&
	grep -qx "$work/soloist-launcher" "$work/qemu.args" ||
	bad "wrapper did not set the explicit ARM loader/shim preload"
grep -qx 'Open Frame' "$work/qemu.args" && grep -qx '/state/a space' "$work/qemu.args" ||
	bad "wrapper did not preserve Soloist arguments"
if OF_SOLOIST_HOST_ARCH=i386 OF_SOLOIST_QEMU_BIN="$work/qemu" \
	OF_SOLOIST_SYSROOT="$runtime" OF_SOLOIST_SHIM="$work/libpulse.so.0" \
	OF_SOLOIST_LAUNCHER="$work/soloist-launcher" OF_SOLOIST_BINARY="$work/soloist" \
	"$root/spotify-soloist/soloist-qemu" --api-key host-visible-key >/dev/null 2>&1; then
	bad "wrapper accepted an API key in QEMU host arguments"
fi

cp "$work/soloist" "$work/not-arm"
printf '\003\000' | dd of="$work/not-arm" bs=1 seek=18 conv=notrunc status=none
if OF_SOLOIST_HOST_ARCH=i386 OF_SOLOIST_QEMU_BIN="$work/qemu" \
	OF_SOLOIST_SYSROOT="$runtime" OF_SOLOIST_SHIM="$work/libpulse.so.0" \
	OF_SOLOIST_LAUNCHER="$work/soloist-launcher" \
	OF_SOLOIST_BINARY="$work/not-arm" \
	"$root/spotify-soloist/soloist-qemu" --version >"$work/bad.out" 2>&1; then
	bad "wrapper accepted a non-ARM Soloist ELF"
fi
grep -qi 'not a little-endian hard-float ARM32 ELF' "$work/bad.out" ||
	bad "wrong Soloist architecture error was not clear"
cp "$work/libpulse.so.0" "$work/bad-shim"
printf '\003\000' | dd of="$work/bad-shim" bs=1 seek=18 conv=notrunc status=none
if OF_SOLOIST_HOST_ARCH=i386 OF_SOLOIST_QEMU_BIN="$work/qemu" \
	OF_SOLOIST_SYSROOT="$runtime" OF_SOLOIST_SHIM="$work/bad-shim" \
	OF_SOLOIST_LAUNCHER="$work/soloist-launcher" \
	OF_SOLOIST_BINARY="$work/soloist" \
	"$root/spotify-soloist/soloist-qemu" --version >"$work/shim.out" 2>&1; then
	bad "wrapper accepted a non-ARM shim"
fi

# Native test of the ARM guest launcher's contract. It is the only side that
# converts the inherited stdin line to Soloist's required guest argv.
cc -Os -Wall -Wextra -Werror -o "$work/launcher-test" \
	"$root/spotify-soloist/soloist-launcher.c"
cat > "$work/target" <<'TARGET'
#!/bin/sh
printf '%s\n' "$@" > "$OF_LAUNCHER_ARGS"
printf 'API_KEY=%s\n' "${API_KEY-unset}" > "$OF_LAUNCHER_ENV"
TARGET
chmod 0755 "$work/target"
printf 'guest-only-key\n' |
	API_KEY=must-not-survive \
	OF_LAUNCHER_ARGS="$work/launcher.args" \
	OF_LAUNCHER_ENV="$work/launcher.env" \
	"$work/launcher-test" "$work/target" --device-name 'Open Frame'
grep -qx -- '--api-key' "$work/launcher.args" &&
	grep -qx 'guest-only-key' "$work/launcher.args" ||
	bad "guest launcher did not inject the API key from stdin"
grep -qx 'API_KEY=unset' "$work/launcher.env" ||
	bad "guest launcher retained API_KEY in Soloist's environment"

# Service is one exec; the stdin key is consumed by the guest launcher and never
# appears in the host wrapper arguments or environment.
state=$work/state
mkdir -p "$state"
printf 'Kitchen Frame\n' > "$work/player-name"
cat > "$work/soloist-start" <<'START'
#!/bin/sh
printf 'API_KEY=%s\n' "${API_KEY-unset}" > "$OF_SOLOIST_START_ENV"
IFS= read -r received_key
printf '%s\n' "$received_key" > "$OF_SOLOIST_START_KEY"
: > "$OF_SOLOIST_START_ARGS"
for arg; do printf '%s\n' "$arg" >> "$OF_SOLOIST_START_ARGS"; done
echo run >> "$OF_SOLOIST_START_COUNT"
START
chmod 0755 "$work/soloist-start"
printf 'private-test-key\n' |
	OF_SOLOIST_WRAPPER="$work/soloist-start" \
	OF_SOLOIST_STATE_DIR="$state" \
	OF_SOLOIST_PLAYER_NAME="$work/player-name" \
	OF_SOLOIST_START_ENV="$work/start.env" \
	OF_SOLOIST_START_KEY="$work/start.key" \
	OF_SOLOIST_START_ARGS="$work/start.args" \
	OF_SOLOIST_START_COUNT="$work/start.count" \
	"$root/spotify-soloist/spotify-soloist-service" >"$work/service.log" 2>&1
[ "$(wc -l < "$work/start.count")" -eq 1 ] || bad "service did not exec exactly one Soloist"
grep -qx 'API_KEY=unset' "$work/start.env" || bad "API key remained in the service environment"
grep -qx 'Kitchen Frame' "$work/start.args" ||
	bad "service did not pass the OpenFrame name"
[ "$(cat "$work/start.key")" = private-test-key ] &&
	! grep -q 'private-test-key' "$work/start.args" ||
	bad "key was not confined to inherited stdin"
! grep -q 'private-test-key' "$work/service.log" || bad "API key appeared in service logs"

# Package fixture: download the exact published shim release, then use a tiny
# ARMhf runtime stand-in so package behavior can be checked without an armhf apt
# transaction. The production build resolves the real runtime with apt.
shim_fixture=$work/shim-release
mkdir -p "$shim_fixture"
curl -fsSL \
	https://github.com/foonerd/alsa_soloist_connect/releases/download/shim-v0.2.13/soloist-shim-0.2.13-armhf.tar.gz \
	-o "$shim_fixture/soloist-shim-0.2.13-armhf.tar.gz"
fixture=$work/fixture/usr/lib/arm-linux-gnueabihf
mkdir -p "$fixture"
armelf "$fixture/ld-linux-armhf.so.3"
printf 'fixture ARM libasound\n' > "$fixture/libasound.so.2"
mkdir -p "$work/out"
OF_SOLOIST_RUNTIME_ROOT="$work/fixture" \
	OF_SOLOIST_SHIM_ARCHIVE="$shim_fixture/soloist-shim-0.2.13-armhf.tar.gz" \
	bash "$root/spotify-soloist/build.sh" \
		"$root/spotify-soloist" 26.12.999 "$work/out" >/dev/null
main=$work/out/openframe-spotify-soloist_26.12.999_i386.deb
arm=$work/out/openframe-spotify-soloist-armhf-runtime_26.12.999_all.deb
[ -f "$main" ] && [ -f "$arm" ] || bad "build did not produce both Debian packages"

depends=$(dpkg-deb -f "$main" Depends)
[[ "$depends" == *"openframe-spotify-soloist-armhf-runtime (= 26.12.999)"* ]] ||
	bad "main package does not pin its ARM runtime"
[[ "$depends" == *qemu-user* && "$depends" == *alsa-utils* ]] ||
	bad "main package is missing QEMU/ALSA dependencies"
[[ "$depends" != *pulseaudio* && "$depends" != *pipewire* &&
	"$depends" != *ffmpeg* && "$depends" != *ofapp-lyrion* ]] ||
	bad "package still pulls the obsolete daemon/LMS/relay path"
[ "$(dpkg-deb -f "$main" Breaks)" = qemu-user-binfmt ] ||
	bad "package does not exclude system-wide binfmt"
contents=$(dpkg-deb --contents "$main")
grep -q 'openframe-spotify-soloist.service' <<< "$contents" &&
	grep -q 'spotify-soloist-service' <<< "$contents" &&
	grep -q 'shim/libpulse.so.0' <<< "$contents" &&
	grep -q 'soloist-launcher' <<< "$contents" ||
	bad "service or pinned shim is missing from package"
grep -q 'ld-linux-armhf.so.3' < <(dpkg-deb --contents "$arm") ||
	bad "isolated ARM loader is missing from runtime package"
! grep -qE '/soloist-armhf$' <<< "$contents" ||
	bad "proprietary Soloist binary was packaged"
grep -q -- '-rw------- .* /etc/openframe-spotify-soloist/api-key' <<< "$contents" ||
	bad "API key conffile is not mode 0600"
dpkg-deb -x "$main" "$work/extracted"
[ ! -s "$work/extracted/etc/openframe-spotify-soloist/api-key" ] ||
	bad "package contains an API key"
launcher=$work/extracted/usr/lib/openframe-spotify-soloist/soloist-launcher
[ "$(od -An -tx1 -j18 -N2 "$launcher" | tr -d '[:space:]')" = 2800 ] &&
	[ $(( $(od -An -tu4 -j36 -N4 "$launcher" | tr -d '[:space:]') & 1024 )) -ne 0 ] ||
	bad "packaged guest launcher is not hard-float ARM32"
source_revision=$(tr -d '[:space:]' < \
	"$work/extracted/usr/lib/openframe-spotify-soloist/shim/SOURCE_REVISION")
[ "$source_revision" = f0924e7a8702c34e12a625908bf1dbfbc3687461 ] ||
	bad "packaged shim source revision is not pinned"
echo "spotify-soloist: wrapper, single exec, shim pin and package checks pass"
