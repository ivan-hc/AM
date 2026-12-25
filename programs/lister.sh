#!/bin/sh

rm -f "stats-appimages" "stats-portable"

# Max parallel workers (override with: JOBS=8 ./script.sh)
JOBS=${JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)}
case $JOBS in ''|*[!0-9]*) JOBS=4 ;; esac

# Append stdin to file $1 with suffix $2 -- shell builtins only, no forked sed
_add() {
	while IFS= read -r l; do
		printf '%s %s\n' "$l" "$1"
	done
}

# Write $1.gz and $1.zst next to $1, keeping the plain file (lister and
# tools/am2pla-site still read it). -n strips gzip's name/mtime so unchanged
# lists compress to identical bytes instead of churning every run.
# $2=gz|zst|both picks the artifacts; default both. Per-file lists use zst
# only: transport gzip (curl --compressed) covers gzip-only clients, so a
# separate per-file .gz would duplicate it. The combined archive keeps both
# formats because it is fetched as bytes (curl --compressed cannot produce
# a zstd stream, and combined .gz is the gzip-only fallback).
_compress() {
	[ -f "$1" ] || return
	case "${2:-both}" in
		gz)   gzip -9 -knf "$1" ;;
		zst)
			# No zstd here: delete any stale .zst so clients fall back to
			# plain instead of fetching last run's list (tried first).
			if command -v zstd >/dev/null 2>&1; then
				zstd -f -k -q --ultra -22 "$1"
			else
				rm -f "$1.zst"
				printf '%s\n' "WARNING: zstd not found, removed stale $1.zst" >&2
			fi
			;;
		both)
			gzip -9 -knf "$1"
			if command -v zstd >/dev/null 2>&1; then
				zstd -f -k -q --ultra -22 "$1"
			else
				rm -f "$1.zst"
				printf '%s\n' "WARNING: zstd not found, removed stale $1.zst" >&2
			fi
			;;
	esac
}

# Publish the combined per-arch archive: canonical 3-file site layout in ONE
# file so zstd's window can exploit the apps≈appimages∪portable duplication
# (measured 430KB vs 855KB per-file for x86_64). Format (plain text, §-framed):
#   # AM-LISTS-V1 <arch>
#   # SECTION apps          ◆ x86_64-apps lines, verbatim
#   # SECTION appimages     ◆ x86_64-appimages lines, verbatim
#   # SECTION portable      ◆ x86_64-portable lines, verbatim
#   # END
# The stats-* files are deliberately NOT in here and never compressed: they
# are plain-only site inputs (tools/am2pla-site fetches them verbatim).
# Sections are written by direct cat (no sort -u) so a round-trip is
# byte-identical to the separate files - no line lost, none invented.
# Only the .gz/.zst artifacts are published: the plain archive (2.8MB) is
# build scratch, deleted after compression - clients without zstd/gzip use
# per-file plain (transport-compressed), never combined plain.
_combined() {
	_comb_arch="$1"
	_comb_out="$2"
	{
		printf '# AM-LISTS-V1 %s\n' "$_comb_arch"
		printf '# SECTION apps\n' && cat "$_comb_arch-apps"
		printf '# SECTION appimages\n' && cat "$_comb_arch-appimages"
		printf '# SECTION portable\n' && cat "$_comb_arch-portable"
		printf '# END\n'
	} > "$_comb_out" || return 1
	_compress "$_comb_out" both
	rm -f "$_comb_out"
}

_run_lister() {
	[ -f "./$arch/$arg" ] || return

	# Look up the app's line ONCE and reuse it (was grepped 3-4x per app)
	line=$(grep "◆ $arg :" "$arch-apps")

	if [ "$arch" = aarch64 ]; then
		xl=$(grep "^◆ $arg :" "x86_64-apps")   # was grepped twice
		if [ -n "$xl" ]; then
			printf '%s\n' "$xl" >> "$arch-tmplist"
		elif [ -n "$line" ]; then
			printf '%s\n' "$line" >> "$arch-tmplist"
		fi
	elif [ -n "$line" ]; then
		printf '%s\n' "$line" >> "$arch-tmplist"
	fi

	# Classify the install script in ONE pass (replaces 2-5 greps)
	class=$(awk '
		/appimageupdatetool/ { u = 1 }
		/appimage-extract .*.desktop|appimage-extract .*share\/applications|^mv .*usr\/local\/share\/applications|HEREDOC.*usr\/local\/share\/applications/ { d = 1 }
		tolower($0) ~ /^curl.*.sh.*chmod.*&&|^curl.*main\/portable2appimage/ { p = 1 }
		/\[Desktop Entry\]/	{ de = 1 }
		/#printf.*AM\.desktop/ { dis = 1 }
		/AM\.desktop/		  { am = 1 }
		END {
			s = ""
			if (u) s = s "u"
			if (d) s = s "D"
			if (p) s = s "P"
			if (de || (am && !dis)) s = s "d"
			else s = s "c"
			print s
		}
	' "./$arch/$arg")

	case $class in
	*u*)	# has appimageupdatetool
		[ -n "$line" ] && printf '%s\n' "$line" >> "$arch-appimages"
		if [ "$arch" = x86_64 ]; then
			case $class in
			*D*) [ -n "$line" ] && printf '%s\n' "$line" | _add "#itsdesktopapp" >> "stats-appimages" ;;
			*)   [ -n "$line" ] && printf '%s\n' "$line" | _add "#itscliapp"	 >> "stats-appimages" ;;
			esac
			case $class in
			*P*) [ -n "$line" ] && printf '%s\n' "$line" | _add "#itsappimageonthefly" >> "stats-portable" ;;
			esac
		fi
		;;
	*)	# portable
		[ -n "$line" ] && printf '%s\n' "$line" >> "$arch-portable"
		if [ "$arch" = x86_64 ]; then
			case $class in
			*d*) [ -n "$line" ] && printf '%s\n' "$line" | _add "#itsdesktopapp" >> "stats-portable" ;;
			*)   [ -n "$line" ] && printf '%s\n' "$line" | _add "#itscliapp"	 >> "stats-portable" ;;
			esac
		fi
		;;
	esac
}

DIRS=$(find . -type d | grep "/" | sed 's:.*/::' | grep -v x86_64 | xargs)
DIRS="x86_64 $DIRS"

for arch in $DIRS; do
	echo "Update $arch lists..."
	rm -f "$arch-appimages" "$arch-portable"

	ARGS=$(awk -v FS="(◆ | : )" '{print $2}' <"$arch-apps" | sort -u)

	# Run workers in batches of $JOBS instead of one unbounded job per app
	i=0
	for arg in $ARGS; do
		_run_lister &
		i=$((i + 1))
		[ $((i % JOBS)) -eq 0 ] && wait
	done
	wait

	for type in appimages portable; do
		if [ -f "$arch-$type" ]; then
			sort -u "$arch-$type" > list && mv list "$arch-$type" && _compress "$arch-$type" zst
		fi
		# stats-* stay plain-only (site inputs, see _combined).
		if [ "$arch" = x86_64 ] && [ -f "stats-$type" ]; then
			sort -u "stats-$type" > list && mv list "stats-$type"
			rm -f "stats-$type.gz" "stats-$type.zst"
		fi
	done

	if [ "$arch" = x86_64 ]; then
		METAPACKAGES="kdegames kdeutils node platform-tools"
		for m in $METAPACKAGES; do
			mpkgs_args=$(grep -Eo "METAPKG=.*" "./$arch/$m" | head -1 | tr '"' '\n' | grep "[a-z]")
			metapkg_page=$(curl -Ls --retry 5 --retry-max-time 120 "https://raw.githubusercontent.com/Portable-Linux-Apps/Portable-Linux-Apps.github.io/refs/heads/main/apps/$m" 2>/dev/null)
			if [ -z "$metapkg_page" ]; then
				exit 1
			elif ! echo "$metapkg_page" | head -1 | grep -qi "^# $m"; then
				exit 1
			else
				for a in $mpkgs_args; do
					if ! grep -q "◆ $a :" "$arch-tmplist"; then
						echo "$metapkg_page" | grep -- " - $a : .*.$" | sed -- "s/^ - /◆ /g; s/$/ This is part of \"$m\"./g" >> "$arch-tmplist"
					fi
				done
			fi
		done
	fi

	if [ -f "$arch-tmplist" ]; then
		sort "$arch-tmplist" > "$arch-apps" && _compress "$arch-apps" zst
	fi
	rm -f "$arch-tmplist"

	# Combined archive needs the final sorted appimages/portable/apps on disk.
	# Missing sublists (empty arch) degrade to empty sections, never abort.
	[ -f "$arch-apps" ] || : > "$arch-apps"
	[ -f "$arch-appimages" ] || : > "$arch-appimages"
	[ -f "$arch-portable" ] || : > "$arch-portable"
	_combined "$arch" "$arch-lists"
done
echo "Done!"
