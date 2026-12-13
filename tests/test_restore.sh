#!/bin/bash
# test_restore.sh: putting apps back after a reinstall (overlay-debian-trixie/usr/lib/openframe/restore),
# apt, dpkg and systemctl stood in for. Runs in a Debian Trixie container (Docker) unless it's in one.
#   bash tests/test_restore.sh
set -u
if [ ! -e /.dockerenv ] && [ -z "${OF_IN_CONTAINER:-}" ]; then
	cd "$(dirname "$0")/.." && exec docker run --rm -e OF_IN_CONTAINER=1 -v "$PWD":/w -w /w debian:trixie bash tests/test_restore.sh
fi
SRC=$PWD/overlay-debian-trixie/usr/lib/openframe/restore
B=/stub; L=/var/lib/openframe-restore
FAILS=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; [ -n "${2:-}" ] && sed 's/^/       /' <<< "$2" | tail -20; FAILS=$((FAILS + 1)); }
mkdir -p $B
# apt-get: install fails for the apps in /bad; update fails once /nonet is there (and /dropnet
# turns into /nonet as an install fails, the network going as it goes in)
cat > $B/apt-get <<'E'
#!/bin/bash
case " $* " in
	*" update "*) [ -e /nonet ] && exit 100; exit 0 ;;
	*" install "*) P=${@: -1}
		if grep -qx "$P" /bad 2>/dev/null; then [ -e /dropnet ] && mv /dropnet /nonet; exit 100; fi
		touch /inst/$P; exit 0 ;;
esac; exit 0
E
cat > $B/dpkg-query <<'E'
#!/bin/bash
P=${@: -1}; [ -e /inst/$P ] && printf 'ii ' || exit 1
E
cat > $B/apt-cache <<'E'
#!/bin/bash
echo " 500 https://apps.openbeak.net trixie/main i386 Packages"   # (the lists kept, network or not)
E
cat > $B/systemctl <<'E'
#!/bin/bash
echo "systemctl $*" >> /calls
E
# a minute's wait: the network back, and with it, the app that failed as it went goes in
cat > $B/sleep <<'E'
#!/bin/bash
[ -e /nonet ] && rm -f /nonet /bad
exit 0
E
chmod +x $B/*
reset() { rm -rf $L /inst /calls /bad /nonet /dropnet /nonet.after /run/of-update /run/of-update.lock; mkdir -p $L /inst /run; printf '%s\n' "$@" > $L/apps.list; }
start() { PATH=$B:$PATH bash "$SRC" > /log 2>&1; }
services() { grep -c sprite-services /calls 2>/dev/null || echo 0; }

reset ofapp-a ofapp-b
start
if [ -e /inst/ofapp-a ] && [ -e /inst/ofapp-b ] && [ ! -e $L/apps.list ] && [ "$(services)" = 1 ]; then ok "all go in: the list gone, the services started"; else bad "all go in: the list gone, the services started" "$(cat /log /calls 2>&1)"; fi

reset ofapp-a ofapp-b; echo ofapp-b > /bad
R=""; for N in 1 2 3 4; do start; R+="$? $(services) $([ -e $L/apps.list ] && echo list || echo gone); "; done
if [ "$R" = "1 1 list; 1 2 list; 0 3 gone; 0 3 gone; " ]; then ok "one won't install: the services started each start, off the list at the third"; else bad "one won't install: the services started each start, off the list at the third" "$R
$(cat /log)"; fi

# the network going as an app goes in: not counted against it; it goes in once the network's back
reset ofapp-a ofapp-b; echo ofapp-b > /bad; touch /dropnet
start
if [ ! -e $L/tries ] && [ -e /inst/ofapp-b ] && [ ! -e $L/apps.list ] && grep -q "can't be reached any more" /log; then ok "the network going as one goes in: not counted, in once it's back"; else bad "the network going as one goes in: not counted, in once it's back" "$(cat /log; cat $L/tries 2>&1)"; fi

(( FAILS )) && { echo "$FAILS failed"; exit 1; }
echo "all passed"
