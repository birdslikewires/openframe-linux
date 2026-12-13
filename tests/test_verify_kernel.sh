#!/bin/bash
# test_verify_kernel.sh: the system check (overlay-debian-trixie/usr/lib/openframe/verify) against
# the kernel itself, on a root with an inode damaged on the "card" that the kernel hasn't loaded:
# a copy of this container's system on an ext4 loop device, mounted errors=remount-ro (an
# OpenFrame's root is errors=panic, which would take the test's machine down), with one inode's
# bytes changed underneath it. Looking that file up would load the inode, fail its checksum and
# make the whole root read-only (on an OpenFrame, restart it), and the
# check couldn't keep its results. So the check must find it from the card, never look it up,
# leave the root writable, and keep what it found. (After such an error, from Linux 6.6, nothing
# more can be read or started from the root at all, not even what's in memory: that's shown too.)
# It needs loop devices, so it
# runs in a privileged Debian Trixie container (Docker) unless it's in one already.
#   bash tests/test_verify_kernel.sh [path to verify] [path to an older verify, to show the harm]
# Prints one line per case; exits non-zero if any case fails.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
if [ ! -e /.dockerenv ] && [ $# -eq 0 ]; then
	exec docker run --rm --privileged -v "$HERE/..:/src:ro" debian:trixie bash /src/tests/test_verify_kernel.sh
fi
SRC=${1:-$HERE/../overlay-debian-trixie/usr/lib/openframe/verify}
OLD=${2:-}
T=$(mktemp -d)
FAILS=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; [ -n "${2:-}" ] && sed 's/^/       /' <<< "$2" | tail -16; FAILS=$((FAILS + 1)); }
losetup -f >/dev/null 2>&1 || { echo "skip: no loop devices (not a privileged container)"; exit 0; }
apt-get -qq update >/dev/null && apt-get -qq install -y e2fsprogs python3 bc >/dev/null 2>&1 || { echo "FAIL: couldn't install e2fsprogs, python3 and bc"; exit 1; }

# The root: this system, on ext4 as the image makes it (4 KiB blocks, metadata_csum)
truncate -s 900M "$T/root.img"
mkdir -p "$T/tree"
tar -C / --one-file-system --exclude=./proc --exclude=./sys --exclude=./dev --exclude=./tmp --exclude=./src -cf - . | tar -C "$T/tree" -xf -
mkdir -p "$T/tree/proc" "$T/tree/sys" "$T/tree/dev" "$T/tree/tmp" "$T/tree/run"
mkfs.ext4 -q -F -b 4096 -J size=16 -d "$T/tree" "$T/root.img" || { echo "FAIL: mkfs.ext4"; exit 1; }
rm -rf "$T/tree"
cp "$T/root.img" "$T/clean.img"

# One inode changed underneath: bc's program (not one the system needs to start), its mtime's bytes
damage() {
	local INO IMAP BLK OFF
	INO=$(debugfs -R "stat /usr/bin/bc" "$1" 2>/dev/null | sed -n 's/^Inode: \([0-9]*\).*/\1/p')
	IMAP=$(debugfs -R "imap <$INO>" "$1" 2>/dev/null)
	BLK=$(sed -n 's/.*located at block \([0-9]*\), offset \(0x[0-9a-f]*\).*/\1/p' <<< "$IMAP")
	OFF=$(sed -n 's/.*located at block \([0-9]*\), offset \(0x[0-9a-f]*\).*/\2/p' <<< "$IMAP")
	[ -n "$BLK" ] && [ -n "$OFF" ] || return 1
	printf '\x55\xaa' | dd of="$1" bs=1 seek=$(( BLK * 4096 + OFF + 0x10 )) conv=notrunc status=none
	echo "$INO"
}

# Mounted as a root is, the check run inside it (chroot), with what's in its own /run
R=$T/r
up() {
	LOOP=$(losetup -f --show "$1")
	mkdir -p "$R" && mount -o errors=remount-ro,noatime "$LOOP" "$R" || return 1
	mount -t proc proc "$R/proc" && mount --rbind /dev "$R/dev" && mount -t tmpfs tmpfs "$R/run" && mount -t sysfs sys "$R/sys"
	cp "$2" "$R/run/verify"
}
down() {
	umount -R "$R/dev" 2>/dev/null; umount "$R/proc" "$R/run" "$R/sys" 2>/dev/null
	umount "$R" 2>/dev/null || umount -l "$R"
	losetup -d "$LOOP" 2>/dev/null
}
writable() { chroot "$R" sh -c 'echo x > /var/tmp/w && rm -f /var/tmp/w' 2>/dev/null; }
check() { chroot "$R" python3 /run/verify check > "$T/out" 2>&1; echo $?; }

# The check now: found from the card, the root left writable, the results kept
cp "$T/clean.img" "$T/root.img"
INO=$(damage "$T/root.img") || { echo "FAIL: couldn't damage bc's inode"; exit 1; }
up "$T/root.img" "$SRC" || { echo "FAIL: couldn't mount the root"; exit 1; }
RC=$(check)
ST=$(cat "$R/var/lib/openframe-verify/status" 2>/dev/null)
if writable; then ok "a damaged inode the kernel hadn't loaded: the root's still writable"; else bad "a damaged inode the kernel hadn't loaded: the root's still writable" "$(cat "$T/out"; dmesg 2>/dev/null | grep -i ext4 | tail -3)"; fi
if grep -qx metadata=damaged <<< "$ST" && grep -qx metadata_inodes=1 <<< "$ST" && grep -qx metadata_critical=0 <<< "$ST"; then ok "  found from the card: one inode, not one the system needs"; else bad "  found from the card: one inode, not one the system needs" "$ST$(cat "$T/out")"; fi
if grep -q "^bc	/usr/bin/bc	unreadable" "$R/var/lib/openframe-verify/damaged.list" 2>/dev/null && [ "$RC" = 3 ]; then ok "  bc counted damaged, without its inode being looked up (exit 3)"; else bad "  bc counted damaged, without its inode being looked up (exit 3)" "exit $RC; $(cat "$R/var/lib/openframe-verify/damaged.list" 2>&1)"; fi
if ! grep -q '^root=' <<< "$ST"; then ok "  root= not set"; else bad "  root= not set" "$ST"; fi
# and the kernel, looking it up itself, would have made the root read-only
chroot "$R" stat /usr/bin/bc >/dev/null 2>&1
if ! writable; then ok "  (looked up after all: the root is read-only, as feared)"; else bad "  (looked up after all: the root is read-only, as feared)"; fi
# (what's left of it then: the kernel's answer, not the check's)
cat "$R/etc/hostname" >/dev/null 2>&1 && echo "     after the error, a file can still be read" || echo "     after the error, not even a file the kernel has in memory can be read"
chroot "$R" true 2>/dev/null && echo "     after the error, a program can still be started" || echo "     after the error, no program can be started from the root"
down

# The check as it was (given an older verify): the harm this guards against
if [ -n "$OLD" ]; then
	cp "$T/clean.img" "$T/root.img"; damage "$T/root.img" >/dev/null
	up "$T/root.img" "$OLD"
	RC=$(check)
	if ! writable; then echo "     the older check made the root read-only (exit $RC): $(grep -c . "$R/var/lib/openframe-verify/status" 2>/dev/null || echo no) status lines kept"; else echo "     the older check left the root writable (exit $RC)"; fi
	down
fi

rm -rf "$T"
(( FAILS == 0 )) && echo "all passed" || echo "$FAILS failed"
(( FAILS == 0 ))
