#!/bin/sh
# Add the "--check" mode to the "AM-updater" of every installation script and template
# Usage: ./tools/add-check-mode.sh [--dry-run]
# It only adds one line per script and can be run again, for example on newly merged scripts

cd "$(dirname "$0")/.." || exit 1

# The line is defined in one place, "APP-MANAGER"
line=$(sed -n "s/^AM_CHECK_LINE='\(.*\)'\$/\1/p" APP-MANAGER)
[ -n "$line" ] || { echo "AM_CHECK_LINE not found in APP-MANAGER"; exit 1; }

dry_run="" verb="Added"
case "${1:-}" in
	'') ;;
	'--dry-run') dry_run=1 verb="Would add" ;;
	*) echo "Usage: $0 [--dry-run]"; exit 1 ;;
esac

added=0 present=0 no_updater=0 skipped=0
for f in templates/* programs/x86_64/* programs/aarch64/* programs/i686/* programs/armv7l/*; do
	[ -f "$f" ] || continue
	if ! grep -q 'AM-updater *<<' "$f"; then
		no_updater=$((no_updater + 1))
	elif grep -qxF -- "$line" "$f"; then
		present=$((present + 1))
	elif [ "$(sed -n '/AM-updater *<</,/^[A-Z]*EOF$/ { /^\[ -n "\$version" \]/p }' "$f" | wc -l)" != 1 ]; then
		skipped=$((skipped + 1))
		echo "SKIPPED, add the line by hand: $f"
	else
		added=$((added + 1))
		[ -n "$dry_run" ] && continue
		# Right after the check for an empty "$version", inside the "AM-updater" only
		sed -i "/AM-updater *<</,/^[A-Z]*EOF\$/ {
			/^\[ -n \"\\\$version\" \]/a $line
		}" "$f"
		grep -qxF -- "$line" "$f" || { echo "FAILED: $f"; exit 1; }
	fi
done

echo "$verb: $added, already there: $present, no AM-updater: $no_updater, skipped: $skipped"
[ -n "$dry_run" ] || cat <<'EOF'

To review the result:
  git diff --numstat -- programs templates | cut -f1,2 | sort | uniq -c        # one added, none removed
  git diff -U0 -- programs templates | grep '^+[^+]' | sort | uniq -c          # the only added line
EOF
