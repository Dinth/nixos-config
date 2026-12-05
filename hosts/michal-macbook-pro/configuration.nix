{
  config,
  pkgs,
  catppuccin,
  ...
}: {
  imports = [
    ./hardware-configuration.nix
    # Not ../../secrets/deployment.nix: that declares every host's secrets,
    # including Linux-only ones the Mac can't (and shouldn't) decrypt.
    ./secrets.nix
  ];

  # No networking.hostName: Mosyle owns the Mac's name (it renames devices
  # every day at 05:00), and two owners would just keep renaming it back and
  # forth. So darwin-rebuild/nh can't pick this config by hostname; `rebuild`
  # names it explicitly, from the checkout at primaryUser.repoPath.
  #
  # On this Mac the checkout sits under Documents/Personal, not the
  # Documents/nixos-config the Linux hosts use.
  primaryUser.repoPath = "${config.users.users.${config.primaryUser.name}.home}/Documents/Personal/nixos-config";
  environment.variables.NH_DARWIN_FLAKE = config.primaryUser.repoPath;
  environment.shellAliases.rebuild = "nh darwin switch -H michal-macbook-pro";

  cli.enable = true;
  # Fonts, mpv, GUI-aware bits of mc (macOS clipboard). The Linux desktop
  # stack in graphical.nix is skipped on Darwin.
  graphical.enable = true;
  agenticAi.enable = true;
  _1password.enable = true; # CLI; 1Password.app itself is installed normally
  yubikey.enable = true;
  weechat.enable = true;
  # Games come as Homebrew casks (Steam, Heroic, OpenTTD, VCMI, DevilutionX),
  # installed through nix-darwin's homebrew module (modules/system/darwin.nix).
  gaming.enable = true;
  # Tailnet only away from home: down on CracoviaPany, up everywhere else.
  tailscale = {
    enable = true;
    homeSsid = "CracoviaPany";
  };
  # ssh.enable defaults to true: Remote Login with the same hardening as Linux.

  home-manager.users.${config.primaryUser.name} = {
    imports = [catppuccin.homeModules.catppuccin];
    home = {
      stateVersion = "26.05";
      username = config.primaryUser.name;
      homeDirectory = "/Users/${config.primaryUser.name}";
    };
  };

  environment.systemPackages = [pkgs.ffmpeg];

  # nix-darwin's own state version (independent of the NixOS/HM releases).
  system.stateVersion = 6;
}
