#!/bin/sh
# Parse a "new app" issue body (see .github/ISSUE_TEMPLATE/) into the
# fields and stdin answers needed to drive "am -t" non-interactively.
#
# Usage: parse-appimage-request.sh BODY_FILE ANSWERS_FILE
# Stdout: key=value lines (app_name, main_site, download_page,
#         description, host, mode, am_arg)
# Exit:   0 parsed, 3 no x86_64 .AppImage URL could be resolved
#         (generic host without a direct link, or no AppImage asset
#         found on the release page),
#         4 not an AppImage request / required fields missing.
set -u

body_file=${1:?usage: parse-appimage-request.sh BODY_FILE ANSWERS_FILE}
answers_file=${2:?usage: parse-appimage-request.sh BODY_FILE ANSWERS_FILE}

fail_invalid() { printf 'error=%s\n' "$1"; exit 4; }
fail_unsupported() { printf 'error=%s\n' "$1"; exit 3; }

[ -f "$body_file" ] || fail_invalid "body file not found: $body_file"

# The "Add portable apps (NOT AppImages)" form has sections 5/6; this
# workflow only handles the AppImages form (sections 1-4).
if grep -q '^### 5\. URL to the application icon' "$body_file"; then
	fail_invalid "not an AppImage request (portable-apps form)"
fi

# Print the first non-blank line of section $1 ("### N. ..."), or nothing.
section_first_line() {
	awk -v want="### $1" '
		$0 ~ want { insec=1; next }
		insec && /^### / { exit }
		insec && NF { print; exit }
	' "$body_file" | sed 's/[[:space:]]*$//; s/_No response_//'
}

# Print only the first paragraph of section $1 as one line: stop at
# the first blank line after text started (packaging notes after a
# blank line must not leak into the app list), join lines, squeeze
# spaces.
section_first_para() {
	awk -v want="### $1" '
		$0 ~ want { insec=1; next }
		insec && /^### / { exit }
		insec && NF { started=1; print; next }
		insec && started && !NF { exit }
	' "$body_file" | tr '\n' ' ' | sed 's/[[:space:]]\+/ /g; s/^ //; s/ $//; s/_No response_//g'
}

raw_name=$(section_first_line '1[.] Name')
raw_site=$(section_first_line '2[.] Main site')
raw_download=$(section_first_line '3[.] Download page')
description=$(section_first_para '4[.] Description')

# First URL token of a string, without fragment/query/trailing slash.
first_url() {
	printf '%s' "$1" | grep -oE 'https?://[^[:space:])`<>"'"'"']+' | head -1 \
		| sed 's/[?#].*$//; s:/*$::'
}

main_site=$(first_url "$raw_site")
download_page=$(first_url "$raw_download")
[ -n "$main_site" ] || fail_invalid "missing or invalid '2. Main site' URL"

# Sanitize the requested name the way template.am derives one from a
# GitHub URL: lowercase, [-a-z0-9] only, no leading/trailing separators.
app_name=$(printf '%s' "$raw_name" | tr '[:upper:]' '[:lower:]' \
	| sed 's/[ ._][._]*/-/g; s/[^a-z0-9-]//g; s/--*/-/g; s/^-//; s/-$//')

case "$main_site" in
	*github.com/*) host=github ;;
	*codeberg.org/*) host=codeberg ;;
	*sourceforge.net*) host=sourceforge ;;
	*download.kde.org/*/stable/*) host=kde ;;
	*) host=generic ;;
esac

# A direct .AppImage link (used by am -t for non-GitHub hosts, whose
# version line is a manual one-line command such as: echo <url>).
direct_link=""
case "$download_page" in
	*.[Aa]pp[Ii]mage|*.[Aa]pp[Ii]mage\?*) direct_link="$download_page" ;;
esac
if [ -z "$direct_link" ]; then
	case "$main_site" in
		*.[Aa]pp[Ii]mage|*.[Aa]pp[Ii]mage\?*) direct_link="$main_site" ;;
	esac
fi
case "$direct_link" in *\?*) direct_link=${direct_link%%\?*} ;; esac

# Description feeds a prompt on most non-GitHub paths and must be
# non-empty there or template.am aborts; fall back to the app name.
[ -n "$description" ] || description="$app_name"
[ -n "$description" ] || description="AppImage"

# --- Resolve the version URL ourselves --------------------------------
# For GitHub/Codeberg the generated script must use template.am's
# live releases-list lookup (a fixed URL never updates; this was
# maintainer feedback on PR #3228), so am -t is driven through that
# flow with deterministic answers (decline latest, decline the
# preview check, blank keyword menu). The URL is pre-resolved here
# only to verify an AppImage asset exists; it is not baked in.
# Other hosts keep the fixed "echo <url>" flow, which is the only
# deterministic one template.am offers there.
#
# Determinism notes for the GitHub flow (prompt order):
#   type(0), site URL, [description prompt only when the repo API
#   returns none], latest?, [re-ask if yes], check-link?, keywords.
# Declining latest and the check means a short/empty API
# description is the only variable: line 3 is then either "latest?"
# (gets blank, not "y") or the description prompt. So answers are:
# 0, <site>, <description>, <blank latest>, <blank check>, <blank
# keywords>... with one extra blank to absorb the re-ask branch.
# The list line then comes from the repo API; when the repo has no
# description, line 3 (issue description) is used, and the
# workflow overwrites the list line with the issue description
# afterwards either way.
resolve_version() {
	case "$1" in
		*github.com/*)
			repo=$(printf '%s' "$1" | sed 's|.*github.com/||; s/[?#].*//; s|/releases.*||; s|/$||' | cut -d/ -f1,2)
			[ -n "$repo" ] || return 1
			for api in "https://api.github.com/repos/$repo/releases" \
			           "https://api.gh.pkgforge.dev/repos/$repo/releases"; do
				if [ -n "${GH_TOKEN:-}" ] && [ "$api" != "${api#*api.github.com}" ]; then
					out=$(curl -Ls --max-time 60 --header "Authorization: token $GH_TOKEN" "$api")
				else
					out=$(curl -Ls --max-time 60 "$api")
				fi
				url=$(printf '%s' "$out" | sed 's/[()",{} ]/\n/g' \
					| grep -oi "https.*download.*mage$" \
					| grep -vi "i386\|i686\|armhf\|aarch64\|arm64\|armv7l" | head -1)
				[ -n "$url" ] && { printf '%s' "$url"; return 0; }
			done
			return 1 ;;
		*codeberg.org/*)
			repo=$(printf '%s' "$1" | sed 's|.*codeberg.org/||; s/[?#].*//; s|/releases.*||; s|/$||')
			[ -n "$repo" ] || return 1
			out=$(curl -Ls --max-time 60 "https://codeberg.org/api/v1/repos/$repo/releases")
			printf '%s' "$out" | sed 's/[()",{} ]/\n/g' \
				| grep -oi "https.*download[^ ]*mage$" \
				| grep -vi "i386\|i686\|armhf\|aarch64\|arm64\|armv7l" | head -1 ;;
		*sourceforge.net*)
			proj=$(printf '%s' "$1" | sed 's|.*/projects/||; s|/.*||')
			out=$(curl -Ls --max-time 60 "https://sourceforge.net/p/$proj/activity/feed?limit=100000")
			printf '%s' "$out" | tr '">< ' '\n' \
				| grep -i "^https://sourceforge.net/projects/.*download" \
				| grep -i "appimage" \
				| grep -vi "i386\|i686\|armhf\|aarch64\|arm64\|armv7l" | head -1 ;;
		*download.kde.org/*/stable/*)
			base=$(printf '%s' "$1" | awk -F/ '{print $1"//"$3"/"$4"/"$5}')
			tag=$(curl -Ls --max-time 60 "$base" | tr '">< ' '\n' | grep "^[0-9].*/$" | tail -1)
			file=$(curl -Ls --max-time 60 "$base/$tag" | tr '">< ' '\n' | grep -i "x86.64.*appimage$" | head -1)
			[ -n "$file" ] && printf '%s' "$base/$tag$file" ;;
		*) return 1 ;;
	esac
}
resolved_url=""
if [ -z "$direct_link" ]; then
	resolved_url=$(resolve_version "$main_site") || resolved_url=""
fi
[ -n "$resolved_url" ] && direct_link="$resolved_url"
[ -n "$direct_link" ] && download_cmd="echo $direct_link"

# Does the same release publish an aarch64 AppImage? template.am
# copies the script to aarch64/ when its live command resolves one;
# the workflow requires that copy when this is non-empty.
resolve_aarch64() {
	case "$1" in
		*github.com/*)
			repo=$(printf '%s' "$1" | sed 's|.*github.com/||; s/[?#].*//; s|/releases.*||; s|/$||' | cut -d/ -f1,2)
			[ -n "$repo" ] || return 1
			for api in "https://api.github.com/repos/$repo/releases" \
			           "https://api.gh.pkgforge.dev/repos/$repo/releases"; do
				if [ -n "${GH_TOKEN:-}" ] && [ "$api" != "${api#*api.github.com}" ]; then
					out=$(curl -Ls --max-time 60 --header "Authorization: token $GH_TOKEN" "$api")
				else
					out=$(curl -Ls --max-time 60 "$api")
				fi
				url=$(printf '%s' "$out" | sed 's/[()",{} ]/\n/g' \
					| grep -oi "https.*download.*mage$" \
					| grep -i "aarch64\|arm64" | head -1)
				[ -n "$url" ] && { printf '%s' "$url"; return 0; }
			done
			return 1 ;;
		*codeberg.org/*)
			repo=$(printf '%s' "$1" | sed 's|.*codeberg.org/||; s/[?#].*//; s|/releases.*||; s|/$||')
			[ -n "$repo" ] || return 1
			out=$(curl -Ls --max-time 60 "https://codeberg.org/api/v1/repos/$repo/releases")
			printf '%s' "$out" | sed 's/[()",{} ]/\n/g' \
				| grep -oi "https.*download[^ ]*mage$" \
				| grep -i "aarch64\|arm64" | head -1 ;;
		*) return 1 ;;
	esac
}
aarch64_url=""
if [ -n "$direct_link" ]; then
	aarch64_url=$(resolve_aarch64 "$main_site") || aarch64_url=""
fi

# --- Decide how to invoke am -t and which stdin answers it needs -----
if [ -z "$app_name" ]; then
	fail_invalid "missing or invalid '1. Name' (must contain a-z0-9)"
fi
if [ -z "$direct_link" ]; then
	case "$host" in
		github|codeberg|sourceforge|kde)
			fail_unsupported "could not resolve a x86_64 .AppImage download URL from $main_site (release assets not found, or the project may not publish an AppImage)" ;;
		*)
			fail_unsupported "generic host without a direct .AppImage link: am -t needs a manual download command for $main_site" ;;
	esac
fi
mode=plain
am_arg="$app_name"
case "$host" in
	github|codeberg)
		# Live releases-list flow. See determinism notes above.
		# "n,n" covers both alignments: without the description
		# prompt they land on check-link/keywords; with it, on
		# latest/check-link. A blank at check-link would run the
		# preview, whose empty result aborts the generation.
		printf '0\n%s\n%s\nn\nn\n\n\n\n' "$main_site" "$description" > "$answers_file" ;;
	*)
		# Fixed-URL flow: template.am dispatches on the site line,
		# so feed a non-dispatching origin (never github/codeberg/
		# sourceforge/kde) to reach the generic flow. The workflow
		# rewrites SITE back to the real main_site before commit.
		# SourceForge/KDE keep their native flows: their "site"
		# must be the projected URL, and they resolve the download
		# themselves, so answers stay host-specific there.
		case "$host" in
			sourceforge)
				printf '0\n%s\n\n%s\n%s\n' "$main_site" "$description" "$download_cmd" > "$answers_file" ;;
			kde)
				printf '0\n%s\n%s\n%s\n' "$main_site" "$description" "$download_cmd" > "$answers_file" ;;
			*)
				site_prompt=$(printf '%s' "$direct_link" | grep -oE '^https?://[^/]+' | head -1)
				case "$site_prompt" in
					*github.com*|*codeberg.org*|*sourceforge*|*download.kde.org*)
						site_prompt="https://$app_name.example.invalid" ;;
				esac
				printf '0\n%s\n%s\n%s\n' "$site_prompt" "$description" "$download_cmd" > "$answers_file" ;;
		esac
		;;
esac

printf 'app_name=%s\n' "$app_name"
printf 'main_site=%s\n' "$main_site"
printf 'download_page=%s\n' "$download_page"
printf 'description=%s\n' "$description"
printf 'host=%s\n' "$host"
printf 'mode=%s\n' "$mode"
printf 'am_arg=%s\n' "$am_arg"
printf 'direct_link=%s\n' "$direct_link"
printf 'aarch64_url=%s\n' "$aarch64_url"
exit 0
