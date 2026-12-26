#!/bin/sh
# usage: sudo ./install.sh [--nix-daemon] [brl fetch flags, e.g. -r unstable]
set -eu
need_mb=3000

die() { echo "install.sh: $*" >&2; exit 1; }
repo="$(cd "$(dirname "$0")" && pwd)"
daemon=false
if [ "${1:-}" = "--nix-daemon" ]; then
	daemon=true
	shift
fi

[ "$(id -u)" = 0 ] || die "run as root"
[ -x /bedrock/bin/brl ] || die "this is not Bedrock Linux"
if [ -e /bedrock/strata/nixos ] || [ -h /bedrock/strata/nixos ]; then
	die "a stratum called nixos already exists"
fi
free_mb="$(df -Pk /bedrock/strata | awk 'NR==2 {print int($4 / 1024)}')"
[ "${free_mb}" -ge "${need_mb}" ] || die "needs ${need_mb} MB free, only ${free_mb} MB available"

mkdir -p /bedrock/share/brl-nixos
cp "${repo}/files/bedrock.nix" "${repo}/files/users.pl" "${repo}/files/configuration.nix" /bedrock/share/brl-nixos/
cp "${repo}/distros/nixos" /bedrock/share/brl-fetch/distros/nixos
chmod 755 /bedrock/share/brl-fetch/distros/nixos
/bedrock/bin/brl fetch "$@" nixos

if "${daemon}"; then
	if /bedrock/bin/strat -r init test -d /run/systemd/system; then
		/bedrock/bin/strat -r init sh -c 'cat >/etc/systemd/system/nixos-nix-daemon.service &&
			systemctl daemon-reload && systemctl enable --now nixos-nix-daemon.service' \
			<"${repo}/files/nixos-nix-daemon.service"
	else
		echo "install.sh: the init stratum does not run systemd; nix-daemon unit not installed" >&2
	fi
fi
