#!/usr/bin/env bash
# The local checks of the image: lint the scripts and the Dockerfile, build the image for
# linux/amd64 from the Dockerfile's defaults, tagged locally as gciq:check (the script never pushes
# it), and check it: no layer holds Garmin files and its build downloads none; a user other than
# root can read connect-iq-sdk-manager's licence and notices and run it; its entrypoint
# refuses to start, with no network, when Garmin's files are missing and it may not fetch them (no
# agreement, no login, a macOS SDK Manager folder, a read-only cache, no manifest); the Garmin
# login never reaches the tester; and on a fresh cache, stand-in tools fetch an SDK, a device and its
# font, which land in the cache's folders, and the tester runs, as it does when the font alone is
# fetched into a cache without Fonts. Stops at the first failure, says which step failed, and exits
# non-zero. The steps are in test/lib.sh.
#
# With GARMIN_SDK_MANAGER_DIR naming a Linux SDK Manager folder (~/.Garmin/ConnectIQ) that holds a
# Linux SDK, the fenix7 device and its fonts, it also runs the smoke tests: the image, with that
# folder mounted read-only and no network, on the two apps in test/, where test/pass must pass and
# test/compile-error must fail at compilation.
#
# Usage: test/check.sh [--lint]    --lint runs the lint only
set -euo pipefail

if [[ $# -gt 1 ]]; then echo "Usage: test/check.sh [--lint]" >&2; exit 2; fi
case "${1:-}" in
	"") lint_only=false ;;
	--lint) lint_only=true ;;
	*) echo "Usage: test/check.sh [--lint]" >&2; exit 2 ;;
esac

# the folder, resolved before lib.sh changes to the repository's root
if [[ -n ${GARMIN_SDK_MANAGER_DIR:-} ]]; then
	GARMIN_SDK_MANAGER_DIR=$(cd "$GARMIN_SDK_MANAGER_DIR" && pwd) \
		|| { echo "check: GARMIN_SDK_MANAGER_DIR names no folder" >&2; exit 2; }
fi

# shellcheck source=test/lib.sh
source "$(dirname "$0")/lib.sh"

lint
if $lint_only; then
	echo
	echo "check: lint passed on $checked"
	exit 0
fi

prepare
build_runtime
check_garmin_free
check_docs_readable
check_refusals
check_login_hidden
check_runs_with_what_it_has
check_stop_cleans
check_fresh_cache_fetches

if [[ -n ${GARMIN_SDK_MANAGER_DIR:-} ]]; then
	smoke_tests "the image, mounted SDK Manager folder" "$runtime" --network none \
		--mount "type=bind,src=$GARMIN_SDK_MANAGER_DIR,dst=/root/.Garmin/ConnectIQ,readonly"
else
	echo
	echo "check: no smoke tests: set GARMIN_SDK_MANAGER_DIR to a Linux SDK Manager folder to run them"
fi

echo
echo "check: all checks passed on $checked"
report "" "$RUNTIME_TAG" "$runtime"
if [[ $checked == *-dirty ]]; then
	echo "check: the work tree has uncommitted changes; commit and run again" >&2
fi
