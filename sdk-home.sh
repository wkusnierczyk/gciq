#!/bin/bash
# Prints the folder of the current Connect IQ SDK: the one CONNECT_IQ_SDK names, when it is set (the
# entrypoint sets it to the SDK it chose), or else the one named by current-sdk.cfg in the SDK
# Manager folder, ~/.Garmin/ConnectIQ, where the compiler and the simulator look for the devices and
# fonts too.
# Exit status: 0 with the folder on stdout; 1 when there is no SDK; 2 when the SDK is there but is
# not a Linux one (the SDK of a macOS SDK Manager folder, say), which cannot run here.
set -euo pipefail

ciq="$HOME/.Garmin/ConnectIQ"
cfg="$ciq/current-sdk.cfg"

# the Linux SDK's simulator is a Linux (ELF) program; the macOS SDK has ConnectIQ.app instead
linux_sdk() {
	[[ $(head -c4 "$1/bin/simulator" 2>/dev/null) == $'\x7fELF' ]]
}

if [[ -n ${CONNECT_IQ_SDK:-} ]]; then
	sdk=${CONNECT_IQ_SDK%/}
	if [[ ! -f $sdk/bin/monkeyc ]]; then
		echo "sdk-home.sh: CONNECT_IQ_SDK names $sdk, which holds no SDK" >&2
		exit 1
	fi
	if ! linux_sdk "$sdk"; then
		echo "sdk-home.sh: CONNECT_IQ_SDK names $sdk, which is not a Linux SDK" >&2
		exit 2
	fi
	echo "$sdk"
	exit 0
fi

if [[ ! -f $cfg ]]; then
	echo "sdk-home.sh: no $cfg" >&2
	exit 1
fi
# the SDK Manager writes the folder with a trailing slash and no newline
path=$(tr -d '\r\n' < "$cfg")
path=${path%/}
if [[ -z $path ]]; then
	echo "sdk-home.sh: $cfg is empty" >&2
	exit 1
fi

# a folder mounted from another machine names the SDK by its path there: then the SDK of that name
# in the folder's Sdks is the one
for sdk in "$path" "$ciq/Sdks/${path##*/}"; do
	if [[ -f $sdk/bin/monkeyc ]]; then
		if linux_sdk "$sdk"; then
			echo "$sdk"
			exit 0
		fi
		echo "sdk-home.sh: $sdk, named by $cfg, is not a Linux SDK" >&2
		exit 2
	fi
done

echo "sdk-home.sh: the SDK named by $cfg, $path, is not there" >&2
exit 1
