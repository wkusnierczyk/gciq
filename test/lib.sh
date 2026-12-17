#!/usr/bin/env bash
# The steps of the local checks, sourced by test/check.sh: the lint, the build of the image for
# linux/amd64, tagged locally (never pushed), and the checks run on it. Each step says what it does;
# the first failure stops the run, names the step and exits non-zero.

SHELLCHECK=koalaman/shellcheck:v0.12.0@sha256:58f379f5dc85dd049c9795f66706745f7cf9c8638f5149f4a5b87c0d42de4149
HADOLINT=hadolint/hadolint:v2.16.1@sha256:e34c5043282e5d76212d5aff8e0cf002fb9348d6ccf19bd487b4a4675a16ff6d
PLATFORM=linux/amd64
RUNTIME_TAG=gciq:check

# the scripts and Dockerfiles the lint covers
SCRIPTS=(tester.sh entrypoint.sh sdk-home.sh downloader.sh test/lib.sh test/check.sh)
DOCKERFILES=(Dockerfile)

cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1

# the checks read the work tree as it is: say which commit, and whether it has uncommitted changes
checked=$(git describe --always --dirty 2>/dev/null || echo "unknown (not a git work tree)")
echo "check: checking $checked"

step=""
work=""
image=""
volumes=()
containers=()
# each run also tags what it builds with a tag of its own, removed at the end: another run moving
# the shared tag cannot then delete the image (Docker's containerd store removes an untagged image)
# or swap it under this run
RUN_SUFFIX="run-$$"
run_tags=()
on_exit() {
	local status=$?
	set +e
	if [[ $status -ne 0 ]]; then echo "check: FAILED at: $step" >&2; fi
	# the temporary folder first: removing it may need the image, which the run tags below keep
	if [[ -n $work ]]; then
		remove_tree "$work"
		if [[ -e $work ]]; then echo "check: could not remove $work" >&2; fi
	fi
	if [[ ${#containers[@]} -gt 0 ]]; then docker rm -f "${containers[@]}" > /dev/null 2>&1; fi
	if [[ ${#volumes[@]} -gt 0 ]]; then docker volume rm "${volumes[@]}" > /dev/null; fi
	if [[ ${#run_tags[@]} -gt 0 ]]; then docker image rm "${run_tags[@]}" > /dev/null; fi
	exit "$status"
}

# removes a folder under the temporary one; on Linux the container writes the apps' bin/ as root,
# so when the user cannot remove it, the image does
remove_tree() {
	if ! rm -rf "$1" 2> /dev/null && [[ -n $image ]]; then
		docker run --rm --platform "$PLATFORM" --network none -v "$work:/work" --entrypoint rm "$image" \
			-rf "/work${1#"$work"}"
		rm -rf "$1"
	fi
}
trap on_exit EXIT
# Ctrl-C stops the script as soon as the running command returns, even one whose status is caught
trap 'exit 130' INT TERM

run_step() {
	step=$1
	echo
	echo "==> $step"
}

fail() {
	echo "check: $1" >&2
	exit 1
}

lint() {
	run_step "lint: shellcheck"
	docker run --rm -v "$PWD:/mnt" -w /mnt "$SHELLCHECK" -x "${SCRIPTS[@]}"

	run_step "lint: hadolint"
	docker run --rm -v "$PWD:/mnt" -w /mnt "$HADOLINT" hadolint "${DOCKERFILES[@]}"
}

prepare() {
	run_step "prepare: a temporary folder for the builds' ids and the apps' copies"
	work=$(mktemp -d)
}

# creates a Docker volume, removed at the end of the run, and sets volume to its name (not run in
# a subshell, so the run keeps track of it)
new_volume() {
	volume=$(docker volume create "gciq-check-$$-${#volumes[@]}")
	volumes+=("$volume")
}

# builds an image, tagged <tag> and <tag>-run-<pid>, and sets built to its id: build_image <tag>
# <docker build options...>. The checks run the image by the id this build wrote, not by the shared
# tag, which another run may have moved. Not run in a subshell, so the run keeps track of its tag
build_image() {
	local tag=$1
	shift
	run_tags+=("$tag-$RUN_SUFFIX")
	docker build --platform "$PLATFORM" --load --iidfile "$work/image-id" -t "$tag" -t "$tag-$RUN_SUFFIX" "$@"
	built=$(<"$work/image-id")
}

# builds the image and sets runtime to its id
build_runtime() {
	run_step "build: the image, $RUNTIME_TAG, for $PLATFORM"
	build_image "$RUNTIME_TAG" .
	runtime=$built
	image=$runtime
}

# Garmin's files, by name in a layer: the SDK's programs and compiler, fonts, the SDK Manager's
# folders with something in them, the SDK's archive; a whiteout (.wh.) of one counts too
# (Ubuntu's own fonts are in a lowercase fonts folder)
GARMIN='(^|/)(\.wh\.)?(monkeybrains\.jar|monkeyc|monkeydo|monkeymotion|barrelbuild)$|\.cft$|\.api\.debug\.xml$|(^|/)Fonts/[^/]+\.(cft|ttf)$|(^|/)Devices/[^/]+/(compiler|simulator)\.json$|(^|/)ConnectIQ/(Sdks|Devices|Fonts)/[^/]|(^|/)connectiq-sdk-[^/]*\.zip$'
# downloading them during the build: Garmin's SDK site and list, the SDK Manager's commands
DOWNLOAD='developer\.garmin\.com|api\.gcs\.garmin\.com|sdks\.json|device[[:space:]]+download|sdk[[:space:]]+(set|download)[[:space:]]'

# no Garmin file in any layer of the image (a file added in one layer and deleted in a later
# one is still in the image), and none downloaded by its build (its history)
check_garmin_free() {
	run_step "image: no layer holds Garmin files, and the build downloads none"
	docker image save -o "$work/runtime.tar" "$runtime"
	# the layers are read in the image itself, which has tar and jq
	docker run --rm --platform "$PLATFORM" --network none -e "GARMIN=$GARMIN" -v "$work/runtime.tar:/runtime.tar:ro" \
		--entrypoint bash "$runtime" -c '
			set -uo pipefail
			mkdir /tmp/image && tar -xf /runtime.tar -C /tmp/image || exit 2
			layers=$(jq -r ".[].Layers[]" /tmp/image/manifest.json) || exit 2
			[[ -n $layers ]] || { echo "no layers in the saved image" >&2; exit 2; }
			status=0 count=0
			while IFS= read -r layer; do
				count=$((count + 1))
				names=$(tar -tf "/tmp/image/$layer") || { echo "cannot read layer $layer" >&2; exit 2; }
				hits=$(grep -E -e "$GARMIN" <<< "$names")
				case $? in
					0) echo "Garmin files in layer $layer:" >&2; head -20 <<< "$hits" >&2; status=1 ;;
					1) ;;
					*) echo "cannot search layer $layer" >&2; exit 2 ;;
				esac
			done <<< "$layers"
			if [[ $status -eq 0 ]]; then echo "none found in $count layers"; fi
			exit $status' || fail "Garmin files in the image"
	rm -f "$work/runtime.tar"

	local history status=0
	history=$(docker history --no-trunc --format '{{.CreatedBy}}' "$runtime") || fail "cannot read the image's history"
	grep -Ei -e "$DOWNLOAD" <<< "$history" || status=$?
	[[ $status -eq 1 ]] || fail "the image's build downloads Garmin's files"
	echo "no download of Garmin's files in its history"
}

# connect-iq-sdk-manager's licence, readme and notices, which the image carries for every user,
# can be read by a user other than root, and the tool runs for one
check_docs_readable() {
	run_step "image: connect-iq-sdk-manager's licence and notices are readable by any user"
	docker run --rm --platform "$PLATFORM" --network none --user 65534:65534 --entrypoint bash "$runtime" -c '
		set -uo pipefail
		status=0
		for file in LICENSE README.md THIRD-PARTY-NOTICES; do
			path=/usr/share/doc/connect-iq-sdk-manager-cli/$file
			if [[ -r $path ]] && head -c 1 "$path" > /dev/null; then echo "readable: $path"; else echo "not readable: $path" >&2; status=1; fi
		done
		connect-iq-sdk-manager version > /dev/null || { echo "connect-iq-sdk-manager does not run" >&2; status=1; }
		exit $status' || fail "a user other than root cannot read connect-iq-sdk-manager's documents, or cannot run it"
}

# a stand-in SDK Manager folder, holding no Garmin file: a Linux SDK whose compiler prints its
# environment and every process's, and fails, named in current-sdk.cfg by a path on another host,
# and, given a simulator.json content, a fenix7 device with it. stand_in_folder <folder> [<simulator.json>]
stand_in_folder() {
	local folder=$1 sdk=connectiq-sdk-lin-0.0.0-stand-in
	mkdir -p "$folder/Sdks/$sdk/bin" "$folder/Fonts"
	printf '#!/bin/sh\necho "environment of the compiler:"\nenv\necho "environments of all processes:"\ncat /proc/[0-9]*/environ | tr "\\000" "\\n"\nexit 1\n' \
		> "$folder/Sdks/$sdk/bin/monkeyc"
	chmod +x "$folder/Sdks/$sdk/bin/monkeyc"
	printf '\177ELF' > "$folder/Sdks/$sdk/bin/simulator"
	printf '%s/' "/srv/sdk-manager/Sdks/$sdk" > "$folder/current-sdk.cfg"
	if [[ $# -gt 1 ]]; then
		mkdir -p "$folder/Devices/fenix7"
		echo '{}' > "$folder/Devices/fenix7/compiler.json"
		printf '%s' "$2" > "$folder/Devices/fenix7/simulator.json"
		touch "$folder/Devices/fenix7/fenix7.bin" "$folder/Devices/fenix7/fenix7.api.debug.xml"
	fi
}

# a stand-in Garmin login in files: the password as the Docker secret, the username in a file
# GARMIN_USERNAME_FILE names. Prints the docker run options that give it
stand_in_login() {
	mkdir -p "$work/login"
	printf 'stand-in-user\n' > "$work/login/username"
	printf 'stand-in-pw\n' > "$work/login/password"
	echo "-v $work/login/password:/run/secrets/garmin_password:ro"
	echo "-v $work/login/username:/login/username:ro"
	echo "-e GARMIN_USERNAME_FILE=/login/username"
}

# the Garmin login never reaches the tester: a stand-in SDK Manager folder that holds everything is
# run, under --init, with a stand-in login in files; neither the compiler's environment nor any
# process's (the init's included) may hold it. The folder is mounted read-write and its
# current-sdk.cfg, which names a path on its host, must be left as it is
check_login_hidden() {
	run_step "image: the Garmin login does not reach the tester, and a mounted folder is left as it is"
	local folder="$work/stand-in-sdk-manager" login
	stand_in_folder "$folder" '{}'
	cp "$folder/current-sdk.cfg" "$work/current-sdk.cfg.before"
	fresh_copy pass
	mapfile -t login < <(stand_in_login)
	local log="$work/login.log" status=0
	# shellcheck disable=SC2068 # the login's options are words, split on purpose
	docker run "${SMOKE[@]}" --network none ${login[@]} \
		-v "$folder:/root/.Garmin/ConnectIQ" -v "$work/pass:/app" -w /app "$runtime" fenix7 > "$log" 2>&1 || status=$?
	cat "$log"
	grep -q "environment of the compiler:" "$log" || fail "the stand-in compiler did not run"
	grep -q "environments of all processes:" "$log" || fail "the stand-in compiler did not read the processes' environments"
	if grep -qE "GARMIN_(USERNAME|PASSWORD)=|stand-in-(user|pw)" "$log"; then fail "the Garmin login reached the tester"; fi
	cmp -s "$folder/current-sdk.cfg" "$work/current-sdk.cfg.before" || fail "the mounted folder's current-sdk.cfg was changed"
	echo "the login stayed out of the tester's environment, and current-sdk.cfg is unchanged"

	# a device whose simulator.json is empty (an interrupted extraction) is not whole
	local empty="$work/stand-in-empty-simulator"
	stand_in_folder "$empty" ''
	expect_refusal "a device whose simulator.json is empty" "the devices fenix7" \
		-v "$empty:/root/.Garmin/ConnectIQ:ro" -v "$work/pass:/app" -w /app "$runtime" fenix7
}

# a folder that lacks only fonts, which cannot be fetched into it (read-only), runs the tests with a
# warning naming them; and a current-sdk.cfg naming an SDK that is not there makes the newest whole
# SDK in Sdks the one used. All with the agreement and a login, and no network: nothing is fetched
check_runs_with_what_it_has() {
	run_step "image: runs without fonts it cannot fetch, and with the SDK it has"
	local folder="$work/stand-in-no-font" login
	stand_in_folder "$folder" '{"fonts": [{"fonts": [{"filename": "STAND_IN_PRESENT"}, {"filename": "STAND_IN_ABSENT"}]}]}'
	printf 'glyphs' > "$folder/Fonts/STAND_IN_PRESENT.cft"
	printf '%s/' "/srv/sdk-manager/Sdks/connectiq-sdk-lin-9.9.9-gone" > "$folder/current-sdk.cfg"
	fresh_copy pass
	mapfile -t login < <(stand_in_login)
	local log="$work/no-font.log" status=0
	# shellcheck disable=SC2068 # the login's options are words, split on purpose
	docker run "${SMOKE[@]}" --network none -e ACCEPT_GARMIN_AGREEMENT=yes ${login[@]} \
		-v "$folder:/root/.Garmin/ConnectIQ:ro" -v "$work/pass:/app" -w /app "$runtime" fenix7 > "$log" 2>&1 || status=$?
	cat "$log"
	grep -q "missing, and the tests run without them: STAND_IN_ABSENT" "$log" || fail "no warning naming the missing font"
	if grep -q "STAND_IN_PRESENT" "$log"; then fail "a font that is there was named missing"; fi
	grep -q "CONNECT_IQ_SDK=/root/.Garmin/ConnectIQ/Sdks/connectiq-sdk-lin-0.0.0-stand-in" "$log" \
		|| fail "the SDK in Sdks was not the one used"
	grep -q "Compiling application" "$log" || fail "the tester did not run"
	echo "it warned about the font it lacks, used the SDK it has, and ran the tester"
}

# a container stopped while a download hangs after the login leaves nothing in the cache: no token,
# no staging folder. A stand-in tool writes a token at its login and hangs; docker stop then sends
# TERM to the entrypoint, PID 1 (no --init), which must clean up before docker's 10 seconds run out
check_stop_cleans() {
	run_step "image: stopped during a download, it leaves no token and no staging folder"
	local folder="$work/stand-in-stopped" tool="$work/stand-in-tool" name="gciq-check-stop-$$" waited=0 status
	stand_in_folder "$folder"
	# a killed run's staging folder, with its token: removed once the next run holds the lock
	mkdir -p "$folder/.staging.killed/tool/.Garmin/ConnectIQ"
	echo '{"accessToken": "stand-in"}' > "$folder/.staging.killed/tool/.Garmin/ConnectIQ/token.json"
	cat > "$tool" <<'TOOL'
#!/bin/sh
case "$1" in
	agreement) exit 0 ;;
	login)
		echo "stand-in login as $GARMIN_USERNAME, with a password: ${GARMIN_PASSWORD:+yes}"
		mkdir -p "$HOME/.Garmin/ConnectIQ"
		echo '{"accessToken": "stand-in"}' > "$HOME/.Garmin/ConnectIQ/token.json"
		echo "stand-in login done, hanging"
		exec sleep 600 ;;
	*) exit 1 ;;
esac
TOOL
	chmod +x "$tool"
	fresh_copy pass
	local login
	mapfile -t login < <(stand_in_login)
	containers+=("$name")
	# shellcheck disable=SC2068 # the login's options are words, split on purpose
	docker run -d --name "$name" --platform "$PLATFORM" --network none -e ACCEPT_GARMIN_AGREEMENT=yes ${login[@]} \
		-v "$folder:/root/.Garmin/ConnectIQ" -v "$tool:/usr/local/bin/connect-iq-sdk-manager:ro" \
		-v "$work/pass:/app" -w /app "$runtime" fenix7 > /dev/null
	until [[ -n $(find "$folder" -path '*/.staging.killed' -prune -o -name token.json -print 2> /dev/null) ]]; do
		[[ $waited -lt 120 ]] || { docker logs "$name"; fail "the stand-in login did not happen"; }
		sleep 0.5
		waited=$((waited + 1))
	done
	echo "the stand-in tool hangs after its login, with a token in the staging folder: stopping the container"
	docker stop -t 10 "$name" > /dev/null
	docker logs "$name"
	docker logs "$name" 2>&1 | grep -q "stand-in login as stand-in-user, with a password: yes" \
		|| fail "the login from the files did not reach the tool"
	status=$(docker inspect --format '{{.State.ExitCode}}' "$name")
	[[ $status -eq 143 ]] || fail "expected the entrypoint to exit with 143 on TERM, got $status (137: killed after 10 seconds)"
	[[ -z $(find "$folder" -name token.json) ]] || fail "a token is left in the cache"
	[[ -z $(find "$folder" -maxdepth 1 -name '.staging.*') ]] || fail "a staging folder is left in the cache"
	echo "it exited with 143 and left no token and no staging folder"
}

# the stand-ins of the fetching checks, with no network and no Garmin file: a downloader.sh that
# "downloads" an SDK whose compiler says it ran and fails, and a connect-iq-sdk-manager whose device
# download writes, into its staging folder, a fenix7 device unless it is there (linked from the
# cache), and the .cft font its simulator.json names only when asked with --include-fonts
stand_in_fetchers() {
	cat > "$work/stand-in-downloader.sh" <<'DOWNLOADER'
#!/bin/sh
set -e
mkdir -p "$1/bin"
printf '#!/bin/sh\necho "the stand-in compiler ran"\nexit 1\n' > "$1/bin/monkeyc"
chmod +x "$1/bin/monkeyc"
printf '\177ELF' > "$1/bin/simulator"
echo connectiq-sdk-lin-0.0.0-stand-in
DOWNLOADER
	cat > "$work/stand-in-fetching-tool" <<'TOOL'
#!/bin/sh
set -e
ciq="$HOME/.Garmin/ConnectIQ"
case "$1" in
	agreement | login) exit 0 ;;
	device)
		if [ ! -e "$ciq/Devices/fenix7" ]; then
			mkdir -p "$ciq/Devices/fenix7"
			echo '{}' > "$ciq/Devices/fenix7/compiler.json"
			echo '{"fonts": [{"fonts": [{"filename": "STAND_IN_FETCHED"}]}]}' > "$ciq/Devices/fenix7/simulator.json"
			touch "$ciq/Devices/fenix7/fenix7.bin" "$ciq/Devices/fenix7/fenix7.api.debug.xml"
			echo "the stand-in tool downloaded the device fenix7"
		fi
		case " $* " in
			*" --include-fonts "*)
				if [ ! -e "$ciq/Fonts/STAND_IN_FETCHED.cft" ]; then
					mkdir -p "$ciq/Fonts"
					printf 'glyphs' > "$ciq/Fonts/STAND_IN_FETCHED.cft"
					echo "the stand-in tool downloaded the font STAND_IN_FETCHED"
				fi ;;
		esac ;;
	*) exit 1 ;;
esac
TOOL
	chmod +x "$work/stand-in-downloader.sh" "$work/stand-in-fetching-tool"
}

# runs the image on test/pass with a cache volume, the agreement, a stand-in login and the stand-in
# fetchers, without network, and checks that the tester ran the stand-in SDK's compiler with every
# font there: fetching_run <cache volume> <log>
fetching_run() {
	local cache=$1 log=$2 login status=0
	fresh_copy pass
	mapfile -t login < <(stand_in_login)
	# shellcheck disable=SC2068 # the login's options are words, split on purpose
	docker run "${SMOKE[@]}" --network none -e ACCEPT_GARMIN_AGREEMENT=yes ${login[@]} -v "$cache:/root/.Garmin" \
		-v "$work/stand-in-downloader.sh:/usr/local/bin/downloader.sh:ro" \
		-v "$work/stand-in-fetching-tool:/usr/local/bin/connect-iq-sdk-manager:ro" \
		-v "$work/pass:/app" -w /app "$runtime" fenix7 > "$log" 2>&1 || status=$?
	cat "$log"
	grep -q "the stand-in tool downloaded the font STAND_IN_FETCHED" "$log" \
		|| fail "the stand-in tool did not fetch the font (was it asked with --include-fonts?)"
	grep -q "Compiling application" "$log" || fail "the tester did not run (exit status $status)"
	grep -q "the stand-in compiler ran" "$log" || fail "the tester did not run the fetched SDK's compiler"
	[[ $status -eq 1 ]] || fail "expected the tester to exit with 1 (the stand-in compiler fails), got $status"
	if grep -q "fonts of the devices are missing" "$log"; then fail "the fetched font was named missing"; fi
}

# the cache volume holds the SDK, the device and the font in their folders, and no staging folder,
# and does not note the font as unavailable: cache_holds_fetched <cache volume>
cache_holds_fetched() {
	docker run --rm --platform "$PLATFORM" --network none -v "$1:/root/.Garmin:ro" --entrypoint bash "$runtime" -c '
		set -u
		ciq=/root/.Garmin/ConnectIQ
		status=0
		[[ -s $ciq/Fonts/STAND_IN_FETCHED.cft ]] || { echo "the font is not in the cache'\''s Fonts" >&2; status=1; }
		[[ -s $ciq/Devices/fenix7/simulator.json ]] || { echo "the device is not in the cache'\''s Devices" >&2; status=1; }
		[[ -x $ciq/Sdks/connectiq-sdk-lin-0.0.0-stand-in/bin/monkeyc ]] || { echo "the SDK is not in the cache'\''s Sdks" >&2; status=1; }
		[[ -z $(find "$ciq" -maxdepth 1 -name ".staging.*") ]] || { echo "a staging folder is left in the cache" >&2; status=1; }
		[[ ! -e $ciq/.unavailable-fonts ]] || { echo "the fetched font was noted as unavailable" >&2; status=1; }
		exit $status' || fail "the fetched files are not in place in the cache"
}

# on a fresh, empty cache volume, the run fetches the SDK, a device and its font, puts each in its
# folder in the cache (which it creates), and runs the tester. Then, with the SDK and the device in
# that cache and no Fonts folder, it fetches the font alone, creating Fonts, and runs the tester
check_fresh_cache_fetches() {
	run_step "image: on a fresh cache, it fetches the SDK, a device and its font into place and runs the tester"
	stand_in_fetchers
	new_volume
	local cache=$volume log="$work/fresh-cache.log"
	fetching_run "$cache" "$log"
	grep -q "the stand-in tool downloaded the device fenix7" "$log" || fail "the stand-in tool did not fetch the device"
	cache_holds_fetched "$cache"
	echo "it fetched the SDK, the device and its font into the fresh cache, and ran the tester"

	run_step "image: with the SDK and the device in the cache and no Fonts folder, it fetches the font into place"
	docker run --rm --platform "$PLATFORM" --network none -v "$cache:/root/.Garmin" --entrypoint rm "$runtime" \
		-rf /root/.Garmin/ConnectIQ/Fonts
	log="$work/fonts-only.log"
	fetching_run "$cache" "$log"
	grep -qF -- "- 1 fonts of the devices" "$log" || fail "the run did not name the font as the one thing missing"
	if grep -qE "the devices fenix7|the Linux Connect IQ SDK|stand-in tool downloaded the device" "$log"; then
		fail "the run took the SDK or the device as missing"
	fi
	cache_holds_fetched "$cache"
	echo "it fetched the font alone into the cache's Fonts, which it created, and ran the tester"
}

# each app runs from a fresh copy without bin/, so no program left from before can pass for it.
# --init: the tester's bash would be PID 1 and ignore Ctrl-C; tini passes the signal to its whole
# process group, so an interrupted run stops instead of letting the script carry on
SMOKE=(--rm --init -e TINI_KILL_PROCESS_GROUP=1 --platform "$PLATFORM")
fresh_copy() {
	remove_tree "${work:?}/$1"
	cp -R "test/$1" "$work/$1"
	rm -rf "${work:?}/$1/bin"
}

# runs the image on an app and checks that it fails before running the tester, with exit status 2
# and a message: expect_refusal <what> <message to find> <docker run options...>
expect_refusal() {
	local what=$1 message=$2
	shift 2
	run_step "image: refuses $what, without network"
	fresh_copy pass
	local log="$work/refusal.log" status=0
	docker run "${SMOKE[@]}" --network none "$@" > "$log" 2>&1 || status=$?
	cat "$log"
	[[ $status -eq 2 ]] || fail "expected the entrypoint to exit with 2, got $status"
	grep -qF -- "$message" "$log" || fail "the entrypoint did not say: $message"
	if grep -q "Compiling application" "$log"; then fail "the tester ran"; fi
	echo "refused, as expected"
}

# the image's entrypoint refuses to start when Garmin's files are missing and it may not
# fetch them, before any network access (the runs have none)
check_refusals() {
	new_volume
	local cache=$volume
	expect_refusal "an empty cache without ACCEPT_GARMIN_AGREEMENT=yes" "ACCEPT_GARMIN_AGREEMENT=yes" \
		-v "$cache:/root/.Garmin" -v "$work/pass:/app" -w /app "$runtime" fenix7
	expect_refusal "an empty cache without a Garmin login" "The devices need a Garmin developer login" \
		-e ACCEPT_GARMIN_AGREEMENT=yes -v "$cache:/root/.Garmin" -v "$work/pass:/app" -w /app "$runtime" fenix7

	# an SDK Manager folder from macOS: its SDK cannot run here (a stand-in, with no Garmin file)
	local mac="$work/mac-sdk-manager" sdk=connectiq-sdk-mac-9.3.1-2026-12-07-7ab200325
	mkdir -p "$mac/Sdks/$sdk/bin"
	touch "$mac/Sdks/$sdk/bin/monkeyc"
	printf '%s/' "/srv/sdk-manager/Sdks/$sdk" > "$mac/current-sdk.cfg"
	expect_refusal "a mounted SDK Manager folder with a macOS SDK" "is one for another system" \
		-e ACCEPT_GARMIN_AGREEMENT=yes -v "$mac:/root/.Garmin/ConnectIQ:ro" -v "$work/pass:/app" -w /app "$runtime" fenix7

	# a read-only cache: the missing files cannot be fetched into it, and the run says so before
	# any download (the login given is a stand-in, never used)
	local readonly_cache="$work/readonly-cache"
	mkdir -p "$readonly_cache"
	expect_refusal "a read-only cache" "is not writable" \
		-e ACCEPT_GARMIN_AGREEMENT=yes -e GARMIN_USERNAME=nobody -e GARMIN_PASSWORD=none \
		-v "$readonly_cache:/root/.Garmin/ConnectIQ:ro" -v "$work/pass:/app" -w /app "$runtime" fenix7

	expect_refusal "a folder without manifest.xml" "no manifest.xml in /tmp" -w /tmp "$runtime" fenix7
}

# runs the tester in an image on the two apps in test/: test/pass must pass, and
# test/compile-error, which does not compile, must fail at compilation.
# smoke_tests <what> <image> <docker run options...>
smoke_tests() {
	local what=$1 tested=$2
	shift 2

	run_step "smoke test, $what: test/pass must pass"
	fresh_copy pass
	docker run "${SMOKE[@]}" "$@" -v "$work/pass:/app" -w /app "$tested" fenix7

	run_step "smoke test, $what: test/compile-error must fail at compilation"
	fresh_copy compile-error
	local log="$work/compile-error.log" status=0
	docker run "${SMOKE[@]}" "$@" -v "$work/compile-error:/app" -w /app "$tested" fenix7 > "$log" 2>&1 || status=$?
	cat "$log"
	# the tester's own failure: exit status 1, the compiler's error at the missing semicolon, the
	# tester's compile-failure message, and no program
	[[ $status -eq 1 ]] || fail "expected the tester to exit with 1, got $status"
	grep -q "SmokeApp.mc:21" "$log" || fail "the compiler did not report the syntax error in SmokeApp.mc"
	grep -q "Compilation failed!" "$log" || fail "the tester failed, but not at compilation"
	[[ ! -e $work/compile-error/bin/app.prg ]] || fail "a program was produced from an app that does not compile"
	echo "the tester rejected the app at compilation, as expected"
}

# says which image a tag names, and warns when another run moved the tag meanwhile: then this
# run's image goes with its run tag at the end, and is not the one to use. report <what> <tag> <id>
report() {
	echo "check: ${1:+$1 }image $3 (tagged $2)"
	if [[ $(docker image inspect --format '{{.Id}}' "$2" 2>/dev/null) != "$3" ]]; then
		echo "check: another run has moved $2 since: this ${1:+$1 }image is removed at the end; run again" >&2
	fi
}
