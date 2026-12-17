<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/wkusnierczyk/gciq/main/logo/gciq-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="https://raw.githubusercontent.com/wkusnierczyk/gciq/main/logo/gciq.svg">
    <img src="https://raw.githubusercontent.com/wkusnierczyk/gciq/main/logo/gciq-auto.svg" alt="gciq logo" width="160">
  </picture>
</p>

# gciq

[![build](https://img.shields.io/github/actions/workflow/status/wkusnierczyk/gciq/ci.yml?branch=main&label=build)](https://github.com/wkusnierczyk/gciq/actions/workflows/ci.yml)
[![release](https://img.shields.io/github/v/release/wkusnierczyk/gciq?sort=semver)](https://github.com/wkusnierczyk/gciq/releases)
[![Docker Hub](https://img.shields.io/docker/v/wkusnierczyk/gciq?sort=semver&label=docker%20hub)](https://hub.docker.com/r/wkusnierczyk/gciq)
[![pulls](https://img.shields.io/docker/pulls/wkusnierczyk/gciq)](https://hub.docker.com/r/wkusnierczyk/gciq)
[![size](https://img.shields.io/docker/image-size/wkusnierczyk/gciq?sort=semver)](https://hub.docker.com/r/wkusnierczyk/gciq)

A Docker image that builds a Garmin Connect IQ app and runs its unit tests in the Connect IQ
simulator, headless: in CI, or locally.

The image holds **none of Garmin's files**: no SDK, no device definitions, no fonts. Garmin's
[Connect IQ licence agreement](https://developer.garmin.com/downloads/connect-iq/sdks/agreement.html)
does not allow redistributing them, so each user gets them under their own acceptance of it. At
start, the image takes them from a folder you mount, or fetches what is missing into a cache, once
you accept the agreement and give your own Garmin developer login.

This is a limited courtesy share, provided as is and maintained on a best-effort basis.

## Contents

- [Quick start](#quick-start)
- [Images and tags](#images-and-tags)
- [Running it](#running-it)
- [In GitHub Actions](#in-github-actions)
- [Building it yourself](#building-it-yourself)
- [Licence](#licence)
- [Contributing](#contributing)

## Quick start

You need Docker, a Garmin developer account, and a Connect IQ app whose manifest lists the device
to test on. Read Garmin's agreement (linked above) first: the run below accepts it, with
`ACCEPT_GARMIN_AGREEMENT=yes`.

Put your Garmin login in two files, in a folder only you can read. The lines below ask for your
Garmin login (its email) and password, the password without showing what you type, so it stays
off the screen and out of your shell's history. They save both only once both are given; Ctrl-C
or Ctrl-D at either question cancels and leaves a saved login as it was. Paste them whole, in zsh,
bash or sh:

```sh
(
  set +x; umask 077
  mkdir -p ~/.garmin-login && chmod 700 ~/.garmin-login && cd ~/.garmin-login || exit 1
  tty=$(stty -g) || exit 1
  trap 'stty "$tty"; rm -f .new-username .new-password' EXIT
  trap 'echo; exit 130' INT QUIT TERM HUP; trap '' TSTP
  user= pw=
  while [ -z "$user" ]; do
    printf 'Garmin login (email): '; IFS= read -r user || { echo; exit 1; }
  done
  stty -echo || exit 1
  while [ -z "$pw" ]; do
    printf 'Garmin password: '; IFS= read -r pw || { echo; exit 1; }; echo
  done
  printf '%s' "$user" >| .new-username && printf '%s' "$pw" >| .new-password &&
    chmod 600 .new-username .new-password &&
    mv -f .new-username garmin_username && mv -f .new-password garmin_password
)
```

Then, in the app's folder, with a device your manifest lists in place of `fenix7`:

```sh
docker run --rm --init -e TINI_KILL_PROCESS_GROUP=1 --platform linux/amd64 \
  -v gciq-cache:/root/.Garmin -v "$HOME/.garmin-login:/run/secrets:ro" \
  -v "$PWD:/app" -w /app -e ACCEPT_GARMIN_AGREEMENT=yes \
  wkusnierczyk/gciq fenix7
```

The first run fetches the latest Linux SDK, the manifest's devices and their fonts into the Docker
volume `gciq-cache`; later runs reuse them and fetch nothing new. The run exits with `0` when the
tests pass (see [Exit status](#exit-status)).

## Images and tags

| Registry | Image |
|---|---|
| Docker Hub | `wkusnierczyk/gciq` |
| GitHub Container Registry | `ghcr.io/wkusnierczyk/gciq` |

Tags: `<version>` for each release (`1.2.3`), and `latest` for the highest stable release. The
version is the image's own, not an SDK version: the SDK is chosen at run time (see
`CONNECT_IQ_VERSION` below). Pin a version tag, or a digest, where reproducibility matters.

The image is built for `linux/amd64` only, as Garmin's Linux simulator is an x86-64 program. On
Apple silicon, Docker runs it under emulation (`--platform linux/amd64`), which is slow.

## Running it

Every example mounts the app's folder as the working directory (`-v "$PWD:/app" -w /app`). After
the image's name come two optional arguments:

- `device_id`: the device to build for and test on. Default `fenix7`; pass a device your manifest
  lists.
- `certificate_path`: the signing key, relative to the app's folder. Default: a throwaway key
  generated for the run.

The image compiles the app with its tests (`monkeyc`), starts the simulator on a virtual display,
runs the tests (`monkeydo -t`), prints their output, and passes when the last line starts with
`PASSED`. It writes the compiled app to `bin/` in the app's folder, as the container's `root`: on a
Linux host, `bin/` then belongs to `root` (`sudo chown -R "$USER" bin` gives it back).

Run it with `--init` and `-e TINI_KILL_PROCESS_GROUP=1`, as the examples do: once the tests run,
the tester is the container's first process, which ignores Ctrl-C and `docker stop` unless an init
passes them on, and the variable has the init pass them to the whole process group, so the
compiler, the simulator and the tests stop too, not only the script waiting on them.

### Where the Garmin files come from

The image looks in `/root/.Garmin/ConnectIQ`, the SDK Manager's folder, for a Linux SDK, the
devices listed in the app's manifest, and their fonts. When everything is there, it fetches nothing,
writes nothing into the folder and needs no network. Two ways to provide them:

**Mount a Linux SDK Manager folder** that holds them, read-only:

```sh
docker run --rm --init -e TINI_KILL_PROCESS_GROUP=1 --platform linux/amd64 \
  -v "$HOME/.Garmin/ConnectIQ:/root/.Garmin/ConnectIQ:ro" \
  -v "$PWD:/app" -w /app wkusnierczyk/gciq fenix7
```

Mounted without `:ro`, a folder that lacks something gets the missing files written into it when
fetching is allowed (below), by the container's `root`, so on a Linux host they belong to `root`. A
fetched SDK becomes the folder's current one (`current-sdk.cfg`) only when the folder has none, or
names one under `/root/.Garmin/`; a host's own choice is left alone.

**Or let it fetch them into a cache volume** (recommended), filled on the first run and reused
after. Fetching needs `ACCEPT_GARMIN_AGREEMENT=yes`, which is never the default: set it only once
you have read and accepted Garmin's agreement. The SDK comes from Garmin's public SDK list, with no
login. The devices and fonts come through
[`connect-iq-sdk-manager`](https://github.com/lindell/connect-iq-sdk-manager-cli), which needs your
Garmin developer login. Give it in files, as the Docker secrets `garmin_username` and
`garmin_password`: here, two files of those names in `~/.garmin-login`, a folder only you can read,
mounted where Docker puts its secrets:

```sh
docker run --rm --init -e TINI_KILL_PROCESS_GROUP=1 --platform linux/amd64 \
  -v gciq-cache:/root/.Garmin \
  -v "$HOME/.garmin-login:/run/secrets:ro" \
  -v "$PWD:/app" -w /app -e ACCEPT_GARMIN_AGREEMENT=yes wkusnierczyk/gciq fenix7
```

or as files anywhere in the container, named by `GARMIN_USERNAME_FILE` and `GARMIN_PASSWORD_FILE`.
In Docker Compose or a swarm service, declare them under `secrets:` with those two names. Given in
files, the login is kept out of the environment that processes inherit: the entrypoint reads it and
hands it to the tool's `login` alone. The files themselves stay mounted, though, and readable to
anything in the container that runs as `root`, the compiler, the simulator and your tests included.
Mount them only for the runs that need to fetch: once the cache holds everything, leave the login
out.

`GARMIN_USERNAME` and `GARMIN_PASSWORD` work too, with a warning, and are best avoided: values given
with `-e` stay readable in `docker inspect`, and, under `--init`, in the init's environment,
`/proc/1/environ`, which every process in the container, your tests included, can read. The
entrypoint takes them out of its own environment, but cannot take them out of those.

When something is missing and may not be fetched, the image says what is missing and what to set,
and exits with `2`. A missing agreement, a missing login for the devices, or a read-only folder
(or a read-only `Sdks`, when the SDK is missing) is refused before any download. A read-only
`Devices`, mounted on its own, is found only when the devices are due: after the SDK, if it was
missing, has been fetched into the folder.

**A macOS SDK Manager folder** cannot be mounted whole: its SDK is the macOS one, which the image
refuses. Mount its `Devices` and `Fonts` read-only, and let the Linux SDK go into a cache volume:

```sh
docker run --rm --init -e TINI_KILL_PROCESS_GROUP=1 --platform linux/amd64 \
  -v gciq-cache:/root/.Garmin \
  -v "$HOME/Library/Application Support/Garmin/ConnectIQ/Devices:/root/.Garmin/ConnectIQ/Devices:ro" \
  -v "$HOME/Library/Application Support/Garmin/ConnectIQ/Fonts:/root/.Garmin/ConnectIQ/Fonts:ro" \
  -v "$PWD:/app" -w /app -e ACCEPT_GARMIN_AGREEMENT=yes wkusnierczyk/gciq fenix7
```

### Choosing the SDK and the manifest

- `MANIFEST`: the manifest to read the devices from. Default: the one `monkey.jungle` names
  (`project.manifest`), or else `manifest.xml`. A `project.manifest` built from a variable (`$(…)`)
  is refused: name the manifest with `MANIFEST` then.
- `CONNECT_IQ_VERSION`: the SDK version to use (`9.3.1`), fetched if the folder has no SDK of that
  version. Unset or `latest`: the folder's current SDK is kept (the one `current-sdk.cfg` names, or
  else the newest whole Linux SDK in `Sdks`), whatever its version, and the latest is fetched only
  when there is none.
- `CONNECT_IQ_SDK`: the path, inside the container, of a Linux SDK of your own to use (mount it
  anywhere). `CONNECT_IQ_VERSION` is then ignored, with a note.

### Fonts

Fonts are not needed to run the tests. When only fonts are missing and cannot be fetched (no
agreement, no login, or a read-only `Fonts` folder), the image names them in a warning and runs the
tests without them; text in those fonts is not drawn.

Garmin does not serve every font a device lists. Those it does not provide are noted in
`.unavailable-fonts` in the folder, so that later runs, without network too, do not ask for them.
They are asked for again whenever the tool runs to fetch something else, and the list is rewritten
then; delete the file to ask for them on the next run that has a login.

### Good to know

- Everything is fetched into a staging folder inside the cache (`.staging.*`) and moved into place
  only once checked, so an interrupted start leaves nothing half there. The tool's login token stays
  in that staging folder, which is removed when the run ends, also on Ctrl-C or `docker stop`. A
  container killed outright leaves it until the next run that fetches, which removes it.
- Containers sharing a folder prepare it one at a time, under a lock (`.prepare.lock`), and each
  fetches only what is still missing.
- Only the devices in the manifest are fetched, so `device_id` must be one of them.

### Exit status

| Status | Meaning |
|---|---|
| `0` | The tests passed. |
| `1` | A test failed, or the app did not compile. |
| `2` | Garmin's files are missing and may not, or could not, be fetched; or the setup is refused. |
| `130`, `143` | Interrupted (Ctrl-C, `docker stop`). Files fetched so far are left whole. |

## In GitHub Actions

Store your Garmin developer login as the repository's secrets `GARMIN_USERNAME` and
`GARMIN_PASSWORD`, and cache the fetched files, keyed on the SDK version and the manifest. A run
that misses the exact key restores the closest cache of the same SDK version, fetches only what is
still missing, and saves the result under its own key once the files are complete:
when the run exits with `0` or `1`, whether or not the tests pass.

```yaml
name: Test

on:
  push:
  pull_request:

jobs:
  test:
    runs-on: ubuntu-latest
    env:
      CONNECT_IQ_VERSION: "9.3.1"   # the SDK to test with; the cache follows it
    steps:
      - uses: actions/checkout@v7

      - name: Restore Garmin's files
        id: cache
        uses: actions/cache/restore@v6
        with:
          path: ${{ runner.temp }}/garmin
          key: garmin-${{ env.CONNECT_IQ_VERSION }}-${{ hashFiles('manifest.xml') }} # your manifest
          restore-keys: garmin-${{ env.CONNECT_IQ_VERSION }}-

      - name: Build and run the tests
        id: test
        env:
          CACHE_HIT: ${{ steps.cache.outputs.cache-hit }}
          GARMIN_USERNAME: ${{ secrets.GARMIN_USERNAME }}
          GARMIN_PASSWORD: ${{ secrets.GARMIN_PASSWORD }}
        run: |
          mkdir -p "$RUNNER_TEMP/garmin"
          # the login only when something may need fetching: not on an exact cache hit
          secrets=()
          if [ "$CACHE_HIT" != true ]; then
            login="$RUNNER_TEMP/garmin-login"
            trap 'rm -rf "$login"' EXIT
            mkdir -m 700 "$login"
            printf '%s' "$GARMIN_USERNAME" > "$login/garmin_username"
            printf '%s' "$GARMIN_PASSWORD" > "$login/garmin_password"
            secrets=(-v "$login:/run/secrets:ro")
          fi
          status=0
          docker run --rm --init -e TINI_KILL_PROCESS_GROUP=1 \
            -v "$RUNNER_TEMP/garmin:/root/.Garmin" "${secrets[@]}" \
            -v "$PWD:/app" -w /app \
            -e ACCEPT_GARMIN_AGREEMENT=yes -e CONNECT_IQ_VERSION \
            wkusnierczyk/gciq:<version> fenix7 || status=$?
          echo "status=$status" >> "$GITHUB_OUTPUT"
          # 0 or 1: the files are complete, and are saved below; anything else fails here
          if [ "$status" -gt 1 ]; then exit "$status"; fi

      - name: Save Garmin's files
        if: steps.cache.outputs.cache-hit != 'true'
        uses: actions/cache/save@v6
        with:
          path: ${{ runner.temp }}/garmin
          key: ${{ steps.cache.outputs.cache-primary-key }}

      - name: Fail if the tests failed
        if: steps.test.outputs.status == '1'
        run: exit 1
```

Replace `<version>` with a release's version. The login is mounted only when the restore was not
an exact hit, as an exact hit already holds everything. It reaches the container as files only (the
step's environment is not passed to it), and the files are removed when the step ends. Setting
`ACCEPT_GARMIN_AGREEMENT=yes` in a workflow accepts Garmin's agreement on your behalf; read it
first.

Changing `CONNECT_IQ_VERSION` starts a fresh cache, which fetches everything once: no SDK of
another version is carried forward.

GitHub scopes caches by branch: a run restores caches saved on its own branch or on the default
branch (for a pull request, also its base branch), so a cache saved on the default branch serves
every branch. Workflows run for pull requests from forks get no secrets: they pass only when a
restored cache already holds the devices.

## Building it yourself

You need Docker with BuildKit (buildx; Docker Desktop and Docker Engine's `docker-buildx-plugin`
have it). The build fails on any platform but `linux/amd64`:

```sh
docker build --platform linux/amd64 -t gciq .
```

Besides Ubuntu's packages, with noble's updates, the build downloads only what builds
`connect-iq-sdk-manager`: a Go image, pinned by digest, the tool's source at its release tag,
checked against the tag's commit, and the Go modules it is built from, checked against Go's
checksum database. It builds the tool from that source with a current Go and current
`golang.org/x/net`, `golang.org/x/text` and `golang.org/x/sys`, as the release's own binary carries
vulnerabilities fixed since. It downloads nothing of Garmin's.

`test/check.sh` lints the scripts and the `Dockerfile` (`shellcheck` and `hadolint`, from pinned
images), builds the image locally as `gciq:check`, never pushing it, and checks it with no Garmin
files: no layer of the image holds any, and its build downloads none; any user can read
`connect-iq-sdk-manager`'s licence and notices; it refuses to start, without
network, when files are missing and may not be fetched; a login given in files never reaches the
tester's environment or any other process's; it runs the tests with a warning when only fonts are
missing; and a container stopped during a download leaves no token and no staging folder. It stops
at the first failure and names the step. It needs bash 4 or newer on the host: stock macOS ships
bash 3.2, so install a newer one (Homebrew's `bash`, say) and put it first on your `PATH`.

```sh
test/check.sh          # lint, build and checks
test/check.sh --lint   # lint only
```

With `GARMIN_SDK_MANAGER_DIR` naming a Linux SDK Manager folder on the host that holds a Linux SDK,
the `fenix7` device and its fonts, it also runs the smoke tests: the image, with that folder mounted
read-only and no network, on the two apps in `test/`, where `test/pass` must pass and
`test/compile-error` must fail at compilation. To get such a folder, fill a host folder through a
bind-mounted cache, running the image once on a copy of `test/pass` (its manifest lists `fenix7`),
with the login files of the [Quick start](#quick-start), from the repository's root:

```sh
mkdir -p "$HOME/gciq-cache"
app=$(mktemp -d) && cp -R test/pass/. "$app"
docker run --rm --init -e TINI_KILL_PROCESS_GROUP=1 --platform linux/amd64 \
  -v "$HOME/gciq-cache:/root/.Garmin" -v "$HOME/.garmin-login:/run/secrets:ro" \
  -v "$app:/app" -w /app -e ACCEPT_GARMIN_AGREEMENT=yes wkusnierczyk/gciq fenix7
GARMIN_SDK_MANAGER_DIR="$HOME/gciq-cache/ConnectIQ" test/check.sh
```

The folder is the cache's `ConnectIQ`, not the cache itself.

CI also scans the image for vulnerabilities with Trivy (`.github/scripts/scan-image.sh`, which needs
Docker and `jq`): it fails on a critical or high one that has a fix, and lists every finding in the
job's summary. A release is scanned the same way before it is pushed. To scan an image locally:

```sh
.github/scripts/scan-image.sh gciq:check
```

## Licence

The recipe (the `Dockerfile`, the scripts and the checks) is under the Apache License 2.0: see
[`LICENSE`](LICENSE) and [`NOTICE`](NOTICE). It is derived from
[`matco/connectiq-tester`](https://github.com/matco/connectiq-tester), by Matthieu Corageoud,
released into the public domain under the Unlicense.

The image carries [`connect-iq-sdk-manager`](https://github.com/lindell/connect-iq-sdk-manager-cli),
under the Apache License 2.0, built from its source (see
[Building it yourself](#building-it-yourself)). Its licence, its readme and the licences of the Go
modules it is built from (MIT, BSD, Apache 2.0, and MPL 2.0) are in the image under
`/usr/share/doc/connect-iq-sdk-manager-cli`; the notices are also in
[`third-party/`](third-party/).

The image is built on Ubuntu and carries Ubuntu's packages, each under its own licence, in
`/usr/share/doc/<package>/copyright`.

The Connect IQ SDK, the device definitions and the fonts are Garmin's property, under Garmin's
terms. They are not in this repository nor in the image, and the Apache licence does not cover them.

The logo, in [`logo/`](logo/), is under the Apache License 2.0 too. The text of the banner
(`logo/social-preview.svg`) is drawn as outlines of Space Grotesk, Inter and JetBrains Mono, each
under the SIL Open Font License 1.1; no font file is included.

## Contributing

Issues and pull requests are welcome on
[`wkusnierczyk/gciq`](https://github.com/wkusnierczyk/gciq). They are handled on a best-effort
basis, with no promise of a reply or a fix.
