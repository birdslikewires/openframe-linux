#!/bin/bash
# Independent package version, counted only from the add-on recipe.

paths=(spotify-soloist .github/workflows/package.yml)
if [ "${1:-}" = --news ]; then
	TZ=UTC git log --reverse --format='%H %cd' --date=format-local:%y.%m -- "${paths[@]}" |
		awk '{ n[$2]++; m=$2; sub(/\..*/, "", m); mm=substr($2,4)+0; print $1, m "." mm "." n[$2] }' |
		while read -r hash ver; do
			git log -1 --format=%B "$hash" | awk '
				/^News:/ {
					sub(/^News:[ \t]*/, "")
					print
				}' | awk -v v="$ver" '{ print v "\t" $0 }'
		done | tac
	exit 0
fi

month=$(TZ=UTC git log -1 --format=%cd --date=format-local:%y.%m -- "${paths[@]}")
count=$(TZ=UTC git log --format=%cd --date=format-local:%y.%m -- "${paths[@]}" | grep -cx "$month")
[ -n "$month" ] && [ "$count" -gt 0 ] || { echo "Can't work out Spotify Soloist add-on version" >&2; exit 1; }
echo "${month%.*}.$((10#${month#*.})).${count}"
