{
  config,
  lib,
  pkgs,
  home-manager,
  isDarwin,
  ...
}: let
  inherit (lib) mkIf;
  # Gated by the shared agenticAi toggle (defined in modules/apps/opencode),
  # so claude-code is enabled alongside opencode rather than depending on an
  # option named after the other tool.
  cfg = config.agenticAi;
  primaryUsername = config.primaryUser.name;
  # /home/<user> on NixOS, /Users/<user> on macOS (modules/system/darwin.nix).
  userHome = config.users.users.${primaryUsername}.home;

  # Per-project settings overlays — merged into each project's
  # .claude/settings.local.json at activation time, preserving any
  # existing keys (other permissions, enabledMcpjsonServers, etc.).
  # Keyed by absolute project path. Use for machine-specific paths
  # like sshfs mounts that don't belong in the committed settings.json.
  projectOverrides = {
    "${userHome}/Documents/komodo_library" = {
      permissions.additionalDirectories = [
        "/mnt/omv/opt/docker"
      ];
    };
    # HAOS /config share (CIFS //10.10.1.11/config). Pre-approve the
    # project-scoped homeassistant MCP server so it loads without a trust
    # prompt. The `.mcp.json` itself is dropped here by claudeCodeHaosMarkers.
    # disabledMcpjsonServers is pinned empty because disabled beats enabled:
    # a `/mcp` toggle once wrote "homeassistant" there and Claude Code then
    # skipped the server silently (no prompt, no failure). jq's `*` replaces
    # arrays, so every rebuild resets it.
    "/mnt/haos" = {
      enabledMcpjsonServers = ["homeassistant"];
      disabledMcpjsonServers = [];
    };
    "/mnt/haos/esphome" = {
      enabledMcpjsonServers = ["homeassistant"];
      disabledMcpjsonServers = [];
    };
    # Finance / health workspaces — see projectMcpServers below.
    "${userHome}/Documents/finance" = {
      enabledMcpjsonServers = ["firefly" "trading212"];
    };
    "${userHome}/Documents/health" = {
      enabledMcpjsonServers = ["healthlog"];
    };
    "${userHome}/Documents/food" = {
      enabledMcpjsonServers = ["tandoor" "grocy"];
    };
  };

  # HAOS marker files written into the CIFS share at activation (the share
  # lives outside $HOME so home.file can't manage it). `.mcp.json` wires the
  # write-capable homeassistant MCP at /mnt/haos and /mnt/haos/esphome; the
  # project CLAUDE.md flips Claude into HA mode whenever cwd is under the share.
  haosMcpJson = ./haos/mcp.json;

  # Trading 212 MCP wrapper — packaged beside the finance workspace's shared
  # AGENTS.md; the secret itself is declared in modules/apps/opencode.
  t212Mcp = pkgs.callPackage ../opencode/projects/finance/trading212-mcp.nix {
    envFile = config.age.secrets.t212-mcp-env.path or "/run/agenix/t212-mcp-env";
  };
  haosClaudeMd = ./haos/CLAUDE.md;

  # The global instructions and the nixos-engineer agent name this flake's
  # checkout, which is not at the same path on every host, so the files carry
  # a {{repoPath}} placeholder filled in from primaryUser.repoPath.
  inherit (config.primaryUser) repoPath;
  globalClaudeMd = builtins.replaceStrings ["{{repoPath}}"] [repoPath] (builtins.readFile ./CLAUDE.md);
  claudeAgents = pkgs.runCommand "claude-agents" {} ''
    cp -r ${./agents} $out
    chmod -R u+w $out
    substituteInPlace $out/nixos-engineer.md \
      --replace-fail '{{repoPath}}' ${lib.escapeShellArg repoPath}
  '';

  # Project paths seeded as trusted in ~/.claude.json. Claude Code 2.1+
  # ignores a project's settings.local.json permissions AND re-prompts for
  # its .mcp.json servers until the folder is explicitly trusted
  # (projects.<path>.hasTrustDialogAccepted). Every project we manage
  # declaratively must therefore also be trusted here — otherwise a fresh
  # checkout or new machine drops all the Nix-declared allow/MCP overlays and
  # prompts on first launch. Add new project roots here as they gain overlays.
  trustedProjects = lib.unique (
    builtins.attrNames projectOverrides
    ++ [
      repoPath
      "${userHome}/Documents/komodo_library"
      "${userHome}/.claude"
      "${userHome}/.config/opencode"
    ]
  );

  # User-scope MCP servers — merged into ~/.claude.json at activation time
  # (instead of settings.json, which is not the documented MCP location).
  # Project-scope servers live in .mcp.json at each project root.
  globalMcpServers = {
    grafana = {
      type = "http";
      url = "http://${config.homeNetwork.hosts.omv}:5133/mcp";
    };
    # Scope: Wi-Fi / access points ONLY. Routing/firewall lives on pfSense
    # (10.10.0.1), wired switching on the Dell PowerConnect 5548P (10.10.0.20) —
    # both via SSH, not UniFi. See the Network equipment section in CLAUDE.md.
    unifi = {
      type = "http";
      url = "http://10.10.1.12:5134/mcp";
    };
    # Self-hosted Nextcloud MCP (nc.wickhay.uk, proxied to 10.10.1.13:5136).
    # Basic-auth credential (base64 of user:app-password) comes from the
    # ragenix `nextcloud-mcp-auth` secret, exported as NEXTCLOUD_MCP_AUTH at
    # shell startup and expanded by Claude Code at launch — env-var expansion
    # is supported in http `headers` (per the MCP docs). The `:-` default
    # keeps a missing var from failing the whole ~/.claude.json parse, so the
    # token never has to live in the nix store.
    nextcloud = {
      type = "http";
      url = "http://${config.homeNetwork.hosts.omv}:5136/mcp";
      headers.Authorization = "Basic \${NEXTCLOUD_MCP_AUTH:-}";
    };
    # Home n8n's built-in MCP (Settings > Instance-level MCP), which replaced
    # the n8n-mcp side container on 10.10.1.13:5138 (removed 2026-12-12). No
    # static token: n8n advertises OAuth with dynamic client registration, so
    # Claude Code walks the sign-in once via `/mcp` → n8n-home → Authenticate
    # and refreshes the token itself. The route is LAN/Tailscale-only. Named
    # n8n-home so it never replaces a work n8n entry called `n8n`.
    n8n-home = {
      type = "http";
      url = "https://auto.wickhay.uk/mcp-server/http";
    };
    # nixpkgs / NixOS option search, by store path. This used to be a
    # project-scope .mcp.json in the nixos-config checkout running a bare
    # `mcp-nixos`, which only starts where that happens to be on PATH.
    # opencode declares the same server the same way.
    nixos = {
      type = "stdio";
      command = lib.getExe pkgs.mcp-nixos;
    };
  };

  # Prints the Tandoor MCP bearer header as JSON for Claude Code's
  # headersHelper (see projectMcpServers.food.tandoor).
  tandoorMcpHeaders = pkgs.writeShellScript "tandoor-mcp-headers" ''
    set -euo pipefail
    ${lib.getExe pkgs.jq} -cn --rawfile t ${config.age.secrets.tandoor-mcp-token.path or "/run/agenix/tandoor-mcp-token"} \
      '{Authorization: ("Bearer " + ($t | rtrimstr("\n")))}'
  '';

  # Project-scope MCP servers, written as .mcp.json into ~/Documents/<project>
  # so finance, health and food data only load inside their own workspace rather
  # than every session. The project instructions are the AGENTS.md shared with
  # opencode (modules/apps/opencode/projects), imported by a one-line CLAUDE.md.
  projectMcpServers = {
    finance = {
      # Firefly III MCP (firefly-iii-mcp, 10.10.1.13:5137) — personal finance:
      # accounts, transactions, budgets, categories, bills. Streamable HTTP on
      # the root path (no /mcp suffix). Bearer token is a Firefly Passport JWT
      # (user id 1, expires 2027-08-12) held in the ragenix `firefly-mcp-token`
      # secret and exported as FIREFLY_MCP_TOKEN at shell startup, same
      # env-expansion trick as nextcloud above. Write tools (create/update/
      # delete/bulk) are deliberately absent from agentPermissions.mcpReadOnly,
      # so every mutation still prompts.
      firefly = {
        type = "http";
        url = "http://${config.homeNetwork.hosts.omv}:5137/";
        headers.Authorization = "Bearer \${FIREFLY_MCP_TOKEN:-}";
      };
      # Trading 212 Stocks ISA (KyuRish/trading212-mcp-server, stdio). The
      # wrapper loads the ISA API key from the ragenix `t212-mcp-env` secret
      # itself, so nothing is exported to the shell. Order/pie tools are in
      # agentPermissions.mcpDeny; reads prompt, same as firefly.
      trading212 = {
        type = "stdio";
        command = lib.getExe t212Mcp;
        args = [];
      };
    };
    health = {
      # HealthLog MCP (health.wickhay.uk, Traefik-only — no published port).
      # No static token: the endpoint advertises OAuth discovery
      # (/.well-known/oauth-protected-resource), so Claude Code walks the
      # PKCE flow once via `/mcp` → healthlog → Authenticate and refreshes the
      # short-lived health:read token itself — nothing to rotate in ragenix
      # (manual hlk_ tokens expire after 90 days). Answers 404 until the `mcp`
      # module is enabled in HealthLog Settings → MCP for the account. Tools
      # are left out of agentPermissions.mcpReadOnly on purpose: health data
      # reads prompt, same as firefly.
      healthlog = {
        type = "http";
        url = "https://health.wickhay.uk/mcp";
      };
    };
    food = {
      # Tandoor recipes MCP (Cliftonz/tandoor-recipe-mcp, komodo_library
      # tandoor stack) — recipes, meal plans, shopping lists, cook log. Stateless
      # HTTP behind Traefik's mcptandoor entrypoint (mcp-allowlist) plus its
      # own bearer from the ragenix `tandoor-mcp-token` secret. Read by a
      # headersHelper rather than ''${ENV} expansion, so it doesn't depend on the
      # launching shell having sourced .zshrc after the secret appeared (an
      # empty var yields "Bearer " and a 401 with OAuth fallback disabled).
      tandoor = {
        type = "http";
        url = "http://${config.homeNetwork.hosts.omv}:5139/mcp";
        headersHelper = toString tandoorMcpHeaders;
      };
      # Grocy MCP (mcp-grocy-api, grocy stack) — stock, shopping list, chores,
      # Grocy recipes/meal plan. No client auth; mcp-allowlist only.
      grocy = {
        type = "http";
        url = "http://${config.homeNetwork.hosts.omv}:5135/mcp";
      };
    };
  };

  # Previously user-scope; removed from ~/.claude.json on activation because
  # the merge below is additive and would otherwise keep them global forever.
  retiredGlobalMcpServers = ["firefly" "healthlog"];

  # Settings attrset — serialised to JSON and installed as a real mutable
  # file via home.activation (see below). programs.claude-code.settings
  # produces a read-only Nix store symlink which breaks Claude Code's
  # permission enforcement (upstream issue #3575).
  claudeSettings = {
    "$schema" = "https://json.schemastore.org/claude-code-settings.json";

    model = "opus";

    # Drop the deprecated includeCoAuthoredBy in favour of explicit attribution.
    # Project CLAUDE.md says no Co-Authored-By lines, so suppress both.
    attribution = {
      commit = "";
      pr = "";
    };

    # Flicker-free rendering + visible extended thinking.
    tui = "fullscreen";
    showThinkingSummaries = true;

    # Collapse completed thinking blocks and command outputs once they
    # finish instead of keeping them expanded in the transcript.
    verbose = false;

    # Never auto-continue an unanswered AskUserQuestion dialog (the design /
    # decision prompts). Default is already "never", but pin it so a stray
    # `/config` change or a future default flip can't reintroduce timeouts.
    askUserQuestionTimeout = "never";

    # Start the Remote Control bridge in every new session so it can be picked
    # up from claude.ai / the mobile app without running /remote-control. Same
    # key the `/config` "Enable Remote Control for all sessions" toggle writes;
    # a project/local `false` still opts a single repo out.
    remoteControlAtStartup = true;

    # Pinned channel — the binary is Nix-managed anyway, so the latest channel
    # buys nothing but extra regressions.
    autoUpdatesChannel = "stable";

    editorMode = "vim";

    # Run Claude's shell commands in the sandbox (bubblewrap on Linux,
    # Seatbelt on macOS): writes are limited to the project and a temp folder,
    # and connections to hosts not yet allowed are asked about. Permission
    # rules still apply on top. A command that fails in it can be retried
    # outside, with a prompt. Turn it off per project with /sandbox.
    sandbox = {
      enabled = true;
      # These need the Nix daemon or Docker socket, root, D-Bus, the SSH
      # agent or forge credentials, so they run as before, unsandboxed and
      # under the normal permission rules. Each is listed in its rtk form
      # too, since the RTK hook rewrites most of them.
      excludedCommands = let
        cmds = [
          "nix"
          "nh"
          "nixos-rebuild"
          "darwin-rebuild"
          "sudo"
          "docker"
          "systemctl"
          "ssh"
          "scp"
          "rsync"
          "git push"
          "git pull"
          "git fetch"
          "gh"
        ];
      in
        lib.concatMap (c: ["${c} *" "rtk ${c} *"]) cmds;
      # rtk records its savings here on every rewritten command.
      filesystem.allowWrite = ["~/.local/share/rtk"];
    };

    # Suppress the periodic "rate this session" survey.
    feedbackSurveyRate = 0;

    statusLine = {
      type = "command";
      command = lib.getExe statusLineScript;
      padding = 1;
      # The statusline script renders vim.mode itself; suppress the duplicate
      # `-- INSERT --` indicator below the prompt.
      hideVimModeIndicator = true;
    };

    # Global per-session environment for Claude Code itself.
    env = {
      # Defer MCP tool schemas to keep context lean.
      ENABLE_TOOL_SEARCH = "true";
      # Raise per-tool output ceiling for large MCP responses.
      MAX_MCP_OUTPUT_TOKENS = "50000";
      # Give slow MCP servers more time to start.
      MCP_TIMEOUT = "10000";
      # Record RTK hook rewrite outcomes locally so `rtk hook-audit` and
      # `rtk gain` / `rtk cc-economics` can show what was saved. Local
      # audit data only, no telemetry.
      RTK_HOOK_AUDIT = "1";
      # Mouse capture stays on (the default "full" mode): with tui=fullscreen
      # the transcript lives in the alt screen, so without capture the wheel
      # can't scroll it and Konsole turns wheel ticks into Up/Down (prompt
      # history). CLAUDE_CODE_DISABLE_MOUSE_CLICKS ("scroll" mode) is no
      # help either — it still enables ?1000 tracking, so Konsole hands the
      # right-click to the app anyway. Use Shift+right-click for Konsole's
      # context menu and Shift+drag for native selection.
    };

    hooks = {
      # RTK ships a first-class Claude Code PreToolUse handler that reads
      # the documented hook payload from stdin and emits the canonical
      # hookSpecificOutput response shape. Calling `rtk hook claude`
      # directly is the supported integration — no wrapper script needed.
      PreToolUse = [
        {
          matcher = "Bash";
          hooks = [
            {
              type = "command";
              command = "${lib.getExe pkgs.rtk} hook claude";
            }
          ];
        }
      ];
      PostToolUse = [
        {
          matcher = "Edit|Write";
          hooks = [
            {
              type = "command";
              command = toString nixFormatHook;
            }
          ];
        }
      ];
      Notification = [
        {
          hooks = [
            {
              type = "command";
              command = toString attentionNotifyScript;
            }
          ];
        }
      ];
      Stop = [
        {
          hooks = [
            {
              type = "command";
              command = toString stopNotifyScript;
            }
          ];
        }
      ];
    };

    permissions = {
      # Documented mechanism for granting access to directories outside the
      # project root — replaces the ad-hoc Read(...) entries that used to
      # live in `allow`.
      additionalDirectories = [
        "${userHome}/.claude"
        "${userHome}/.config/opencode"
      ];

      # Bash patterns come from libs/agent-permissions.nix so claude-code
      # and opencode stay in lockstep. Each base command expands to two
      # entries — the literal spelling and the `rtk <cmd>` mirror —
      # because RTK's PreToolUse hook rewrites every bash invocation to
      # `rtk <cmd>` and that rewritten form needs its own permission.
      allow =
        lib.concatMap (cmd: [
          "Bash(${cmd}:*)"
          "Bash(rtk ${cmd}:*)"
        ])
        config.agentPermissions.readOnlyBash
        ++ ["WebSearch" "WebFetch"]
        ++ config.agentPermissions.mcpReadOnly;

      ask =
        lib.concatMap (cmd: [
          "Bash(${cmd}:*)"
          "Bash(rtk ${cmd}:*)"
        ])
        config.agentPermissions.askBash
        # Write/exec forms of read-only commands (find -delete, git branch -D,
        # ...), used verbatim. Ask is evaluated before allow regardless of
        # order, so these win over the prefix allows above.
        ++ lib.concatMap (pattern: [
          "Bash(${pattern})"
          "Bash(rtk ${pattern})"
        ])
        config.agentPermissions.askBashPatterns
        # Any command naming a decrypted secret or an SSH private key. The
        # Read denies below only bind the file tools, so without this the
        # `cat`/`head`/`strings` allows above would print one unprompted. The
        # leading `*` covers the `rtk` spelling too.
        ++ map (needle: "Bash(*${needle}*)") config.agentPermissions.secretBashNeedles;

      # Secret-file globs come from libs/agent-permissions.nix so
      # claude-code and opencode deny the same paths. Project-relative
      # patterns need the `./` prefix to match; each bare glob expands to
      # a root-level and a nested (`**/`) form so it also catches e.g.
      # packages/api/.env.
      deny =
        lib.concatMap (g: [
          "Read(./${g})"
          "Read(./**/${g})"
        ])
        config.agentPermissions.denyReadGlobs
        # Absolute paths (decrypted ragenix secrets, SSH private keys): the
        # globs start with `/`, and `//` is how a Read rule spells the
        # filesystem root.
        ++ map (g: "Read(/${g})") config.agentPermissions.secretPaths
        ++ config.agentPermissions.mcpDeny;
    };
  };

  claudeSettingsFile = pkgs.runCommand "claude-code-settings.json" {} ''
    ${lib.getExe pkgs.jq} '.' \
      ${pkgs.writeText "claude-settings-raw.json" (builtins.toJSON claudeSettings)} \
      > $out
  '';

  # Merges claudeSettingsFile into ~/.claude/settings.json (see the
  # activation step below). A missing or unparsable file starts from {}.
  mergeSettingsScript = pkgs.writeShellScript "merge-claude-settings.sh" ''
    set -euo pipefail
    PATH=${pkgs.coreutils}/bin:$PATH
    jq=${lib.getExe pkgs.jq}
    dir="$HOME/.claude"
    target="$dir/settings.json"
    prev="$dir/.settings.nix-managed.json"
    mkdir -p "$dir"
    cur=/dev/null
    if [ -s "$target" ] && "$jq" -e 'type == "object"' "$target" >/dev/null 2>&1; then
      cur="$target"
    elif [ -s "$target" ]; then
      echo "claude-code: $target is not valid JSON; kept as $target.broken" >&2
      mv -f "$target" "$target.broken"
    fi
    old=/dev/null
    if [ -s "$prev" ] && "$jq" -e 'type == "object"' "$prev" >/dev/null 2>&1; then
      old="$prev"
    fi
    tmp="$(mktemp "$target.XXXXXX")"
    "$jq" -n --slurpfile cur "$cur" --slurpfile old "$old" \
      --slurpfile new ${claudeSettingsFile} '
      ($cur[0] // {}) as $c | ($old[0] // {}) as $o | $new[0] as $n
      | ($c | delpaths([$o | keys[] | select(. as $k | $n | has($k) | not) | [.]]))
        * $n
    ' > "$tmp"
    chmod 600 "$tmp"
    mv -f "$tmp" "$target"
    install -m 600 ${claudeSettingsFile} "$prev"
  '';

  # Merges the managed user-scope MCP servers and project-trust seeds into
  # ~/.claude.json without touching other mutable state (OAuth tokens,
  # sessions, history). The trust reduce sets only the two flags on each
  # managed project, preserving any existing per-project keys.
  mergeGlobalClaudeJsonScript = pkgs.writeShellScript "merge-claude-global-json.sh" ''
    set -euo pipefail
    CLAUDE_JSON="$HOME/.claude.json"
    MCP_JSON=${lib.escapeShellArg (builtins.toJSON globalMcpServers)}
    TRUSTED_JSON=${lib.escapeShellArg (builtins.toJSON trustedProjects)}
    RETIRED_JSON=${lib.escapeShellArg (builtins.toJSON retiredGlobalMcpServers)}

    # A corrupt file would fail jq below and with it the whole switch: set it
    # aside (Claude Code also keeps its own backups) and start from {}.
    if [ -s "$CLAUDE_JSON" ] && ! ${lib.getExe pkgs.jq} -e 'type == "object"' "$CLAUDE_JSON" >/dev/null 2>&1; then
      echo "claude-code: $CLAUDE_JSON is not valid JSON; kept as $CLAUDE_JSON.broken" >&2
      mv -f "$CLAUDE_JSON" "$CLAUDE_JSON.broken"
    fi
    if [ ! -s "$CLAUDE_JSON" ]; then
      ${lib.getExe' pkgs.coreutils "install"} -m 600 /dev/null "$CLAUDE_JSON"
      echo '{}' > "$CLAUDE_JSON"
    fi

    TMP="$(${lib.getExe' pkgs.coreutils "mktemp"} "$CLAUDE_JSON.XXXXXX")"
    # copyOnSelect is a global-config key (read from ~/.claude.json, not
    # settings.json). Off: a mouse selection no longer clobbers the
    # clipboard; copy it explicitly with Ctrl+C / Ctrl+Shift+C instead.
    ${lib.getExe pkgs.jq} --argjson mcp "$MCP_JSON" --argjson trusted "$TRUSTED_JSON" \
      --argjson retired "$RETIRED_JSON" '
      .mcpServers = (((.mcpServers // {}) | delpaths([$retired[] | [.]])) + $mcp)
      | .copyOnSelect = false
      | reduce $trusted[] as $p (.;
          .projects[$p] = ((.projects[$p] // {})
            + {hasTrustDialogAccepted: true, hasCompletedProjectOnboarding: true}))
    ' "$CLAUDE_JSON" > "$TMP"
    ${lib.getExe' pkgs.coreutils "mv"} "$TMP" "$CLAUDE_JSON"
    ${lib.getExe' pkgs.coreutils "chmod"} 600 "$CLAUDE_JSON"
  '';

  # Merges per-project settings overlays into each project's
  # .claude/settings.local.json without clobbering existing keys.
  # jq's `*` operator deep-merges objects (arrays are replaced, so
  # the Nix-declared list becomes the source of truth for those keys).
  # Skips projects whose directory doesn't exist yet.
  mergeProjectSettingsScript = pkgs.writeShellScript "merge-claude-project-settings.sh" ''
    set -euo pipefail
    ${lib.concatStringsSep "\n" (lib.mapAttrsToList (projectPath: overrides: ''
        if [ -d ${lib.escapeShellArg projectPath} ]; then
          SETTINGS=${lib.escapeShellArg "${projectPath}/.claude/settings.local.json"}
          NEW=${lib.escapeShellArg (builtins.toJSON overrides)}
          # Best-effort, like mergeHaosMarkersScript below. `-d` also succeeds
          # on an autofs mountpoint whose backing mount is failing (/mnt/haos
          # when HAOS rejects the CIFS auth): the directory exists, but every
          # write into it returns ENODEV. Unguarded, that aborts the whole
          # home-manager activation under `set -e`, which in turn fails the
          # switch and silently strands every other user unit on its old
          # generation.
          # Chained with && rather than newlines: `set -e` is suspended inside
          # a group on the left of `||`, so a plain sequence would run every
          # remaining write after the first ENODEV and emit a cascade of
          # errors. This stops at the first failure instead.
          {
            ${lib.getExe' pkgs.coreutils "mkdir"} -p ${lib.escapeShellArg "${projectPath}/.claude"} &&
            { [ -s "$SETTINGS" ] || echo '{}' > "$SETTINGS"; } &&
            TMP="$(${lib.getExe' pkgs.coreutils "mktemp"} "$SETTINGS.XXXXXX")" &&
            ${lib.getExe pkgs.jq} --argjson new "$NEW" '. * $new' \
              "$SETTINGS" > "$TMP" &&
            ${lib.getExe' pkgs.coreutils "mv"} "$TMP" "$SETTINGS"
          } || echo "claude-code: skipped project settings for ${projectPath} (unwritable)" >&2
        fi
      '')
      projectOverrides)}
  '';

  # Drops the HA marker files onto the CIFS share. Guarded by `[ -d ]` (which
  # also triggers the autofs automount); writes are best-effort so a rebuild
  # never fails when HAOS is unreachable. `.mcp.json` carries the literal
  # ${HOMEASSISTANT_MCP_URL} placeholder — Claude Code expands it from the env
  # at launch, so the auth-keyed URL never lands on disk.
  mergeHaosMarkersScript = pkgs.writeShellScript "write-claude-haos-markers.sh" ''
    set -euo pipefail
    cp=${lib.getExe' pkgs.coreutils "cp"}
    for d in /mnt/haos /mnt/haos/esphome; do
      if [ -d "$d" ]; then
        "$cp" -f ${haosMcpJson} "$d/.mcp.json" || true
      fi
    done
    if [ -d /mnt/haos ]; then
      "$cp" -f ${haosClaudeMd} /mnt/haos/CLAUDE.md || true
    fi
  '';

  # Two-line status bar: model + dir + git branch on line 1,
  # context-usage bar + cost (+ rate limits + RTK savings) on line 2.
  # Catppuccin-ish ANSI palette.
  statusLineScript = pkgs.writeShellApplication {
    name = "claude-statusline.sh";
    runtimeInputs = with pkgs; [jq git coreutils sqlite];
    text = ''
      input=$(cat)

      model=$(jq -r '.model.display_name // .model.id // "?"'         <<<"$input")
      dir=$(jq   -r '.workspace.current_dir // .cwd // "."'            <<<"$input")
      pct_raw=$(jq -r '.context_window.used_percentage // 0'           <<<"$input")
      cost=$(jq -r '.cost.total_cost_usd // 0'                         <<<"$input")
      effort=$(jq -r '.effort.level // empty'                          <<<"$input")
      thinking=$(jq -r 'if .thinking.enabled then "↯" else "" end'     <<<"$input")
      vim_mode=$(jq -r '.vim.mode // empty'                            <<<"$input")
      rl_5h=$(jq -r '.rate_limits.five_hour.used_percentage // empty'  <<<"$input")
      rl_7d=$(jq -r '.rate_limits.seven_day.used_percentage // empty'  <<<"$input")
      rl_5h_reset=$(jq -r '.rate_limits.five_hour.resets_at // empty'  <<<"$input")
      rl_7d_reset=$(jq -r '.rate_limits.seven_day.resets_at // empty'  <<<"$input")

      pct=''${pct_raw%.*}
      pct=''${pct:-0}

      short_dir=''${dir/#$HOME/\~}

      branch=""
      dirty=""
      if git -C "$dir" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        branch=$(git -C "$dir" branch --show-current 2>/dev/null || true)
        if [ -n "$(git -C "$dir" status --porcelain 2>/dev/null)" ]; then
          dirty="*"
        fi
      fi

      cost_fmt=$(printf '%.2f' "$cost")

      BW=12
      filled=$((pct * BW / 100))
      [ "$filled" -gt "$BW" ] && filled=$BW
      empty=$((BW - filled))
      bar=""
      for ((i=0;i<filled;i++)); do bar+="▓"; done
      for ((i=0;i<empty;i++));  do bar+="░"; done

      RST=$'\e[0m'
      DIM=$'\e[2m'
      B=$'\e[1m'
      MAUVE=$'\e[38;5;141m'
      BLUE=$'\e[38;5;75m'
      TEAL=$'\e[38;5;73m'
      GREEN=$'\e[38;5;108m'
      YELLOW=$'\e[38;5;179m'

      branch_color=$GREEN
      [ -n "$dirty" ] && branch_color=$YELLOW

      line1="''${MAUVE}''${B}''${model}''${RST}"
      [ -n "$effort" ]   && line1+=" ''${DIM}(''${effort})''${RST}"
      [ -n "$thinking" ] && line1+=" ''${MAUVE}''${thinking}''${RST}"
      line1+="  ''${BLUE}''${short_dir}''${RST}"
      [ -n "$branch" ]   && line1+="  ''${branch_color}⎇ ''${branch}''${dirty}''${RST}"
      [ -n "$vim_mode" ] && line1+="  ''${DIM}[''${vim_mode}]''${RST}"

      line2="''${TEAL}''${bar}''${RST} ''${DIM}''${pct}%''${RST}  ''${YELLOW}\$''${cost_fmt}''${RST}"

      # Compact "time until reset" from a resets_at value. Claude Code sends it
      # as a Unix timestamp in seconds (schema: resets_at is a number); we also
      # tolerate milliseconds and ISO 8601 so a payload-format change doesn't
      # break rendering. Emits e.g. 3h20m, 2d4h, or 45m — empty if unparseable.
      fmt_reset() {
        local raw=$1 epoch now delta d h m
        if [[ "$raw" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
          epoch=''${raw%.*}
          [ "$epoch" -gt 100000000000 ] && epoch=$((epoch / 1000))   # ms → s
        else
          epoch=$(date -d "$raw" +%s 2>/dev/null || echo "")
        fi
        [ -z "$epoch" ] && return 0
        now=$(date +%s)
        delta=$((epoch - now))
        [ "$delta" -lt 0 ] && delta=0
        d=$((delta / 86400)); h=$(((delta % 86400) / 3600)); m=$(((delta % 3600) / 60))
        if   [ "$d" -gt 0 ]; then printf '%dd%dh' "$d" "$h"
        elif [ "$h" -gt 0 ]; then printf '%dh%dm' "$h" "$m"
        else                      printf '%dm'    "$m"
        fi
      }

      fmt_rl() {
        local pct=$1 label=$2 reset_raw=$3 color reset_str=""
        pct=''${pct%.*}
        pct=''${pct:-0}
        if   [ "$pct" -ge 90 ]; then color=$'\e[38;5;174m'   # rose
        elif [ "$pct" -ge 70 ]; then color=$'\e[38;5;179m'   # peach
        else                         color=$'\e[38;5;108m'   # green
        fi
        [ -n "$reset_raw" ] && reset_str=$(fmt_reset "$reset_raw")
        printf '  %s%s: %d%%%s' "$color" "$label" "$pct" "$RST"
        [ -n "$reset_str" ] && printf '%s ↻%s%s' "$DIM" "$reset_str" "$RST"
      }

      [ -n "$rl_5h" ] && line2+=$(fmt_rl "$rl_5h" "5h" "$rl_5h_reset")
      [ -n "$rl_7d" ] && line2+=$(fmt_rl "$rl_7d" "7d" "$rl_7d_reset")

      # RTK savings segment: "RTK -49% (587t) / -36% (3.2Kt)"
      # First pair = current Claude session (since cost.total_duration_ms ago).
      # Second pair = all-time across every Claude session.
      # Whole segment hidden when rtk has no history yet (fresh install).
      fmt_tokens() {
        local n=$1
        if   [ "$n" -ge 1000000 ]; then printf '%d.%dM' $((n / 1000000)) $(((n / 100000) % 10))
        elif [ "$n" -ge 1000 ];    then printf '%d.%dK' $((n / 1000))    $(((n / 100)    % 10))
        else                            printf '%d'      "$n"
        fi
      }
      fmt_pair() {
        local pct=$1 saved=$2 sign=""
        [ "$pct" -gt 0 ] && sign="-"
        printf '%s%d%% (%st)' "$sign" "$pct" "$(fmt_tokens "$saved")"
      }
      rtk_db="''${XDG_DATA_HOME:-$HOME/.local/share}/rtk/history.db"
      rtk_segment=""
      if [ -f "$rtk_db" ]; then
        dur_ms=$(jq -r '.cost.total_duration_ms // 0' <<<"$input")
        dur_s=$((dur_ms / 1000))
        # Discard sc (session command count) — present in SELECT so the row
        # shape stays symmetric but unused downstream.
        # rtk stores timestamps as ISO 8601 with `T` separator and nanoseconds
        # (e.g. 2026-05-13T14:52:51.331824182+00:00). sqlite's datetime('now')
        # returns the canonical form `2026-05-13 17:58:16`. Naive string
        # comparison on the raw column treats every row as "after now" because
        # 'T' (0x54) > ' ' (0x20). Wrap the column in datetime() so both sides
        # normalize before comparing. The idx_timestamp index is skipped, but
        # the table is tiny (rtk-rewrite events only) so the cost is trivial.
        rtk_row=$(sqlite3 "$rtk_db" "
          WITH sess AS (
            SELECT COUNT(*) c, COALESCE(SUM(saved_tokens),0) s,
                   COALESCE(CAST(AVG(savings_pct) AS INT),0) p
            FROM commands
            WHERE datetime(timestamp) >= datetime('now', '-' || $dur_s || ' seconds')
          ),
          allt AS (
            SELECT COUNT(*) c, COALESCE(SUM(saved_tokens),0) s,
                   COALESCE(CAST(AVG(savings_pct) AS INT),0) p
            FROM commands
          )
          SELECT s.s, s.p, a.c, a.s, a.p FROM sess s, allt a;
        " 2>/dev/null) || rtk_row=""
        if [ -n "$rtk_row" ]; then
          IFS='|' read -r ss sp ac as ap <<<"$rtk_row" || true
          if [ "''${ac:-0}" -gt 0 ]; then
            sess_str=$(fmt_pair "''${sp:-0}" "''${ss:-0}")
            allt_str=$(fmt_pair "''${ap:-0}" "''${as:-0}")
            rtk_segment="$sess_str / $allt_str"
          fi
        fi
      fi
      [ -n "$rtk_segment" ] && line2+="  ''${MAUVE}RTK ''${rtk_segment}''${RST}"

      printf '%s\n%s' "$line1" "$line2"
    '';
  };

  # Desktop notification when Claude finishes a turn. The hook payload on
  # stdin gives session_id + cwd; we include cwd so notifications across
  # parallel sessions are distinguishable. Failures are swallowed (no DBus
  # in headless / cron contexts). On macOS a notify-send look-alike posts
  # it to Notification Center instead.
  notifySend =
    if isDarwin
    then lib.getExe (pkgs.callPackage ../../../libs/notify-send-macos.nix {})
    else lib.getExe' pkgs.libnotify "notify-send";
  stopNotifyScript = pkgs.writeShellScript "claude-stop-notify.sh" ''
    cwd=$(${lib.getExe pkgs.jq} -r '.cwd // empty' 2>/dev/null) || cwd=""
    label=''${cwd##*/}
    ${notifySend} \
      --app-name='Claude Code' \
      --icon=utilities-terminal \
      --urgency=low \
      "Claude finished" \
      "''${label:-session} done" \
      2>/dev/null || true
  '';

  # The same, for the moments Claude stops and waits: a permission prompt, or
  # a prompt left idle. The payload's `message` says which.
  attentionNotifyScript = pkgs.writeShellScript "claude-attention-notify.sh" ''
    payload=$(</dev/stdin)
    cwd=$(${lib.getExe pkgs.jq} -r '.cwd // empty' <<<"$payload" 2>/dev/null) || cwd=""
    message=$(${lib.getExe pkgs.jq} -r '.message // empty' <<<"$payload" 2>/dev/null) || message=""
    label=''${cwd##*/}
    ${notifySend} \
      --app-name='Claude Code' \
      --icon=utilities-terminal \
      --urgency=normal \
      "Claude is waiting (''${label:-session})" \
      "''${message:-It needs you to continue.}" \
      2>/dev/null || true
  '';

  # Runs after every Edit and Write. A .nix file inside this flake's checkout
  # is formatted with alejandra, the formatter `nix fmt` and CI enforce, so
  # the tree never drifts and nobody has to remember the format step. Other
  # repositories are left alone: they may use a different formatter.
  #
  # A file alejandra cannot parse ends the hook with exit 2, which hands the
  # parse error to Claude at once instead of at the next `nix flake check`.
  # When the file did change, Claude is told to read it again, because the
  # text it just wrote is no longer what is on disk.
  nixFormatHook = pkgs.writeShellScript "claude-nix-format.sh" ''
    file=$(${lib.getExe pkgs.jq} -r '.tool_input.file_path // empty' 2>/dev/null) || exit 0
    case "$file" in
      ${lib.escapeShellArg repoPath}/*.nix) ;;
      *) exit 0 ;;
    esac
    [ -f "$file" ] || exit 0

    before=$(${pkgs.coreutils}/bin/cksum <"$file")
    if ! errors=$(${lib.getExe pkgs.alejandra} --quiet "$file" 2>&1); then
      printf 'alejandra could not format %s:\n%s\n' "$file" "$errors" >&2
      exit 2
    fi
    if [ "$before" != "$(${pkgs.coreutils}/bin/cksum <"$file")" ]; then
      ${lib.getExe pkgs.jq} -cn --arg file "$file" '{
        hookSpecificOutput: {
          hookEventName: "PostToolUse",
          additionalContext: ("alejandra reformatted " + $file + ". Read it again before editing it further.")
        }
      }'
    fi
  '';
in {
  config = mkIf cfg.enable {
    # nix-ld and the shared agentic dev toolchain (formatters, linters, LSP
    # servers, rtk, mcp-nixos, nix-output-monitor, …) are declared once in
    # modules/apps/opencode. The agenticAi toggle always co-enables both this
    # module and opencode, so keeping the package set in a single place avoids
    # the two lists drifting out of sync.
    home-manager.users.${primaryUsername} = {
      # Export HOMEASSISTANT_MCP_URL for the project-scope .mcp.json files on the
      # HA config share (/mnt/haos, /mnt/haos/esphome). The URL contains a private
      # auth key so it lives in ragenix; read at shell startup so it's available
      # whenever `claude` is launched from a zsh session.
      programs.zsh.initContent = lib.mkAfter ''
        if [ -r "${config.age.secrets.ha-mcp-url.path}" ]; then
          export HOMEASSISTANT_MCP_URL="$(< "${config.age.secrets.ha-mcp-url.path}")"
        fi
        if [ -r "${config.age.secrets.nextcloud-mcp-auth.path}" ]; then
          export NEXTCLOUD_MCP_AUTH="$(< "${config.age.secrets.nextcloud-mcp-auth.path}")"
        fi
        if [ -r "${config.age.secrets.firefly-mcp-token.path}" ]; then
          export FIREFLY_MCP_TOKEN="$(< "${config.age.secrets.firefly-mcp-token.path}")"
        fi
        if [ -r "${config.age.secrets.tandoor-mcp-token.path}" ]; then
          export TANDOOR_MCP_TOKEN="$(< "${config.age.secrets.tandoor-mcp-token.path}")"
        fi
      '';
      # Register the claude-cli:// URL scheme handler declaratively. Claude Code
      # adds this to mimeapps.list at runtime, but once home-manager owns the
      # file it becomes a read-only store symlink the app can no longer write,
      # so the association has to be declared here to persist.
      xdg.mimeApps = {
        defaultApplications."x-scheme-handler/claude-cli" = "claude-code-url-handler.desktop";
        associations.added."x-scheme-handler/claude-cli" = "claude-code-url-handler.desktop";
      };
      # Global Claude Code instructions
      home.file.".claude/CLAUDE.md".text = globalClaudeMd;
      # User-scope subagents — invoked by main Claude via the Agent tool with
      # subagent_type matching the `name:` field in each frontmatter.
      home.file.".claude/agents" = {
        source = claudeAgents;
        recursive = true;
      };
      # User-scope skills — auto-activated by description match (e.g. the
      # home-assistant workflow skill).
      home.file.".claude/skills" = {
        source = ./skills;
        recursive = true;
      };
      # Finance / health / food workspaces (see projectMcpServers above). PERSONAL.md
      # is the ragenix-decrypted private context (modules/apps/opencode). It
      # only exists once `ragenix -e <workspace>-personal.age` has created the
      # secret; until then the import below names a missing file, which Claude
      # Code skips, so the workspace loads AGENTS.md alone.
      home.file."Documents/finance/.mcp.json".text = builtins.toJSON {mcpServers = projectMcpServers.finance;};
      home.file."Documents/finance/CLAUDE.md".text = "@AGENTS.md\n@PERSONAL.md\n";
      home.file."Documents/health/.mcp.json".text = builtins.toJSON {mcpServers = projectMcpServers.health;};
      home.file."Documents/health/CLAUDE.md".text = "@AGENTS.md\n@PERSONAL.md\n";
      home.file."Documents/food/.mcp.json".text = builtins.toJSON {mcpServers = projectMcpServers.food;};
      home.file."Documents/food/CLAUDE.md".text = "@AGENTS.md\n@PERSONAL.md\n";
      # Install settings.json as a real mutable file instead of a Nix store
      # symlink. Claude Code does a write-test on settings.json at startup;
      # a read-only symlink causes the entire permission system to fall back
      # to asking for everything (upstream issue #3575).
      #
      # Merged, not replaced: keys Claude Code writes itself (enabledPlugins
      # from /plugin, /config toggles) survive a rebuild. The Nix-managed keys
      # win, and a key dropped from claudeSettings is removed by comparing
      # with the copy of the last managed file kept beside it.
      home.activation.claudeCodeSettings = home-manager.lib.hm.dag.entryAfter ["writeBoundary"] ''
        $DRY_RUN_CMD ${mergeSettingsScript}
      '';
      # Merge user-scope MCP servers + project-trust seeds into ~/.claude.json
      # (the documented user-scope MCP location), preserving Claude Code's
      # mutable state.
      home.activation.claudeCodeGlobalJson = home-manager.lib.hm.dag.entryAfter ["claudeCodeSettings"] ''
        $DRY_RUN_CMD ${mergeGlobalClaudeJsonScript}
      '';
      # Merge Nix-declared per-project overlays into each project's
      # .claude/settings.local.json. Used for machine-specific paths
      # (e.g. sshfs mounts) that don't belong in committed settings.json.
      home.activation.claudeCodeProjectSettings = home-manager.lib.hm.dag.entryAfter ["claudeCodeGlobalJson" "linkGeneration"] ''
        $DRY_RUN_CMD ${mergeProjectSettingsScript}
      '';
      # Drop the HA marker files (.mcp.json + CLAUDE.md) onto the /mnt/haos CIFS
      # share so working there auto-loads HA mode + the homeassistant MCP.
      home.activation.claudeCodeHaosMarkers = home-manager.lib.hm.dag.entryAfter ["claudeCodeProjectSettings"] ''
        $DRY_RUN_CMD ${mergeHaosMarkersScript}
      '';
      programs.claude-code = {
        enable = true;
        # Language servers for Claude's LSP tool (go to definition, find
        # references, diagnostics after an edit). Home Manager puts them in a
        # plugin it passes with --plugin-dir. Same servers opencode uses.
        lspServers = {
          nix = {
            command = lib.getExe pkgs.nil;
            extensionToLanguage.".nix" = "nix";
          };
          bash = {
            command = lib.getExe pkgs.bash-language-server;
            args = ["start"];
            extensionToLanguage = {
              ".sh" = "shellscript";
              ".bash" = "shellscript";
            };
          };
          python = {
            command = lib.getExe' pkgs.pyright "pyright-langserver";
            args = ["--stdio"];
            extensionToLanguage.".py" = "python";
          };
          yaml = {
            command = lib.getExe pkgs.yaml-language-server;
            args = ["--stdio"];
            extensionToLanguage = {
              ".yaml" = "yaml";
              ".yml" = "yaml";
            };
          };
        };
      };
      # The Linux sandbox's two helpers (macOS needs none).
      home.packages = lib.optionals (!isDarwin) [pkgs.bubblewrap pkgs.socat];
    };
  };
}
