{
  config,
  lib,
  pkgs,
  home-manager,
  isDarwin,
  ...
}: let
  inherit (lib) mkIf mkOption;
  cfg = config.agenticAi;
  primaryUsername = config.primaryUser.name;

  # opencode ships only "catppuccin" (mocha) and "catppuccin-macchiato" as
  # built-in catppuccin themes — there's no latte/frappe build-in — so any
  # flavor other than macchiato falls back to the default catppuccin. Follows
  # the system-wide theme.flavor.
  opencodeTheme =
    if config.theme.flavor == "macchiato"
    then "catppuccin-macchiato"
    else "catppuccin";

  # This machine's own llama-server (modules/services/llama-cpp), offered as a
  # provider where it runs. opencode cannot ask an OpenAI-compatible server
  # which models it has, so the ids come from llamaCpp.agentModels. `or`: that
  # module is not imported on macOS.
  llamaModels = config.llamaCpp.agentModels or {};
  llamaProvider = lib.optionalAttrs ((config.llamaCpp.enable or false) && llamaModels != {}) {
    llama = {
      name = "llama-server (this machine)";
      npm = "@ai-sdk/openai-compatible";
      options.baseURL = "http://127.0.0.1:${toString config.llamaCpp.port}/v1";
      models =
        lib.mapAttrs (_: name: {
          inherit name;
          tools = true;
          # The context every model gets unless its own section of the preset
          # file says otherwise; opencode compacts the conversation before
          # reaching it.
          limit = {
            context = config.llamaCpp.contextSize;
            output = 4096;
          };
        })
        llamaModels;
    };
  };

  # AGENTS.md marker dropped onto the HAOS /config CIFS share (outside $HOME,
  # so home.file can't manage it). Dropped at both /mnt/haos and the common
  # /mnt/haos/esphome subproject so opencode picks it up regardless of which it
  # is launched from. Guarded by `[ -d ]` (triggers the autofs mount) and
  # best-effort so a rebuild never fails when HAOS is unreachable.
  mergeHaosMarkerScript = pkgs.writeShellScript "write-opencode-haos-marker.sh" ''
    set -euo pipefail
    for d in /mnt/haos /mnt/haos/esphome; do
      if [ -d "$d" ]; then
        ${lib.getExe' pkgs.coreutils "cp"} -f ${./haos/AGENTS.md} "$d/AGENTS.md" || true
      fi
    done
  '';

  # Project-scoped MCPs: firefly, healthlog and tandoor/grocy only load inside
  # their own workspace (~/Documents/finance, ~/Documents/health,
  # ~/Documents/food) instead of every session, so that data stays out of
  # unrelated work. Each folder
  # gets an opencode.json (merged over the global config by opencode) plus a
  # shared AGENTS.md that claude-code's CLAUDE.md imports.
  # Trading 212 MCP wrapper (projects/finance/trading212-mcp.nix). Falls back
  # to the default agenix path while the secret isn't created yet, so hosts
  # still evaluate; the wrapper then fails with a clear message.
  t212Mcp = pkgs.callPackage ./projects/finance/trading212-mcp.nix {
    envFile = config.age.secrets.t212-mcp-env.path or "/run/agenix/t212-mcp-env";
  };
  projectMcpServers = {
    finance = {
      # Firefly III MCP (firefly-iii-mcp, 10.10.1.13:5137) — personal
      # finance: accounts, transactions, budgets, categories, bills.
      # Streamable HTTP on the root path (no /mcp suffix). The bearer
      # token is a Firefly Passport JWT (user id 1, expires 2027-08-12)
      # from the ragenix `firefly-mcp-token` secret, exported as
      # $FIREFLY_MCP_TOKEN in zsh below and resolved by opencode's
      # `{env:...}` at launch, so it never lands in the nix store.
      firefly = {
        type = "remote";
        url = "http://${config.homeNetwork.hosts.omv}:5137/";
        enabled = true;
        timeout = 20000;
        headers = {
          Authorization = "Bearer {env:FIREFLY_MCP_TOKEN}";
        };
      };
      # Trading 212 Stocks ISA (KyuRish/trading212-mcp-server, stdio). The
      # wrapper loads the ISA API key from the ragenix `t212-mcp-env` secret
      # itself. Order/pie tools are denied via agentPermissions.mcpDeny.
      trading212 = {
        type = "local";
        command = [(lib.getExe t212Mcp)];
        enabled = true;
        timeout = 20000;
      };
    };
    health = {
      # HealthLog MCP (health.wickhay.uk) — same server Claude Code uses.
      # No static token: the endpoint advertises OAuth discovery, so
      # opencode walks the PKCE flow once via `opencode mcp auth
      # healthlog` and refreshes the short-lived health:read token
      # itself. 404s until the `mcp` module is enabled in HealthLog
      # Settings → MCP.
      healthlog = {
        type = "remote";
        url = "https://health.wickhay.uk/mcp";
        enabled = true;
        timeout = 20000;
      };
    };
    food = {
      # Tandoor recipes MCP (komodo_library tandoor stack, Traefik :5139 with
      # mcp-allowlist) — bearer from the ragenix `tandoor-mcp-token` secret,
      # exported as $TANDOOR_MCP_TOKEN in zsh below.
      tandoor = {
        type = "remote";
        url = "http://${config.homeNetwork.hosts.omv}:5139/mcp";
        enabled = true;
        timeout = 20000;
        headers = {
          Authorization = "Bearer {env:TANDOOR_MCP_TOKEN}";
        };
      };
      # Grocy MCP (grocy stack, Traefik :5135, mcp-allowlist, no client auth).
      grocy = {
        type = "remote";
        url = "http://${config.homeNetwork.hosts.omv}:5135/mcp";
        enabled = true;
        timeout = 20000;
      };
    };
  };
  projectConfig = mcp:
    builtins.toJSON {
      "$schema" = "https://opencode.ai/config.json";
      # Encrypted private context (see the *-personal secrets below); opencode
      # skips it when absent.
      instructions = ["PERSONAL.md"];
      inherit mcp;
    };
in {
  options = {
    agenticAi = {
      enable = mkOption {
        type = lib.types.bool;
        default = false;
        # One toggle for the agentic AI coding stack. Gates both this module
        # (opencode) and modules/apps/claude-code, so claude-code no longer
        # silently rides on an option named "opencode".
        description = "Install the agentic AI coding tools (opencode + claude-code).";
      };
    };
  };
  config = mkIf cfg.enable (lib.mkMerge [
    # nix-ld (run unpatched Linux binaries agents download) only exists on
    # NixOS; nix-darwin doesn't declare it.
    (lib.optionalAttrs (!isDarwin) {
      programs.nix-ld = {
        enable = true;
        libraries = with pkgs; [
          # General logic and compression
          stdenv.cc.cc
          zlib
          zstd
        ];
      };
    })
    # Mosyle MDM snapshot (no API/MCP exists, so agents read this instead).
    # Encrypted because it holds tokens, serials and family members' names
    # and this repo is public; ragenix decrypts it straight into the
    # knowledge dir beside the plain-text topics below. Guarded on the .age
    # existing so hosts evaluate before it's been created/rekeyed.
    # Trading 212 Stocks ISA API credentials for the finance workspace's
    # trading212 MCP, as an env file (TRADING212_API_KEY=,
    # TRADING212_API_SECRET=, ENVIRONMENT=live) sourced by the wrapper only.
    # Guarded like mosyle-knowledge so hosts evaluate before it exists.
    (mkIf (builtins.pathExists ../../../secrets/t212-mcp-env.age) {
      age.secrets.t212-mcp-env = {
        file = ../../../secrets/t212-mcp-env.age;
        owner = primaryUsername;
        group =
          if isDarwin
          then "staff"
          else "users";
        mode = "0400";
      };
    })
    # Private context for the finance / health / food workspaces (holdings,
    # amounts, goals, conditions, diet) — the AGENTS.md beside it is public, this isn't.
    # Decrypted straight into the workspace as PERSONAL.md, which both agents
    # load (opencode `instructions`, claude-code `@PERSONAL.md`). Edit with
    # `ragenix -e <name>-personal.age` in secrets/. Guarded per file so a
    # workspace without one still evaluates.
    (lib.mkMerge (map (project:
      mkIf (builtins.pathExists ../../../secrets/${project}-personal.age) {
        age.secrets."${project}-personal" = {
          file = ../../../secrets/${project}-personal.age;
          owner = primaryUsername;
          group =
            if isDarwin
            then "staff"
            else "users";
          mode = "0400";
          path = "${config.users.users.${primaryUsername}.home}/Documents/${project}/PERSONAL.md";
        };
      }) ["finance" "health" "food"]))
    # On a fresh Mac the agenix launchd job links mosyle.md before Home
    # Manager has run, creating ~/.config/opencode/knowledge as root, and HM
    # (running as the user) then can't link the topics below beside it.
    # Create the directories as the user first; chown also repairs a Mac that
    # already hit this. optionalAttrs: the option doesn't exist on NixOS.
    (lib.optionalAttrs isDarwin {
      system.activationScripts.preActivation.text = let
        home = config.users.users.${primaryUsername}.home;
      in ''
        for d in .config .config/opencode .config/opencode/knowledge; do
          mkdir -p "${home}/$d"
          chown ${primaryUsername}:staff "${home}/$d"
        done
      '';
    })
    (mkIf (builtins.pathExists ../../../secrets/mosyle-knowledge.age) {
      age.secrets.mosyle-knowledge = {
        file = ../../../secrets/mosyle-knowledge.age;
        owner = primaryUsername;
        # The user's primary group: "users" on NixOS, "staff" on macOS.
        group =
          if isDarwin
          then "staff"
          else "users";
        mode = "0400";
        path = "${config.users.users.${primaryUsername}.home}/.config/opencode/knowledge/mosyle.md";
      };
    })
    {
      home-manager.users.${primaryUsername} = {
        home.packages = with pkgs;
          [
            yamlfmt
            yamllint # YAML linter — agents validate compose.yaml locally instead of improvising
            php83Packages.php-cs-fixer
            shfmt
            libxml2
            yaml-language-server
            phpactor
            bash-language-server
            pyright
            lemminx
            shellcheck
            prettier
            mcp-nixos
            djlint
            ruff
            nix-output-monitor
            rtk # Rust Token Killer - reduces LLM token consumption
            actionlint # GitHub Actions workflow linter, for .github/workflows
          ]
          # `esphome config <device>.yaml` validates a device file. Linux only:
          # the ESPHome sources live on the HAOS share, which the Mac does not
          # mount.
          ++ lib.optionals (!isDarwin) [
            esphome
          ];
        # Knowledge files — split by topic, loaded per-agent to avoid wasting context
        home.file.".config/opencode/knowledge/hosts.md".source = ./knowledge/hosts.md;
        home.file.".config/opencode/knowledge/docker.md".source = ./knowledge/docker.md;
        home.file.".config/opencode/knowledge/homeassistant.md".source = ./knowledge/homeassistant.md;
        # {{repoPath}} in the file is this host's checkout of the flake.
        home.file.".config/opencode/knowledge/nixos.md".text =
          builtins.replaceStrings ["{{repoPath}}"] [config.primaryUser.repoPath]
          (builtins.readFile ./knowledge/nixos.md);
        # Finance / health / food workspaces (see projectMcpServers above).
        home.file."Documents/finance/AGENTS.md".source = ./projects/finance/AGENTS.md;
        home.file."Documents/finance/opencode.json".text = projectConfig projectMcpServers.finance;
        home.file."Documents/health/AGENTS.md".source = ./projects/health/AGENTS.md;
        home.file."Documents/health/opencode.json".text = projectConfig projectMcpServers.health;
        home.file."Documents/food/AGENTS.md".source = ./projects/food/AGENTS.md;
        home.file."Documents/food/opencode.json".text = projectConfig projectMcpServers.food;
        home.file.".config/opencode/skills" = {
          source = ./skills;
          recursive = true;
        };
        # Export the MCP credentials (HA URL with its private auth key, Firefly
        # bearer token) from their ragenix secrets so opencode's `homeassistant`
        # and `firefly` MCPs can resolve `{env:...}` at launch. Declared here (not
        # only in the claude-code module) so opencode doesn't silently depend on
        # claude-code being enabled. Home Manager merges this with any other
        # initContent fragment; a double export is harmless and idempotent.
        programs.zsh.initContent = lib.mkAfter ''
          if [ -r "${config.age.secrets.ha-mcp-url.path}" ]; then
            export HOMEASSISTANT_MCP_URL="$(< "${config.age.secrets.ha-mcp-url.path}")"
          fi
          if [ -r "${config.age.secrets.firefly-mcp-token.path}" ]; then
            export FIREFLY_MCP_TOKEN="$(< "${config.age.secrets.firefly-mcp-token.path}")"
          fi
          if [ -r "${config.age.secrets.tandoor-mcp-token.path}" ]; then
            export TANDOOR_MCP_TOKEN="$(< "${config.age.secrets.tandoor-mcp-token.path}")"
          fi
        '';
        # Drop the HA marker (AGENTS.md) onto the /mnt/haos CIFS share so working
        # there auto-loads HA mode. The homeassistant MCP is already global.
        home.activation.opencodeHaosMarker = home-manager.lib.hm.dag.entryAfter ["writeBoundary"] ''
          $DRY_RUN_CMD ${mergeHaosMarkerScript}
        '';
        home.sessionVariables = {
          OPENCODE_LOG_LEVEL = "info"; # Bump to "debug" only when troubleshooting
          #        OPENCODE_METRICS_ENABLED = "true";
          #        OPENCODE_METRICS_ENDPOINT = "http://10.10.1.13:9090/metrics";  # Prometheus - to add
        };
        programs.opencode = {
          enable = true;
          # OpenCode 2 reads terminal-client settings from cli.json, where theme
          # is an object; the old tui.json is ignored.
          cli.theme.name = opencodeTheme;
          settings = {
            provider =
              {
                opencode = {
                  #               timeout = 120000;
                  #               retryAttempts = 3;
                  #               retryDelay = 1000;
                  #               retryExponentialBase = 2.0;
                  #               retryJitter = true;
                  #               maxRetryDelay = 60000;
                };
                google = {
                  #               timeout = 120000;
                  #               retryAttempts = 3;
                  #               retryDelay = 1000;
                  #               retryExponentialBase = 2.0;
                  #               retryJitter = true;
                  #               maxRetryDelay = 60000;
                };
                ollama = {
                  name = "Ollama (${config.homeNetwork.hosts.omv})";
                  npm = "@ai-sdk/openai-compatible";
                  options = {
                    baseURL = "http://${config.homeNetwork.hosts.omv}:11434/v1";
                  };
                  #               timeout = 240000;  # 3 minutes - local models can be slower
                  #               retryAttempts = 2;  # Fewer retries for local server
                  #               retryDelay = 500;
                  #               retryExponentialBase = 1.5;
                  #               maxRetryDelay = 5000;
                  models = {
                    "gpt-oss:20b" = {
                      name = "GPT-OSS 20B";
                      tools = true;
                    };
                    "mistral-nemo:latest" = {
                      name = "Mistral Nemo";
                      tools = true;
                    };
                  };
                };
              }
              // llamaProvider;
            #           rateLimit = {
            #             enabled = true;
            #             maxRequestsPerMinute = 30;
            #             maxRequestsPerHour = 500;
            #             maxTokensPerDay = 2000000;
            #             costAlert = {
            #               dailyThreshold = 10;  # Alert at $100/day
            #               notificationEmail = "michal@gawronskikot.com";
            #             };
            #           };
            watcher.ignore = [
              ".git/**"
              ".direnv/**"
              "node_modules/**"
              "dist/**"
              "target/**"
              "result/**"
              "__pycache__/**" # Python cache
              "*.pyc" # Compiled Python
              ".venv/**" # Python virtual envs
              ".pytest_cache/**" # Pytest cache
              ".mypy_cache/**" # Type checking cache
              "vendor/**" # PHP/composer dependencies
              ".home-assistant/**" # HA runtime data (if editing in place)
            ];
            agent = import ./agents.nix {inherit (config.primaryUser) repoPath;};
            plugin = [
              # "opencode-gemini-auth@latest"
              "opencode-google-antigravity-auth@latest"
              "@tarquinen/opencode-dcp@latest"
              "@mohak34/opencode-notifier@latest"
              "rtk-for-opencode@latest" # Rust Token Killer - reduces token consumption by 60-90%
            ];
            # Bash patterns generated from libs/agent-permissions.nix.
            # Each base command produces two glob entries — the literal
            # spelling and the `rtk <cmd>` mirror — so RTK's PreToolUse
            # rewrite still hits the right rule.
            permission = let
              bashFromList = decision: cmds:
                lib.listToAttrs (lib.concatMap (cmd: [
                    {
                      name = "${cmd}*";
                      value = decision;
                    }
                    {
                      name = "rtk ${cmd}*";
                      value = decision;
                    }
                  ])
                  cmds);
              # askBashPatterns are complete patterns: used as-is, no "*" added.
              bashPatterns = decision: patterns:
                lib.listToAttrs (lib.concatMap (pattern: [
                    {
                      name = pattern;
                      value = decision;
                    }
                    {
                      name = "rtk ${pattern}";
                      value = decision;
                    }
                  ])
                  patterns);
              # Auto-allow the full read-only Home Assistant MCP set. opencode
              # names MCP tools `<server>_<tool>` and (unlike the comment in
              # libs/agent-permissions.nix once claimed) supports per-tool
              # granularity. Derived from the shared mcpReadOnly list — strip
              # the Claude-Code `mcp__homeassistant__` prefix and re-prefix
              # with the opencode `homeassistant_` server name — so both
              # agents stay in lockstep: a read tool added to the shared list
              # is granted here automatically. Only the `homeassistant`
              # server's entries are taken (grafana/nixos MCPs aren't wired
              # into opencode).
              haPrefix = "mcp__homeassistant__";
              haReadOnly = lib.listToAttrs (map (t: {
                  name = "homeassistant_" + lib.removePrefix haPrefix t;
                  value = "allow";
                })
                (lib.filter (lib.hasPrefix haPrefix) config.agentPermissions.mcpReadOnly));
              # Shared MCP denies (`mcp__<server>__<tool>` → `<server>_<tool>`).
              mcpDeny = lib.listToAttrs (map (t: let
                  parts = lib.splitString "__" (lib.removePrefix "mcp__" t);
                in {
                  name = "${lib.head parts}_${lib.concatStringsSep "__" (lib.tail parts)}";
                  value = "deny";
                })
                config.agentPermissions.mcpDeny);
              # Deny reads of secret material, from the shared denyReadGlobs
              # list (same paths as the claude-code `deny` block). `*` = allow
              # is the catch-all; opencode resolves last-matching-rule-wins and
              # sorted JSON keys emit `*` first, so the deny globs override it.
              # Each bare glob also gets a nested `**/` form.
              denyRead =
                {"*" = "allow";}
                // lib.listToAttrs (lib.concatMap (g: [
                    {
                      name = g;
                      value = "deny";
                    }
                    {
                      name = "**/${g}";
                      value = "deny";
                    }
                  ])
                  config.agentPermissions.denyReadGlobs)
                # Absolute paths (decrypted ragenix secrets, SSH private keys),
                # used as they are. `/` sorts after `*`, so these also land
                # after the catch-all.
                // lib.genAttrs config.agentPermissions.secretPaths (_: "deny");
              # A read-only command that names a secret path prompts. Built as
              # `<readOnlyBash entry>*<needle>*` for the same reason as
              # askBashPatterns: that key sorts after the `<entry>*` allow, and
              # the last match wins.
              secretBashPatterns = lib.concatMap (cmd: map (needle: "${cmd}*${needle}*") config.agentPermissions.secretBashNeedles) config.agentPermissions.readOnlyBash;
              secretBash = bashPatterns "ask" secretBashPatterns;
            in
              {
                # "*" = "ask" is the catch-all. opencode *allows* any bash command
                # that matches no rule, so without it everything outside these
                # lists (sed -i, dd, python3 -c, bash -c ...) ran unprompted --
                # the inverse of Claude Code, which asks. Sorted keys emit "*"
                # first and the last matching rule wins, so every rule below
                # still overrides it; askBashPatterns sort after the allows they
                # narrow (enforced in libs/agent-permissions.nix).
                bash =
                  {"*" = "ask";}
                  // bashFromList "ask" config.agentPermissions.askBash
                  // bashFromList "allow" config.agentPermissions.readOnlyBash
                  // bashPatterns "ask" config.agentPermissions.askBashPatterns
                  // secretBash;
                edit = "ask";
                read = denyRead;
                context_info = "allow";
                list = "allow";
                glob = "allow";
                grep = "allow";
                webfetch = "allow";
                websearch = "allow";
                write = "ask";
                task = "allow";
                todowrite = "allow";
                todoread = "allow";
              }
              // haReadOnly
              // mcpDeny;
            lsp = {
              yaml = {
                command = [
                  (lib.getExe pkgs.yaml-language-server)
                  "--stdio"
                ];
                extensions = [
                  ".yaml"
                  ".yml"
                ];
              };
              php = {
                command = [
                  (lib.getExe pkgs.phpactor)
                  "language-server"
                ];
                extensions = [".php"];
              };
              bash = {
                command = [
                  (lib.getExe pkgs.bash-language-server)
                  "start"
                ];
                extensions = [
                  ".sh"
                  ".bash"
                ];
              };
              python = {
                command = [
                  (lib.getExe pkgs.pyright)
                  "--stdio"
                ];
                extensions = [".py"];
              };
              xml = {
                command = [(lib.getExe pkgs.lemminx)];
                extensions = [".xml"];
              };
              # nil, the server Kate already uses: syntax errors, undefined
              # names and unused bindings come back with the edit that made
              # them, instead of at the next `nix flake check`.
              nix = {
                command = [(lib.getExe pkgs.nil)];
                extensions = [".nix"];
              };
            };
            formatter = {
              # alejandra, not nixfmt — the flake's `nix fmt` and the
              # checks.format gate both enforce alejandra, so formatting Nix
              # with anything else just makes `nix flake check` fail.
              alejandra = {
                command = [
                  (lib.getExe pkgs.alejandra)
                  "-q"
                  "$FILE"
                ];
                extensions = [".nix"];
              };
              jsonc = {
                command = [
                  (lib.getExe pkgs.prettier)
                  "--parser"
                  "json"
                  "$FILE"
                ];
                extensions = [".json"];
              };
              djlint = {
                command = [
                  "${pkgs.djlint}/bin/djlint"
                  "$FILE"
                  "--reformat"
                  "--indent"
                  "2"
                ];
                extensions = [
                  ".html"
                  ".jinja"
                  ".jinja2"
                  ".j2"
                ];
              };
              yamlfmt = {
                command = [
                  (lib.getExe pkgs.yamlfmt)
                  "$FILE"
                ];
                extensions = [
                  ".yaml"
                  ".yml"
                ];
              };
              python = {
                command = [
                  (lib.getExe pkgs.ruff)
                  "format"
                  "$FILE"
                ];
                extensions = [".py"];
              };
            };
            mcp = {
              grafana = {
                type = "remote";
                url = "http://${config.homeNetwork.hosts.omv}:5133/mcp";
                enabled = true;
                timeout = 30000;
                #               retryAttempts = 3;
                #               retryDelay = 1000;
                #               circuitBreaker = {
                #                 enabled = true;
                #                 failureThreshold = 5;
                #                 recoveryTimeout = 60;
                #               };
              };
              # Scope: Wi-Fi / access points ONLY. Routing/firewall lives on pfSense
              # (10.10.0.1), wired switching on the Dell PowerConnect 5548P
              # (10.10.0.20) — both via SSH, not UniFi. See knowledge/hosts.md.
              unifi = {
                type = "remote";
                url = "http://10.10.1.12:5134/mcp";
                enabled = true;
                timeout = 20000;
                #               retryAttempts = 3;
                #               retryDelay = 1000;
                #               headers = {
                #                 Accept = "text/event-stream";
                #               };
                #               circuitBreaker = {
                #                 enabled = true;
                #                 failureThreshold = 3;
                #                 recoveryTimeout = 30;
                #               };
              };
              nixos = {
                enabled = true;
                type = "local";
                command = [(lib.getExe pkgs.mcp-nixos)];
                timeout = 15000;
              };
              # Home Assistant MCP — the same server Claude Code uses. The URL holds
              # a private auth key, so it comes from the ragenix `ha-mcp-url` secret
              # via the $HOMEASSISTANT_MCP_URL env var (exported in zsh below);
              # opencode resolves `{env:...}` at launch. Per-agent access is gated
              # by `tools.homeassistant = true` in agents.nix.
              homeassistant = {
                type = "remote";
                url = "{env:HOMEASSISTANT_MCP_URL}";
                enabled = true;
                timeout = 20000;
              };
            };
          };
        };
      };
    }
  ]);
}
