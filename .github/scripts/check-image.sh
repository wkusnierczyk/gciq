#!/usr/bin/env bash
# Checks a built image before it is used or published: its system starts and has what the simulator
# needs, the download tools and the tester's scripts, any user can read the licence and notices of
# connect-iq-sdk-manager, and it holds none of Garmin's files, in any layer (a file added in one
# layer and deleted in a later one is still in the published image).
# With the Dockerfile, it also checks that the build downloads none of them. The SDK, the device
# files and the fonts are fetched at run time, by the user, and never shipped in the image:
# Garmin's Connect IQ agreement does not allow redistributing them.
#
# Usage: .github/scripts/check-image.sh <image> [<Dockerfile>]
# Needs docker, tar and jq.
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 ]]; then echo "Usage: .github/scripts/check-image.sh <image> [<Dockerfile>]" >&2; exit 2; fi
image=$1
dockerfile=${2:-}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# Garmin's files, by name in a layer: the SDK's programs and compiler, its fonts (.cft anywhere,
# and .cft or .ttf in a Fonts folder: Ubuntu's own .ttf files sit under a lowercase fonts folder), a
# device's API debug file or its compiler or simulator definition, the SDK Manager's folders with
# something in them, the SDK's archive; a whiteout (.wh.) of one counts too
GARMIN='(^|/)(\.wh\.)?(monkeybrains\.jar|monkeyc|monkeydo|monkeymotion|barrelbuild)$|\.cft$|\.api\.debug\.xml$|(^|/)Fonts/[^/]+\.(cft|ttf)$|(^|/)Devices/[^/]+/(compiler|simulator)\.json$|(^|/)ConnectIQ/(Sdks|Devices|Fonts)/[^/]|(^|/)connectiq-sdk-[^/]*\.zip$'
# downloading them during the build: Garmin's SDK site, list and API, the SDK Manager's commands
DOWNLOAD='developer\.garmin\.com|api\.gcs\.garmin\.com|sdks\.json|device[[:space:]]+download|sdk[[:space:]]+(set|download)[[:space:]]'

status=0

if [[ -n $dockerfile ]]; then
	echo "==> the build downloads none of Garmin's files ($dockerfile)"
	found=0
	grep -nEi -e "$DOWNLOAD" "$dockerfile" > "$work/downloads" || found=$?
	if [[ $found -gt 1 ]]; then echo "cannot read $dockerfile" >&2; exit 2; fi
	if [[ $found -eq 0 ]]; then
		echo "the build downloads Garmin's files:" >&2
		cat "$work/downloads" >&2
		status=1
	else
		echo "no download found"
	fi
fi

echo "==> the image starts and has its tools"
if ! docker run --rm --platform linux/amd64 --entrypoint /bin/sh "$image" -c '
	set -e
	java -version
	for tool in Xvfb xvfb-run python3 jq curl tar connect-iq-sdk-manager entrypoint.sh tester.sh sdk-home.sh downloader.sh; do
		command -v "$tool" > /dev/null || { echo "missing: $tool" >&2; exit 1; }
	done
	echo "all tools found"
'; then
	echo "the image does not start, or lacks a tool" >&2
	status=1
fi

echo "==> connect-iq-sdk-manager's licence and notices are readable by any user"
if ! docker run --rm --platform linux/amd64 --network none --user 65534:65534 --entrypoint /bin/sh "$image" -c '
	set -e
	for file in LICENSE README.md THIRD-PARTY-NOTICES; do
		head -c 1 "/usr/share/doc/connect-iq-sdk-manager-cli/$file" > /dev/null || { echo "not readable: $file" >&2; exit 1; }
	done
	echo "all readable"
'; then
	echo "connect-iq-sdk-manager's licence or notices cannot be read by a user other than root" >&2
	status=1
fi

echo "==> no layer of the image holds Garmin's files"
docker save -o "$work/image.tar" "$image"
mkdir "$work/image"
tar -xf "$work/image.tar" -C "$work/image"
layers=0
while IFS= read -r layer; do
	layers=$((layers + 1))
	tar -tf "$work/image/$layer" > "$work/names" || { echo "cannot read layer $layer" >&2; exit 2; }
	found=0
	grep -E -e "$GARMIN" "$work/names" > "$work/garmin" || found=$?
	if [[ $found -gt 1 ]]; then echo "cannot search layer $layer" >&2; exit 2; fi
	if [[ $found -eq 0 ]]; then
		echo "Garmin's files in layer $layer:" >&2
		head -20 "$work/garmin" >&2
		status=1
	fi
done < <(jq -r '.[].Layers[]' "$work/image/manifest.json")
if [[ $layers -eq 0 ]]; then echo "no layers found in the saved image" >&2; exit 2; fi
if [[ $status -eq 0 ]]; then echo "none found in $layers layers"; fi
exit $status
