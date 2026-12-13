#!/bin/bash
# test_verify.sh: the system check (overlay-debian-trixie/usr/lib/openframe/verify). The
# metadata check on a fresh ext4 filesystem made as the image makes its root (metadata_csum,
# flex_bg), clean and then damaged the ways an OpenFrame 1's MMC was found damaged (an inode
# table with other data ORed into it, inode table blocks read back as zeros, a bitmap), and the
# superblock and a group descriptor, each with the kernel's crc32c and with Python's; damage to
# file data alone isn't the metadata's. Then the file check against a real package (bc): as
# installed, zeroed, changed, missing, and missing only from what the image deletes anyway; a
# link its list names; its records lost; every package in the container as installed; a damaged
# inode's paths never looked up (as the metadata check finds them); results the root can't keep
# in /run; and results that can't be kept anywhere, or a dpkg status that can't be read, giving
# exit 4. It
# runs in a Debian Trixie container (Docker) unless it's in one already, and installs
# e2fsprogs and bc there.
#   bash tests/test_verify.sh [path to verify]
# Prints one line per case; exits non-zero if any case fails.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
if [ ! -e /.dockerenv ] && [ $# -eq 0 ]; then
	exec docker run --rm -v "$HERE/..:/src:ro" debian:trixie bash /src/tests/test_verify.sh
fi
SRC=${1:-$HERE/../overlay-debian-trixie/usr/lib/openframe/verify}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
FAILS=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; [ -n "${2:-}" ] && sed 's/^/       /' <<< "$2" | tail -12; FAILS=$((FAILS + 1)); }

if ! command -v mkfs.ext4 >/dev/null || ! command -v python3 >/dev/null || ! command -v bc >/dev/null; then
	apt-get -qq update >/dev/null && apt-get -qq install -y e2fsprogs python3 bc >/dev/null 2>&1 || { echo "FAIL: couldn't install e2fsprogs, python3 and bc"; exit 1; }
fi
export OF_VERIFY_VARDIR="$T/var"

# A root as of-imgcreate.sh makes it (mkfs.ext4 -J size=32, the defaults), smaller, three groups,
# with a few thousand files in it.
IMG=$T/root.img
mkdir -p "$T/tree"
cp -a /usr/lib/python3* /usr/share/zoneinfo "$T/tree/" 2>/dev/null
truncate -s 300M "$IMG"
mkfs.ext4 -q -F -b 4096 -J size=8 -d "$T/tree" "$IMG" || { echo "FAIL: mkfs.ext4"; exit 1; }
dumpe2fs -h "$IMG" 2>/dev/null | grep -q metadata_csum || { echo "FAIL: no metadata_csum"; exit 1; }
G0=$(dumpe2fs "$IMG" 2>/dev/null | sed -n '/^Group 0:/,/^Group 1:/p')
BBM=$(sed -n 's/.*Block bitmap at \([0-9]*\).*/\1/p' <<< "$G0")
ITAB=$(sed -n 's/.*Inode table at \([0-9]*\)-.*/\1/p' <<< "$G0")
DATA=$(debugfs -R "bmap /zoneinfo/UTC 0" "$IMG" 2>/dev/null)

# poke <copy> <block> <how>: a copy of the image (or of $FROM), one block of it changed
poke() {
	cp "${FROM:-$IMG}" "$T/$1"
	python3 - "$T/$1" "$2" "$3" <<'EOF'
import sys, os
path, block, how = sys.argv[1], int(sys.argv[2]), sys.argv[3]
with open(path, "r+b") as f:
    f.seek(block * 4096)
    b = bytearray(f.read(4096 * (8 if how == "zeros8" else 1)))
    if how == "or":              # another block's data ORed in, as the MMC did
        junk = os.urandom(len(b))
        b = bytearray(x | y for x, y in zip(b, junk))
    elif how.startswith("zeros"):
        b = bytearray(len(b))
    elif how == "flip":          # one bit, early in the block
        b[40] ^= 0x10
    elif how == "sb":            # the superblock's s_mtime, inside the first block at 1024
        b[1024 + 0x2C] ^= 0x01
    f.seek(block * 4096)
    f.write(b)
EOF
}

meta() {   # meta <name> <image> <want: ok|damaged> [what the detail must say]
	local crc out
	for crc in kernel python; do
		out=$( [ $crc = python ] && export OF_VERIFY_PYCRC=1; python3 "$SRC" image "$2" 0 2>&1)
		if [[ "$out" == "metadata=$3"* ]] && [[ -z "${4:-}" || "$out" == *"$4"* ]]; then
			ok "$1 ($crc crc32c): $3"
		else
			bad "$1 ($crc crc32c): wanted $3${4:+ ($4)}" "$out"
		fi
	done
}

meta "a fresh root" "$IMG" ok
poke or.img "$ITAB" or;        meta "group 0's first inode table block with other data ORed in" "$T/or.img" damaged "inode:"
poke zeros.img "$ITAB" zeros8; meta "eight inode table blocks reading as zeros" "$T/zeros.img" damaged "(zeros)"
poke bbm.img "$BBM" flip;      meta "a bit flipped in group 0's block bitmap" "$T/bbm.img" damaged "block bitmap"
poke sb.img 0 sb;              meta "the superblock changed" "$T/sb.img" damaged "superblock"
poke gd.img 1 flip;            meta "a group descriptor changed" "$T/gd.img" damaged "descriptor"
poke data.img "$DATA" zeros;   meta "a file's data zeroed (not the metadata's to find)" "$T/data.img" ok
# Damaged inodes are counted (of-update asks for a reinstall then); other metadata's aren't inodes
inodes() {   # inodes <name> <image> <want: some|none>
	local out n
	out=$(python3 "$SRC" image "$2" 0 2>&1)
	n=$(sed -n 's/^metadata_inodes=//p' <<< "$out")
	local good=0
	if [[ "$n" =~ ^[0-9]+$ ]]; then
		if [ "$3" = some ]; then (( n > 0 )) && good=1; else (( n == 0 )) && good=1; fi
	fi
	if (( good )); then ok "$1: $3"; else bad "$1: wanted $3" "$out"; fi
}
inodes "damaged inodes counted (ORed in)" "$T/or.img" some
inodes "damaged inodes counted (zeros)" "$T/zeros.img" some
inodes "a bitmap isn't inodes" "$T/bbm.img" none
inodes "a fresh root has none" "$IMG" none
# A damaged inode bitmap: the table is still looked at (every inode that isn't empty), and a
# damaged descriptor leaves its group's inodes unknown
IBM=$(sed -n 's/.*Inode bitmap at \([0-9]*\).*/\1/p' <<< "$G0")
poke ibm.img "$IBM" flip;      meta "a bit flipped in group 0's inode bitmap" "$T/ibm.img" damaged "inode bitmap"
inodes "an inode bitmap damaged, the table sound" "$T/ibm.img" none
FROM=$T/ibm.img poke ibmor.img "$ITAB" or
inodes "an inode bitmap damaged and the table too: counted" "$T/ibmor.img" some
unknown() {   # unknown <name> <image> <want>
	local out n
	out=$(python3 "$SRC" image "$2" 0 2>&1)
	n=$(sed -n 's/^metadata_unknown=//p' <<< "$out")
	if [ "$n" = "$3" ]; then ok "$1: $3"; else bad "$1: wanted $3" "$out"; fi
}
unknown "a group descriptor damaged: its inodes unknown" "$T/gd.img" 1
unknown "a fresh root: none unknown" "$IMG" 0

# The file check, on bc as installed here
files() {   # files <name> <want rc> <what the output must say>
	local out rc
	out=$(python3 "$SRC" check --packages bc 2>&1); rc=$?
	if [ $rc = "$2" ] && [[ "$out" == *"$3"* ]]; then ok "$1"; else bad "$1 (rc $rc, wanted $2: $3)" "$out"; fi
}
cp -a /usr/bin/bc "$T/bc.orig"
files "bc as installed" 0 "all as installed"
SZ=$(stat -c %s /usr/bin/bc)
dd if=/dev/zero of=/usr/bin/bc bs="$SZ" count=1 conv=notrunc status=none
files "bc zeroed" 1 "/usr/bin/bc (zeros)"
cp -a "$T/bc.orig" /usr/bin/bc; printf 'x' | dd of=/usr/bin/bc bs=1 seek=100 conv=notrunc status=none
files "bc changed" 1 "/usr/bin/bc (changed)"
rm -f /usr/bin/bc
files "bc missing" 1 "/usr/bin/bc (missing)"
cp -a "$T/bc.orig" /usr/bin/bc
DOC=$(grep -m1 ' usr/share/doc/' /var/lib/dpkg/info/bc.md5sums | cut -c35-)
if [ -n "$DOC" ]; then
	rm -f "/$DOC"
	files "a doc file missing (the image deletes them)" 0 "all as installed"
fi

cp -a "$T/bc.orig" /usr/bin/bc
# A symbolic link its list names (the checksums don't cover links): there, then gone
ln -s bc /usr/bin/bc-link; cp -a /var/lib/dpkg/info/bc.list "$T/bc.list"; echo /usr/bin/bc-link >> /var/lib/dpkg/info/bc.list
files "a link bc's list names, there" 0 "all as installed"
rm /usr/bin/bc-link
files "a link bc's list names, gone" 1 "/usr/bin/bc-link (missing)"
cp -a "$T/bc.list" /var/lib/dpkg/info/bc.list
# bc's own records lost
mv /var/lib/dpkg/info/bc.md5sums "$T/"
files "bc's checksums lost" 1 "bc.md5sums (missing)"
mv "$T/bc.md5sums" /var/lib/dpkg/info/
mv /var/lib/dpkg/info/bc.list "$T/"
files "bc's list lost" 1 "bc.list (missing)"
mv "$T/bc.list" /var/lib/dpkg/info/
files "bc's records back" 0 "all as installed"
# The folders the image empties, gone altogether (as images made before 26 November left them,
# and of-clean does): no loss, though bc's list names them
mkdir -p "$T/kept"; for d in /usr/share/man /usr/share/doc; do [ -d "$d" ] && cp -a "$d" "$T/kept/"; rm -rf "$d"; done
grep -qx /usr/share/man /var/lib/dpkg/info/bc.list || grep -qx /usr/share/doc /var/lib/dpkg/info/bc.list || bad "bc's list names neither /usr/share/man nor /usr/share/doc: the next case tests nothing"
files "/usr/share/man and /usr/share/doc gone altogether" 0 "all as installed"
for d in man doc; do [ -d "$T/kept/$d" ] && cp -a "$T/kept/$d" /usr/share/; done

# Everything installed here, as it is: nothing missing or damaged
out=$(python3 "$SRC" check --files 2>&1); rc=$?
if [ $rc = 0 ] && [[ "$out" == *"all as installed"* ]]; then ok "every package in a fresh system, as installed"; else bad "every package in a fresh system, as installed (rc $rc)" "$out"; fi
# A damaged package the system needs to start is named critical (dash, which the shell is); bc isn't one. A check of some packages only updates the status the whole check above left
crit() {   # crit <name> <package> <want critical=>
	local out got
	out=$(python3 "$SRC" check --packages "$2" 2>&1)
	got=$(sed -n 's/^critical=//p' "$OF_VERIFY_VARDIR/status")
	if [ "$got" = "$3" ]; then ok "$1"; else bad "$1 (critical=$got, wanted $3)" "$out"; fi
}
printf 'x' | dd of=/usr/bin/bc bs=1 seek=100 conv=notrunc status=none
crit "bc damaged: not critical" bc ""
cp -a "$T/bc.orig" /usr/bin/bc
cp -a /usr/bin/dash "$T/dash.orig"; printf 'x' | dd of=/usr/bin/dash bs=1 seek=100 conv=notrunc status=none
crit "dash damaged: critical" dash dash
cp -a "$T/dash.orig" /usr/bin/dash
crit "dash back: nothing critical" dash ""

# Which damaged inodes the system needs: a critical package's file and the folders above it, the
# filesystem's own inodes, and not a file of the owner's (looked up here, on the container's root)
python3 - "$SRC" > "$T/ci.out" 2>&1 <<'EOF'
import importlib.machinery, importlib.util, os, sys
loader = importlib.machinery.SourceFileLoader("verify", sys.argv[1])
spec = importlib.util.spec_from_loader("verify", loader)
v = importlib.util.module_from_spec(spec)
loader.exec_module(v)
open("/root/photo.jpg", "w").close()
dash, lib, mine = os.lstat("/usr/bin/dash").st_ino, os.lstat("/usr/lib").st_ino, os.lstat("/root/photo.jpg").st_ino
hit = v.critical_inodes([dash, lib, mine, 8])
print("dash", dash in hit, "lib", lib in hit, "mine", mine in hit, "journal", 8 in hit)
crit = v.critical()
print("libacl1", "libacl1" in crit, "bc", "bc" in crit)
EOF
if grep -qx "dash True lib True mine False journal True" "$T/ci.out"; then ok "damaged inodes the system needs, looked up"; else bad "damaged inodes the system needs, looked up" "$(cat "$T/ci.out")"; fi
# critical() follows dependencies: libacl1 (coreutils needs it), not bc
if grep -qx "libacl1 True bc False" "$T/ci.out"; then ok "critical packages: dependencies followed"; else bad "critical packages: dependencies followed" "$(cat "$T/ci.out")"; fi

# A damaged inode (as the metadata check finds it): its paths never looked up, counted unreadable;
# a damaged folder the same for everything in it; and nothing else touched
python3 - "$SRC" > "$T/guard.out" 2>&1 <<'EOF'
import importlib.machinery, importlib.util, os, sys
loader = importlib.machinery.SourceFileLoader("verify", sys.argv[1])
spec = importlib.util.spec_from_loader("verify", loader)
v = importlib.util.module_from_spec(spec)
loader.exec_module(v)
bc = os.lstat("/usr/bin/bc").st_ino
real_stat, real_lstat, real_open = os.stat, os.lstat, os.open
touched = []
def watch(f):
    def g(p, *a, **k):
        try:
            if real_lstat(p).st_ino in v.GUARD.bad:
                touched.append(p)
        except (OSError, TypeError):
            pass
        return f(p, *a, **k)
    return g
v.GUARD = v.Lookup([bc], [], 0)
os.stat, os.lstat, os.open = watch(real_stat), watch(real_lstat), watch(real_open)
bad, files, nbytes, missing = v.check_files({"bc"})
os.stat, os.lstat, os.open = real_stat, real_lstat, real_open
print("file", sorted({(p, why) for _, p, why in bad if p == "/usr/bin/bc"}), "touched", touched)
d = os.lstat("/usr/bin").st_ino
v.GUARD = v.Lookup([d], [], 0)
print("folder", v.GUARD.blocked("/usr/bin/bc"), v.GUARD.blocked("/bin/bc"), v.GUARD.blocked("/usr/lib"))
v.GUARD = v.Lookup([], [0], real_lstat("/").st_ino + 10**9)   # every inode's group unknown
print("group", v.GUARD.blocked("/usr/bin/bc"))
# a folder the system needs that can't be read: every damaged inode counts as needed
open("/root/photo2.jpg", "w").close()
mine = real_lstat("/root/photo2.jpg").st_ino
v.GUARD = v.Lookup([mine], [], 0)
print("clear", sorted(v.critical_inodes([mine])) == [])
v.GUARD = v.Lookup([mine], [], 0)
v.GUARD.lists["/usr/bin"] = False
print("unreadable", sorted(v.critical_inodes([mine])) == [mine])
EOF
if grep -qx "file \[('/usr/bin/bc', 'unreadable')\] touched \[\]" "$T/guard.out"; then ok "a damaged inode: counted unreadable, never looked up"; else bad "a damaged inode: counted unreadable, never looked up" "$(cat "$T/guard.out")"; fi
if grep -qx "folder True True False" "$T/guard.out"; then ok "  a damaged folder: everything through it (links too), nothing else"; else bad "  a damaged folder: everything through it (links too), nothing else" "$(cat "$T/guard.out")"; fi
if grep -qx "clear True" "$T/guard.out" && grep -qx "unreadable True" "$T/guard.out"; then ok "  a folder the system needs that can't be read: every damaged inode counts as needed"; else bad "  a folder the system needs that can't be read: every damaged inode counts as needed" "$(cat "$T/guard.out")"; fi
if grep -qx "group True" "$T/guard.out"; then ok "  a group that couldn't be looked at: its inodes too"; else bad "  a group that couldn't be looked at: its inodes too" "$(cat "$T/guard.out")"; fi

# The results can't be kept on the root: in /run instead, said so
touch "$T/afile"
out=$(OF_VERIFY_VARDIR="$T/afile/var" OF_VERIFY_RUNDIR="$T/run" python3 "$SRC" check --files 2>&1); rc=$?
if [ $rc = 0 ] && [[ "$out" == *"couldn't be kept on the root"* ]] && grep -q '^checked=' "$T/run/status" 2>/dev/null; then ok "results the root can't keep: in /run"; else bad "results the root can't keep: in /run (rc $rc)" "$out"; fi
# Kept on the root again: the copy in /run goes
mkdir -p "$T/var2"
OF_VERIFY_VARDIR="$T/var2" OF_VERIFY_RUNDIR="$T/run" python3 "$SRC" check --files >/dev/null 2>&1
if [ -s "$T/var2/status" ] && [ ! -e "$T/run/status" ]; then ok "  kept on the root again: the copy in /run gone"; else bad "  kept on the root again: the copy in /run gone" "$(ls "$T/run" "$T/var2" 2>&1)"; fi
# Nowhere: said, and the exit code says so, with no traceback
out=$(OF_VERIFY_VARDIR="$T/afile/var" OF_VERIFY_RUNDIR="$T/afile/run" python3 "$SRC" check --files 2>&1); rc=$?
if [ $rc = 4 ] && [[ "$out" == *"couldn't be kept"* ]] && [[ "$out" != *Traceback* ]]; then ok "results that can't be kept anywhere: exit 4"; else bad "results that can't be kept anywhere: exit 4 (rc $rc)" "$out"; fi
# dpkg's status unreadable: it couldn't check (4), and says so
mv /var/lib/dpkg/status "$T/status"
out=$(python3 "$SRC" check --files 2>&1); rc=$?
mv "$T/status" /var/lib/dpkg/status
if [ $rc = 4 ] && [[ "$out" == *"couldn't check"* ]] && [[ "$out" != *Traceback* ]]; then ok "dpkg's status gone: exit 4"; else bad "dpkg's status gone: exit 4 (rc $rc)" "$out"; fi

if [ $FAILS -eq 0 ]; then echo "All passed."; else echo "$FAILS failed."; fi
exit $(( FAILS > 0 ))
