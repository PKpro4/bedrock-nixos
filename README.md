# bedrock-nixos

NixOS as a Bedrock Linux stratum, fetched with `brl fetch`.

## Requirements

- Bedrock Linux 0.7.31, x86_64 (aarch64 is listed but untested)
- About 3000 MB free on the Bedrock root (the fresh stratum is about 1.8 GB and
  the install peaks near 2.4 GB). Each upgrade keeps the old system until you run
  `nix-collect-garbage -d`, so leave more room than that
- Network access

## Install

1. `git clone https://github.com/PKpro4/bedrock-nixos && cd bedrock-nixos`
2. `sudo ./install.sh --nix-daemon`
   - `--nix-daemon` adds a systemd unit to your init stratum, so ordinary users
     can run `nix` while NixOS is not the running init. Leave it out if you only
     use `nix` as root.
   - Extra `brl fetch` flags go after it, e.g. `-r unstable`. The default is the
     current stable release.

## Configure and rebuild

Edit `/etc/nixos/configuration.nix` inside the stratum. From another stratum
that is `/bedrock/strata/nixos/etc/nixos/configuration.nix`. Then:

    sudo nixos-rebuild switch      # build and apply
    sudo nixos-rebuild boot        # apply at next boot
    sudo nixos-rebuild test        # apply without adding a boot default
    sudo nixos-rebuild dry-activate
    sudo nixos-rebuild switch --rollback
    sudo nixos-rebuild switch --upgrade

`environment.systemPackages`, `programs.*` and `services.*` work as usual.
Keep the `./bedrock.nix` import. With flakes, add `bedrock.nix` and `users.pl`
to your flake and import `bedrock.nix` as a module.

When NixOS is not the running init, `switch` and `test` only run activation:
packages, `/etc` and users are updated, but no service is started or stopped.
Services start the next time you boot NixOS.

## Boot with NixOS as init

Reboot and pick `nixos` in Bedrock's init menu. To make it the default, set
`default = nixos:/sbin/init` under `[init]` in `/bedrock/etc/bedrock.conf`.

**This has not been tested.** Keep your current default until one boot has
worked, so you can pick your old init again.

## Uninstall

Boot another init first. Then:

    sudo systemctl disable --now nixos-nix-daemon && sudo rm /etc/systemd/system/nixos-nix-daemon.service
    sudo brl remove -d nixos
    sudo rm -r /bedrock/share/brl-nixos /bedrock/share/brl-fetch/distros/nixos

Also delete the `nixos` line in `/root/.nix-channels`. The `nixbld` users and
group stay in `/etc/passwd`, `/etc/group` and `/etc/shadow`.

## Differences from real NixOS

- **Kernel, initrd and boot loader are Bedrock's.** `boot.kernel*`,
  `boot.initrd.*`, `boot.loader.*` and `boot.extraModulePackages` do nothing.
  There are no NixOS entries in your boot menu; roll back with `nixos-rebuild`.
- `hardware.firmware` and `hardware.enableRedistributableFirmware` add to the
  firmware Bedrock merges from all strata, instead of replacing it. Reboot after
  changing them.
- **Shared files are never written.** Options that would change them are
  silently ignored: `fileSystems`, `swapDevices` (fstab), `networking.hosts`,
  `networking.hostName` (`/etc/hostname`), `time.timeZone`, `environment.etc`
  entries for `localtime`, `environment`, `resolv.conf`, `login.defs`,
  `sudoers`, `crypttab`, `machine-id`, `passwd`, `group`, `shadow`. Change those
  from any stratum as you normally would.
- **No NixOS sudo.** `security.sudo` and `security.sudo-rs` are forced off; use
  the sudo from another stratum.
- **Users and groups are only added.** An account that already exists is never
  changed, including one NixOS created earlier: later changes to its
  `extraGroups`, shell or password are ignored (use `usermod` or `passwd`).
  Removing a user from the configuration does not delete it. New users can be
  added to existing groups. A fixed uid or gid that is taken gets another one,
  which can confuse a module that assumes the number.
- **New users get `/bedrock/cross/bin/<shell>` as their shell**, so it works
  from every stratum. That may be another stratum's build of the shell.
- `users.mutableUsers` is forced on. `services.userborn`, `systemd.sysusers` and
  `system.etc.overlay` are refused.
- A few `/etc` directories (`systemd/system`, `fonts`, ...) are relative links,
  and contain Bedrock's own links.
- `/usr/local/bin`, `/usr/share/fonts` and a few `/usr/local/share` folders point
  into the system profile so other strata can use NixOS's programs. They follow
  the profile, so `nixos-rebuild test` does not change them.
- Setuid programs (`/run/wrappers`) exist only while NixOS is init. NixOS's `su`,
  `mount` and the like do not work from another init; use another stratum's.
- **Builds are not sandboxed.** Nix's sandbox fails inside a stratum that is not
  init (`cannot pivot old root directory`). If you always boot NixOS as init, you
  can try `nix.settings.sandbox = true;`.
- Under another init, `/run/current-system` appears only after the next rebuild
  or when the nix-daemon unit starts, and `/run/opengl-driver` never does, so
  NixOS graphical programs have no GPU drivers there.
- `brl update nixos` does nothing. Use `nixos-rebuild switch --upgrade`.
- Booting NixOS remounts `/` read-write and `/nix/store` read-only, as real NixOS
  does.
- A Bedrock update might remove the two files `install.sh` adds under
  `/bedrock/share`. The installed stratum does not need them.

## Test

    tests/check.sh /some/empty/dir

Runs the real fetch in an unprivileged sandbox with fake shared files and checks
the safety rules. It needs user namespaces, subuids, network and a few GB.
