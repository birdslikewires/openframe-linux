#!/bin/bash
# test_mmc_id.sh: mmc-id (overlay-debian-trixie/usr/lib/openframe/mmc-id), which makes the
# unit's LAN MAC from its internal memory: 02, the maker's id, the year since 2000 and the
# month, then the serial number's last six hex digits; and prints the chip's maker, name,
# date and size. Made-up chips in a made-up /sys (OF_SYS): .131's Micron, an OpenFrame 2's,
# one with a name, an SD card (not used), a USB-only unit (no chip), and chips that don't say
# enough (no maker, serial all zeros or all ones, no date). Needs only bash:
#   bash tests/test_mmc_id.sh
# Prints one line per case; exits non-zero if any case fails.
set -u
HERE=$(cd "$(dirname "$0")/.." && pwd)
M="$HERE/overlay-debian-trixie/usr/lib/openframe/mmc-id"
FAILS=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; [ -n "${2:-}" ] && sed 's/^/       /' <<< "$2" | tail -12; FAILS=$((FAILS + 1)); }
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

# chip <dir> <type> <manfid> <serial> <date> <name> <sectors>
chip() {
	local D="$T/sys/bus/mmc/devices/$1"
	mkdir -p "$D/block/mmcblk0"
	echo "$2" > "$D/type"; echo "$3" > "$D/manfid"; echo "$4" > "$D/serial"; echo "$5" > "$D/date"; echo "$6" > "$D/name"
	echo "$7" > "$D/block/mmcblk0/size"
}
fresh() { rm -rf "$T/sys"; mkdir -p "$T/sys/bus/mmc/devices"; }
run() { OF_SYS="$T/sys" bash "$M" "$@"; }

fresh
chip mmc2:0001 MMC 0x000013 0x83a9c3f3 07/2009 "" 2007040
out=$(run)
want=$'mac=02:13:97:a9:c3:f3\nmaker=13\nname=\ndate=07/2009\nsize=980\n'
[ "$out"$'\n' = "$want" ] && ok ".131's Micron: 02:13:97:a9:c3:f3, its details" || bad ".131's Micron" "$out"
[ "$(run mac)" = "02:13:97:a9:c3:f3" ] && ok "'mac' prints the MAC alone" || bad "'mac' alone" "$(run mac)"

fresh
chip mmc0:0001 MMC 0x000015 0x0000002a 12/2008 "MAG2GA" 3956736
out=$(run)
[ "$(run mac)" = "02:15:8c:00:00:2a" ] && grep -qx 'name=MAG2GA' <<< "$out" && grep -qx 'size=1932' <<< "$out" && grep -qx 'date=12/2008' <<< "$out" &&
	ok "Samsung from December 2008: 8c, small serial padded, name and size" || bad "Samsung" "$out"

fresh
chip mmc0:0001 MMC 0x000045 0x1234567890 01/2010 "SEM02G" 3956736
[ "$(run mac)" = "02:45:a1:56:78:90" ] && ok "2010 is a, a serial wider than 32 bits keeps its last six digits" || bad "2010" "$(run mac)"

fresh
chip mmc0:aaaa SD 0x000003 0x11223344 05/2012 "SU04G" 7744512
run >/dev/null; [ $? = 1 ] && [ -z "$(run)" ] && ok "an SD card isn't the internal memory: nothing, exit 1" || bad "SD card" "$(run)"
chip mmc2:0001 MMC 0x000013 0x83a9c3f3 07/2009 "" 2007040
[ "$(run mac)" = "02:13:97:a9:c3:f3" ] && ok "the MMC beside an SD card is the one used" || bad "MMC beside SD" "$(run mac)"

fresh
run >/dev/null; [ $? = 1 ] && ok "no chip: nothing, exit 1" || bad "no chip"
rm -rf "$T/sys"
run >/dev/null; [ $? = 1 ] && ok "no MMC bus at all: exit 1" || bad "no MMC bus"

for c in "no maker|0x000000|0x83a9c3f3|07/2009" "serial all zeros|0x000013|0x00000000|07/2009" \
	"serial all ones|0x000013|0xffffffff|07/2009" "no date|0x000013|0x83a9c3f3|" "month 13|0x000013|0x83a9c3f3|13/2009" \
	"serial not a number|0x000013|junk|07/2009"; do
	IFS='|' read -r what manf ser date <<< "$c"
	fresh
	chip mmc2:0001 MMC "$manf" "$ser" "$date" "" 2007040
	out=$(run); st=$?
	[ $st = 1 ] && [ -z "$out" ] && ok "$what: nothing, exit 1" || bad "$what" "$out"
done

fresh
chip mmc2:0001 MMC 0x000013 0x83a9c3f3 07/2009 $'  Rev\x01K  ' 2007040
grep -qx 'name=RevK' <<< "$(run)" && ok "a name's control characters and edge spaces are dropped" || bad "name cleaned" "$(run)"

exit $FAILS
