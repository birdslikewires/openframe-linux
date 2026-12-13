#!/bin/bash
# test_recover.sh: reinstalling from a USB stick (overlay-debian-trixie/usr/lib/openframe/recover).
# First its course, with the sticks, the network and each step stood in for: the smallest stick
# for the owner's things; waiting for the network, and Try again; a stick that fails twice
# rejected, and another asked for; a stick taken out part way waited for again. Then the stick
# made ready for real, on a loop device standing in for it: the owner's things on its system
# (grown to hold them, an app's cache left out), an older OpenFrame Flash replaced, this unit's
# settings and flash.txt on OF-BOOT, and what's written read back. It runs in a privileged Debian
# Trixie container (Docker: loop devices) unless it's in one already.
#   bash tests/test_recover.sh [path to recover]
# Prints one line per case; exits non-zero if any case fails.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
if [ ! -e /.dockerenv ] && [ $# -eq 0 ]; then
	exec docker run --rm --privileged -v "$HERE/..:/src:ro" debian:trixie bash /src/tests/test_recover.sh
fi
SRC=${1:-$HERE/../overlay-debian-trixie/usr/lib/openframe/recover}
FLASH=$HERE/../overlay-debian-trixie/usr/lib/openframe/flash/flash
T=$(mktemp -d)
FAILS=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; [ -n "${2:-}" ] && sed 's/^/       /' <<< "$2" | tail -20; FAILS=$((FAILS + 1)); }

# ---- its course, everything stood in for ----

# A shell with recover's functions, its paths in $T/run, and the world in files under $T:
# disks (usb_disks' lines), net (there: the system can be fetched), and a queue of answers for
# each step (download.rc, check.rc, prepare.rc: one a line, 0 once they run out).
cat > "$T/env.sh" <<EOF
. "$SRC" lib
RUNDIR="$T/run"; STATE=\$RUNDIR/state; BASELINE=\$RUNDIR/baseline; GO=\$RUNDIR/go
RETRY=\$RUNDIR/retry; REJECTED=\$RUNDIR/rejected; W=\$RUNDIR/work; GONE=\$RUNDIR/baseline.gone
OF_RECOVER_NOREBOOT=1
sleep() { command sleep 0.02; }
systemctl() { :; }; umount() { :; }
root_cid() { echo testcid; }
owner_kib() { cat "$T/kib" 2>/dev/null || echo 1000; }
usb_disks() { cat "$T/disks" 2>/dev/null; }
usb_serials() { cut -d' ' -f2 "$T/disks" 2>/dev/null | cut -d: -f1; }
disk_name() { echo "Test Stick"; }
blockdev() { echo 8000000000; }
same_stick() { [ -n "\$SYS" ] && grep -q " \$SYS\\\$" "$T/disks" 2>/dev/null; }
latest() { echo x >> "$T/latest.calls"; [ -e "$T/net" ] && URL=https://test/openframe.img.gz; }
next() { local R; R=\$(head -1 "$T/\$1.rc" 2>/dev/null); sed -i 1d "$T/\$1.rc" 2>/dev/null; echo x >> "$T/\$1.calls"; return \${R:-0}; }
download() { [ -e "$T/pull" ] && { rm -f "$T/pull"; : > "$T/disks"; }; next download; }
check_stick() { next check; }
prepare_stick() { next prepare; }
EOF

# Starts a run (in the background), with no stick in; then $1, if given, put in
start() {
	rm -rf "$T/run" "$T"/*.calls "$T"/*.rc "$T/latest.calls"; : > "$T/disks"
	bash -c ". '$T/env.sh'; run" > "$T/log" 2>&1 & RUN=$!
	want state=waiting || bad "started" "$(cat "$T/log")"
	[ -n "${1:-}" ] && echo "$1" > "$T/disks"
	return 0
}
# Waits (up to 10 s) for the state to have line $1 (and $2...): false if it never does
want() {
	local N L
	for ((N = 0; N < 500; N++)); do
		for L in "$@"; do grep -qxF -- "$L" "$T/run/state" 2>/dev/null || continue 2; done
		return 0
	done
	return 1
}
calls() { wc -l < "$T/$1.calls" 2>/dev/null || echo 0; }
token() { sed -n 's/^token=//p' "$T/run/state"; }
finish() { local N; for ((N = 0; N < 500; N++)); do kill -0 "$RUN" 2>/dev/null || break; command sleep 0.02; done; kill "$RUN" 2>/dev/null; wait "$RUN"; }
STICK_A="sdb SERA:pt1,fs1:8000000000 /sys/usb1#5"
STICK_B="sdb SERB:pt2,fs2:8000000000 /sys/usb1#6"

# The network away: offline, Try again looks at once, and on its return it carries on
rm -f "$T/net"; echo 1000 > "$T/kib"
start
if want state=waiting min=2; then ok "waits for a stick: 2 GB will do"; else bad "waits for a stick: 2 GB will do" "$(cat "$T/run/state" "$T/log")"; fi
echo "$STICK_A" > "$T/disks"
want state=found && token > "$T/run/go"
if want state=offline; then ok "the network away: waits for it (offline)"; else bad "the network away: waits for it (offline)" "$(cat "$T/run/state" "$T/log")"; fi
command sleep 0.2; N=$(calls latest); touch "$T/run/retry"; command sleep 0.2
if (( $(calls latest) > N )) && grep -qx state=offline "$T/run/state" && [ ! -e "$T/run/retry" ]; then ok "Try again: the network looked for at once"; else bad "Try again: the network looked for at once" "$(calls latest) after $N; $(cat "$T/run/state")"; fi
touch "$T/net"
if want state=restarting; then ok "the network back: carries on to the restart"; else bad "the network back: carries on to the restart" "$(cat "$T/run/state" "$T/log")"; fi
finish

# The network gone as it downloads (rc 1): waits for it, then downloads again
touch "$T/net"
start "$STICK_A"; echo 1 > "$T/download.rc"
want state=found && token > "$T/run/go"
if want state=offline; then :; else bad "a download that fails: waits (offline)" "$(cat "$T/run/state" "$T/log")"; fi
touch "$T/run/retry"
if want state=restarting && [ "$(calls download)" = 2 ]; then ok "a download that fails: waits, then downloads again"; else bad "a download that fails: waits, then downloads again" "$(calls download) downloads; $(cat "$T/run/state" "$T/log")"; fi
finish

# A big collection: a bigger stick asked for; a small one said
echo 1500000 > "$T/kib"
start
if want state=waiting min=4; then ok "1.5 GB of the owner's things: 4 GB asked for"; else bad "1.5 GB of the owner's things: 4 GB asked for" "$(cat "$T/run/state")"; fi
echo "sdb SMALL:p,f:2000000000 /sys/usb1#4" > "$T/disks"
if want state=small stick=2000 min=4; then ok "a 2 GB stick: too small, said so"; else bad "a 2 GB stick: too small, said so" "$(cat "$T/run/state")"; fi
kill "$RUN"; wait "$RUN" 2>/dev/null
if grep -qx state=cancelled "$T/run/state"; then ok "stopped: cancelled"; else bad "stopped: cancelled" "$(cat "$T/run/state")"; fi

# A stick that fails twice: rejected, said while it's in, then another asked for, which works
echo 1000 > "$T/kib"
start; printf '1\n1\n' > "$T/check.rc"
echo "$STICK_A" > "$T/disks"
want state=found && token > "$T/run/go"
if want state=rejected "name=Test Stick"; then ok "fails twice: rejected"; else bad "fails twice: rejected" "$(cat "$T/run/state" "$T/log")"; fi
if [ "$(calls download)" = 2 ] && grep -qxF "SERA:pt1,fs1:8000000000" "$T/run/rejected"; then ok "  tried once more first, then never again"; else bad "  tried once more first, then never again" "$(calls download) downloads; $(cat "$T/run/rejected" 2>&1)"; fi
command sleep 0.3
if grep -qx state=rejected "$T/run/state"; then ok "  said for as long as it's in"; else bad "  said for as long as it's in" "$(cat "$T/run/state")"; fi
: > "$T/disks"
if want state=waiting; then ok "  taken out: another asked for"; else bad "  taken out: another asked for" "$(cat "$T/run/state")"; fi
echo "${STICK_A%#5}#9" > "$T/disks"; command sleep 0.3
if grep -qx state=waiting "$T/run/state"; then ok "  put back: not used"; else bad "  put back: not used" "$(cat "$T/run/state")"; fi
echo "$STICK_B" > "$T/disks"
want state=found && token > "$T/run/go"
if want state=restarting; then ok "  another stick: it works"; else bad "  another stick: it works" "$(cat "$T/run/state" "$T/log")"; fi
finish

# A stick already in as the owner asks: not used, even put back at once; taken out for a few seconds
# and put back, it counts as new (with a go-ahead of its own)
rm -rf "$T/run" "$T"/*.calls "$T"/*.rc; echo "$STICK_A" > "$T/disks"
bash -c ". '$T/env.sh'; run" > "$T/log" 2>&1 & RUN=$!
want state=waiting; command sleep 0.3
if grep -qx state=waiting "$T/run/state" && grep -qxF "SERA:pt1,fs1:8000000000" "$T/run/baseline"; then ok "a stick in before asking: not used"; else bad "a stick in before asking: not used" "$(cat "$T/run/state" "$T/log")"; fi
: > "$T/disks"; command sleep 1; echo "${STICK_A%#5}#8" > "$T/disks"; command sleep 0.5
if grep -qx state=waiting "$T/run/state"; then ok "  out for a moment and back: still not used"; else bad "  out for a moment and back: still not used" "$(cat "$T/run/state")"; fi
: > "$T/disks"; command sleep 4; echo "${STICK_A%#5}#9" > "$T/disks"
if want state=found && [ ! -s "$T/run/baseline" ]; then ok "  out for a few seconds and back: counts as new, asked about"; else bad "  out for a few seconds and back: counts as new, asked about" "$(cat "$T/run/state" "$T/run/baseline" "$T/log")"; fi
token > "$T/run/go"
if want state=restarting; then ok "  and used once it's chosen"; else bad "  and used once it's chosen" "$(cat "$T/run/state" "$T/log")"; fi
finish

# The stick failing as it's made ready, once: tried again, and it works
start "$STICK_A"; echo 2 > "$T/prepare.rc"
want state=found && token > "$T/run/go"
if want state=restarting && [ "$(calls prepare)" = 2 ] && [ "$(calls download)" = 2 ]; then ok "fails once as it's made ready: written again, and it works"; else bad "fails once as it's made ready: written again, and it works" "$(calls download) downloads, $(calls prepare) prepares; $(cat "$T/run/state" "$T/log")"; fi
finish

# Taken out as it downloads: waited for again (not failed), then put back and used
start "$STICK_A"; echo 2 > "$T/download.rc"; touch "$T/pull"
want state=found && token > "$T/run/go"
if want state=waiting; then ok "taken out as it downloads: waits for a stick again"; else bad "taken out as it downloads: waits for a stick again" "$(cat "$T/run/state" "$T/log")"; fi
echo "${STICK_A%#5}#7" > "$T/disks"
want state=found && token > "$T/run/go"
if want state=restarting && [ ! -s "$T/run/rejected" ]; then ok "  put back: used, not rejected"; else bad "  put back: used, not rejected" "$(cat "$T/run/state" "$T/log")"; fi
finish

# Something else (not the stick's fault): failed, with why
start "$STICK_A"; echo 1 > "$T/prepare.rc"
want state=found && token > "$T/run/go"
if want state=failed why=copy; then ok "not the stick's fault: failed (copy)"; else bad "not the stick's fault: failed (copy)" "$(cat "$T/run/state" "$T/log")"; fi
finish

# ---- the stick made ready, for real, on a loop device ----

if ! losetup -f >/dev/null 2>&1; then
	echo "skip the stick made ready: no loop devices (not a privileged container)"
else
	apt-get -qq update >/dev/null 2>&1 && apt-get -qq install -y e2fsprogs dosfstools fdisk >/dev/null 2>&1 || { echo "FAIL couldn't install the tools"; exit 1; }
	# a loop device's partition nodes (no udev here to make them)
	nodes() { local P; for P in /sys/block/${1##*/}/${1##*/}p*; do [ -e "$P/dev" ] || continue; rm -f "/dev/${P##*/}"; mknod "/dev/${P##*/}" b $(tr : ' ' < "$P/dev"); done; }
	# The stick: 600 MB, the image's layout in small (OF-BOOT, then a 64 MB system), with an older Flash
	truncate -s 600M "$T/stick.img"
	printf 'start=2048, size=65536, type=c\nsize=131072, type=83\n' | sfdisk -q "$T/stick.img"
	STICK=$(losetup -P -f --show "$T/stick.img"); DEV=$STICK; nodes "$DEV"
	mkfs.vfat -n OF-BOOT "${DEV}p1" >/dev/null && mkfs.ext4 -q -L of-root "${DEV}p2"
	mkdir -p "$T/m" && mount "${DEV}p2" "$T/m" && mkdir -p "$T/m/usr/lib/openframe/flash" &&
		printf '#!/usr/bin/env bash\n## flash v26.11.26 (30th November 2026)\n' > "$T/m/usr/lib/openframe/flash/flash" && umount "$T/m"
	# The internal memory, for its size (the backup's room)
	truncate -s 100M "$T/mmc.img"; MMCDEV=$(losetup -f --show "$T/mmc.img")
	# The owner's things, more than the stick's system holds; an app's cache, which stays behind
	mkdir -p /media/internal/Photos /var/lib/sprite /var/lib/private/sprite-apps/app1/cache /boot/settings /usr/lib/openframe/flash
	head -c 90M /dev/urandom > /media/internal/Photos/big.jpg
	echo "a picture" > /media/internal/Photos/small.jpg
	echo "home" > /var/lib/sprite/home.txt
	echo "data" > /var/lib/private/sprite-apps/app1/data.txt
	head -c 20M /dev/urandom > /var/lib/private/sprite-apps/app1/cache/big
	echo "name=Kitchen" > /boot/settings/name.txt
	echo "flash=no" > /boot/settings/flash.txt
	cp "$FLASH" /usr/lib/openframe/flash/flash
	(
		. "$SRC" lib
		RUNDIR="$T/run2"; W=$RUNDIR/work; mkdir -p "$W"
		DEV=$STICK; SYS=x; CID=testcid; URL=https://test/openframe-v6.18.99.img.gz
		same_stick() { true; }; fw_keep() { false; }; state() { :; }
		root_disk() { echo "${MMCDEV##*/}"; }
		udevadm() { nodes "$DEV"; }   # (after the stick's partitions change)
		prepare_stick; echo "rc=$?"
	) > "$T/prep.log" 2>&1
	nodes "$DEV"
	if grep -qx rc=0 "$T/prep.log"; then ok "the stick made ready"; else bad "the stick made ready" "$(cat "$T/prep.log")"; fi
	SIZE=$(cat "/sys/block/${DEV##*/}/${DEV##*/}p2/size")
	if (( SIZE > 131072 )); then ok "  its system grown for the owner's things ($(( SIZE / 2048 )) MiB)"; else bad "  its system grown for the owner's things" "$SIZE sectors"; fi
	mount -o ro "${DEV}p2" "$T/m"
	R="$T/m/var/lib/openframe-flash/restore/testcid"
	L=$(tar -tf "$R/restore.tar" 2>&1)
	if grep -qx media/internal/Photos/big.jpg <<< "$L" && grep -qx var/lib/sprite/home.txt <<< "$L" && grep -qx var/lib/private/sprite-apps/app1/data.txt <<< "$L"; then ok "  the owner's things on it"; else bad "  the owner's things on it" "$L"; fi
	if ! grep -q 'app1/cache/' <<< "$L"; then ok "  an app's cache left behind"; else bad "  an app's cache left behind" "$L"; fi
	if grep -qx unreadable=0 "$R/info.txt" && grep -qx image=openframe-v6.18.99.img.gz "$R/info.txt"; then ok "  info.txt (nothing unreadable)"; else bad "  info.txt (nothing unreadable)" "$(cat "$R/info.txt")"; fi
	if cmp -s "$FLASH" "$T/m/usr/lib/openframe/flash/flash"; then ok "  the older OpenFrame Flash replaced with ours"; else bad "  the older OpenFrame Flash replaced with ours" "$(head -3 "$T/m/usr/lib/openframe/flash/flash")"; fi
	umount "$T/m"
	mount -o ro "${DEV}p1" "$T/m"
	F=$(cat "$T/m/settings/flash.txt" 2>&1)
	if grep -qx flash=yes <<< "$F" && grep -qx backup=yes <<< "$F" && grep -qx firmware=yes <<< "$F"; then ok "  flash.txt: flash, backup, firmware"; else bad "  flash.txt: flash, backup, firmware" "$F"; fi
	if grep -qx name=Kitchen "$T/m/settings/name.txt" 2>/dev/null; then ok "  this unit's settings on OF-BOOT"; else bad "  this unit's settings on OF-BOOT" "$(ls "$T/m/settings")"; fi
	umount "$T/m"
	# What's read back: a list that matches passes, one that doesn't (a stick that didn't keep it) fails
	(
		. "$SRC" lib
		DEV=$STICK; SYS=x; same_stick() { true; }
		mkdir -p "$T/m"; mount "${DEV}p1" "$T/m"
		( cd "$T/m/settings" && md5sum ./name.txt ) > "$T/good.md5"
		sed 's/^[0-9a-f]*/0123456789abcdef0123456789abcdef/' "$T/good.md5" > "$T/bad.md5"
		read_back "$T/m" settings "$T/good.md5" "${DEV}p1" vfat && echo good=0 || echo good=1
		mount "${DEV}p1" "$T/m"
		read_back "$T/m" settings "$T/bad.md5" "${DEV}p1" vfat && echo bad=0 || echo bad=1
	) > "$T/rb.log" 2>&1
	if grep -qx good=0 "$T/rb.log" && grep -qx bad=1 "$T/rb.log"; then ok "read back: a match passes, a mismatch fails"; else bad "read back: a match passes, a mismatch fails" "$(cat "$T/rb.log")"; fi
	losetup -d "$DEV" "$MMCDEV"
fi

rm -rf "$T"
(( FAILS == 0 )) && echo "all passed" || echo "$FAILS failed"
(( FAILS == 0 ))
