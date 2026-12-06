#!/bin/sh
# Local test (Docker, privileged, with loop devices): /usr/lib/openframe/media on a real system disk, as a remote install from the OpenPeak system leaves one: the remote image (openframe-server's packages/remote-install: root to 549 MiB, the stock data partition kept as the third), followed by a stock image's data partition with an owner's files in it. The disk's partitions are loop devices; the system's root is mounted and chrooted into, with the quota features switched on as new images have them. The overlay's media scripts are copied in first.
#
#   tests/media-merge.sh <remote image .img.gz> <stock image>
#
# Set QUOTAS=1 to switch on the root's quota features too, where the kernel Docker runs on has ext4 quotas (QFMT_V2). Cases: a few photos (merged: the files in /media/internal, which the group media may change, the partition gone from the table, the root grown over it, the folder's limit set); more than fits with room for updates (kept: the files shown in /media/internal from the partition, which stays); an empty media folder (merged).
set -u
cd "$(dirname "$0")/.." || exit 1
REMOTE=$(cd "$(dirname "$1")" && pwd)/$(basename "$1"); STOCK=$(cd "$(dirname "$2")" && pwd)/$(basename "$2")
pass=0; fail=0
ok()  { pass=$((pass+1)); echo "PASS  $*"; }
bad() { fail=$((fail+1)); echo "FAIL  $*"; }
check() { case "$3" in *"$2"*) ok "$1";; *) bad "$1 (wanted '$2', got '$(echo "$3" | tr '\n' ' ' | tail -c 500)')";; esac; }

for case in photos big empty; do
	out=$(docker run --rm --privileged --platform linux/386 -v "$REMOTE":/remote.img.gz:ro -v "$STOCK":/stock.img:ro \
		-v "$PWD/overlay-debian-trixie":/overlay:ro -e CASE=$case -e QUOTAS="${QUOTAS:-}" debian:trixie sh -c '
	apt-get -qq update >/dev/null 2>&1; apt-get -qq install -y e2fsprogs fdisk >/dev/null 2>&1
	cd /tmp
	gunzip -c /remote.img.gz > disk.img
	dd if=/stock.img of=p4.ext bs=512 skip=1125248 count=882816 status=none
	case $CASE in
		photos) head -c 5000000 /dev/urandom > a.jpg; head -c 300000 /dev/urandom > b.jpg ;;
		big) head -c 200000000 /dev/urandom > a.jpg; head -c 1000 /dev/urandom > b.jpg ;;
	esac
	if [ $CASE != empty ]; then
		debugfs -w -R "mkdir /media/Photos" p4.ext >/dev/null 2>&1
		debugfs -w -R "write a.jpg /media/Photos/a.jpg" p4.ext >/dev/null 2>&1
		debugfs -w -R "write b.jpg /media/b.jpg" p4.ext >/dev/null 2>&1
		# (pictures deeper down, two of a name, and music with its cover, which stays as it is)
		head -c 3000 /dev/urandom > c.png; head -c 2000 /dev/urandom > x1.jpg; head -c 2100 /dev/urandom > x2.jpg; head -c 4000 /dev/urandom > song.mp3; head -c 1500 /dev/urandom > cover.jpg
		for d in /media/Photos/2010 /media/Music; do debugfs -w -R "mkdir $d" p4.ext >/dev/null 2>&1; done
		debugfs -w -R "write c.png /media/Photos/2010/c.png" p4.ext >/dev/null 2>&1
		debugfs -w -R "write x1.jpg /media/Photos/x.jpg" p4.ext >/dev/null 2>&1
		debugfs -w -R "write x2.jpg /media/Photos/2010/x.jpg" p4.ext >/dev/null 2>&1
		debugfs -w -R "write song.mp3 /media/Music/song.mp3" p4.ext >/dev/null 2>&1
		debugfs -w -R "write cover.jpg /media/Music/cover.jpg" p4.ext >/dev/null 2>&1
	fi
	# (the copy of the image a remote install fetched in advance, which the installer leaves behind)
	head -c 300000 /dev/urandom > image.img.gz
	debugfs -w -R "mkdir /.ofinstall" p4.ext >/dev/null 2>&1
	debugfs -w -R "write image.img.gz /.ofinstall/image.img.gz" p4.ext >/dev/null 2>&1
	dd if=p4.ext of=disk.img bs=512 seek=1125248 conv=notrunc status=none
	L=$(losetup -fP --show disk.img)
	# (no udev in a container: the partitions nodes made from /sys)
	for d in /sys/block/${L##*/}/${L##*/}p*; do [ -e /dev/${d##*/} ] || mknod /dev/${d##*/} b $(tr ":" " " < $d/dev); done
	# (The quota features only where the kernel running the test has ext4 quotas, QFMT_V2: Docker Desktop'"'"'s does not, and a filesystem with them then will not mount. Without them the merge is tested, and the limit is left out, as media does on such a system.)
	# (and off where it has not, as images built with a kernel that has quotas have them on)
	if [ -n "${QUOTAS:-}" ]; then tune2fs -O project,quota -Q prjquota ${L}p2 >/dev/null 2>&1; else e2fsck -fy ${L}p2 >/dev/null 2>&1; tune2fs -O ^quota ${L}p2 >/dev/null 2>&1; fi
	mkdir -p /r; mount ${L}p2 /r; mount ${L}p1 /r/boot
	for d in dev proc sys; do mount --bind /$d /r/$d; done
	mount -t tmpfs tmpfs /r/run
	cp /overlay/usr/lib/openframe/media /overlay/usr/lib/openframe/media-quota /r/usr/lib/openframe/
	cp /overlay/usr/local/sbin/of-expand /r/usr/local/sbin/
	echo "== boot"; chroot /r /usr/lib/openframe/media boot
	echo "== before"; chroot /r ls -R /media/internal | head; df -k /r | tail -1
	# (Photos having made its folder under the stock files, on the root, as it can while a merge is copying)
	if [ $CASE = photos ]; then mkdir -p /rv; mount --bind /r /rv; mkdir -p /rv/media/internal/photos; echo own > /rv/media/internal/photos/own.jpg; umount /rv; fi
	echo "== merge"; chroot /r /usr/lib/openframe/media merge
	echo "== status"; chroot /r /usr/lib/openframe/media status
	echo "== mark"; cat /r/var/lib/openframe-media/stock
	echo "== files"
	if [ -f a.jpg ]; then
		P=/r/media/internal/photos
		cmp -s a.jpg $P/Photos/a.jpg && echo "a.jpg intact"; cmp -s b.jpg $P/b.jpg && echo "b.jpg intact"
		cmp -s c.png $P/Photos/c.png && echo "deeper picture in its album"
		{ cmp -s x1.jpg "$P/Photos/x.jpg" && cmp -s x2.jpg "$P/Photos/x (2).jpg"; } || { cmp -s x2.jpg "$P/Photos/x.jpg" && cmp -s x1.jpg "$P/Photos/x (2).jpg"; } && echo "same names both kept"
		cmp -s song.mp3 /r/media/internal/Music/song.mp3 && cmp -s cover.jpg /r/media/internal/Music/cover.jpg && echo "music left with its cover"
		[ -e /r/media/internal/Photos ] || echo "emptied folder gone"
		echo "pictures mark: $(sed -n "s/^pictures=//p" /r/var/lib/openframe-media/stock)"
		[ "$(cat $P/own.jpg 2>/dev/null)" = own ] && [ ! -e "/r/media/internal/From the OpenPeak system" ] && echo "merged with Photos own folder"
	fi
	[ -e /r/run/openframe-media/stock/.ofinstall ] && echo "copy still there" || echo "no copy left"
	[ -f a.jpg ] && echo "modes: $(chroot /r stat -c "%A %G" /media/internal/photos/Photos) / $(chroot /r stat -c "%A %G" /media/internal/photos/b.jpg)"
	echo "== table"; sfdisk -d $L | grep -c "^$L" | sed "s/^/partitions: /"
	echo "root KiB: $(df -k /r | tail -1 | awk "{ print \$2 }")"
	echo "== limit"
	chroot /r sh -c "mountpoint -q /media/internal && echo bound || echo on-root"
	df -k /r/media/internal | tail -1
	for d in run sys proc dev boot; do umount /r/$d 2>/dev/null; done; umount /r/media/internal 2>/dev/null; umount /r/run/openframe-media/stock 2>/dev/null; umount /r
	e2fsck -fn ${L}p2 >/dev/null 2>&1; echo "fsck=$?"
	losetup -d $L' 2>&1)
	echo "$out" | sed -n '/^== merge/,/^== mark/p' | head -8
	case $case in
	photos)
		check "photos: merged" "state=merged" "$out"
		check "photos: a.jpg moved in, intact" "a.jpg intact" "$out"
		check "photos: b.jpg moved in, intact" "b.jpg intact" "$out"
		check "photos: a deeper picture in its album" "deeper picture in its album" "$out"
		check "photos: two of a name both kept" "same names both kept" "$out"
		check "photos: music left with its cover" "music left with its cover" "$out"
		check "photos: the emptied folder gone" "emptied folder gone" "$out"
		check "photos: merged into a photos folder Photos made meanwhile" "merged with Photos own folder" "$out"
		check "photos: the partition gone from the table" "partitions: 2" "$out"
		check "photos: the root grown over it" "root KiB: 88" "$out"
		check "photos: the folder on the root, with its limit" "on-root" "$out"
		check "photos: the group media may change them" "modes: drwxrwsr-x media / -rw-rw-r-- media" "$out"
		check "photos: the root checks out" "fsck=0" "$out" ;;
	big)
		check "big: kept" "state=kept" "$out"
		check "big: the partition stays" "partitions: 3" "$out"
		check "big: its files shown in /media/internal" "bound" "$out"
		check "big: its pictures in photos, intact" "a.jpg intact" "$out"
		check "big: music left with its cover" "music left with its cover" "$out"
		check "big: pictures marked as done" "pictures mark: moved" "$out"
		check "big: the remote install's copy of the image removed" "no copy left" "$out"
		check "big: the group media may change them" "modes: drwxrwsr-x media / -rw-rw-r-- media" "$out"
		check "big: the root checks out" "fsck=0" "$out" ;;
	empty)
		check "empty: merged" "state=merged" "$out"
		check "empty: the partition gone" "partitions: 2" "$out" ;;
	esac
	[ $fail -gt 0 ] && echo "$out" | tail -40
done
echo "== $pass passed, $fail failed"
[ $fail -eq 0 ]
