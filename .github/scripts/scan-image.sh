#!/usr/bin/env bash
# Scans a built image for known vulnerabilities with Trivy, run from its image pinned by digest: the
# image's Ubuntu packages, and the Go modules and standard library of connect-iq-sdk-manager. Every
# finding is reported, by severity and package, in the job's summary (GITHUB_STEP_SUMMARY; on stdout
# outside GitHub Actions). It fails on a critical or high one that has a fix: Ubuntu's fix lands on a
# rebuild (the Dockerfile takes noble's updates), a Go one by raising the Go image or the module in
# the Dockerfile. One without a fix is reported, not failed on: no change to the recipe can take it.
#
# Usage: .github/scripts/scan-image.sh <image>
# Needs docker and jq. TRIVY may name another Trivy image. Exits 0 when no critical or high finding
# has a fix, 1 when one has, and 2 when the scan itself failed or found no system packages.
set -euo pipefail

if [[ $# -ne 1 ]]; then echo "Usage: .github/scripts/scan-image.sh <image>" >&2; exit 2; fi
image=$1
trivy_image=${TRIVY:-aquasec/trivy:0.77.0@sha256:6c905f47039ccead7e05e9c452b9a880e02d5a410d7eb6b70fa71fd9f7f54a36}
work=$(mktemp -d)
# Trivy's databases, in a volume of their own (Trivy runs as root: files it leaves in $work, a cache
# among them, could not all be removed here)
cache=trivy-cache-$$
cleanup() {
	docker volume rm -f "$cache" > /dev/null 2>&1 || true
	rm -rf "$work"
}
trap cleanup EXIT

# the image as a tar: Trivy reads it without the Docker socket
echo "==> saving $image"
# scan_failed <what>: the scan could not be made, which is no verdict on the image
scan_failed() {
	echo "the scan failed: $1" >&2
	exit 2
}
docker save -o "$work/image.tar" "$image" || scan_failed "cannot save $image"
docker volume create "$cache" > /dev/null || scan_failed "cannot create a volume for Trivy's databases"
trivy() {
	docker run --rm -v "$work:/scan" -v "$cache:/root/.cache" "$trivy_image" "$@"
}

# One scan, every finding. The two jars of Ubuntu's packages (OpenJDK's jrt-fs.jar, in any JDK, and
# the Java CA certificates' tool) are skipped: their packages are scanned as Ubuntu's, and either jar
# alone would make Trivy fetch its Java database, a download of about 1 GB, for no finding
echo "==> every finding"
trivy image --quiet --scanners vuln --format json --output /scan/report.json \
	--skip-files '/usr/lib/jvm/*/lib/jrt-fs.jar' \
	--skip-files /usr/share/ca-certificates-java/ca-certificates-java.jar \
	--input /scan/image.tar || scan_failed "Trivy exited with $?"
# a scan that found no system packages (Trivy did not detect the OS) has looked at almost nothing
jq -e 'any(.Results[]?; .Class == "os-pkgs")' "$work/report.json" > /dev/null \
	|| scan_failed "the scan found no OS packages (or its report cannot be read)"

# the findings, each with where it is: the file for a library (a jar, the Go binary), else the
# system's packages ("Ubuntu packages"); and the test for a finding that fails the scan. A jq
# program, in single quotes on purpose
# shellcheck disable=SC2016
findings='
	def where: if .Class == "os-pkgs" then "\((.Type // "system")[:1] | ascii_upcase)\((.Type // "system")[1:]) packages" else null end;
	def failing: (.Severity == "CRITICAL" or .Severity == "HIGH") and (.FixedVersion // "") != "";
	[.Results[]? | (where // .Target) as $where | .Vulnerabilities[]? | . + {Where: (.PkgPath // $where)}]'

# by severity, those with a fix and those without; then every finding, by severity and package
summary=$(jq -r "$findings"' as $all
	| def rank: {CRITICAL: 0, HIGH: 1, MEDIUM: 2, LOW: 3, UNKNOWN: 4}[.] // 5;
	"## Vulnerabilities in the image",
	"",
	"Trivy on `\($image)`, every finding; the scan fails on a critical or high one that has a fix.",
	"",
	"| Severity | With a fix | Without | All |",
	"|:-|-:|-:|-:|",
	(["CRITICAL", "HIGH", "MEDIUM", "LOW", "UNKNOWN"][] as $severity
		| [$all[] | select(.Severity == $severity)] as $found
		| "| \($severity) | \([$found[] | select((.FixedVersion // "") != "")] | length) | \([$found[] | select((.FixedVersion // "") == "")] | length) | \($found | length) |"),
	"",
	if ($all | length) == 0 then "No vulnerabilities found." else
		"<details><summary>Every finding (\($all | length))</summary>",
		"",
		"| Severity | Package | Installed | Fixed in | Vulnerability | In |",
		"|:-|:-|:-|:-|:-|:-|",
		($all | sort_by((.Severity | rank), .PkgName, .VulnerabilityID)[]
			| "| \(.Severity) | `\(.PkgName)` | `\(.InstalledVersion)` | \(if (.FixedVersion // "") == "" then "–" else "`\(.FixedVersion)`" end) | \(.VulnerabilityID) | `\(.Where)` |"),
		"",
		"</details>"
	end
' --arg image "$image" "$work/report.json") || scan_failed "cannot read Trivy's report"
if [[ -n ${GITHUB_STEP_SUMMARY:-} ]]; then
	printf '%s\n' "$summary" >> "$GITHUB_STEP_SUMMARY"
	echo "every finding is in the job's summary"
else
	printf '%s\n' "$summary"
fi

# the critical and high findings that have a fix, from the same report, by the summary's test
echo "==> critical and high findings with a fix"
failing=$(jq -r "$findings"' | map(select(failing))[]
	| "\(.Severity) \(.PkgName) \(.InstalledVersion), fixed in \(.FixedVersion): \(.VulnerabilityID) (\(.Where))"' "$work/report.json") \
	|| scan_failed "cannot read Trivy's report"
if [[ -n $failing ]]; then
	printf '%s\n' "$failing" >&2
	echo "the image has $(wc -l <<< "$failing" | tr -d ' ') critical or high vulnerabilities that have a fix" >&2
	exit 1
fi
echo "none"
