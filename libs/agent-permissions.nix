{
  config,
  lib,
  ...
}: let
  inherit (lib) mkOption types;
  cfg = config.agentPermissions;
in {
  # Shared permission lists for AI coding agents. Both modules/apps/
  # claude-code and modules/apps/opencode read from here so they stay
  # in lockstep — adding a tool to one automatically permits it in
  # the other.
  #
  # Each Bash entry is a literal command prefix (no glob, no rtk
  # prefix). The consuming modules wrap it for their own syntax:
  #   - claude-code: `Bash(<cmd>:*)` and `Bash(rtk <cmd>:*)`
  #   - opencode:    `"<cmd>*" = "allow|ask"` and `"rtk <cmd>*"`
  # The rtk mirror exists because RTK's PreToolUse hook rewrites
  # every bash invocation to `rtk <cmd>`, which then needs its own
  # permission entry.
  options.agentPermissions = {
    readOnlyBash = mkOption {
      type = types.listOf types.str;
      readOnly = true;
      description = "Bash command prefixes that run without prompting.";
      default = [
        # Git read-only
        "git status"
        "git log"
        "git diff"
        "git show"
        "git branch"
        "git remote"
        # opencode only: Claude Code's ask on `git config` (askBash) wins
        # over any allow, so there these two still prompt.
        "git config --get"
        "git config --list"
        "git rev-parse"
        "git ls-files"
        "git ls-remote"
        "git describe"
        "git tag --list"
        "git blame"
        "git shortlog"
        "git reflog"
        # Nix read-only
        "nix search"
        "nix eval"
        "nix show-config"
        "nix flake show"
        "nix flake check"
        "nix flake info"
        "nix flake metadata"
        "nix log"
        "nix run nixpkgs#alejandra"
        "nix-instantiate --parse"
        "nix-instantiate --show-trace"
        # `nix fmt` writes formatted .nix files in place — technically a
        # mutation, but idempotent and trivially revertable via git, so
        # safe to allow without prompting.
        "nix fmt"
        # Scoped to the flake check derivations (alejandra/deadnix/statix
        # + host toplevels) — not a blanket `nix build` so the agents
        # can't pull arbitrary derivations from nixpkgs.
        "nix build .#checks"
        # Standalone lint binaries (also reachable via `nix flake check`).
        "alejandra"
        "deadnix"
        "statix"
        # Nix install / store diagnostics
        "nix-info"
        "nix-store -q"
        "nix-tree"
        "nix-diff"
        "nh search"
        # File listing / inspection
        "ls"
        "pwd"
        "find"
        "grep"
        "rg"
        "cat"
        "head"
        "tail"
        # RTK's hook rewrites cat/head/tail to `rtk read`, not `rtk cat`, so
        # the mirrors of the three above never match the rewritten command.
        # (Mirrored again as `rtk rtk read`, which is harmless.)
        "rtk read"
        "less"
        "wc"
        "sort"
        "uniq"
        "file"
        "stat"
        "tree"
        "eza"
        "diff"
        "readlink"
        "realpath"
        "strings"
        "xxd"
        "hexdump"
        # Text shape-shifting — pure stdin → stdout, no writes
        "cut"
        "tr"
        "paste"
        "tac"
        "column"
        # Structured-data query / lint
        "jq"
        "yq"
        "yamllint"
        "actionlint"
        # `esphome config` is not here: like `docker compose config` it prints
        # the device config with every !secret resolved.
        # systemd / journal read-only
        "journalctl"
        "systemctl status"
        "systemctl is-active"
        "systemctl is-enabled"
        "systemctl list-units"
        "systemctl list-unit-files"
        "systemctl list-timers"
        "systemctl show"
        "dmesg"
        # System info
        "uname"
        "hostname"
        "whoami"
        "id"
        "which"
        "type"
        "date"
        "uptime"
        "uuidgen"
        "df"
        "du"
        "free"
        "lsblk"
        "lsusb"
        "lspci"
        "sensors"
        # Network read-only
        "ip addr"
        "ip route"
        "ip link"
        "ss"
        "ps"
        "pgrep"
        "dig"
        "doggo"
        # Audio / printing / desktop
        "pactl list"
        "pw-top"
        "lpstat"
        "lpinfo"
        # qdbus moved to askBash: it calls any D-Bus method, not only reads.
        # Media inspection (read-only metadata extraction)
        "ffprobe"
        # Docker read-only
        "docker ps"
        "docker logs"
        # docker inspect is in askBash: it prints each container's
        # environment, secrets included.
        "docker images"
        "docker stats"
        "docker version"
        "docker info"
        "docker network ls"
        "docker network inspect"
        "docker volume ls"
        "docker volume inspect"
        # `docker compose config` moved to askBash: "read-only", but it prints
        # the config with every ${VAR} resolved, secrets included, into the
        # transcript.
        # GitHub read-only
        "gh pr list"
        "gh pr view"
        "gh issue list"
        "gh issue view"
        "gh repo view"
        "gh repo list"
        "gh run list"
        "gh run view"
        "gh workflow list"
        "gh workflow view"
        "gh release list"
        "gh release view"
        # `gh api` moved to askBash: -X/--method, -f/-F (implies POST) and
        # --input make it a write client for anything the token can reach.
      ];
    };

    askBashPatterns = mkOption {
      type = types.listOf types.str;
      readOnly = true;
      description = ''
        Full Bash patterns (`*` matches any text, spaces included) that must
        prompt even though their command's prefix is in readOnlyBash — the
        write/exec forms of otherwise read-only tools. Used verbatim, plus an
        `rtk ` mirror:
          - claude-code: `Bash(<pattern>)` in `ask`; ask beats allow
            regardless of order, so these always win.
          - opencode: `"<pattern>" = "ask"`. opencode applies the *last*
            matching rule and the keys are emitted sorted, so each pattern is
            written `<readOnlyBash entry>*<rest>`: that sorts after the
            `<entry>*` allow key it narrows. An assertion enforces the shape.
        Substring matching over-asks occasionally (e.g. `git branch --format`
        hits `-f`); a prompt is the safe failure.
      '';
      default = [
        # find: run, delete, or write files. (Claude Code already refuses to
        # auto-approve -exec/-delete; opencode has no such analysis.)
        "find*-delete*"
        "find*-exec*" # also -execdir
        "find*-ok*" # also -okdir
        "find*-fprint*" # -fprint, -fprint0, -fprintf
        "find*-fls*"
        # git branch: delete, rename, force, re-point upstream.
        "git branch*-d*" # also --delete
        "git branch*-D*"
        "git branch*-m*" # also --move
        "git branch*-M*"
        "git branch*-f*" # also --force
        "git branch*-u*" # also --set-upstream-to, --unset-upstream
        # git remote: anything that changes remotes (or fetches).
        "git remote*add*"
        "git remote*remove*"
        "git remote*rm*"
        "git remote*rename*"
        "git remote*set-*" # set-url, set-head, set-branches
        "git remote*prune*"
        "git remote*update*"
        # Read-only commands with a write-to-file flag.
        "git log*--output*"
        "git show*--output*"
        "git diff*--output*"
        "nix eval*--write-to*"
        "sort*-o*" # also --output
        "tree*-o*"
        "xxd*-r*"
        "yq*-i*" # also --inplace
        "journalctl*--vacuum*"
        "journalctl*--rotate*"
        # Print the environment, which `env` is gated for (see askBash).
        "jq*env*" # jq -n env
        "jq*ENV*" # jq -n '$ENV'
        "yq*env*" # env(), strenv()
        "yq*ENV*"
        "ps* e*" # BSD-style `e`: ps e, ps aux e
        "ps*eww*"
      ];
    };

    askBash = mkOption {
      type = types.listOf types.str;
      readOnly = true;
      description = ''
        Bash command prefixes that require explicit approval. Includes
        `env` — `env` with no args dumps the entire process environment,
        which can contain MCP auth tokens (HOMEASSISTANT_MCP_URL etc.)
        and the transcript would record them.
      '';
      default = [
        # Git write
        "git config"
        "git add"
        "git reset"
        "git commit"
        "git push"
        "git pull"
        "git merge"
        "git rebase"
        "git checkout"
        "git switch"
        "git stash"
        # Filesystem write. chmod/mkdir live here, not in readOnlyBash:
        # chmod can flip a private key world-readable or mark a dropped
        # file executable, and mkdir is a write — neither is read-only.
        "rm"
        "mv"
        "cp"
        "chmod"
        "mkdir"
        # Process management
        "kill"
        "killall"
        "pkill"
        # Privilege escalation
        "sudo"
        "nixos-rebuild"
        # Network egress
        "ping"
        "curl"
        "wget"
        "ssh"
        "scp"
        "rsync"
        # systemd write
        "systemctl start"
        "systemctl stop"
        "systemctl restart"
        "systemctl reload"
        "systemctl enable"
        "systemctl disable"
        # Docker write
        "docker compose"
        "docker run"
        "docker stop"
        # GitHub write
        "gh pr create"
        "gh issue create"
        # Network probing / device control — read forms are safe but
        # write forms (`nmcli con up`, `xrandr --output …`, `mount …`)
        # mutate, and disambiguating is brittle, so prompt for all.
        "nmap"
        "nmcli"
        "xrandr"
        "mount"
        # See description above.
        "env"
        "printenv"
        # Prints each container's Config.Env.
        "docker inspect"
        # Moved out of readOnlyBash (see the notes there).
        "qdbus"
        "docker compose config"
        "gh api"
      ];
    };

    mcpReadOnly = mkOption {
      type = types.listOf types.str;
      readOnly = true;
      description = ''
        MCP tool names that bypass the prompt for read-only queries.
        Claude Code uses these via permissions.allow. opencode does
        support per-tool MCP allows (`<server>_<tool>` keys) but is
        not driven from this list — it pins the specific HA read tools
        it needs inline in modules/apps/opencode.
      '';
      default = [
        # mcp-nixos 2.x has two tools: `nix` (search/info/options over
        # nixpkgs, NixOS, Home Manager, nix-darwin, flakes) and
        # `nix_versions` (package version history). The 1.x names
        # (home_manager_options_by_prefix, nixos_search, ...) no longer exist.
        "mcp__nixos__nix"
        "mcp__nixos__nix_versions"
        # Grafana MCP — read-only queries only.
        "mcp__grafana__query_prometheus"
        "mcp__grafana__query_prometheus_histogram"
        "mcp__grafana__list_prometheus_label_names"
        "mcp__grafana__list_prometheus_label_values"
        "mcp__grafana__list_prometheus_metric_names"
        "mcp__grafana__list_prometheus_metric_metadata"
        "mcp__grafana__query_loki_logs"
        "mcp__grafana__query_loki_stats"
        "mcp__grafana__query_loki_patterns"
        "mcp__grafana__list_loki_label_names"
        "mcp__grafana__list_loki_label_values"
        "mcp__grafana__search_dashboards"
        "mcp__grafana__search_folders"
        "mcp__grafana__get_dashboard_by_uid"
        "mcp__grafana__get_dashboard_summary"
        "mcp__grafana__get_dashboard_property"
        "mcp__grafana__get_dashboard_panel_queries"
        "mcp__grafana__get_annotations"
        "mcp__grafana__get_annotation_tags"
        "mcp__grafana__generate_deeplink"
        # Home Assistant MCP — read-only queries only.
        "mcp__homeassistant__ha_get_overview"
        "mcp__homeassistant__ha_get_state"
        "mcp__homeassistant__ha_get_entity"
        "mcp__homeassistant__ha_get_entity_exposure"
        "mcp__homeassistant__ha_get_device"
        "mcp__homeassistant__ha_get_integration"
        "mcp__homeassistant__ha_get_zone"
        "mcp__homeassistant__ha_get_todo"
        "mcp__homeassistant__ha_get_addon"
        "mcp__homeassistant__ha_get_blueprint"
        "mcp__homeassistant__ha_get_camera_image"
        "mcp__homeassistant__ha_get_dashboard_screenshot"
        "mcp__homeassistant__ha_get_history"
        "mcp__homeassistant__ha_get_logs"
        "mcp__homeassistant__ha_get_system_health"
        "mcp__homeassistant__ha_get_updates"
        "mcp__homeassistant__ha_get_automation_traces"
        "mcp__homeassistant__ha_get_helper_schema"
        "mcp__homeassistant__ha_get_operation_status"
        "mcp__homeassistant__ha_get_skill_home_assistant_best_practices"
        "mcp__homeassistant__ha_get_skill_guide"
        "mcp__homeassistant__ha_search"
        "mcp__homeassistant__ha_search_entities"
        "mcp__homeassistant__ha_deep_search"
        "mcp__homeassistant__ha_list_floors_areas"
        "mcp__homeassistant__ha_list_resources"
        "mcp__homeassistant__ha_list_services"
        "mcp__homeassistant__ha_read_resource"
        "mcp__homeassistant__ha_check_config"
        "mcp__homeassistant__ha_eval_template"
        "mcp__homeassistant__ha_config_get_automation"
        "mcp__homeassistant__ha_config_get_calendar_events"
        "mcp__homeassistant__ha_config_get_category"
        "mcp__homeassistant__ha_config_get_dashboard"
        "mcp__homeassistant__ha_config_get_label"
        "mcp__homeassistant__ha_config_get_scene"
        "mcp__homeassistant__ha_config_get_script"
        "mcp__homeassistant__ha_config_list_areas"
        "mcp__homeassistant__ha_config_list_dashboard_resources"
        "mcp__homeassistant__ha_config_list_floors"
        "mcp__homeassistant__ha_config_list_groups"
        "mcp__homeassistant__ha_config_list_helpers"
        "mcp__homeassistant__ha_get_hacs_info"
        "mcp__homeassistant__ha_hacs_search"
        "mcp__homeassistant__ha_hacs_repository_info"
      ];
    };

    mcpDeny = mkOption {
      type = types.listOf types.str;
      readOnly = true;
      description = ''
        MCP tools an agent must never call, in Claude Code naming
        (`mcp__<server>__<tool>`). claude-code puts them in `deny`;
        opencode rewrites each to `<server>_<tool>` = "deny".
      '';
      # Trading 212 (finance workspace): every order and pie mutation, plus
      # the CSV export request. The ISA API key is also issued without the
      # orders:execute / pies:write scopes, so these would 403 anyway — this
      # keeps the agent from attempting them at all.
      default = map (t: "mcp__trading212__${t}") [
        "place_market_order"
        "place_limit_order"
        "place_stop_order"
        "place_stop_limit_order"
        "cancel_order_by_id" # the server's tool name
        "cancel_order" # older name, kept in case it returns
        "create_pie"
        "update_pie"
        "duplicate_pie"
        "delete_pie"
        "request_csv_export"
      ];
    };

    denyReadGlobs = mkOption {
      type = types.listOf types.str;
      readOnly = true;
      description = ''
        Bare file-path globs an agent must never read — secret material.
        Both agents deny the same paths. Each consuming module wraps the
        globs in its own syntax and expands each to a root-level and a
        nested (`**/`) form:
          - claude-code: `Read(./<glob>)` + `Read(./**/<glob>)` in `deny`.
          - opencode:    `read` map `<glob>` / `**/<glob>` = "deny" under a
            `"*" = "allow"` catch-all (opencode resolves last-match-wins,
            and sorted JSON keys put `*` first so the deny globs override).
      '';
      default = [
        ".env"
        ".env.*"
        "*.key"
        "*.pem"
        "secrets/**"
      ];
    };

    agentReadableSecrets = mkOption {
      type = types.listOf types.str;
      readOnly = true;
      description = ''
        ragenix secrets that exist for the agents to read: each is decrypted
        to a path inside a workspace (a symlink into the secrets directory),
        so denying the whole directory would deny these too. Everything else
        in config.age.secrets is denied by name through secretPaths.
      '';
      default = [
        # modules/apps/opencode: ~/.config/opencode/knowledge/mosyle.md
        "mosyle-knowledge"
        # ~/Documents/<workspace>/PERSONAL.md
        "finance-personal"
        "health-personal"
        "food-personal"
      ];
    };

    secretPaths = mkOption {
      type = types.listOf types.str;
      readOnly = true;
      description = ''
        Absolute path globs of secret material outside any project, which
        denyReadGlobs (project-relative) cannot reach: every ragenix secret
        as decrypted on this host, bar agentReadableSecrets, and the user's
        SSH private keys. Denied to the agents' file-reading tools:
          - claude-code: `Read(/<glob>)` in `deny`; a leading `//` is its
            spelling of the filesystem root.
          - opencode:    `read` map `<glob>` = "deny".
        Listed per secret rather than as one directory glob so the readable
        ones stay readable (a deny cannot be carved back open), and derived
        from config.age.secrets so a new secret is covered without a change
        here. Both the /run/agenix/<name> symlink and the generation
        directory it resolves into are named, whichever the agent matches on.
      '';
      default = let
        secretsDir = config.age.secretsDir or "/run/agenix";
        mountPoint = config.age.secretsMountPoint or "/run/agenix.d";
        denied = lib.filter (name: !(lib.elem name cfg.agentReadableSecrets)) (lib.attrNames (config.age.secrets or {}));
      in
        lib.concatMap (name: [
          "${secretsDir}/${name}"
          "${mountPoint}/*/${name}"
        ])
        denied
        ++ ["${config.users.users.${config.primaryUser.name}.home}/.ssh/id_*"];
    };

    secretBashNeedles = mkOption {
      type = types.listOf types.str;
      readOnly = true;
      description = ''
        Substrings that mark a Bash command as reaching for secretPaths. The
        denies above only bind the file-reading tools; `cat`, `head`,
        `strings`, `xxd` and the rest of readOnlyBash would otherwise print a
        decrypted secret into the transcript unprompted. A command containing
        one of these prompts instead:
          - claude-code: `Bash(*<needle>*)` in `ask`.
          - opencode:    `"<readOnlyBash entry>*<needle>*" = "ask"` for every
            entry, so each key sorts after the allow it narrows.
        Ask rather than deny, so searching the repo for the string
        "/run/agenix" is still possible at the cost of one approval. This
        stops the helpful `cat`; it is not a sandbox, and a path assembled
        from variables or globs still gets through.
      '';
      default = let
        secretsDir = config.age.secretsDir or "/run/agenix";
        mountPoint = config.age.secretsMountPoint or "/run/agenix.d";
      in
        # /run/agenix.d already contains "/run/agenix"; only a host that moves
        # the mount point elsewhere needs it as a needle of its own.
        [secretsDir]
        ++ lib.optional (!lib.hasPrefix secretsDir mountPoint) mountPoint
        # /proc/<pid>/environ: another process's environment, tokens included.
        ++ [".ssh/id_" "/environ"];
    };
  };

  # Every askBashPatterns entry must narrow a readOnlyBash entry as
  # `<entry>*<rest>`, or opencode (last match wins, sorted keys) could evaluate
  # the broader allow after it and run the command unprompted.
  config.assertions =
    map (pattern: {
      assertion = lib.any (cmd: lib.hasPrefix "${cmd}*" pattern) cfg.readOnlyBash;
      message = "agentPermissions.askBashPatterns: '${pattern}' must start with '<readOnlyBash entry>*' so its opencode rule sorts after the allow rule it narrows.";
    })
    cfg.askBashPatterns;
}
