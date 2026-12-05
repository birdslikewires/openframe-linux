#!/bin/bash
# Tests for usb-write (/usr/lib/openframe/usb-write): a USB drive made writable for a moment for an
# app, through a folder handed over the socket. Needs root and loop devices, so it runs in a
# privileged container (docker run --rm --privileged -v "$PWD:/w" -w /w debian:trixie
# bash tests/test_usb_write.sh); it installs what it needs. A FAT image on a loop device stands
# for the drive, mounted read-only with music-mount's options; the app is a client in a mount
# namespace of its own in which the drive is read-only too, as in an app's sandbox
# (ProtectSystem=strict), and not root, but in the group media. Whether a device is on USB is
# udev's to say, which a container hasn't, so the test says yes for the loop device.
set -u
cd "$(dirname "$0")/.."
SCRIPT="$PWD/overlay-debian-trixie/usr/lib/openframe/usb-write"
pass=0 fail=0
ok() { echo "ok - $1"; pass=$((pass + 1)); }
no() { echo "FAIL - $1"; fail=$((fail + 1)); }
[ "$(id -u)" = 0 ] || { echo "needs root (a privileged container)"; exit 1; }
export DEBIAN_FRONTEND=noninteractive
command -v mkfs.vfat > /dev/null || { apt-get -qq update > /dev/null; apt-get -qq install -y --no-install-recommends dosfstools python3 util-linux mount > /dev/null; }

work=$(mktemp -d)
getent group media > /dev/null || groupadd -r media
GID=$(getent group media | cut -d: -f3)
useradd -r -M -G media -s /usr/sbin/nologin ofapp 2> /dev/null || true
truncate -s 64M "$work/stick.img"
mkfs.vfat -n STICK "$work/stick.img" > /dev/null
LOOP=$(losetup -f --show "$work/stick.img")
# usb-write only takes /dev/sd* devices: a name for the loop device that looks like one
rm -f /dev/sdz1
mknod /dev/sdz1 b "$((0x$(stat -c %t "$LOOP")))" "$((0x$(stat -c %T "$LOOP")))"
MNT="/media/music/STICK"
mkdir -p "$MNT"
mount -t vfat -o "ro,nosuid,nodev,noexec,nosymfollow,noatime,uid=0,gid=$GID,fmask=0113,dmask=0002,utf8" /dev/sdz1 "$MNT"
trap 'umount -l "$MNT" 2>/dev/null; losetup -d "$LOOP"; rm -f /dev/sdz1; rm -rf "$work"' EXIT

# The service, its udev check answered yes, on one end of a socket pair passed as its stdin
cat > "$work/serve.py" <<EOF
import importlib.machinery, sys
m = importlib.machinery.SourceFileLoader("usbwrite", "$SCRIPT").load_module()
m.is_usb = lambda dev: True
m.main()
EOF
# The app: asks, writes a file through the folder it's handed (and by the path, which must fail), closes
cat > "$work/app.py" <<'EOF'
import os, socket, sys
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect(sys.argv[1])
s.sendall(("open %s\n" % sys.argv[2]).encode())
msg, fds, _, _ = socket.recv_fds(s, 256, 1)
print("reply", msg.decode().strip(), len(fds))
if not fds:
    sys.exit(0)
d = fds[0]
try:
    open(os.path.join("/media/music", sys.argv[2], "bypath.txt"), "w")
    print("bypath written")
except OSError as e:
    print("bypath refused", e.errno)
os.mkdir("Exported", 0o775, dir_fd=d)
fd = os.open("Exported/photo.jpg", os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o664, dir_fd=d)
os.write(fd, b"\xff\xd8 a photo")
os.close(fd)
os.close(d)
print("written")
s.sendall(b"close\n")
print("then", s.recv(64).decode().strip())
EOF
# A listening socket, as systemd's (Accept=yes hands each connection over as stdin)
cat > "$work/listen.py" <<EOF
import os, socket, subprocess, sys, grp
p = "$work/usb.sock"
l = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
l.bind(p)
os.chown(p, 0, grp.getgrnam("media").gr_gid)
os.chmod(p, 0o660)
l.listen(4)
os.chmod("$work", 0o755)
open("$work/ready", "w").close()
for _ in range(int(sys.argv[1])):
    c, _ = l.accept()
    subprocess.Popen([sys.executable, "-I", "$work/serve.py"], stdin=c.fileno()).wait() if sys.argv[2] == "wait" else subprocess.Popen([sys.executable, "-I", "$work/serve.py"], stdin=c.fileno())
    c.close()
EOF
chmod 755 "$work"
python3 "$work/listen.py" 3 wait > "$work/service.log" 2>&1 &
LPID=$!
for _ in $(seq 50); do [ -e "$work/ready" ] && break; sleep 0.1; done

# The app's view: a mount namespace of its own, the drive read-only in it, run as ofapp (group media)
app() { unshare -m sh -c "mount --make-rslave / && mount -o remount,bind,ro '$MNT' && setpriv --reuid=ofapp --regid=ofapp --init-groups python3 -I '$work/app.py' '$work/usb.sock' '$1'" 2>&1; }

out=$(app STICK)
grep -q '^reply ok 1$' <<< "$out" && ok "the app is handed the drive's folder" || no "folder handed over: $out"
grep -q '^bypath refused 30$' <<< "$out" && ok "by its path, the drive is still read-only in the app's view (EROFS)" || no "by path: $out"
grep -q '^written$' <<< "$out" && ok "the app writes through the folder, in its read-only view" || no "write through the folder: $out"
grep -q '^then closed$' <<< "$out" && ok "closed: told it's safe to take out" || no "close reply: $out"
findmnt -rno OPTIONS "$MNT" | grep -q '^ro,' && ok "read-only again afterwards" || no "still $(findmnt -rno OPTIONS "$MNT")"
[ "$(cat "$MNT/Exported/photo.jpg" | head -c 4 | od -An -tx1 | tr -d ' ')" = ffd82061 ] && ok "the file's on the drive" || no "file on the drive"
[ "$(stat -c '%G %a' "$MNT/Exported/photo.jpg")" = "media 664" ] && ok "its file is the group media's, 664" || no "file owner $(stat -c '%U %G %a' "$MNT/Exported/photo.jpg")"

out=$(app ../../etc)
grep -q '^reply error: notusb 0$' <<< "$out" && ok "a folder that isn't a drive's is refused" || no "outside: $out"
out=$(app NOTHERE)
grep -q '^reply error: notusb 0$' <<< "$out" && ok "a folder with no drive mounted is refused" || no "missing: $out"
wait "$LPID"

# Someone not in the group media can't reach the socket at all
python3 "$work/listen.py" 1 wait > /dev/null 2>&1 &
LPID=$!
sleep 0.5
useradd -r -M -s /usr/sbin/nologin other 2> /dev/null || true
out=$(setpriv --reuid=other --regid=other --init-groups python3 -I "$work/app.py" "$work/usb.sock" STICK 2>&1)
grep -q 'PermissionError' <<< "$out" && ok "outside the group media, the socket refuses" || no "other user: $out"
kill "$LPID" 2> /dev/null; wait "$LPID" 2> /dev/null

# Two apps at once on one drive: the second is told it's busy; and the drive goes read-only when the app just goes, without close
rm -f "$work/ready" "$work/usb.sock"
python3 "$work/listen.py" 2 nowait > /dev/null 2>&1 &
LPID=$!
for _ in $(seq 50); do [ -e "$work/ready" ] && break; sleep 0.1; done
cat > "$work/hold.py" <<'EOF'
import socket, sys, time
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.connect(sys.argv[1])
s.sendall(b"open STICK\n")
msg, fds, _, _ = socket.recv_fds(s, 256, 1)
print(msg.decode().strip(), flush=True)
time.sleep(float(sys.argv[2]))
EOF
python3 -I "$work/hold.py" "$work/usb.sock" 3 > "$work/hold1" &
H=$!
sleep 1
second=$(python3 -I "$work/hold.py" "$work/usb.sock" 0)
[ "$second" = "error: busy" ] && ok "a second app, while the first has the drive, is told it's busy" || no "second: $second"
findmnt -rno OPTIONS "$MNT" | grep -q '^rw,' && ok "read-write while the first has it" || no "while held: $(findmnt -rno OPTIONS "$MNT")"
wait "$H"
sleep 2
findmnt -rno OPTIONS "$MNT" | grep -q '^ro,' && ok "read-only again when the app goes without closing" || no "after going: $(findmnt -rno OPTIONS "$MNT")"
kill "$LPID" 2> /dev/null

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
