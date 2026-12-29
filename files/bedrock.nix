# NixOS as a Bedrock Linux stratum.  Bedrock owns the kernel, the boot process
# and a set of /etc files shared by all strata; NixOS must keep its hands off.
{ config, lib, pkgs, ... }:
let
  # bedrock.conf [global] etc and [etc-symlinks]
  shared = [
    "adjtime" "crypttab" "default/grub" "environment" "fstab" "hostname" "hosts"
    "localtime" "login.defs" "machine-id" "modprobe.d/blacklist.conf" "rc.local"
    "resolv.conf" "resolvconf/run" "sudoers"
  ] ++ lib.concatMap (f: map (s: f + s) [ "" "+" "-" ".OLD" ".org" ]) [ "group" "gshadow" "passwd" "shadow" ];

  # Symlinks `brl` places below /etc (bedrock.conf [symlinks]).
  links =
    let
      sd = n: "/bedrock/share/systemd/${n}.service";
    in
    {
      "systemd/system/bedrock-fix-mounts.service" = sd "bedrock-fix-mounts";
      "systemd/system/bedrock-fix-resolv.service" = sd "bedrock-fix-resolv";
      "systemd/system/bedrock-stop-fuse-filesystems.service" = sd "bedrock-stop-fuse-filesystems";
      "systemd/system/multi-user.target.wants/bedrock-fix-mounts.service" = sd "bedrock-fix-mounts";
      "systemd/system/multi-user.target.wants/bedrock-stop-fuse-filesystems.service" = sd "bedrock-stop-fuse-filesystems";
      "systemd/system/network-online.target.wants/bedrock-fix-resolv.service" = sd "bedrock-fix-resolv";
      "X11/xorg.conf.d/99-bedrock-fonts.conf" = "/bedrock/run/xorg-fonts";
      "fonts/conf.d/99-bedrock-fonts.conf" = "/bedrock/share/fonts/fontconf.conf";
      "X11/Xsession.d/99bedrock_env" = "/bedrock/run/profile";
      "X11/xinit/xinitrc.d/99bedrock_env" = "/bedrock/run/profile";
      "bash_completion.d/brl" = "/bedrock/share/bash/completion/brl";
      "bash_completion.d/strat" = "/bedrock/share/bash/completion/strat";
      "fish/conf.d/99bedrock.fish" = "/bedrock/run/fprofile";
      "fish/completions/brl.fish" = "/bedrock/share/fish/completion/brl.fish";
      "fish/completions/strat.fish" = "/bedrock/share/fish/completion/strat.fish";
      "resolvconf/update.d/00bedrock" = "/bedrock/share/resolvconf/00bedrock";
    };

  # `brl` follows these paths from outside this stratum, where absolute links
  # into /etc/static break.  Every directory NixOS links as a whole gets the
  # Bedrock links added to a copy, and is later linked relatively.
  etc = pkgs.runCommandLocal "bedrock-etc" { } ''
    mkdir -p $out/etc $out/dirs
    cp -a ${config.system.build.etc}/etc/. $out/etc/
    chmod -R u+w $out/etc  # build users cannot write the copied 0555 directories
    : > $out/dirs.list
    materialize() {
      local real
      real=$(readlink -f "$1")
      rm "$1"
      cp -a "$real" "$1"
      chmod -R u+w "$1"
    }
    add() {
      local parts p=$out/etc rel="" top="" i
      IFS=/ read -ra parts <<< "$1"
      for ((i = 0; i < ''${#parts[@]} - 1; i++)); do
        p=$p/''${parts[i]}
        rel=''${rel:+$rel/}''${parts[i]}
        if [ -z "$top" ] && [ -L "$p" ] && [ -d "$p" ]; then
          top=$rel
          local copy=$out/dirs/''${rel//\//-}
          if [ "$(readlink "$p")" != "$copy" ]; then
            cp -a "$(readlink -f "$p")" "$copy"
            chmod -R u+w "$copy"
            ln -sfnT "$copy" "$p"
            echo "$rel" >> $out/dirs.list
          fi
        elif [ -n "$top" ] && [ -L "$p" ] && [ -d "$p" ]; then
          materialize "$p"
        fi
      done
      # Directories NixOS does not link as a whole are left for brl to fill.
      if [ -n "$top" ]; then
        mkdir -p "$p"
        ln -sfnT "$2" "$p/''${parts[-1]}"
      fi
    }
    ${lib.concatStrings (lib.mapAttrsToList (p: t: "add ${lib.escapeShellArgs [ p t ]}\n") links)}
  '';

  # True when PID 1 belongs to this stratum; anything unclear counts as false.
  isInit = ''{ [ /proc/1/root/ -ef / ] && [[ "$(readlink /proc/1/exe 2>/dev/null)" == /nix/store/* ]]; }'';

  nixos-rebuild = pkgs.writeShellScriptBin "nixos-rebuild" ''
    export NIX_PATH="''${NIX_PATH:-${lib.concatStringsSep ":" config.nix.nixPath}}"
    # systemd-run would start the switch inside another stratum's systemd.
    ${isInit} || export NIXOS_REBUILD_NO_SYSTEMD_RUN=1
    exec ${config.system.build.nixos-rebuild}/bin/nixos-rebuild "$@"
  '';

  switch = pkgs.writeText "switch-to-configuration" ''
    #!${pkgs.runtimeShell}
    export PATH=${lib.makeBinPath [ pkgs.coreutils ]}
    if ${isInit}; then
      exec @out@/bin/.switch-to-configuration-real "$@"
    fi
    notice() { echo "bedrock: NixOS is not the running init: $1" >&2; }
    case "''${1-}" in
      switch | test) notice "running activation only, no services touched" ;;
      boot) notice "only the profile was updated" && exit 0 ;;
      dry-activate) notice "dry activation only" && NIXOS_ACTION=dry-activate exec @out@/dry-activate ;;
      check) exit 0 ;;
      *) echo "usage: $0 switch|boot|test|dry-activate|check" >&2 && exit 1 ;;
    esac
    NIXOS_ACTION="$1" exec @out@/activate
  '';

  overlaps = a: b: a == b || lib.hasPrefix "${a}/" b || lib.hasPrefix "${b}/" a;
in
{
  assertions = [
    {
      assertion = lib.all (e: !e.enable || !lib.any (overlaps e.target) shared) (lib.attrValues config.environment.etc);
      message = "bedrock: environment.etc must not replace a file Bedrock shares between strata";
    }
    {
      assertion = !config.services.userborn.enable && !config.systemd.sysusers.enable && !config.system.etc.overlay.enable;
      message = "bedrock: userborn, systemd.sysusers and the /etc overlay would rewrite shared files";
    }
  ];

  environment.etc = lib.mkMerge [
    # nixpkgs asserts on the mere existence of etc."resolv.conf", so that one is
    # only overridden when resolved defines it.
    (lib.genAttrs (lib.remove "resolv.conf" shared) (_: { enable = lib.mkForce false; }))
    (lib.mkIf config.services.resolved.enable { "resolv.conf".enable = lib.mkForce false; })
    {
      # Real files, so Bedrock can inject into them and read them from outside.
      profile.mode = "0644";
      shells.mode = "0644";
    }
    (lib.mkIf config.programs.zsh.enable {
      zshenv.mode = "0644";
      zprofile.mode = "0644";
    })
  ];

  security.sudo.enable = lib.mkForce false;
  security.sudo-rs.enable = lib.mkForce false;
  users.mutableUsers = lib.mkForce true;
  # Login shells of users from other strata; some login screens hide users whose
  # shell is not in /etc/shells.
  environment.shells = map (s: "/bedrock/cross/bin/${s}") [ "sh" "bash" "zsh" "fish" ];

  # A stratum that is not init is a chroot below a shared mount, where the
  # sandbox's pivot_root fails, and sandbox-fallback does not cover that error.
  nix.settings.sandbox = lib.mkDefault false;

  boot.kernel.enable = lib.mkForce false;
  boot.initrd.enable = lib.mkForce false;
  boot.loader.grub.enable = lib.mkForce false;
  boot.loader.systemd-boot.enable = lib.mkForce false;

  system.activationScripts = {
    # Bedrock has already mounted these.
    specialfs = lib.mkForce "";
    # The kernel-wide modprobe path must only change when this stratum is init.
    modprobe = lib.mkForce (lib.stringAfter [ "specialfs" ] ''
      if ${isInit}; then echo ${pkgs.kmod}/bin/modprobe > /proc/sys/kernel/modprobe; fi
    '');

    bedrockPreEtc = ''
      for d in $(cat /var/lib/nixos/bedrock-dirs 2>/dev/null); do
        if [ -L "/etc/$d" ]; then rm "/etc/$d"; fi
      done
      for d in $(cat ${etc}/dirs.list); do
        # A directory holding nothing but brl's own links can be replaced.
        if [ -d "/etc/$d" ] && [ ! -L "/etc/$d" ] && [ -z "$(find "/etc/$d" ! -type d ! -lname '/bedrock/*')" ]; then
          rm -rf "/etc/$d"
        fi
      done
    '';
    etc.deps = [ "bedrockPreEtc" ];
    bedrockPostEtc = lib.stringAfter [ "etc" ] ''
      mkdir -p /var/lib/nixos
      cp ${etc}/dirs.list /var/lib/nixos/bedrock-dirs
      chmod u+w /var/lib/nixos/bedrock-dirs
      for d in $(cat ${etc}/dirs.list); do
        up=$(echo "$d" | tr -cd / | tr / x)
        ln -sfnT "../''${up//x/..\/}$(readlink "/etc/static/$d" | cut -c2-)" "/etc/$d"
      done
    '';

    bedrockPaths = lib.stringAfter [ "usrbinenv" "binsh" ] ''
      mkdir -p /sbin /bin /lib /usr/local/share /usr/share
      ln -sfn /nix/var/nix/profiles/system/init /sbin/init
      # Bedrock's systemd units call /bin/udevadm.
      ln -sfn /run/current-system/systemd/bin/udevadm /bin/udevadm
      # Let other strata find NixOS's files through Bedrock's usual paths.
      bedrockLink() {
        if [ ! -L "$1" ]; then rmdir "$1" 2>/dev/null || true; fi
        if [ ! -e "$1" ] || [ -L "$1" ]; then ln -sfn "/nix/var/nix/profiles/system/$2" "$1"; fi
      }
      bedrockLink /usr/local/bin sw/bin
      # Bedrock merges every stratum's /lib/firmware and points the kernel at it.
      bedrockLink /lib/firmware bedrock-firmware
      for d in applications icons man pixmaps themes xsessions wayland-sessions; do
        bedrockLink "/usr/local/share/$d" "sw/share/$d"
      done
      bedrockLink /usr/share/fonts sw/share/X11/fonts
    '';
  };
  fonts.fontDir.enable = lib.mkDefault true;
  environment.pathsToLink = [ "/share/applications" "/share/icons" "/share/pixmaps" "/share/themes" "/share/xsessions" "/share/wayland-sessions" ];

  environment.systemPackages = [ (lib.hiPrio nixos-rebuild) ];

  system.systemBuilderCommands = lib.mkAfter ''
    # NixOS would chmod /root and /home, which all strata share.
    for f in $out/activate $out/dry-activate; do
      sed -i 's|^install -m 0700 -d /root$|mkdir -p /root|; s|^install -m 0755 -d /home$|mkdir -p /home|' $f
      if grep -qE 'install .* -d /(root|home)' $f; then echo "bedrock: could not patch the users script" >&2; exit 1; fi
    done

    # Fail the build rather than run an unwrapped script against shared files.
    for f in $out/activate $out/dry-activate; do
      sed -i 's|-w \(/nix/store/[^ ]*update-users-groups\.pl\) |-w ${./users.pl} \1 |' $f
      if grep -q 'update-users-groups\.pl' $f; then
        grep -q -- '-w ${./users.pl} ' $f || { echo "bedrock: could not wrap the users script" >&2; exit 1; }
      fi
    done
    grep -q 'update-users-groups\.pl' $out/activate || { echo "bedrock: users script not found" >&2; exit 1; }
    grep -qF '${config.system.build.etc}/etc' $out/activate || { echo "bedrock: etc activation not found" >&2; exit 1; }
    sed -i 's|${config.system.build.etc}/etc|${etc}/etc|g' $out/activate
    ln -sfnT ${etc}/etc $out/etc

    ln -s ${config.hardware.firmware}/lib/firmware $out/bedrock-firmware

    # NixOS's kmod looks here for modules; they are Bedrock's.
    mkdir -p $out/kernel-modules/lib
    ln -s /lib/modules $out/kernel-modules/lib/modules

    mv $out/bin/switch-to-configuration $out/bin/.switch-to-configuration-real
    substitute ${switch} $out/bin/switch-to-configuration --replace-fail @out@ $out
    chmod +x $out/bin/switch-to-configuration
  '';
}
