#!/bedrock/libexec/busybox sh
# usage: tests/check.sh WORKDIR
#
# Runs distros/nixos's fetch() in an unprivileged user namespace against fake
# shared /etc files, then checks that NixOS never touches them.  Needs network,
# subuids and about 3 GB free in WORKDIR; an existing WORKDIR/root is reused.
# Stubs (things that need real root): mounting /sys and /dev (bind mounts
# instead), the CA bundle owner check, step progress, and brl's stratum lookup.
if [ "${1:-}" != --inside ]; then
	[ -n "${1:-}" ] || { echo "usage: $0 WORKDIR" >&2; exit 1; }
	mkdir -p "$1"
	exec unshare --map-root-user --map-auto --mount --pid --fork --mount-proc --propagation private \
		/bedrock/libexec/busybox sh "$0" --inside "$(realpath "$1")" "$(realpath "$(dirname "$0")/..")"
fi
work="$2"
repo="$3"

. /bedrock/share/common-code

mount() {
	case "$*" in
	"-t sysfs "*) /bedrock/libexec/busybox mount --rbind /sys "$4" ;;
	"--bind /dev/pts "*) ;;
	"--bind /dev "*) /bedrock/libexec/busybox mount --rbind /dev "$3" ;;
	*) /bedrock/libexec/busybox mount "$@" ;;
	esac
}
# brl only trusts a root-owned CA bundle; host root shows up as nobody here.
stat() { /bedrock/libexec/busybox stat "$@" | sed "s/^nobody:nobody:/root:root:/"; }
# The helpers fetch() borrows from brl-fetch itself.
eval "$(sed -n -e '/^checksum_download() {/,/^}/p' -e '/^setup_chroot() {/,/^}/p' /bedrock/libexec/brl-fetch)"
ok() { echo "ok: $*"; }
die() { echo "FAIL: $*" >&2; exit 1; }

distro=nixos distro_arch=x86_64 target_arch=x86_64
target_dir="${work}/root"
bootstrap_dir="${target_dir}/brl-bootstrap"
cache="${work}/cache"
nixos_files="${repo}/files"
nixos_host_root="${work}/host"
etc="${target_dir}/etc"
shared="fstab sudoers hosts hostname login.defs"

fakes() {
	mkdir -p "${etc}" "${nixos_host_root}/root" "${target_dir}/root" "${target_dir}/home/alice"
	hash='$6$abcdefgh$notarealhash'
	cat >"${etc}/passwd" <<EOT
root:x:0:0:root:/root:/bedrock/cross/bin/bash
messagebus:x:81:81::/:/bedrock/cross/bin/nologin
alice:x:1000:1000:Alice:/home/alice:/bedrock/cross/bin/fish
squatter:x:30001:30001::/:/bedrock/cross/bin/nologin
EOT
	printf '%s\n' root:x:0:root messagebus:x:81: wheel:x:998:alice users:x:982: alice:x:1000: squatter:x:30001: >"${etc}/group"
	printf '%s\n' "root:${hash}:19000:0:99999:7:::" 'messagebus:!*:19000::::::' "alice:${hash}:19000:0:99999:7:::" \
		'squatter:!:19000::::::' 'orphan:!:19000::::::' >"${etc}/shadow"
	echo 'UUID=1234 / ext4 rw,custom 0 1' >"${etc}/fstab"
	echo '%wheel ALL=(ALL:ALL) ALL # custom' >"${etc}/sudoers"
	echo '127.0.0.1 localhost custom' >"${etc}/hosts"
	echo fakehost >"${etc}/hostname"
	echo 'UID_MIN 1000 # custom' >"${etc}/login.defs"
	chmod 600 "${etc}/shadow"
	chmod 440 "${etc}/sudoers"
	chmod 750 "${target_dir}/root" "${target_dir}/home"
	mkdir -p "${work}/orig"
	for f in passwd group shadow ${shared}; do cp -p "${etc}/${f}" "${work}/orig/${f}"; done
}

check_shared() {
	for f in ${shared}; do
		cmp -s "${work}/orig/${f}" "${etc}/${f}" || die "$1: ${f} changed"
		[ "$(stat -c %a "${work}/orig/${f}")" = "$(stat -c %a "${etc}/${f}")" ] || die "$1: mode of ${f} changed"
	done
	for f in passwd group shadow; do
		while IFS= read -r line; do
			case "${f}:${line}" in
			group:wheel:*) echo "$(grep '^wheel:' "${etc}/group")," | grep -q "^${line}," || die "$1: wheel lost members" ;;
			*) grep -qxF -- "${line}" "${etc}/${f}" || die "$1: ${f} entry changed: ${line%%:*}" ;;
			esac
		done <"${work}/orig/${f}"
		[ -z "$(cut -d: -f1 "${etc}/${f}" | sort | uniq -d)" ] || die "$1: duplicate names in ${f}"
	done
	[ "$(stat -c %a "${etc}/shadow")" = 600 ] || die "$1: mode of shadow changed"
	[ "$(stat -c %a "${target_dir}/root") $(stat -c %a "${target_dir}/home")" = "750 750" ] || die "$1: mode of /root or /home changed"
	ok "$1: shared files untouched, accounts only added"
}

fresh=false
# (a symlink that only resolves inside the root)
if ! [ -h "${target_dir}/nix/var/nix/profiles/system" ]; then
	fresh=true
	. "${repo}/distros/nixos"
	fetch_abort() { die "$* (${target_dir} kept)"; }
	mkdir -p "${bootstrap_dir}" "${cache}"
	fakes
	target_release="$(default_release)"
	[ -n "${target_release}" ] || die "no release found"
	target_mirror="$(list_mirrors)"
	echo "release: ${target_release}"
	step_init 8
	fetch
	rm -rf "${bootstrap_dir}"
	echo "stratum size after fetch: $(du -sxm "${target_dir}" | cut -f1) MB"
	check_shared fetch
else
	setup_chroot "${target_dir}"
fi
trap - EXIT

in_root() {
	chroot "${target_dir}" /nix/var/nix/profiles/system/sw/bin/env -i HOME=/root USER=root \
		PATH=/usr/local/bin:/usr/bin:/bin "$@"
}
profile=/nix/var/nix/profiles/system

# Exactly what `brl` does to a stratum, run from outside it.
stratum_root() { echo "${target_dir}"; }
brl_links() {
	out="$(enforce_symlinks nixos 2>&1)" || die "enforce_symlinks failed: ${out}"
	[ -z "${out}" ] || die "enforce_symlinks complained: ${out}"
	ok "brl's symlinks are in place: $1"
}
brl_links "first pass"

in_root "${profile}/activate" >"${work}/activate.log" 2>&1 || { cat "${work}/activate.log"; die "activate"; }
check_shared "first activation"
sum1="$(cd "${etc}" && sha256sum passwd group shadow)"
in_root "${profile}/activate" >"${work}/activate2.log" 2>&1 || { cat "${work}/activate2.log"; die "activate (2nd)"; }
check_shared "second activation"
[ "$(cd "${etc}" && sha256sum passwd group shadow)" = "${sum1}" ] || die "activation is not idempotent"
brl_links "after activation"
grep -q '^nixbld1:' "${etc}/passwd" || die "no build users"
grep '^nixbld1:' "${etc}/passwd" | grep -qv ':30001:' || die "nixbld1 reused a taken uid"
[ -f "${etc}/profile" ] && ! [ -h "${etc}/profile" ] || die "/etc/profile is not a real file"
grep -qx /bedrock/cross/bin/fish "${etc}/shells" || die "cross shells missing from /etc/shells"
ok "build users added, /etc/profile is a real file"
in_root "${profile}/sw/bin/test" -d /lib/firmware || die "/lib/firmware does not resolve"
ok "/lib/firmware resolves to NixOS's firmware"

# Rebuild: add a package and a user, switch, then roll back.  PID 1 is this
# script, so it is foreign to the stratum and the safe path must be taken.
conf="${etc}/nixos/configuration.nix"
[ -e "${work}/configuration.nix" ] || cp "${conf}" "${work}/configuration.nix"
sed -e '$d' -e 's/^    git$/    git hello/' "${work}/configuration.nix" >"${conf}"
cat >>"${conf}" <<'EOT'
  programs.zsh.enable = true;
  users.users.bob = { isNormalUser = true; extraGroups = [ "wheel" ]; initialPassword = "test"; };
  users.users.alice = { isNormalUser = true; uid = 4242; shell = pkgs.zsh; };
}
EOT
mkdir -p "${target_dir}/run/fake" "${target_dir}/run/systemd/system"
for c in systemctl systemd-run; do
	printf '#!/bin/sh\necho "%s $*" >>/tmp/forbidden\n' "${c}" >"${target_dir}/run/fake/${c}"
	chmod +x "${target_dir}/run/fake/${c}"
done
rm -f "${target_dir}/tmp/forbidden"
rebuild() {
	chroot "${target_dir}" "${profile}/sw/bin/env" -i HOME=/root USER=root \
		PATH=/run/fake:/usr/local/bin:/usr/bin:/bin nixos-rebuild "$@"
}
rebuild switch >"${work}/switch.log" 2>&1 || { tail -n 40 "${work}/switch.log"; die "nixos-rebuild switch"; }
grep -q 'not the running init' "${work}/switch.log" || die "safe path was not taken"
[ "$(in_root /usr/local/bin/hello)" = "Hello, world!" ] || die "hello via /usr/local/bin"
ok "nixos-rebuild switch; hello runs from /usr/local/bin"
check_shared "switch"
grep -q '^bob:x:[0-9]*:982::/home/bob:/bedrock/cross/bin/bash$' "${etc}/passwd" || die "bob: $(grep ^bob "${etc}/passwd")"
grep -q '^wheel:x:998:alice,bob$' "${etc}/group" || die "bob not added to wheel"
grep -q '^bob:\$6\$' "${etc}/shadow" || die "bob has no password"
[ -f "${etc}/zshenv" ] && ! [ -h "${etc}/zshenv" ] || die "zshenv is not a real file"
brl_links "after switch"

rebuild switch --rollback >"${work}/rollback.log" 2>&1 || { tail -n 40 "${work}/rollback.log"; die "rollback"; }
! [ -e "${target_dir}/usr/local/bin/hello" ] && ! in_root /bin/sh -c 'command -v hello' || die "hello survived rollback"
ok "rollback"
rebuild dry-activate >"${work}/dry.log" 2>&1 || { tail -n 40 "${work}/dry.log"; die "dry-activate"; }
rebuild boot >"${work}/boot.log" 2>&1 || { tail -n 40 "${work}/boot.log"; die "boot"; }
ok "dry-activate and boot"

# The wrapper must pick the real program only when PID 1 is inside the stratum.
system="$(chroot "${target_dir}" "${profile}/sw/bin/readlink" -f "${profile}")"
real="${target_dir}${system}/bin/.switch-to-configuration-real"
mv "${real}" "${real}.saved"
printf '#!/bin/sh\necho REAL >>/tmp/real-called\n' >"${real}"
chmod +x "${real}"
rm -f "${target_dir}/tmp/real-called"
for action in switch test boot dry-activate; do
	in_root "${profile}/bin/switch-to-configuration" "${action}" >"${work}/foreign.log" 2>&1 || { cat "${work}/foreign.log"; die "${action}"; }
done
! [ -e "${target_dir}/tmp/real-called" ] || die "real switch program ran under a foreign PID 1"
! [ -e "${target_dir}/tmp/forbidden" ] || die "called: $(cat "${target_dir}/tmp/forbidden")"
ok "foreign PID 1: no systemctl, no systemd-run, real switch program never ran"
unshare --pid --fork chroot "${target_dir}" "${profile}/sw/bin/bash" -c \
	"${profile}/sw/bin/mount -t proc proc /proc && ${profile}/bin/switch-to-configuration test; exit \$?"
[ -e "${target_dir}/tmp/real-called" ] || die "real switch program not used when the stratum is init"
ok "stratum PID 1: real switch program used"
mv "${real}.saved" "${real}"
check_shared "end"
cp "${work}/configuration.nix" "${conf}"
echo "ALL CHECKS PASSED (fresh fetch: ${fresh})"
