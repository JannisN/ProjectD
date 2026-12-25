#!/bin/sh
# Builds the tests of the simulation and runs all groups at the same time
cd "$(dirname "$0")"
./build.sh tests || exit 1
out=$(mktemp -d)
trap 'rm -r "$out"' EXIT
for t in rest crater water dam structures placement mesh display player save island erosion landslide trees sleep calm; do
	( SANDBOX_TEST=$t timeout 60 bin/tests > "$out/$t" 2>&1; echo "exit code $?" >> "$out/$t" ) &
done
wait
for t in "$out"/*; do echo "== $(basename "$t")"; cat "$t"; done
! grep -L "exit code 0" "$out"/* | grep -q .
