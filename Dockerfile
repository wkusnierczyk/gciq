# The Connect IQ tester's runtime image: what the Connect IQ simulator needs to build an app and run
# its unit tests, headless, and no Garmin files. Its entrypoint (entrypoint.sh) takes the SDK, the
# devices and the fonts from ~/.Garmin/ConnectIQ, a cache volume or a mounted SDK Manager folder; when
# they are missing there, it fetches them at start, once the user accepts Garmin's agreement.
#
# Ubuntu 24.04 (noble), pinned by the digest of its multi-platform index: from SDK 9.3.1 on, the
# simulator needs glibc 2.38 and webkit2gtk 4.1, which Ubuntu 22.04 (jammy) lacks.
FROM ubuntu:noble@sha256:168a88cc61bdd95c8f871e3903d4e0a525e340c2b28a70dadd6d1503ecc7c391

LABEL org.opencontainers.image.source="https://github.com/wkusnierczyk/gciq"
LABEL org.opencontainers.image.description="Connect IQ tester: builds a Connect IQ app and runs its unit tests in the simulator, headless; fetches Garmin's SDK, devices and fonts at run time and holds none of them. Derived from matco/connectiq-tester (Unlicense)"
LABEL org.opencontainers.image.licenses="Apache-2.0"

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# the image is for linux/amd64 only: Garmin's Linux simulator and the SDK Manager command line tool
# below are x86-64 programs
ARG TARGETARCH
RUN if [[ $TARGETARCH != amd64 ]]; then echo "build for linux/amd64 (--platform linux/amd64), not $TARGETARCH" >&2; exit 1; fi

# install required dependencies
# libwebkit2gtk-4.1-0, libusb-1.0-0, libsm6 and xvfb are required by the simulator
# (libwebkit2gtk-4.1-0 brings libsoup-3.0-0 and libjavascriptcoregtk-4.1-0, which the simulator also links)
# openssl is required to create a fake certificate
# curl, jq, wget and unzip download the SDK and the SDK Manager command line tool; python3 and jq
# read the app's monkey.jungle and manifest and the devices' files
# DL3008: versions are not pinned, the Ubuntu archive drops old versions and a pin would break the build
# DL3015: recommended packages are kept, the simulator has not been tested without them, and curl
# and wget need ca-certificates from them for HTTPS
# hadolint ignore=DL3008,DL3015
RUN apt-get update && apt-get -y install \
	openjdk-17-jre-headless \
	libwebkit2gtk-4.1-0 \
	libusb-1.0-0 \
	libsm6 \
	xvfb \
	curl \
	jq \
	wget \
	unzip \
	python3 \
	&& apt-get clean \
	&& rm -rf /var/lib/apt/lists/*

# connect-iq-sdk-manager (github.com/lindell/connect-iq-sdk-manager-cli, Apache-2.0) downloads the
# devices and fonts: a pinned release, checked against its SHA-256 (the release's checksums.txt). Its
# licence, readme and the notices of the Go modules it is built from go to
# /usr/share/doc/connect-iq-sdk-manager-cli
ARG SDK_MANAGER_CLI_VERSION=0.8.4
ARG SDK_MANAGER_CLI_SHA256=5d57b8f9cfcd02d3b3f48e19d6daca0480e4c6f627926f15d8617ef8a6f57e0b
RUN curl -fsSL -o /tmp/sdk-manager-cli.tar.gz \
		"https://github.com/lindell/connect-iq-sdk-manager-cli/releases/download/v${SDK_MANAGER_CLI_VERSION}/connect-iq-sdk-manager-cli_${SDK_MANAGER_CLI_VERSION}_Linux_x86_64.tar.gz" \
	&& echo "${SDK_MANAGER_CLI_SHA256}  /tmp/sdk-manager-cli.tar.gz" | sha256sum -c - \
	&& mkdir -p /usr/share/doc/connect-iq-sdk-manager-cli \
	&& tar -xzf /tmp/sdk-manager-cli.tar.gz --no-same-owner --no-same-permissions -C /usr/local/bin connect-iq-sdk-manager \
	&& tar -xzf /tmp/sdk-manager-cli.tar.gz --no-same-owner --no-same-permissions -C /usr/share/doc/connect-iq-sdk-manager-cli LICENSE README.md \
	&& chmod 0755 /usr/local/bin/connect-iq-sdk-manager \
	&& chmod 0644 /usr/share/doc/connect-iq-sdk-manager-cli/LICENSE /usr/share/doc/connect-iq-sdk-manager-cli/README.md \
	&& rm /tmp/sdk-manager-cli.tar.gz
COPY --chmod=0644 third-party/connect-iq-sdk-manager-cli-0.8.4-notices.txt /usr/share/doc/connect-iq-sdk-manager-cli/THIRD-PARTY-NOTICES

# the tester and its tools: the SDK is found through ~/.Garmin/ConnectIQ/current-sdk.cfg, or the
# entrypoint's choice (sdk-home.sh)
COPY tester.sh entrypoint.sh sdk-home.sh downloader.sh /usr/local/bin/

ENTRYPOINT [ "/usr/local/bin/entrypoint.sh" ]
