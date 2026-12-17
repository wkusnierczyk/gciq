# The Connect IQ tester's runtime image: what the Connect IQ simulator needs to build an app and run
# its unit tests, headless, and no Garmin files. Its entrypoint (entrypoint.sh) takes the SDK, the
# devices and the fonts from ~/.Garmin/ConnectIQ, a cache volume or a mounted SDK Manager folder; when
# they are missing there, it fetches them at start, once the user accepts Garmin's agreement.
#
# Two stages: sdk-manager builds the SDK Manager command line tool, and the image is the second
# stage, which takes only the tool and its licence files from the first.

# connect-iq-sdk-manager (github.com/lindell/connect-iq-sdk-manager-cli, Apache-2.0) downloads the
# devices and fonts. It is built here from source, at its release tag (checked against the tag's
# commit), with a current Go, pinned by the digest of its multi-platform index, and with current
# golang.org/x/net, x/text and x/sys: the release's own binary, built with an older Go and older
# modules, carries vulnerabilities fixed since. The rest of its modules are the tag's own (go.sum;
# the raised ones are checked against the Go checksum database). A pure Go build (CGO_ENABLED=0),
# cross-compiled on the build platform for linux/amd64, with -trimpath, and stamped with the
# version, commit and commit date as the release's goreleaser stamps them. A change to the modules
# regenerates the notices in third-party/ with go-licenses (the commands are at the top of that
# file).
FROM --platform=$BUILDPLATFORM golang:1.27.5-trixie@sha256:0927a69e8e51ee2a7c8a9eebd81faf0dc9b363f3192a7e84f8c9b41635565f3c AS sdk-manager
SHELL ["/bin/bash", "-o", "pipefail", "-c"]
ARG SDK_MANAGER_CLI_VERSION=0.8.4
ARG SDK_MANAGER_CLI_COMMIT=ed5d91fbacc05ad561aa448640a539a73b6c6ace
WORKDIR /src
RUN git clone --quiet --depth 1 --branch "v${SDK_MANAGER_CLI_VERSION}" \
		https://github.com/lindell/connect-iq-sdk-manager-cli.git . \
	&& commit=$(git rev-parse HEAD) \
	&& if [[ $commit != "$SDK_MANAGER_CLI_COMMIT" ]]; then echo "v${SDK_MANAGER_CLI_VERSION} is $commit, not $SDK_MANAGER_CLI_COMMIT" >&2; exit 1; fi \
	&& date=$(TZ=UTC git log -1 --format=%cd --date=format-local:%Y-%m-%dT%H:%M:%SZ) \
	&& go get golang.org/x/net@v0.65.0 golang.org/x/text@v0.45.0 golang.org/x/sys@v0.51.0 \
	&& CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath \
		-ldflags "-s -w -X main.version=${SDK_MANAGER_CLI_VERSION} -X main.commit=${commit} -X main.date=${date}" \
		-o /out/connect-iq-sdk-manager .

# Ubuntu 24.04 (noble), pinned by the digest of its multi-platform index: from SDK 9.3.1 on, the
# simulator needs glibc 2.38 and webkit2gtk 4.1, which Ubuntu 22.04 (jammy) lacks.
FROM ubuntu:noble@sha256:168a88cc61bdd95c8f871e3903d4e0a525e340c2b28a70dadd6d1503ecc7c391

LABEL org.opencontainers.image.source="https://github.com/wkusnierczyk/gciq"
LABEL org.opencontainers.image.description="Connect IQ tester: builds a Connect IQ app and runs its unit tests in the simulator, headless; fetches Garmin's SDK, devices and fonts at run time and holds none of them. Derived from matco/connectiq-tester (Unlicense)"
LABEL org.opencontainers.image.licenses="Apache-2.0"

SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# the image is for linux/amd64 only: Garmin's Linux simulator and the SDK Manager command line tool
# are x86-64 programs
ARG TARGETARCH
RUN if [[ $TARGETARCH != amd64 ]]; then echo "build for linux/amd64 (--platform linux/amd64), not $TARGETARCH" >&2; exit 1; fi

# install required dependencies, after taking noble's updates (apt-get upgrade): the pinned base
# image lags them, and its packages, glibc among them, would keep vulnerabilities fixed there
# libwebkit2gtk-4.1-0, libusb-1.0-0, libsm6 and xvfb are required by the simulator
# (libwebkit2gtk-4.1-0 brings libsoup-3.0-0 and libjavascriptcoregtk-4.1-0, which the simulator also links)
# openssl is required to create a fake certificate
# curl, jq, wget and unzip download the SDK; python3 and jq read the app's monkey.jungle and
# manifest and the devices' files
# DL3008: versions are not pinned, the Ubuntu archive drops old versions and a pin would break the build
# DL3015: recommended packages are kept, the simulator has not been tested without them, and curl
# and wget need ca-certificates from them for HTTPS
# hadolint ignore=DL3008,DL3015
RUN apt-get update && apt-get -y --no-install-recommends upgrade && apt-get -y install \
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
	&& rm -rf /var/lib/apt/lists/* \
	&& mkdir -m 0755 /usr/share/doc/connect-iq-sdk-manager-cli

# connect-iq-sdk-manager, built in the sdk-manager stage above; its licence, readme and the notices
# of the Go modules it is built from go to /usr/share/doc/connect-iq-sdk-manager-cli, made above
# with mode 0755: a COPY --chmod gives the folder it creates the files' mode, 0644, which no
# other user could enter
COPY --from=sdk-manager --chmod=0755 /out/connect-iq-sdk-manager /usr/local/bin/
COPY --from=sdk-manager --chmod=0644 /src/LICENSE /src/README.md /usr/share/doc/connect-iq-sdk-manager-cli/
COPY --chmod=0644 third-party/connect-iq-sdk-manager-cli-0.8.4-notices.txt /usr/share/doc/connect-iq-sdk-manager-cli/THIRD-PARTY-NOTICES

# the tester and its tools: the SDK is found through ~/.Garmin/ConnectIQ/current-sdk.cfg, or the
# entrypoint's choice (sdk-home.sh)
COPY tester.sh entrypoint.sh sdk-home.sh downloader.sh /usr/local/bin/

ENTRYPOINT [ "/usr/local/bin/entrypoint.sh" ]
