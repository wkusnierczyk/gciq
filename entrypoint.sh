#!/bin/bash
# The image's entrypoint. Makes sure the SDK Manager folder, ~/.Garmin/ConnectIQ (a cache volume, or a
# mounted SDK Manager folder), holds what tester.sh needs: a Linux Connect IQ SDK, the devices in the
# app's manifest and their fonts. Fetches what is missing into it, then runs tester.sh with the same
# arguments, telling it which SDK to use (CONNECT_IQ_SDK). When nothing is missing, it fetches
# nothing, writes nothing and needs no network.
#
# The manifest is the one monkey.jungle names (project.manifest), manifest.xml when it names none,
# or the one MANIFEST names.
#
# The files are Garmin's, under its Connect IQ SDK licence agreement. They are fetched only when the
# user sets ACCEPT_GARMIN_AGREEMENT=yes, never by default:
#   - the SDK from Garmin's public list (downloader.sh), with no login: CONNECT_IQ_VERSION names
#     it; unset or "latest", the folder's current SDK is kept (or else the newest in its Sdks), and
#     the latest is fetched only when there is none. CONNECT_IQ_SDK, when set, names the SDK to use,
#     and CONNECT_IQ_VERSION is then ignored;
#   - the devices and their fonts with connect-iq-sdk-manager (lindell/connect-iq-sdk-manager-cli),
#     which needs a Garmin developer login: read from the files GARMIN_USERNAME_FILE and
#     GARMIN_PASSWORD_FILE name, by default the Docker secrets /run/secrets/garmin_username and
#     /run/secrets/garmin_password, or else from GARMIN_USERNAME and GARMIN_PASSWORD. They are taken
#     out of the environment at once and given to the tool's login only, never to the tester.
# Fonts that are missing and cannot be fetched (no agreement, no login, a read-only Fonts folder) are
# named in a warning, and the tests run without them, as with a folder that never had them.
#
# A fetched SDK becomes the folder's current one (current-sdk.cfg) only when the folder has none, or
# names one inside the container (a cache): a mounted SDK Manager folder's own choice, a path on its
# host, is left as it is.
#
# Everything is fetched into a staging folder inside the cache and moved into place only once
# checked, so an interrupted start leaves nothing half there; the tool's login token and settings
# stay in that staging folder, which is removed on exit, also on an interruption, and at the next
# start if the container was killed. Containers sharing a cache prepare it one at a time (a lock in
# the cache).
#
# Exit status: tester.sh's, or 2 when the files are missing and cannot be fetched.
set -euo pipefail

say() {
	echo "entrypoint: $1"
}

# each argument is a line of the message
die() {
	local line
	for line in "$@"; do echo "entrypoint: $line" >&2; done
	exit 2
}

# tracing (bash -x, SHELLOPTS) is off while the login is handled, so it is never printed
xtrace=false
xtrace_off() {
	case $- in *x*) xtrace=true ;; *) xtrace=false ;; esac
	set +x
}
xtrace_restore() {
	if $xtrace; then set -x; fi
}

# the login, for the tool alone, out of the environment the tester and its tools inherit: from a file
# (<NAME>_FILE, or the Docker secret), or else from the variable itself.
# read_login <variable> <Docker secret> sets login to the value
read_login() {
	local variable=$1 file_variable="${1}_FILE" secret="/run/secrets/$2" file
	file=${!file_variable:-}
	if [[ -z $file && -r $secret ]]; then file=$secret; fi
	if [[ -n $file ]]; then
		[[ -r $file ]] || die "$file_variable names $file, which cannot be read"
		login=$(< "$file")
	else
		login=${!variable:-}
		if [[ -n $login ]]; then login_from_environment=true; fi
	fi
}
{ xtrace_off; } 2> /dev/null
login_from_environment=false
read_login GARMIN_USERNAME garmin_username
garmin_username=$login
read_login GARMIN_PASSWORD garmin_password
garmin_password=$login
login=""
login_given=false
if [[ -n $garmin_username && -n $garmin_password ]]; then login_given=true; fi
unset GARMIN_USERNAME GARMIN_PASSWORD GARMIN_USERNAME_FILE GARMIN_PASSWORD_FILE
xtrace_restore
if $login_from_environment; then
	say "warning: the Garmin login is given in the environment (-e), where docker inspect shows it, and,"
	say "  under --init, so does the init's environment; give it in files instead: Docker secrets"
	say "  garmin_username and garmin_password, or GARMIN_USERNAME_FILE and GARMIN_PASSWORD_FILE"
fi
have_login() {
	$login_given
}

CIQ_HOME="$HOME/.Garmin/ConnectIQ"
AGREEMENT_URL="https://developer.garmin.com/downloads/connect-iq/sdks/agreement.html"
# the fonts Garmin did not provide when asked (the tool skips a font it cannot find), one per line:
# they are not asked for again, so a later run without network agrees with the run that fetched.
# Whenever the tool runs, it asks for them again, and the list is rewritten; delete it to retry
UNAVAILABLE_FONTS="$CIQ_HOME/.unavailable-fonts"

# the staging folder of this run, removed on exit, whatever the exit
staging=""
cleanup() {
	if [[ -n $staging ]]; then rm -rf "$staging"; fi
}
trap cleanup EXIT

# The downloads run in the background, in a process group of their own, and the script waits for
# them: bash runs a trap only once a foreground command returns, so a download hanging (after the
# login, say) would keep the trap, and the staging folder's removal, from running before docker stop
# kills the container. On INT or TERM the download's group is stopped, reaped, and the script exits
# through the EXIT trap, well within docker stop's 10 seconds.
tool_pid=""
stop_tool() {
	local waited=0
	if [[ -n $tool_pid ]]; then
		kill -TERM -- "-$tool_pid" 2> /dev/null || true
		# two seconds to stop, then killed
		while [[ $waited -lt 10 ]] && kill -0 -- "-$tool_pid" 2> /dev/null; do
			sleep 0.2
			waited=$((waited + 1))
		done
		kill -KILL -- "-$tool_pid" 2> /dev/null || true
		wait "$tool_pid" 2> /dev/null || true
		tool_pid=""
	fi
}
trap 'stop_tool; exit 130' INT
trap 'stop_tool; exit 143' TERM

# runs a command as a download: in the background, in a group of its own (setsid), waited for
run_tool() {
	local status=0
	setsid "$@" &
	tool_pid=$!
	wait "$tool_pid" || status=$?
	tool_pid=""
	return "$status"
}

# the version in an SDK's folder name, connectiq-sdk-<system>-<version>-<date>-<commit>
sdk_version() {
	local name=${1%/}
	name=${name##*/}
	if [[ $name =~ ^connectiq-sdk-[a-z]+-([0-9.]+)- ]]; then echo "${BASH_REMATCH[1]}"; fi
}

# a Linux SDK, whole enough to run: its compiler, and its simulator a Linux (ELF) program
valid_sdk() {
	[[ -f $1/bin/monkeyc && $(head -c4 "$1/bin/simulator" 2>/dev/null) == $'\x7fELF' ]]
}

# the newest whole Linux SDK in the folder's Sdks, of a version if one is given
cached_sdk() {
	local dir newest="" newest_version="" version
	for dir in "$CIQ_HOME/Sdks/connectiq-sdk-lin-${1:-}"*/; do
		dir=${dir%/}
		valid_sdk "$dir" || continue
		version=$(sdk_version "$dir")
		if [[ -n ${1:-} && $version != "$1" ]]; then continue; fi
		if [[ -z $newest ]] || [[ $(printf '%s\n%s\n' "$newest_version" "$version" | sort -V | tail -1) == "$version" ]]; then
			newest=$dir
			newest_version=$version
		fi
	done
	[[ -n $newest ]] && echo "$newest"
}

# makes a fetched SDK the folder's current one, in current-sdk.cfg (written aside, then renamed),
# when the folder has no current SDK or names one inside the container (under this home); a path on
# a mounted folder's host is the host's choice, left as it is. A host whose home is /root too looks
# like a cache: its current-sdk.cfg is rewritten. Prints whether it wrote it
remember_sdk() {
	local cfg="$CIQ_HOME/current-sdk.cfg" path
	if [[ -f $cfg ]]; then
		path=$(tr -d '\r\n' < "$cfg")
		if [[ $path != "$HOME/.Garmin/"* ]]; then
			return 1
		fi
	fi
	{ printf '%s/' "$1" > "$CIQ_HOME/.current-sdk.cfg.$$" \
		&& mv -f "$CIQ_HOME/.current-sdk.cfg.$$" "$cfg"; } 2> /dev/null \
		|| die "could not write $cfg"
}

# the manifest monkey.jungle names (the last project.manifest), if it names one
jungle_manifest() {
	python3 -c 'import re, sys
manifest = ""
for line in open(sys.argv[1], encoding="utf-8-sig", errors="replace"):
	match = re.match(r"\s*project\.manifest\s*=\s*(.*?)\s*$", line.split("#", 1)[0])
	if match:
		manifest = match.group(1)
print(manifest)' monkey.jungle
}

# the devices the manifest lists
manifest_products() {
	python3 -c 'import sys, xml.etree.ElementTree as ET
for product in ET.parse(sys.argv[1]).iter("{http://www.garmin.com/xml/connectiq}product"):
	print(product.get("id"))' "$MANIFEST"
}

# a JSON file holding an object (an empty file, which jq reads as nothing, does not)
json_object() {
	jq -e 'type == "object"' "$1" > /dev/null 2>&1
}

# a device whole enough to use: its compiler and simulator definitions, JSON objects, its program
# and API files, and the image its simulator shows (the files every device of the SDK Manager has)
complete_device() {
	local dir=$1 id=${1##*/} image
	[[ -r $dir/$id.bin && -r $dir/$id.api.debug.xml ]] || return 1
	json_object "$dir/compiler.json" && json_object "$dir/simulator.json" || return 1
	image=$(jq -r '.image // empty' "$dir/simulator.json" 2> /dev/null) || return 1
	[[ -z $image || -r $dir/$image ]]
}

# a font is there when its glyphs are, a readable .cft or .ttf; an .md5 beside it is only the SDK
# Manager's note of a download
font_present() {
	[[ -s $1/$2.cft && -r $1/$2.cft ]] || [[ -s $1/$2.ttf && -r $1/$2.ttf ]]
}

# the listed devices that are not whole in the folder
missing_devices() {
	local device
	for device in "${products[@]}"; do
		if ! complete_device "$CIQ_HOME/Devices/$device"; then echo "$device"; fi
	done
}

# the fonts of the listed devices that are not in the folder; fails when a device's simulator.json
# cannot be read. Names with a space are left out, as Garmin's SDK Manager leaves them, since they
# cannot be downloaded, and so are the fonts Garmin did not provide, unless the argument is "all"
missing_fonts() {
	local device names font all=""
	for device in "${products[@]}"; do
		if complete_device "$CIQ_HOME/Devices/$device"; then
			json_object "$CIQ_HOME/Devices/$device/simulator.json" || return 1
			names=$(jq -r '[.fonts[]?.fonts[]?.filename] | unique | .[]' "$CIQ_HOME/Devices/$device/simulator.json") || return 1
			all+="$names"$'\n'
		fi
	done
	while IFS= read -r font; do
		if [[ -z $font || $font == *" "* ]] || font_present "$CIQ_HOME/Fonts" "$font"; then continue; fi
		if [[ ${1:-} != all && -f $UNAVAILABLE_FONTS ]] && grep -qxF -- "$font" "$UNAVAILABLE_FONTS"; then continue; fi
		echo "$font"
	done < <(sort -u <<< "$all")
}

# sets sdk to the SDK to use (empty when it is missing), and fills the arrays devices and fonts with
# what is missing
assess() {
	local status=0 out
	sdk=""
	sdk=$(sdk-home.sh 2> /dev/null) || status=$?
	case $status in
		0)
			if [[ -n $want && $(sdk_version "$sdk") != "$want" ]]; then sdk=""; fi
			;;
		2)
			die "the SDK to use is one for another system: ${CONNECT_IQ_SDK:-$(< "$CIQ_HOME/current-sdk.cfg")}" \
				"The simulator here runs the Linux SDK. For a macOS SDK Manager folder, mount only its Devices and" \
				"Fonts, read-only, and let the Linux SDK be fetched into a cache volume:" \
				"  -v <cache volume>:/root/.Garmin" \
				"  -v <folder>/Devices:/root/.Garmin/ConnectIQ/Devices:ro -v <folder>/Fonts:/root/.Garmin/ConnectIQ/Fonts:ro"
			;;
		*)
			sdk=""
			;;
	esac
	# with no current SDK, or not the one wanted: the newest whole one in Sdks (of that version)
	if [[ -z $sdk && -z ${CONNECT_IQ_SDK:-} ]] && out=$(cached_sdk "$want"); then sdk=$out; fi

	out=$(missing_devices)
	devices=()
	if [[ -n $out ]]; then mapfile -t devices <<< "$out"; fi
	if ! out=$(missing_fonts); then die "could not read the fonts of the devices in $CIQ_HOME/Devices"; fi
	fonts=()
	if [[ -n $out ]]; then mapfile -t fonts <<< "$out"; fi
}

# a folder the run could write into, or create (it creates nothing); not a path that is there but is
# no folder (a file, a dangling link), which could not be created
can_write() {
	if [[ -d $1 ]]; then
		[[ -w $1 ]]
	elif [[ -e $1 || -L $1 ]]; then
		return 1
	else
		[[ -d ${1%/*} && -w ${1%/*} ]]
	fi
}

# a folder the run writes into, created if need be, or a clear refusal
writable() {
	{ mkdir -p "$1" 2> /dev/null && [[ -w $1 ]]; } \
		|| die "$1 is not writable, so the missing files cannot be fetched into it." \
			"Mount a writable cache volume at /root/.Garmin (or a writable SDK Manager folder at $CIQ_HOME)," \
			"or mount an SDK Manager folder that already holds everything."
}

# whether the missing fonts can be fetched: the agreement, a login, and a Fonts folder to put them in
fonts_fetchable() {
	[[ ${ACCEPT_GARMIN_AGREEMENT:-} == yes ]] && have_login && can_write "$CIQ_HOME" && can_write "$CIQ_HOME/Fonts"
}

# names the fonts left missing; the tests run without them
warn_fonts() {
	if [[ ${#fonts[@]} -gt 0 ]]; then
		say "warning: ${#fonts[@]} fonts of the devices are missing, and the tests run without them: ${fonts[*]}"
		say "  (text in them is not drawn; to fetch them, give ACCEPT_GARMIN_AGREEMENT=yes, a Garmin login, and a"
		say "  writable $CIQ_HOME/Fonts)"
	fi
}

# a staging folder for this run, inside the cache, so that what it holds moves into place by renaming
new_staging() {
	if [[ -z $staging ]]; then
		staging=$(mktemp -d "$CIQ_HOME/.staging.XXXXXX" 2> /dev/null) || die "could not create a staging folder in $CIQ_HOME"
	fi
}

# fetches the SDK into the staging folder and moves it into Sdks, unless an SDK of that name is
# there already and whole, which is never replaced
fetch_sdk() {
	local name target
	if ! run_tool downloader.sh "$staging/sdk" "${want:-latest}" > "$staging/sdk-name"; then
		die "could not download the SDK ${want:-(the latest)}"
	fi
	name=$(< "$staging/sdk-name")
	target="$CIQ_HOME/Sdks/$name"
	if valid_sdk "$target"; then
		say "SDK $name is in the cache already"
	else
		valid_sdk "$staging/sdk" || die "the downloaded SDK $name is not a Linux SDK"
		{ rm -rf "$target" && mv "$staging/sdk" "$target"; } || die "could not move the SDK into $CIQ_HOME/Sdks"
	fi
	sdk=$target
	# the SDK of this run, whatever current-sdk.cfg says
	export CONNECT_IQ_SDK=$sdk
	if remember_sdk "$target"; then
		say "using SDK $name, now the current one in $CIQ_HOME/current-sdk.cfg"
	else
		say "using SDK $name; $CIQ_HOME/current-sdk.cfg names a path on the folder's host, left as it is"
	fi
}

# fetches the devices and fonts into a home of their own in the staging folder, where the cache's
# whole devices and present fonts are linked, so the tool skips them (it asks again for the fonts
# noted as unavailable); then moves what it fetched into the cache, each device once checked whole,
# and the fonts when Fonts can be written; Devices and Fonts, missing from a fresh cache, are created
# first. The tool's login token and settings stay in the staging folder, removed on exit
fetch_devices() {
	local home="$staging/tool" ciq="$staging/tool/.Garmin/ConnectIQ" dir file name status=0
	mkdir -p "$ciq/Devices" "$ciq/Fonts" || die "could not prepare $staging"
	for dir in "$CIQ_HOME/Devices"/*/; do
		dir=${dir%/}
		if [[ -d $dir ]] && complete_device "$dir"; then ln -s "$dir" "$ciq/Devices/${dir##*/}"; fi
	done
	for file in "$CIQ_HOME/Fonts"/*.cft "$CIQ_HOME/Fonts"/*.ttf; do
		if [[ -s $file ]]; then ln -s "$file" "$ciq/Fonts/${file##*/}"; fi
	done

	# the login goes in the tool's environment, for that command only: never in its arguments, nor
	# in a trace
	{ xtrace_off; } 2> /dev/null
	HOME=$home run_tool connect-iq-sdk-manager agreement accept \
		&& HOME=$home GARMIN_USERNAME=$garmin_username GARMIN_PASSWORD=$garmin_password run_tool connect-iq-sdk-manager login \
		&& HOME=$home run_tool connect-iq-sdk-manager device download --manifest "$MANIFEST" --include-fonts \
		|| status=$?
	xtrace_restore
	if [[ $status -ne 0 ]]; then die "could not download the devices and fonts"; fi

	for dir in "$ciq/Devices"/*/; do
		dir=${dir%/}
		name=${dir##*/}
		if [[ -L $dir || ! -d $dir ]]; then continue; fi
		complete_device "$dir" || die "the downloaded device $name is not whole"
		writable "$CIQ_HOME/Devices"
		{ rm -rf "${CIQ_HOME:?}/Devices/$name" && mv "$dir" "$CIQ_HOME/Devices/$name"; } \
			|| die "could not move the device $name into $CIQ_HOME/Devices"
	done
	if can_write "$CIQ_HOME/Fonts"; then
		writable "$CIQ_HOME/Fonts"
		for file in "$ciq/Fonts"/*; do
			if [[ -L $file || ! -f $file ]]; then continue; fi
			mv -f "$file" "$CIQ_HOME/Fonts/" || die "could not move ${file##*/} into $CIQ_HOME/Fonts"
		done
		fonts_fetched=true
	fi
}

MANIFEST=${MANIFEST:-}
if [[ -z $MANIFEST && -f monkey.jungle ]]; then
	MANIFEST=$(jungle_manifest) || die "could not read monkey.jungle in $PWD"
	if [[ $MANIFEST == *"\$("* ]]; then
		die "monkey.jungle names the manifest with a variable ($MANIFEST): name it with MANIFEST"
	fi
fi
MANIFEST=${MANIFEST:-manifest.xml}
if [[ ! -f $MANIFEST ]]; then
	die "no $MANIFEST in $PWD: run the container in the app's folder (-v <app>:/app -w /app)," \
		"or name the manifest with MANIFEST"
fi
if ! product_list=$(manifest_products); then
	die "could not read the devices in $MANIFEST"
fi
products=()
if [[ -n $product_list ]]; then mapfile -t products <<< "$product_list"; fi

# the SDK: CONNECT_IQ_SDK's, or the folder's current one, unless CONNECT_IQ_VERSION names another;
# "latest" is the default
want=${CONNECT_IQ_VERSION:-}
if [[ $want == latest ]]; then want=""; fi
if [[ -n ${CONNECT_IQ_SDK:-} && -n $want ]]; then
	say "note: CONNECT_IQ_SDK names the SDK to use, so CONNECT_IQ_VERSION ($want) is ignored"
	want=""
fi
if [[ -n ${CONNECT_IQ_SDK:-} ]] && ! sdk-home.sh > /dev/null; then
	die "CONNECT_IQ_SDK names $CONNECT_IQ_SDK, which is not a whole Linux SDK"
fi

assess
# fonts alone, which cannot be fetched, do not stop the tests
if [[ -n $sdk && ${#devices[@]} -eq 0 ]] && { [[ ${#fonts[@]} -eq 0 ]] || ! fonts_fetchable; }; then
	warn_fonts
	export CONNECT_IQ_SDK=$sdk
	exec tester.sh "$@"
fi

missing=()
if [[ -z $sdk ]]; then missing+=("the Linux Connect IQ SDK ${want:-(the latest)}"); fi
if [[ ${#devices[@]} -gt 0 ]]; then missing+=("the devices ${devices[*]}"); fi
if [[ ${#fonts[@]} -gt 0 ]]; then missing+=("${#fonts[@]} fonts of the devices"); fi
say "missing from $CIQ_HOME:"
for item in "${missing[@]}"; do say "  - $item"; done

if [[ ${ACCEPT_GARMIN_AGREEMENT:-} != yes ]]; then
	die "These are Garmin's files, under its Connect IQ SDK licence agreement ($AGREEMENT_URL)." \
		"To fetch them, read it and accept it by setting ACCEPT_GARMIN_AGREEMENT=yes; the devices and fonts" \
		"also need a Garmin developer login, in the Docker secrets garmin_username and garmin_password," \
		"or GARMIN_USERNAME_FILE and GARMIN_PASSWORD_FILE." \
		"Or mount, at $CIQ_HOME, an SDK Manager folder that holds them."
fi
if [[ ${#devices[@]} -gt 0 ]] && ! have_login; then
	die "The devices need a Garmin developer login: give it in the Docker secrets garmin_username and" \
		"garmin_password, or GARMIN_USERNAME_FILE and GARMIN_PASSWORD_FILE (or GARMIN_USERNAME and GARMIN_PASSWORD)." \
		"Or mount, at $CIQ_HOME, an SDK Manager folder that holds them."
fi

# from here on the run writes into the folder: one container at a time
writable "$CIQ_HOME"
exec 9> "$CIQ_HOME/.prepare.lock" || die "could not create $CIQ_HOME/.prepare.lock"
if ! flock -n 9; then
	say "another container is preparing $CIQ_HOME: waiting for it"
	flock 9
fi
# staging folders are made only under the lock: any there now is a killed run's, its token included
rm -rf "$CIQ_HOME"/.staging.*
# what another container fetched meanwhile is not fetched again
assess

if [[ -z $sdk ]]; then
	writable "$CIQ_HOME/Sdks"
	new_staging
	fetch_sdk
fi

fonts_fetched=false
if [[ ${#devices[@]} -gt 0 ]] || { [[ ${#fonts[@]} -gt 0 ]] && fonts_fetchable; }; then
	if [[ ${#devices[@]} -gt 0 ]]; then writable "$CIQ_HOME/Devices"; fi
	new_staging
	if can_write "$CIQ_HOME/Fonts"; then
		# a stale .md5, whose font is gone, would make the SDK Manager take the font as there
		for font in "${fonts[@]}"; do rm -f "$CIQ_HOME/Fonts/$font.md5"; done
	fi
	fetch_devices

	assess
	if [[ ${#devices[@]} -gt 0 ]]; then die "still missing after the download: the devices ${devices[*]}"; fi
	# the tool exits successfully when Garmin does not have a font: the fonts still missing, those
	# noted before included, are noted afresh, not asked for again until the tool runs again
	if $fonts_fetched; then
		out=$(missing_fonts all) || die "could not read the fonts of the devices in $CIQ_HOME/Devices"
		if [[ -n $out ]]; then
			printf '%s\n' "$out" > "$UNAVAILABLE_FONTS" || die "could not write $UNAVAILABLE_FONTS"
			say "warning: Garmin did not provide $(wc -l <<< "$out") fonts, noted in $UNAVAILABLE_FONTS (delete it to"
			say "  ask again): $(tr '\n' ' ' <<< "$out")"
		else
			rm -f "$UNAVAILABLE_FONTS"
		fi
		fonts=()
	fi
fi
warn_fonts

if [[ -z $sdk ]] || ! CONNECT_IQ_SDK=$sdk sdk-home.sh > /dev/null 2>&1; then die "no usable SDK after the download"; fi
cleanup
staging=""
exec 9>&-
export CONNECT_IQ_SDK=$sdk
exec tester.sh "$@"
