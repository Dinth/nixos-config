{
  config,
  lib,
  isDarwin,
  ...
}: {
  options.primaryUser = lib.mkOption {
    type = lib.types.submodule {
      options = {
        name = lib.mkOption {
          type = lib.types.str;
          description = "The username of the primary user.";
        };
        fullName = lib.mkOption {
          type = lib.types.str;
          description = "The full name of the primary user.";
        };
        email = lib.mkOption {
          type = lib.types.str;
          description = "The email address of the primary user.";
        };
        uid = lib.mkOption {
          type = lib.types.int;
          default = 1000;
          description = ''
            Numeric UID of the primary user. Pinned so modules can derive
            /run/user/<uid> reliably (e.g. dashcam-sd notify-send, sshfs uid=).
          '';
        };
        publicKeys = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          description = "A list of SSH public keys for the primary user.";
          default = [];
        };
        repoPath = lib.mkOption {
          type = lib.types.str;
          default = "${config.users.users.${config.primaryUser.name}.home}/Documents/nixos-config";
          defaultText = lib.literalExpression ''"''${config.users.users.<name>.home}/Documents/nixos-config"'';
          description = ''
            Where this flake is checked out on this host. Everything that has
            to name the checkout reads it from here: nh's flake path, the mc
            hotlist, the agents' trusted project and prompts, and the AppArmor
            and audit rules guarding it. Set it on a host whose checkout lives
            somewhere else.
          '';
        };
      };
    };
    description = "Configuration for the main user of this system.";
  };

  config = lib.mkMerge [
    # The same person on every host, so declared once here rather than in each
    # hosts/*/configuration.nix. mkDefault, so a host can still override a field.
    {
      primaryUser = {
        name = lib.mkDefault "michal";
        fullName = lib.mkDefault "Michal Gawronski-Kot";
        email = lib.mkDefault "michal@gawronskikot.com";
        publicKeys = lib.mkDefault [
          "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINnJL7HYauYQWLSdKDZwGJBj/OWu+rBZEcaxS/Dn/Wtq"
          "sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAIHw58iDAXminEmYKnzUjRzMhpR7rvULZZUZ0izMdiuhSAAAABHNzaDo="
          "sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAIK+KGs2KSEQaHkzK+awc4QXMKu6kMn10F7cZ4raPcQJKAAAABHNzaDo="
          "sk-ssh-ed25519@openssh.com AAAAGnNrLXNzaC1lZDI1NTE5QG9wZW5zc2guY29tAAAAIMOPDiAQbAD53X2neUh/vbIv7pRx2+qkZ7Ti9PH+CJ1yAAAABHNzaDo="
        ];
      };
    }
    # On macOS the account (UID 501+) is created by the MDM; nix-darwin must
    # not be told a UID for a user it doesn't manage.
    (lib.optionalAttrs (!isDarwin) {
      users.users.${config.primaryUser.name}.uid = lib.mkDefault config.primaryUser.uid;
    })
  ];
}
