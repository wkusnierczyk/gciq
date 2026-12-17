# Releasing

A release is a version tag, `v<major>.<minor>.<patch>` (`v1.2.3`, or `v1.2.3-rc.1` for a
pre-release). Pushing it runs `.github/workflows/release.yml`. Its first job, one run per tag,
builds the image once, checks it (`.github/scripts/check-image.sh`: it starts, any user can
read `connect-iq-sdk-manager`'s licence and notices, and none of its layers holds Garmin's files),
scans it (`.github/scripts/scan-image.sh`: a critical or high
vulnerability that has a fix stops the release), pushes that same image to Docker Hub and GHCR
as `<version>`, and then creates the GitHub Release for the tag, marked as a pre-release for a
pre-release tag, with notes generated from the changes since the previous release (the README's
release badge reads it). Its second job, one run at a time, finds the highest stable version
among the tags and, once that version's image is in both registries, points `latest` at it and
syncs the Docker Hub description from that version's `README.md`. A pre-release, or a fix to an
older line, never takes `latest`.

## Set up once, before the first release

- **The `release` environment** (Settings, Environments): the owner as required reviewer, so
  every release waits for an approval; deployment branches and tags limited to the tag pattern
  `v*`. Both jobs run in it, so each asks for the approval.
- **In that environment**, the secret `DOCKERHUB_TOKEN`, a Docker Hub access token with read,
  write and delete scope (the description sync needs the delete scope), and the variable
  `DOCKERHUB_USERNAME`, the Docker Hub account the image is pushed under. The username is a
  variable, not a secret, so the logs show the image's name.
- **The Docker Hub repository** `<DOCKERHUB_USERNAME>/gciq`, public.
- **After the first push to GHCR**, set the package `ghcr.io/wkusnierczyk/gciq` to public
  (the package's settings, *Change visibility*): GHCR makes a new package visible to its owner
  only. The image's `org.opencontainers.image.source` label links the package to this repository.

GHCR and the GitHub Release need nothing else: the workflow pushes and creates the release with
its own `GITHUB_TOKEN` (`packages: write`, and `contents: write` on the release job only).

## Limits

Docker Hub keeps 100 bytes of the short description (the repository's description here) and
25000 bytes of the README; the workflow warns when either is longer.
