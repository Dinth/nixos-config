{
  config,
  lib,
  pkgs,
  machineType ? "",
  ...
}: let
  primaryUsername = config.primaryUser.name;
  # Kernel modules nothing here uses; see boot.extraModprobeConfig below.
  unusedKernelModules = [
    # Obscure network protocols
    "ax25"
    "netrom"
    "rose"
    # Obscure filesystems
    "adfs"
    "affs"
    "bfs"
    "befs"
    "cramfs"
    "efs"
    "exofs"
    "freevxfs"
    "gfs2"
    "hfs"
    "hpfs"
    "jfs"
    "minix"
    "nilfs2"
    "omfs"
    "qnx4"
    "qnx6"
    "sysv"
    "ufs"
    # Network/Other
    "ksmbd"
    "tipc"
    "sctp"
    "dccp"
    "rds"
  ];
  rpFilter =
    if config.tailscale.enable or false
    then 2
    else 1;

  # Audit watch on the config repo (a flake setup: the real config lives in
  # the user's checkout, not /etc/nixos). Kept out of security.audit.rules
  # because the file loader (`auditctl -R`) is all-or-nothing, and a `dir=`
  # watch on a directory that does not exist -- a host without the checkout,
  # e.g. r230 -- fails with ENOENT and would take every later rule with it.
  # audit-rules-nixos loads these afterwards as optional ExecStartPost lines.
  repoWatchRules = map (arch: "-a always,exit -F arch=${arch} -F dir=${config.primaryUser.repoPath}/ -F perm=wa -F key=nixos-config") ["b64" "b32"];

  # ─── Shared AppArmor deny rules ──────────────────────────────────────
  # `deny` wins over `allow` when both match the same path, so these
  # blocks turn a permissive `/** rwlkmix,` allow into a blocklist.
  #
  # Block 1: things no application ever has a legitimate reason to read.
  # Credentials, ragenix secrets, NAS/HAOS mounts, /etc/shadow, the
  # NixOS source tree (contains SSH pubkeys, hostnames, MQTT URLs).
  #
  # A plain `deny` is silent: the access fails and nothing is logged, so the
  # desktop notifier (apparmor-notify below) never hears of it. The credential
  # rules are therefore `audit deny` — an app reaching for ~/.ssh or a ragenix
  # secret is exactly the event worth a log line and a notification. /mnt and
  # /etc/nixos stay silent: they are broad, and scanned for harmless reasons.
  #
  # A `deny` can't be carved back open by a later allow, so the few exceptions
  # an app genuinely needs are taken out of the block itself:
  #   - readableSecrets: ragenix secret names the app reads by design (Chrome's
  #     cloud-management enrolment token is a symlink into /run/agenix).
  #   - allow1Password: the browser bridge 1Password-BrowserSupport is exec'd
  #     by the browser and inherits its profile (`ix`), so denying 1Password's
  #     data dirs there would deny them to the bridge as well.
  #   - allowClaude: same story for Claude Code's browser bridge, a native
  #     messaging host under ~/.claude that Chrome starts.
  #   - gameLibrary: a directory under /mnt the game launchers install from
  #     (the GOG installers on the NAS). The rest of /mnt stays denied.
  apparmorDenySecrets = {
    readableSecrets ? [],
    allow1Password ? false,
    allowClaude ? false,
    gameLibrary ? null,
  }: let
    # agenix decrypts each secret to <secretsMountPoint>/<generation>/<name>
    # and points /run/agenix/<name> at it with a symlink. AppArmor mediates
    # the resolved path, so a per-secret exception has to name the real
    # location; listing every other secret keeps the deny exhaustive.
    deniedSecrets = lib.filter (name: !(lib.elem name readableSecrets)) (lib.attrNames config.age.secrets);
    secretRules =
      if readableSecrets == []
      then ''
        audit deny /run/agenix/** rwx,
        audit deny ${config.age.secretsMountPoint}/** rwx,
      ''
      else
        ''
          audit deny ${config.age.secretsMountPoint}/*/ r,
        ''
        + lib.concatMapStrings (name: ''
          audit deny "${config.age.secretsMountPoint}/*/${name}" rwx,
        '')
        deniedSecrets;
  in
    ''
      audit deny @{HOME}/.ssh/** rwx,
      audit deny @{HOME}/.ssh/ rwx,
      audit deny @{HOME}/.gnupg/** rwx,
      audit deny @{HOME}/.gnupg/ rwx,
      audit deny @{HOME}/.config/git/** rwx,
      audit deny @{HOME}/.gitconfig rwx,
    ''
    + lib.optionalString (!allow1Password) ''
      audit deny @{HOME}/.config/1Password/** rwx,
      audit deny @{HOME}/.local/share/1Password/** rwx,
    ''
    + lib.optionalString (!allowClaude) ''
      audit deny @{HOME}/.claude/** rwx,
      audit deny @{HOME}/.claude.json rwx,
    ''
    + ''
      audit deny @{HOME}/.local/share/kwalletd/** rwx,
      audit deny @{HOME}/.local/share/keyrings/** rwx,
      audit deny ${config.primaryUser.repoPath}/secrets/** rwx,
      # Tokens and logins kept outside the usual key stores: GitHub CLI,
      # opencode (auth.json and the deployed knowledge files), the pam_u2f
      # key handles, weechat's server passwords and logs, shell history.
      audit deny @{HOME}/.config/gh/** rwx,
      audit deny @{HOME}/.local/share/opencode/** rwx,
      audit deny @{HOME}/.config/opencode/** rwx,
      audit deny @{HOME}/.config/Yubico/** rwx,
      audit deny @{HOME}/.weechat/** rwx,
      audit deny @{HOME}/.config/weechat/** rwx,
      audit deny @{HOME}/.local/share/weechat/** rwx,
      audit deny @{HOME}/.local/share/zsh/** rwx,
      audit deny @{HOME}/.zsh_history rwx,
      audit deny @{HOME}/.bash_history rwx,
      # Agent sockets. Denying the key files is not enough while an agent
      # holding the unlocked keys will sign for anyone who can connect to its
      # socket; connecting needs write access to the socket path.
      audit deny /run/user/*/ssh-agent rw,
      audit deny /run/user/*/gnupg/** rw,
      audit deny /run/user/*/keyring/** rw,
      audit deny @{HOME}/.1password/agent.sock rw,
    ''
    + secretRules
    + (
      if gameLibrary == null
      then "deny /mnt/** rwx,\n"
      else apparmorDenyTreeExcept "/mnt" gameLibrary
    )
    + ''
      audit deny /etc/shadow rwx,
      deny /etc/nixos/** rwx,
    '';

  # Deny everything under `root` except the subtree `keep`. AppArmor has no
  # "all but this" and a deny cannot be re-opened, so this spells the
  # exception out one character at a time: for /mnt and /mnt/omv/Games it
  # emits /mnt/[^o]**, /mnt/o[^m]**, /mnt/om[^v]**, /mnt/omv[^/]**, … and
  # finally /mnt/omv/Games[^/]**. A path survives only if it is a prefix of
  # `keep` or lies below it. Falls back to denying all of `root` when `keep`
  # is elsewhere or has characters that are special inside a [...] class.
  apparmorDenyTreeExcept = root: keep: let
    rel = lib.removePrefix "${root}/" keep;
    safe = lib.hasPrefix "${root}/" keep && !(lib.hasSuffix "/" rel) && builtins.match "[A-Za-z0-9_./-]+" rel != null;
    rule = prefix: char: "deny ${root}/${prefix}[^${char}]** rwx,\n";
  in
    if !safe
    then "deny ${root}/** rwx,\n"
    else
      lib.concatStrings (lib.imap0 (i: char: rule (lib.substring 0 i rel) char) (lib.stringToCharacters rel))
      + rule rel "/";

  # Where the game launchers read installers from (modules/system/gaming).
  gameLibrary = config.gaming.engines.gogLibrary or null;

  # Block 2: other browsers' profile dirs. Skipped in google-chrome's
  # own profile (it obviously needs to read its own data).
  apparmorDenyOtherBrowsers = ''
    deny @{HOME}/.config/chromium/** rwx,
    deny @{HOME}/.config/BraveSoftware/** rwx,
    deny @{HOME}/.config/vivaldi/** rwx,
    deny @{HOME}/.config/microsoft-edge/** rwx,
    deny @{HOME}/.mozilla/** rwx,
  '';

  # Block 3: Chrome's session/cookies/login-data dir. Used by every
  # profile EXCEPT chrome itself (cookie-theft is the main attack we
  # care about — games or random Electron apps reading Chrome's DB).
  apparmorDenyChrome = ''
    deny @{HOME}/.config/google-chrome/** rwx,
    deny @{HOME}/.cache/google-chrome/** rwx,
  '';

  # The permissive allow base. Anything not explicitly denied above is
  # allowed: full filesystem, network, capabilities, IPC, mounts.
  # Profiles using this become "blocklist" rather than "allowlist".
  #
  # Every profile using it also carries the mediate_deleted flag. Qt (and
  # glibc tooling) writes files as an unnamed O_TMPFILE and then linkat()s
  # it into place; without the flag AppArmor cannot name the unlinked
  # source ("Failed name lookup - deleted entry"), so /** never matches and
  # the link is denied. Children inherit the profile via ix, so a link
  # clicked in Discord ran kde-open under it, which could neither write its
  # ksycoca cache nor create its KIO worker socket ("Can not create a socket
  # for launching a KIO worker for protocol 'https'").
  #
  # No `change_profile`: a bare one lets the process switch itself to any
  # profile, `unconfined` included (aa-exec -p unconfined), which turns the
  # whole blocklist off. Nothing confined here asks for it — the Chrome and
  # Electron sandboxes use namespaces and seccomp, not AppArmor transitions —
  # and a refused attempt is logged.
  #
  # Known limit, not fixable in a blocklist: mount + userns + capability have
  # to stay (bubblewrap, the Chrome sandbox), and a process holding them can
  # bind-mount a denied directory to another path, where these path-based
  # rules no longer match. The denies stop programs that read well-known
  # paths, not ones written to get around AppArmor.
  apparmorPermissiveBase = ''
    /** rwlkmix,
    / rwlkmix,

    network,
    capability,
    signal,
    unix,
    dbus,
    mount,
    umount,
    pivot_root,
    ptrace,
    userns,
    mqueue,
    io_uring,
  '';
in {
  boot = {
    blacklistedKernelModules = unusedKernelModules;
    # `blacklist` only stops a module being loaded automatically for a device
    # or alias; a protocol module such as sctp or rds is still loaded on
    # demand when any user opens a socket of that family. An `install` line
    # makes every load attempt run `false` instead.
    extraModprobeConfig = lib.concatMapStrings (name: "install ${name} ${pkgs.coreutils}/bin/false\n") unusedKernelModules;
    kernel.sysctl = {
      "kernel.kptr_restrict" = 2;
      "kernel.dmesg_restrict" = 1;
      # 1 (the kernel default), not 2. Level 1 still stops a same-uid process
      # from attaching to anything that isn't its own descendant (browser,
      # ssh-agent, gpg-agent, KWallet). Level 2 makes ptrace CAP_SYS_PTRACE-only
      # and ignores PR_SET_PTRACER, which Wine relies on: every Wine process
      # names wineserver as its tracer, and wineserver needs /proc/<pid>/mem and
      # PTRACE_ATTACH on them. Under 2, Proton games can die within a second
      # (Space Marine MCE from EGS via Lutris). It also breaks gdb, strace -p
      # and DrKonqi backtraces.
      "kernel.yama.ptrace_scope" = 1;
      "net.ipv4.conf.all.log_martians" = 1;
      "net.ipv4.icmp_echo_ignore_broadcasts" = 1;
      "kernel.unprivileged_bpf_disabled" = 1;
      "net.core.bpf_jit_harden" = 2;
      # Only root may trigger loading of a TTY line-discipline module (a
      # recurring source of kernel bugs reachable by any user with a terminal).
      "dev.tty.ldisc_autoload" = 0;
      # userfaultfd handling of kernel-mode faults only for privileged
      # processes. Already the kernel default; pinned so it stays that way.
      "vm.unprivileged_userfaultfd" = 0;
      # No kernel.ftrace_enabled = 0: on this kernel (7.x, DYNAMIC_FTRACE) the
      # write returns EOPNOTSUPP, so it never applied and only failed
      # systemd-sysctl.service, making every switch exit 4.
      # Block kexec — stops loading a replacement kernel at runtime, closing a
      # path that bypasses Secure Boot / signed-kernel guarantees. One-way latch.
      "kernel.kexec_load_disabled" = 1;
      # Deny unprivileged access to perf_event_open (kernel-info leak / attack
      # surface). Level 3 is the hardened-kernel max; treated as 2 on mainline.
      "kernel.perf_event_paranoid" = 3;
      # ── Network hardening (IPv4; IPv6 is disabled below) ──────────────
      # Reverse-path filtering: drop spoofed source addresses. Strict (1)
      # except on Tailscale hosts: with an exit node or a subnet route in use,
      # replies arrive on an interface other than the one the kernel would
      # route back through, and strict mode drops them. Loose (2) still drops
      # sources with no route at all, and is what Tailscale asks for.
      "net.ipv4.conf.all.rp_filter" = rpFilter;
      "net.ipv4.conf.default.rp_filter" = rpFilter;
      # Ignore ICMP redirects — a MITM can't reroute our traffic.
      "net.ipv4.conf.all.accept_redirects" = 0;
      "net.ipv4.conf.default.accept_redirects" = 0;
      "net.ipv4.conf.all.secure_redirects" = 0;
      "net.ipv4.conf.default.secure_redirects" = 0;
      # We are not a router — never send ICMP redirects.
      "net.ipv4.conf.all.send_redirects" = 0;
      "net.ipv4.conf.default.send_redirects" = 0;
      # Reject source-routed packets (classic spoofing vector).
      "net.ipv4.conf.all.accept_source_route" = 0;
      "net.ipv4.conf.default.accept_source_route" = 0;
      # Disable IPv6 per-interface rather than ipv6.disable=1 — the kernel
      # param removes AF_INET6 entirely, breaking services that bind [::] (e.g. periphery, dhcpcd)
      "net.ipv6.conf.all.disable_ipv6" = 1;
      "net.ipv6.conf.default.disable_ipv6" = 1;
    };
    # NOTE: there is no `audit_backlog_wait_time` kernel command-line
    # parameter — the kernel only accepts `audit=` and `audit_backlog_limit=`
    # (both set for us by security.audit.{enable,backlogLimit}). Passing it
    # here got it logged as "Unknown kernel command line parameters" and
    # handed to userspace as an env var, leaving backlog_wait_time at its
    # 60000 (60s) default. It is set at runtime as the first audit rule below.
    tmp = {
      useTmpfs = true;
      tmpfsSize = "50%";
      cleanOnBoot = true;
    };
  };
  environment.systemPackages = with pkgs; [
    doas-sudo-shim
    lynis # vulnerability scanner
    clamav # AV scanner
    vulnix # Nix derivations vulnerability scanner
    #    aide
  ];
  # Upstream nixpkgs bug: apparmor-utils declares pythonPath = [notify2 psutil
  # libapparmor] but omits tkinter, while aa-notify (4.1.x) imports
  # apparmor.gui unconditionally at import time — and apparmor/gui.py does
  # `import tkinter`. So aa-notify dies with ModuleNotFoundError: No module
  # named '_tkinter' before parsing a single argument. Applied as an overlay
  # rather than only in the unit's ExecStart so an interactive `aa-notify`
  # works too.
  nixpkgs.overlays = [
    (_final: prev: {
      apparmor-utils = prev.apparmor-utils.overrideAttrs (old: {
        pythonPath = (old.pythonPath or []) ++ [prev.python3Packages.tkinter];
      });
    })
  ];
  services.journald.settings.Journal = {
    SystemMaxFileSize = "200M";
    SystemMaxUse = "2G";
    MaxFileSec = "1day";
    MaxRetentionSec = "7day";
  };
  security = {
    audit = {
      enable = true;
      # Queue depth for records the kernel has generated but auditd has not
      # drained yet. 8192 was being overrun: `auditctl -s` reported a growing
      # `lost` counter and the kernel logged "audit: rate limit exceeded".
      backlogLimit = 32768;
      # Records/second ceiling, enforced by the kernel. This was 200, which is
      # below what this host actually produces (execve bursts during a
      # nixos-rebuild alone exceed it), so the kernel was silently dropping
      # audit records — holes in the log exactly when it matters most. 0 =
      # unlimited; overflow protection is backlogLimit plus the -f 1 below.
      rateLimit = 0;
      rules =
        [
          # Never let a full backlog block the syscall that generated the
          # record: the 60000 (60 s) default would let a stalled auditd freeze
          # userspace. auditctl takes it as a rules-file line; there is no
          # kernel command-line equivalent (see the NOTE above boot.tmp).
          "--backlog_wait_time 0"

          # ── Exclusions ────────────────────────────────────────────────
          # Standalone record types that are pure volume here. These work:
          # a post-fix `ausearch` over the log shows none of them landing.
          "-a always,exclude -F msgtype=SERVICE_START"
          "-a always,exclude -F msgtype=SERVICE_STOP"
          "-a always,exclude -F msgtype=BPF"
          # Docker generates these constantly (iptables/netfilter changes, network setup)
          "-a always,exclude -F msgtype=NETFILTER_CFG"
          "-a always,exclude -F msgtype=NETFILTER_PKT"
          # PROCTITLE stays excluded: it is a hex-encoded copy of the command
          # line attached to *every* syscall event, and for the execve rules
          # below the EXECVE record already carries argv.
          "-a always,exclude -F msgtype=PROCTITLE"
          #
          # PATH and CWD are deliberately NOT excluded. They used to be, which
          # quietly defeated every file rule in this list: PATH is the ancillary
          # record naming the file a syscall touched, and CWD resolves relative
          # paths. Without them a `-F dir=`/`-F path=` rule still fires, but the
          # resulting SYSCALL record says only "a write-open happened" with no
          # filename — the one fact the rule exists to capture. They are the
          # payload of a file watch, not overhead.

          # File rules carry no -S list on purpose. `-F perm=wa` already limits
          # a rule to the syscalls that write or change attributes, and the
          # earlier `-S openat,openat2` cut that down to opens only. Nothing
          # here is edited in place: /etc/passwd, group and shadow are written
          # to a temporary file and renamed over, and most of /etc is symlinks
          # that are replaced, so rename, unlink, link, chmod and chown are the
          # calls that matter, and none of them was recorded.

          # AppArmor configuration changes
          "-a always,exit -F arch=b64 -F dir=/etc/apparmor.d/ -F perm=wa -F key=apparmor_changes"
          "-a always,exit -F arch=b32 -F dir=/etc/apparmor.d/ -F perm=wa -F key=apparmor_changes"

          # Kernel module loading and unloading
          "-a always,exit -F arch=b64 -S init_module,finit_module -F key=module_insertion"
          "-a always,exit -F arch=b32 -S init_module,finit_module -F key=module_insertion"
          "-a always,exit -F arch=b64 -S delete_module -F key=module_removal"
          "-a always,exit -F arch=b32 -S delete_module -F key=module_removal"

          # Privilege escalation monitoring
          "-a always,exit -F arch=b64 -S execve,execveat -C auid!=euid -F auid!=unset -F euid=0 -F key=privesc_execve"
          "-a always,exit -F arch=b32 -S execve,execveat -C auid!=euid -F auid!=unset -F euid=0 -F key=privesc_execve"

          # NixOS configuration changes: see repoWatchRules -- they are loaded
          # separately, as optional rules, by audit-rules-nixos below.

          # The whole generated /etc. Most files under /etc are symlinks into
          # /etc/static, itself a symlink to the store that activation swaps on
          # every switch, so one watch on that link records each change of
          # system configuration (and anything else that repoints it).
          "-a always,exit -F arch=b64 -F path=/etc/static -F perm=wa -F key=etc_static"
          "-a always,exit -F arch=b32 -F path=/etc/static -F perm=wa -F key=etc_static"

          # Identity files monitoring
          "-a always,exit -F arch=b64 -F path=/etc/passwd -F perm=wa -F key=identity"
          "-a always,exit -F arch=b32 -F path=/etc/passwd -F perm=wa -F key=identity"
          "-a always,exit -F arch=b64 -F path=/etc/group -F perm=wa -F key=identity"
          "-a always,exit -F arch=b32 -F path=/etc/group -F perm=wa -F key=identity"
          "-a always,exit -F arch=b64 -F path=/etc/shadow -F perm=wa -F key=identity"
          "-a always,exit -F arch=b32 -F path=/etc/shadow -F perm=wa -F key=identity"

          # Privileged command execution. Watches the binary the setuid
          # wrapper execs (security.wrappers.doas.source, a store path), not
          # /run/wrappers/bin/doas: the rules load before /run/wrappers exists,
          # so that path was rejected with ENOENT on every boot (and hidden by
          # the old per-rule `|| true` loader), and each switch recreates the
          # wrappers in a fresh /run/wrappers/wrappers.* dir, which would leave
          # a path watch on the old one. Every doas run passes through this
          # execve with euid 0, so nothing is lost.
        ]
        ++ lib.optionals config.security.doas.enable [
          "-a always,exit -F arch=b64 -S execve,execveat -F path=${config.security.wrappers.doas.source} -F key=privileged"
          "-a always,exit -F arch=b32 -S execve,execveat -F path=${config.security.wrappers.doas.source} -F key=privileged"
        ]
        ++ [
          # Network configuration changes
          "-a always,exit -F arch=b64 -F path=/etc/hosts -F perm=wa -F key=network_modifications"
          "-a always,exit -F arch=b32 -F path=/etc/hosts -F perm=wa -F key=network_modifications"
          "-a always,exit -F arch=b64 -F path=/etc/resolv.conf -F perm=wa -F key=network_modifications"
          "-a always,exit -F arch=b32 -F path=/etc/resolv.conf -F perm=wa -F key=network_modifications"

          # Privilege configuration changes
          "-a always,exit -F arch=b64 -F path=/etc/doas.conf -F perm=wa -F key=privileged_modifications"
          "-a always,exit -F arch=b32 -F path=/etc/doas.conf -F perm=wa -F key=privileged_modifications"

          # SSH configuration changes
          "-a always,exit -F arch=b64 -F path=/etc/ssh/sshd_config -F perm=wa -F key=sshd_config"
          "-a always,exit -F arch=b32 -F path=/etc/ssh/sshd_config -F perm=wa -F key=sshd_config"
        ];
    };
    auditd = {
      enable = true;
      # The NixOS module only defaults space_left/admin_space_left, and
      # auditd's own default is num_logs = 0, i.e. *no rotation at all*.
      # /var/log/audit/audit.log had therefore been growing as a single file
      # since January. Cap and rotate it.
      settings = {
        max_log_file = 64; # MiB per file
        max_log_file_action = "rotate";
        num_logs = 8; # → 512 MiB ceiling for the whole audit trail
        # Percentages, not the module's absolute-MiB defaults (75/50 MiB on a
        # 3.6T root means "warn once the disk is already full").
        space_left = "5%";
        space_left_action = "syslog";
        admin_space_left = "2%";
        admin_space_left_action = "syslog";
        # Default here is SUSPEND, which stops audit logging and needs a manual
        # restart. Rotate instead: losing the oldest log beats losing the newest.
        disk_full_action = "rotate";
        # auditd recreates audit.log on every rotation as root:root 0600,
        # which would undo the systemd.tmpfiles rules below (they only run at
        # boot) and break the user-session aa-notify that tails this file.
        # A group of its own rather than wheel: the trail holds every
        # privileged command line, and wheel is "may use doas", not "may read
        # the audit log".
        log_group = "auditlog";
      };
    };
    apparmor = {
      enable = true;
      killUnconfinedConfinables = false;
      packages = with pkgs; [apparmor-utils apparmor-profiles];
      policies = {
        # ── Deny-only permissive profiles ────────────────────────────
        # These all use the same pattern:
        #   1. allow practically everything (`/** rwlkmix`, full network,
        #      capabilities, IPC, mounts) so we don't break the app
        #   2. explicitly `deny` paths the app never needs — credentials,
        #      ragenix secrets, server mounts, browser session data,
        #      /etc/shadow, the NixOS source tree
        # Safe to start in `enforce` because we're not introducing any
        # restriction the app was already hitting; we're only blocking
        # paths it had no business reading in the first place.

        # Google Chrome — keep access to its own ~/.config/google-chrome
        #
        # Attached by store glob, like the electron/discord profiles, not by
        # ${pkgs.google-chrome}: the installed Chrome is an override
        # (commandLineArgs, modules/apps/google-chrome), i.e. a different store
        # path, so the interpolated one was never executed and Chrome ran
        # unconfined. Interpolating it also pulled that unused 1.5 GiB Chrome
        # closure into every host, headless r230 included. Matches the ELF the
        # wrapper scripts exec; its children inherit via `ix`.
        #
        # attach_disconnected: Chrome's network service runs in its own mount
        # namespace, where the nscd socket it opens for host lookups is a
        # "disconnected path" (run/nscd/socket, no leading /) that /** never
        # matches. Without the flag those lookups were denied and WebRTC logged
        # "Failed to resolve address for stun.l.google.com, errorcode -105".
        "google-chrome" = lib.mkIf config.graphical.enable {
          state = "enforce";
          profile = ''
            abi <abi/4.0>,
            include <tunables/global>
            /nix/store/*-google-chrome-*/share/google/chrome/chrome flags=(enforce, attach_disconnected, mediate_deleted) {
              ${apparmorPermissiveBase}
              ${apparmorDenySecrets {
              readableSecrets = ["chrome-enrolment"];
              allow1Password = true;
              allowClaude = true;
            }}
              ${apparmorDenyOtherBrowsers}
            }
          '';
        };

        # Electron apps via pkgs.electron (Signal-desktop, etc.) —
        # deny google-chrome's session data as well as other browsers.
        "electron-common" = {
          state = "enforce";
          profile = ''
            abi <abi/4.0>,
            include <tunables/global>
            /nix/store/*-electron-unwrapped-*/libexec/electron/electron flags=(enforce, mediate_deleted) {
              ${apparmorPermissiveBase}
              ${apparmorDenySecrets {}}
              ${apparmorDenyOtherBrowsers}
              ${apparmorDenyChrome}
            }
          '';
        };

        # Discord — bundles its own Electron at opt/Discord/.Discord-wrapped
        #
        # attach_disconnected: since 26.11 (1.0.168) nixpkgs runs Discord in a
        # buildFHSEnv bwrap sandbox. Inside it the inherited stdin /dev/null and
        # the D-Bus sockets are "disconnected paths" that /** never matches;
        # node's startup fstat of fd 0 is then denied and Discord aborts
        # (exit 134) before showing a window.
        "discord" = {
          state = "enforce";
          profile = ''
            abi <abi/4.0>,
            include <tunables/global>
            /nix/store/*-discord-*/opt/Discord/.Discord-wrapped flags=(enforce, attach_disconnected, mediate_deleted) {
              ${apparmorPermissiveBase}
              ${apparmorDenySecrets {}}
              ${apparmorDenyOtherBrowsers}
              ${apparmorDenyChrome}
            }
          '';
        };

        # Games — Steam, Lutris, Wine (incl. Proton via ix-inherit),
        # gamescope, Heroic. Anti-cheat (EAC / BattlEye on Linux) checks
        # ptrace_scope and /proc tampering, not AppArmor state, so a
        # deny-only profile is safe to enforce here. Steam Runtime uses
        # bubblewrap which needs `mount`/`pivot_root` — both granted in
        # the permissive base.
        #
        # attach_disconnected: Lutris's FHS bwrap → umu-run → pressure-vessel
        # nests bwrap, and inside the inner namespace /proc/<pid>/uid_map is a
        # "disconnected path" that /** never matches — without the flag bwrap
        # dies with "setting up uid map: Permission denied".
        #
        # /mnt is denied except the GOG installer directory on the NAS
        # (gameLibrary), which Lutris, Heroic and Wine install from.
        #
        # `ix` on `/** rwlkmix` makes child processes (Proton, game .exe
        # under Wine, Steam Runtime helpers) inherit this profile, so we
        # don't need to enumerate every game binary.
        "games" = {
          state = "enforce";
          profile = ''
            abi <abi/4.0>,
            include <tunables/global>

            profile games-steam /nix/store/*-steam-*/bin/steam flags=(enforce, attach_disconnected, mediate_deleted) {
              ${apparmorPermissiveBase}
              ${apparmorDenySecrets {inherit gameLibrary;}}
              ${apparmorDenyOtherBrowsers}
              ${apparmorDenyChrome}
            }

            profile games-lutris /nix/store/*-lutris-*/bin/lutris flags=(enforce, attach_disconnected, mediate_deleted) {
              ${apparmorPermissiveBase}
              ${apparmorDenySecrets {inherit gameLibrary;}}
              ${apparmorDenyOtherBrowsers}
              ${apparmorDenyChrome}
            }

            profile games-wine /nix/store/*-wine-*/bin/wine flags=(enforce, attach_disconnected, mediate_deleted) {
              ${apparmorPermissiveBase}
              ${apparmorDenySecrets {inherit gameLibrary;}}
              ${apparmorDenyOtherBrowsers}
              ${apparmorDenyChrome}
            }

            profile games-wine64 /nix/store/*-wine-*/bin/wine64 flags=(enforce, attach_disconnected, mediate_deleted) {
              ${apparmorPermissiveBase}
              ${apparmorDenySecrets {inherit gameLibrary;}}
              ${apparmorDenyOtherBrowsers}
              ${apparmorDenyChrome}
            }

            profile games-wineserver /nix/store/*-wine-*/bin/wineserver flags=(enforce, attach_disconnected, mediate_deleted) {
              ${apparmorPermissiveBase}
              ${apparmorDenySecrets {inherit gameLibrary;}}
              ${apparmorDenyOtherBrowsers}
              ${apparmorDenyChrome}
            }

            profile games-gamescope /nix/store/*-gamescope-*/bin/gamescope flags=(enforce, attach_disconnected, mediate_deleted) {
              ${apparmorPermissiveBase}
              ${apparmorDenySecrets {inherit gameLibrary;}}
              ${apparmorDenyOtherBrowsers}
              ${apparmorDenyChrome}
            }

            profile games-heroic /nix/store/*-heroic-unwrapped-*/bin/heroic flags=(enforce, attach_disconnected, mediate_deleted) {
              ${apparmorPermissiveBase}
              ${apparmorDenySecrets {inherit gameLibrary;}}
              ${apparmorDenyOtherBrowsers}
              ${apparmorDenyChrome}
            }
          '';
        };

        # clamonacc - runs as root, should be restricted
        # attach_disconnected is required for fanotify-based scanning
        "clamav-clamonacc" = {
          state = "enforce";
          profile = ''
            abi <abi/4.0>,
            include <tunables/global>
            ${lib.getBin pkgs.clamav}/bin/clamonacc flags=(attach_disconnected) {
              include <abstractions/base>
              include <abstractions/nameservice>

              capability sys_admin,      # fanotify
              capability dac_read_search, # read all files

              /nix/store/** r,
              /nix/store/*/lib/** mr,
              /nix/store/*/bin/** rix,

              # ClamAV operational paths
              /var/lib/clamav/** r,
              /var/lib/quarantine/ rw,
              /var/lib/quarantine/** rw,
              /var/log/clamav/** rw,
              /run/clamav/** rw,
              /etc/clamav/** r,

              # Read access for scanning. `/ r,` is required separately —
              # `/** r,` does not match the root directory itself, and clamonacc
              # opens an FD on / to anchor *at() syscalls during quarantine moves.
              / r,
              /** r,

              # Deny sensitive modifications
              deny /etc/** w,
              deny /boot/** w,
              deny /nix/** w,
            }
          '';
        };
      };
    };
    sudo.enable = false;
    doas = {
      enable = true;
      extraRules = [
        {
          users = [primaryUsername];
          persist = true;
          keepEnv = true;
          # keepEnv also kept HOME (and XDG_*_HOME), so `doas nix …` /
          # `doas nixos-rebuild` ran as root but wrote root-owned files into
          # ~/.cache/nix, breaking the user's own nix with "attempt to write a
          # readonly database". Give root its own home and cache dirs.
          setEnv = ["HOME=/root" "-XDG_CACHE_HOME" "-XDG_CONFIG_HOME" "-XDG_DATA_HOME" "-XDG_STATE_HOME"];
        }
      ];
    };
  };
  # Readers of /var/log/audit (see security.auditd.settings.log_group).
  users.groups.auditlog.members = [primaryUsername];
  # Firejail for ad-hoc sandboxing (e.g., firejail --private ./untrusted-binary)
  # No wrapped binaries - AppArmor handles everyday apps. It is a setuid-root
  # binary, so it stays off the server, where nothing untrusted is run by hand.
  programs.firejail.enable = machineType != "server";
  systemd = {
    # Where audit records go, on purpose: auditd's /var/log/audit/audit.log is
    # the local trail (ausearch, aa-notify), and Alloy ships that file to
    # Loki as job="audit" for the off-box copy (modules/services/alloy).
    # journald's own copy through this socket only duplicated them and ate
    # into the 2G journal cap, pushing ordinary logs out before 7 days.
    sockets.systemd-journald-audit.enable = false;
    # Allow the auditlog group to read audit logs, so the user-session
    # aa-notify can tail them. These only run at boot and auditd rewrites the
    # log's ownership when it starts and on every rotation, so they are the
    # belt to `security.auditd.settings.log_group = "auditlog"`'s braces.
    tmpfiles.rules = [
      "d /var/log/audit 0750 root auditlog - -"
      "f /var/log/audit/audit.log 0640 root auditlog - -"
      # lynis-scan writes --report-file here; without the dir the weekly
      # report is silently lost (the service redirects output to /dev/null).
      "d /var/log/lynis 0750 root wheel - -"
    ];
    user.services.apparmor-notify = {
      description = "AppArmor Desktop Notifications";
      enable = true;
      after = ["graphical-session.target"];
      wantedBy = ["graphical-session.target"];
      partOf = ["graphical-session.target"];
      # NB: no ConditionPathExists on the audit log. A user unit cannot order
      # itself after the system-level auditd.service, so the condition was
      # racing it — and a failed condition means "skip", evaluated once, with
      # no retry. That is exactly what happened: the log was unreadable to
      # this user at graphical-session time, the unit was skipped, and it then
      # sat inactive for the entire uptime. Restart=always below turns that
      # same situation into a retry loop that recovers on its own.
      unitConfig.StartLimitIntervalSec = 0; # never give up permanently
      serviceConfig = {
        # -p: poll mode
        # -s 1: show summary
        # -w 5: wait 5 seconds (to group bursts of notifications)
        ExecStart = "${pkgs.apparmor-utils}/bin/aa-notify -p -s 1 -w 5 -f /var/log/audit/audit.log";
        # aa-notify is a forking daemon: notify_about_new_entries() calls
        # os.fork() and the parent immediately os._exit(0), leaving the child
        # to tail the log. Under the default Type=simple systemd sees that
        # parent exit as the service ending — and since it also kills any
        # other running aa-notify by process name on startup, Restart would
        # have torn down and respawned the real daemon every RestartSec
        # forever, even with zero errors.
        Type = "forking";
        # `always`, not `on-failure`: aa-notify also exits 0 in cases we want
        # to recover from (log rotated out from under it, transient read
        # failure). It is a tailer — it should never stay stopped.
        Restart = "always";
        RestartSec = "10s";
      };
    };
    services = {
      # Rules load with upstream's strict `auditctl -R` (#483085, AppArmor
      # rejecting rules, was fixed upstream in 26.11), so a bad rule now fails
      # the unit loudly instead of vanishing. Only the repo watch is optional:
      # the leading `-` lets it fail where the checkout is absent.
      audit-rules-nixos.serviceConfig.ExecStartPost =
        map (rule: "-${lib.getExe' config.security.audit.package "auditctl"} ${rule}") repoWatchRules;
      # nixpkgs' apparmor module writes `profiledir = /var/cache/apparmor/logprof`
      # into logprof.conf, and the same module has apparmor.service create both
      # that directory and its parent via CacheDirectory=, with
      # CacheDirectoryMode=0700. The python tooling resolves profiledir with
      # find_first_dir(), which returns None for a path it cannot reach and
      # then silently falls back to /etc/apparmor.d. On NixOS that tree is an
      # incomplete 38-entry closure (upstream ships 124), so the user-session
      # aa-notify's read_profiles() dies on the first unresolvable include —
      # "tunables/global not found". 0700 root-only is exactly such a path for
      # a unit running as a normal user, so aa-notify never started.
      #
      # An earlier attempt at this set the modes from tmpfiles.rules, which
      # never held: systemd re-applies CacheDirectoryMode over them on every
      # apparmor.service start (and on reload during a switch), so the two
      # fought over the same directories and systemd always won. Override the
      # mode at its source instead — the directories then have one owner.
      #
      # Only the mode is forced, not the CacheDirectory list, so a future
      # upstream change to *which* cache directories exist still applies.
      # These hold compiled policy, which is a build product of the
      # world-readable profiles in /etc/apparmor.d and the store; nothing in
      # them is secret.
      apparmor.serviceConfig.CacheDirectoryMode = lib.mkForce "0755";
      # auditd only reads auditd.conf at startup, and nothing in the unit
      # references that file — so `nixos-rebuild switch` would install a new
      # /etc/audit/auditd.conf while leaving the running daemon on its old
      # in-memory settings indefinitely (observed: rotation and log_group
      # changes not taking effect against an auditd from a 4-day-old boot).
      #
      # This has to be a *reload*, not a restart: upstream's auditd.service
      # sets RefuseManualStop=yes, so systemd will not stop it and a
      # restartTrigger is silently a no-op. Upstream also ships no ExecReload,
      # so supply one — auditd re-reads its config on SIGHUP and records a
      # DAEMON_CONFIG event on success.
      auditd = {
        reloadTriggers = [config.environment.etc."audit/auditd.conf".source];
        serviceConfig.ExecReload = "${pkgs.coreutils}/bin/kill -HUP $MAINPID";
      };
      # Run vulnix daily. The report goes to the journal (`journalctl -u
      # vulnix-scan`), and from there to Loki on the hosts that run Alloy, as
      # unit="vulnix-scan", where it can be searched and alerted on.
      vulnix-scan = {
        # vulnix's NVD cache defaults to ~/.cache/vulnix and ignores
        # XDG_CACHE_HOME, which crashed it on the read-only /root; point it
        # at the systemd-provided CacheDirectory so ProtectHome can stay on.
        script = "${lib.getExe pkgs.vulnix} --system --gc-roots --whitelist ${./vulnix-whitelist.toml} --cache-dir /var/cache/vulnix --verbose";
        serviceConfig = {
          Type = "oneshot";
          User = "root";
          Nice = 5;
          IOSchedulingClass = 2;
          IOSchedulingPriority = 6;
          # vulnix exit codes: 0 = clean, 1 = only whitelisted findings,
          # 2 = vulnerabilities found. All three are successful scans, not
          # service failures — the report is in the journal.
          SuccessExitStatus = [0 1 2];
          # A report is a few thousand lines at once; journald's default rate
          # limit would drop the tail of it.
          LogRateLimitIntervalSec = 0;
          # Sandbox: vulnix only reads the store + gc-roots and talks to the
          # NVD mirror. read-only /home (not full ProtectHome) because
          # --gc-roots follows result symlinks into user checkouts.
          CacheDirectory = "vulnix";
          ProtectSystem = "strict";
          ProtectHome = "read-only";
          PrivateTmp = true;
          NoNewPrivileges = true;
          ProtectKernelModules = true;
          ProtectKernelTunables = true;
          ProtectControlGroups = true;
          RestrictSUIDSGID = true;
          LockPersonality = true;
          RestrictRealtime = true;
        };
        after = ["network-online.target"];
        wants = ["network-online.target"];
      };
      # Run lynis weekly. The audit is printed to the journal, and reaches
      # Loki the same way as vulnix (unit="lynis-scan"); the line to watch is
      # "Hardening index". --quick never waits for a key press, --no-colors
      # keeps escape codes out of the log. The report file stays for
      # `lynis show details <TEST-ID>`.
      lynis-scan = {
        script = "${lib.getExe pkgs.lynis} audit system --quick --no-colors --report-file /var/log/lynis/lynis-report.dat";
        serviceConfig = {
          Type = "oneshot";
          User = "root";
          LogRateLimitIntervalSec = 0;
          # Deliberately NOT filesystem/namespace-sandboxed: lynis audits the
          # real system state (mount options, /tmp perms, home dirs, ...), so
          # ProtectSystem/ProtectHome/PrivateTmp would make it audit the
          # sandbox instead. Only side-effect-free restrictions here.
          NoNewPrivileges = true;
          LockPersonality = true;
          RestrictRealtime = true;
          ProtectClock = true;
        };
      };
    };
    timers = {
      vulnix-scan = {
        wantedBy = ["timers.target"];
        timerConfig = {
          OnCalendar = "daily";
          Persistent = true;
        };
      };
      lynis-scan = {
        wantedBy = ["timers.target"];
        timerConfig = {
          OnCalendar = "Weekly";
          Persistent = true;
        };
      };
    };
  };
}
