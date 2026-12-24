#!/bin/sh
# runs all tests at the same time (after ./compile.sh) and shows what failed, with -v everything
cd "$(dirname "$0")" || exit 1
folder=$(mktemp -d)
for t in rigid soft "water calm" "water dam" "water light" "water heavy" "water mix" "water hose" "play 0 4" "play 5 7" "play 8 9" "play 10 11"; do
	set -- "$1" $t
	(node "$2.mjs" $3 $4 > "$folder/$2$3$4" 2>&1; echo "exit $?" >> "$folder/$2$3$4") &
done
wait
grep -h "^ok" "$folder"/* | wc -l | sed 's/$/ checks passed/'
if [ "$1" = -v ]; then cat "$folder"/*; else grep -hvE "^ok|^exit 0" "$folder"/*; fi
! grep -qE "^exit [^0]" "$folder"/*
result=$?
rm -r "$folder"
exit $result
