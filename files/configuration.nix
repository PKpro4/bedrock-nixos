# Edit this file, then run `nixos-rebuild switch` as root.
{ config, pkgs, ... }:
{
  imports = [ ./bedrock.nix ];  # keep this: it protects the other strata

  environment.systemPackages = with pkgs; [
    vim
    git
  ];

  nix.settings.experimental-features = [ "nix-command" "flakes" ];

  # The release this stratum was installed with.  Leave it alone on upgrades.
  system.stateVersion = "@stateVersion@";
}
