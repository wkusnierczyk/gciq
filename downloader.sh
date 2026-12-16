#!/bin/bash
# Downloads Garmin's Linux Connect IQ SDK of a version (or the latest one) from Garmin's public list
# of SDKs, with no login, and unzips it into a folder. Prints the SDK's name (its zip's, without
# .zip, as the SDK Manager names its folder) on stdout, and its progress on stderr.

set -eo pipefail

#retrieve parameters
DESTINATION=${1:-}
VERSION=${2:-}

#check parameters
if [[ -z $DESTINATION || -z $VERSION ]]
then
	echo "Usage: downloader.sh <destination> <version|latest>" >&2
	exit 1
fi

CONNECTIQ_SDK_URL="https://developer.garmin.com/downloads/connect-iq/sdks"
CONNECTIQ_SDK_INFO_URL="${CONNECTIQ_SDK_URL}/sdks.json"

#retrieve SDK file name from the version; the list is in release order, so the latest is the last
if ! filename=$(curl -fsS "${CONNECTIQ_SDK_INFO_URL}" | jq -er --arg version "$VERSION" '[.[] | select((.linux | type) == "string" and (.linux | length) > 0)] | if $version == "latest" then last else map(select(.version == $version)) | first end | .linux'); then
	echo "Unable to find Linux SDK for version $VERSION" >&2
	exit 1
fi
url="${CONNECTIQ_SDK_URL}/${filename}"
echo "Downloading from $url" >&2

zip=$(mktemp)
trap 'rm -f "$zip"' EXIT
wget -nv "${url}" -O "$zip"
unzip -q "$zip" -d "${DESTINATION}"

echo "${filename%.zip}"
