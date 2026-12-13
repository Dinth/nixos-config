{
  config,
  lib,
  pkgs,
  ...
}: {
  environment.systemPackages = with pkgs; [
    ragenix
  ];
  # Every secret here is the primary user's, read-only to them, from
  # ./<name>.age unless it says otherwise.
  age.secrets = lib.mapAttrs (name: secret:
    {
      file = ./. + "/${name}.age";
      owner = config.primaryUser.name;
      group = "users";
      mode = "0400";
    }
    // secret) {
    user-password = {file = ./michal-password.age;};
    chrome-enrolment = {};
    wifi-password = {};
    wifi-iot-password = {};
    nas-vm-creds = {};
    smb-haos-creds = {};
    opencode-gemini = {};
    lnxlink-mqtt = {mode = "0644";};
    tailscale-auth-key = {};
    id-ed25519-sk-rk-1 = {};
    id-ed25519-sk-rk-2 = {};
    id-ed25519-sk-rk-3 = {};
    id-ed25519 = {};
    id-ed25519-passphrase = {};
    ha-mcp-url = {};
    firefly-mcp-token = {};
    # Client bearer for the tandoor-mcp container (komodo_library tandoor
    # stack, TANDOOR_MCP_HTTP_TOKEN in Komodo) used by ~/Documents/food.
    tandoor-mcp-token = {};
    nextcloud-mcp-auth = {};
  };
}
