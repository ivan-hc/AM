#!/usr/bin/env sh
# Run only the update functions, with local stand-ins for all network and app operations.
. "$(dirname "$0")/test-common.sh"
manager=${AM_MANAGER:-$(dirname "$0")/../APP-MANAGER}
[ -f "$manager" ] || manager=/opt/am/APP-MANAGER
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
_log "Testing interruption of parallel updates"

# Use AM's own interpreter for its extracted functions.
awk '
	NR == 1 { print }
	/^(_alt_gh_on|_alt_gh_off|_check_version|_sync_third_party_lists)\(\)/,/^}$/
	/^_update_mark_failed\(\)/ { copy = 1 }
	/^_use_force_latest\(\)/ { exit }
	copy
' "$manager" > "$tmp/update.sh" || _fail "Cannot read $manager"
cat >> "$tmp/update.sh" <<'DRIVER'
_online_check() { :; }
_update_github_api_key_in_the_updater_files() { :; }
_clean_all_tmp_directories_from_appspath() { :; }
_update_determine_gh_apps_number() { :; }
_clean_amcachedir() { :; }
_update_list_updatable_apps() { [ "$signal" != scan ] || _check_version; }
_check_version_if_version_file_exists() { [ "$arg" != one ] || interrupt_job; }
_update_updatable_apps_msg_head() { :; }
_update_determine_apps_version_changes() { echo summary; }
_determine_args() { :; }
_use_verify() { :; }
_use_sync() { echo sync; [ "$signal" != sync ] || _sync_third_party_lists; }
_am_extras_sources() { :; }
_third_party_lsts_generator() { interrupt_job; }
interrupt_job() {
	trap 'touch "$TMPDIR/$signal.stopped"; exit' TERM
	kill -INT "$manager_pid"
	sleep 2
}

cd "$TMPDIR" || exit 1
export manager_pid=$$
AMCLI=appman
AMCACHEDIR="$TMPDIR"
third_party_lists=demo
APPMAN_APPSPATH="$TMPDIR"
ARGS="one two"
ARGPATHS=$(printf '%s\n' "$PWD/one" "$PWD/two")
WGETV=1
GH_API_ALLOWED=0
ALT_GH=https://example.invalid
_use_update "$@"
DRIVER
chmod +x "$tmp/update.sh" || exit 1

for app in one two; do
	mkdir "$tmp/$app" || exit 1
	touch "$tmp/$app/remove" "$tmp/$app/version"
	cat > "$tmp/$app/AM-updater" <<'UPDATER'
#!/usr/bin/env sh
# https://api.github.com
case "${signal:?}" in
	success|sync) exit 0 ;;
	failure) exit 1 ;;
esac
# Wait for the child to handle TERM before the updater exits.
trap 'exit 143' TERM
sh -c '
	trap "echo stopped > stopped; exit" TERM
	# The second worker signals the manager once both traps are in place.
	if ! mkdir ../ready 2>/dev/null; then
		kill -s "$signal" "$manager_pid"
	fi
	sleep 2
	exit 1
'
UPDATER
	chmod +x "$tmp/$app/AM-updater"
done

run_update() {
	expected=$1 signal=$2 status=0
	shift 2
	TMPDIR="$tmp" signal="$signal" "$tmp/update.sh" -U "$@" > "$tmp/log" 2>&1 || status=$?
	[ "$status" = "$expected" ] || _fail "$signal: expected $expected, got $status"
}

check_interrupt() {
	run_update "$@"
	rmdir "$tmp/ready" || _fail "$2: updaters did not run"
	for app in one two; do
		[ -f "$tmp/$app/stopped" ] || _fail "$2: $app child did not stop"
		grep -Fq 'https://api.github.com' "$tmp/$app/AM-updater" || _fail "$2: proxy left enabled"
		rm -f "$tmp/$app/stopped"
	done
	if grep -Eq 'summary|sync|is updated' "$tmp/log"; then
		_fail "$2: unexpected output after cancellation"
	fi
}

for stage in scan sync; do
	run_update 130 "$stage"
	[ -f "$tmp/$stage.stopped" ] || _fail "$stage job did not stop"
done
check_interrupt 130 INT
check_interrupt 143 TERM one two
run_update 0 success
grep -q "^sync$" "$tmp/log" || _fail "Normal update skipped sync"
run_update 1 failure one
grep -q "ONE update failed" "$tmp/log" || _fail "Missing update failure"
_pass
