{
  config,
  pkgs,
  ...
}: {
  environment.systemPackages = with pkgs; [
    ragenix
  ];
  age.secrets = {
    user-password = {
      file = ./michal-password.age;
      owner = "michal";
      group = "users";
      mode = "0400";
    };
    chrome-enrolment = {
      file = ./chrome-enrolment.age;
      owner = "michal";
      group = "users";
      mode = "0400";
    };
    wifi-password = {
      file = ./wifi-password.age;
      owner = "michal";
      group = "users";
      mode = "0400";
    };
    wifi-iot-password = {
      file = ./wifi-iot-password.age;
      owner = "michal";
      group = "users";
      mode = "0400";
    };
    nas-vm-creds = {
      file = ./nas-vm-creds.age;
      owner = "michal";
      group = "users";
      mode = "0400";
    };
    smb-haos-creds = {
      file = ./smb-haos-creds.age;
      owner = "michal";
      group = "users";
      mode = "0400";
    };
    opencode-gemini = {
      file = ./opencode-gemini.age;
      owner = "michal";
      group = "users";
      mode = "0400";
    };
    lnxlink-mqtt = {
      file = ./lnxlink-mqtt.age;
      owner = "michal";
      group = "users";
      mode = "0644";
    };
    tailscale-auth-key = {
      file = ./tailscale-auth-key.age;
      owner = "michal";
      group = "users";
      mode = "0400";
    };
    id-ed25519-sk-rk-1 = {
      file = ./id-ed25519-sk-rk-1.age;
      owner = "michal";
      group = "users";
      mode = "0400";
    };
    id-ed25519-sk-rk-2 = {
      file = ./id-ed25519-sk-rk-2.age;
      owner = "michal";
      group = "users";
      mode = "0400";
    };
    id-ed25519-sk-rk-3 = {
      file = ./id-ed25519-sk-rk-3.age;
      owner = "michal";
      group = "users";
      mode = "0400";
    };
    id-ed25519 = {
      file = ./id-ed25519.age;
      owner = "michal";
      group = "users";
      mode = "0400";
    };
    id-ed25519-passphrase = {
      file = ./id-ed25519-passphrase.age;
      owner = "michal";
      group = "users";
      mode = "0400";
    };
    ha-mcp-url = {
      file = ./ha-mcp-url.age;
      owner = "michal";
      group = "users";
      mode = "0400";
    };
    firefly-mcp-token = {
      file = ./firefly-mcp-token.age;
      owner = "michal";
      group = "users";
      mode = "0400";
    };
    # Client bearer for the tandoor-mcp container (komodo_library tandoor
    # stack, TANDOOR_MCP_HTTP_TOKEN in Komodo) used by ~/Documents/food.
    tandoor-mcp-token = {
      file = ./tandoor-mcp-token.age;
      owner = "michal";
      group = "users";
      mode = "0400";
    };
    nextcloud-mcp-auth = {
      file = ./nextcloud-mcp-auth.age;
      owner = "michal";
      group = "users";
      mode = "0400";
    };
  };
}
