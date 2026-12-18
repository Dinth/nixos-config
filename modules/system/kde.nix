{
  config,
  lib,
  pkgs,
  machineType ? "",
  ...
}: let
  inherit (lib) mkIf mkOption mkDefault;
  cfg = config.kde;
  primaryUsername = config.primaryUser.name;
  # One pointer size per host, handed to Plasma (workspace.cursor.size) and to
  # Home Manager (home.pointerCursor.size, i.e. XCURSOR_SIZE for GTK and
  # XWayland clients) alike, so the two cannot drift apart. 24 is Plasma's own
  # default; the tablet's small, dense screen gets a bigger one.
  cursorSize =
    if machineType == "tablet"
    then 36
    else 24;
  # Scale of the host's own display. KWin keeps it per output in
  # ~/.config/kwinoutputconfig.json, a state file it rewrites itself and that
  # plasma-manager has no option for, so a fresh install would get whatever
  # KWin guesses from the panel's DPI. The kde-display-scale service below
  # asks the running KWin for this value at every login instead.
  #
  # kwinrc [Xwayland] Scale is not an input: KWin 6 writes that key itself,
  # from the largest output scale, so X clients follow this value too.
  displayScale =
    if machineType == "tablet"
    then "1.5"
    else "1.25";
  kscreenDoctor = lib.getExe' pkgs.kdePackages.libkscreen "kscreen-doctor";
  # The built-in panel where there is one (the tablet, docked or not),
  # otherwise the primary output (the desktop's monitor). Other screens keep
  # the scale chosen for them in System Settings. Outputs already at the
  # wanted scale are left alone.
  setDisplayScale = pkgs.writeShellScript "kde-display-scale" ''
    set -euo pipefail
    outputs=$(${kscreenDoctor} -j | ${lib.getExe pkgs.jq} -r --argjson want ${displayScale} '
      [.outputs[] | select(.connected and .enabled != false)] as $on
      | [$on[] | select(.name | test("^(eDP|LVDS|DSI)"))] as $panel
      | (if ($panel | length) > 0 then $panel else [$on[] | select(.priority == 1)] end)[]
      | select(.scale != $want)
      | .name
    ')
    for output in $outputs; do
      echo "display scale: setting $output to ${displayScale}"
      ${kscreenDoctor} "output.$output.scale.${displayScale}"
    done
  '';
  hmConfig = config.home-manager.users.${primaryUsername};
  pmStartup = hmConfig.programs.plasma.startup;
  # The panel declared under programs.plasma.panels, packaged as the layout
  # template plasmashell builds its default panel from (see xdg.dataFile
  # below). The script is the one plasma-manager generates, minus its
  # statement that removes every existing panel: at a first start there is
  # none, and "Add Panel > Default Panel" should add a panel, not replace the
  # others.
  #
  # One store directory holding real files, on purpose: KPackage ignores a
  # package file whose resolved path lies outside the package directory
  # (Package::filePath), which is what per-file store links would be.
  panelTemplateId = "org.kde.plasma.desktop.defaultPanel";
  panelTemplate =
    pkgs.runCommand "plasma-declared-panel-template" {
      metadata = builtins.toJSON {
        KPackageStructure = "Plasma/LayoutTemplate";
        KPlugin = {
          Id = panelTemplateId;
          Name = "Default Panel";
          Description = "The panel declared in the NixOS configuration";
        };
        "X-Plasma-ContainmentCategories" = ["panel"];
        "X-Plasma-Shell" = "plasmashell";
      };
      layout = builtins.replaceStrings ["panels().forEach((panel) => panel.remove());"] [""] pmStartup.desktopScript.panels.text;
      passAsFile = ["metadata" "layout"];
    } ''
      mkdir -p $out/contents
      cp "$metadataPath" $out/metadata.json
      cp "$layoutPath" $out/contents/layout.js
    '';
  # Plasma's system monitor widget with two lines of its view changed, linked
  # into the user's data directory below (an applet's package is looked up
  # there before the system's; its C++ plugin stays the installed one).
  #
  # Without it the widgets under programs.plasma.desktop.widgets are empty
  # frames. A widget that a layout script adds with a size, which is how
  # plasma-manager adds desktop widgets, gets its view built before the applet
  # is initialised: Containment::addApplet emits appletAboutToBeAdded, which
  # creates and sizes the view, and only then calls applet->init(). The view
  # reads Plasmoid.faceController right away, and init() is what creates it.
  # The property is declared CONSTANT, so the binding is never evaluated
  # again; null checks alone (tried in March) leave the frame just as empty.
  # Here the view keeps its own reference and fills it in once control is
  # back in the event loop, by which time init() has run. Widgets restored
  # from the layout file or dropped in by hand were never affected.
  # Unchanged in plasma-workspace master as of 2026-12.
  #
  # --replace-fail: a Plasma release that touches these lines fails the build
  # here, so the change is re-read against the new file or dropped.
  systemMonitorApplet =
    pkgs.runCommand "plasma-systemmonitor-applet-late-init" {
      contentItemLine = "contentItem: Plasmoid.faceController.fullRepresentation";
      contentItemFix = ''
        property var faceController: Plasmoid.faceController
        Component.onCompleted: {
            if (!faceController) {
                Qt.callLater(function() {
                    chartFace.faceController = Plasmoid.faceController;
                });
            }
        }
        contentItem: faceController ? faceController.fullRepresentation : null
      '';
      targetLine = "target: Plasmoid.faceController.fullRepresentation";
      targetFix = ''
        target: chartFace.faceController ? chartFace.faceController.fullRepresentation : null
        when: !!chartFace.faceController
      '';
    } ''
      cp -rL ${pkgs.kdePackages.plasma-workspace}/share/plasma/plasmoids/org.kde.plasma.systemmonitor $out
      chmod -R u+w $out
      substituteInPlace $out/contents/ui/FullRepresentation.qml \
        --replace-fail "$contentItemLine" "$contentItemFix" \
        --replace-fail "$targetLine" "$targetFix"
    '';
in {
  options = {
    kde = {
      enable = mkOption {
        type = lib.types.bool;
        default = false;
        description = "Enable full KDE features.";
      };
    };
  };
  config = mkIf cfg.enable {
    # The display manager is set up in modules/apps/plasma-login-manager.
    # accounts-daemon and the Qt 5 integration are the plasma6 module's own
    # defaults.
    services.desktopManager.plasma6.enable = mkDefault true;
    # Parts of the plasma6 module's default set that nothing here uses: Elisa
    # (Haruna, VLC and mpv play media) and the help centre.
    environment.plasma6.excludePackages = [
      pkgs.kdePackages.elisa
      pkgs.kdePackages.khelpcenter
    ];
    # Only what the plasma6 module's default package set and programs.kde-pim
    # below do not already install: Dolphin's plugins, Ark, Gwenview, the KIO
    # workers, thumbnailers, image format plugins and Kontact all come from
    # those. So does the touch keyboard (plasma-keyboard), which kwinrc below
    # switches on for the tablet.
    environment.systemPackages = with pkgs; [
      kdePackages.korganizer
      kdePackages.ktorrent
      kdePackages.kdepim-addons
      kdePackages.kompare
      # Online Accounts in System Settings, used for the Nextcloud account
      # (see services.dbus.packages below). Its sign-in page is QML that
      # imports QtWebEngine, which System Settings only finds if the module is
      # in the system profile.
      kdePackages.kaccounts-providers
      kdePackages.kaccounts-integration
      kdePackages.qtwebengine
      kdePackages.skanlite
      kdePackages.ksshaskpass
      kdePackages.filelight # disk usage visualiser
      kdePackages.kcalc # calculator
      haruna # KDE video player based on mpv
      kdePackages.ksystemlog
      libreoffice-qt
      kdePackages.isoimagewriter
    ];
    # Online Accounts stores every account through signond, which it expects
    # D-Bus to start on demand. Nothing else puts signond's service file where
    # the session bus looks, and adding an account then fails with "The name
    # is not activatable" (nixpkgs#582991).
    #
    # This is the bare daemon: it has the password method the Nextcloud and
    # ownCloud providers use, but not the OAuth plugin a Google account needs
    # (not packaged in nixpkgs), and no KWallet backend, so it keeps secrets
    # in an unencrypted SQLite file under ~/.config/signond.
    services.dbus.packages = [pkgs.kdePackages.signond];
    # No xdg.portal settings: the plasma6 module installs the KDE, GTK and
    # KWallet portals and points xdg-desktop-portal at plasma-workspace's
    # kde-portals.conf. A portals.conf written from here (xdg.portal.config)
    # is found first and replaces that file whole, losing its per-interface
    # lines (Secret=kwallet, Notification=plasmanotify, Settings=kde;gtk).
    programs = {
      partition-manager.enable = true;
      # `enable` is what installs anything at all (Akonadi and the PIM
      # runtime); `kontact` alone is ignored without it.
      kde-pim = {
        enable = true;
        kontact = true;
      };
      kdeconnect.enable = true;
    };
    qt = {
      enable = true;
      platformTheme = "kde";
      # No `style`: qt.style is implemented as QT_STYLE_OVERRIDE, which forces
      # one widget style on every Qt app, those shipping their own included.
      # The KDE platform theme already applies Breeze (or whatever System
      # Settings selects).
    };
    #    security.wrappers = {
    #      kwin_wayland = {
    #        owner = "root";
    #        group = "root";
    #        source = "${lib.getExe' pkgs.kdePackages.kwin "kwin_wayland"}";
    #      };
    #    };
    # Session variables for KDE
    environment.sessionVariables = {
      # QT_QPA_PLATFORMTHEME comes from qt.platformTheme above.
      # Prefer Wayland but fall back to X (xcb) where there is no Wayland
      # socket to connect to, e.g. inside Steam's gamescope session
      # (modules/apps/steam); bare "wayland" hard-fails Qt apps there. Plasma
      # itself has had no X11 session since 6.8.
      QT_QPA_PLATFORM = "wayland;xcb";
      # Let KWin draw server-side window decorations for Qt clients.
      QT_WAYLAND_DISABLE_WINDOWDECORATION = "1";
      # Dropped: QT_STYLE_OVERRIDE (it overrides apps that ship their own
      # style; qt.style above is left unset for the same reason), XDG_SESSION_TYPE /
      # XDG_CURRENT_DESKTOP (set per-session by the display manager — hardcoding
      # them lies to portals/Electron outside Wayland), and NIXOS_OZONE_WL
      # (already set in modules/system/graphical.nix).
    };
    home-manager.users.${primaryUsername} = {
      # Dolphin's Places panel. The file stays a read-only store link on
      # purpose (places added by hand would not survive a rebuild anyway), but
      # it is filled in per host: the home directory comes from the user
      # declaration, and a network place is listed only where that share is
      # mounted (modules/services/network-mounts).
      home.file.".local/share/user-places.xbel".text = let
        mounts = config.services.networkMounts or {};
        mounted = flag: (mounts.enable or false) && flag;
        place = id: path: title: ''
          <bookmark href="file://${path}">
           <title>${title}</title>
           <info>
            <metadata owner="http://freedesktop.org">
             <bookmark:icon name="folder-network"/>
            </metadata>
            <metadata owner="http://www.kde.org">
             <ID>${id}</ID>
            </metadata>
           </info>
          </bookmark>
        '';
      in
        builtins.replaceStrings ["@HOME@" "@NETWORK_PLACES@"] [
          config.users.users.${primaryUsername}.home
          (lib.optionalString (mounted (mounts.smb.vm or false)) (place "1750682635/0" "/mnt/VM" "VM")
            + lib.optionalString (mounted (mounts.smb.haosConfig or false)) (place "1750682635/1" "/mnt/haos" "Home Assistant")
            + lib.optionalString (mounted (mounts.sftp.omv or false)) (place "1751920796/0" "/mnt/omv" "OMV Server"))
        ] (builtins.readFile ./dolphin-places.xbel);

      # mimeapps.list is read-only (graphical.nix), so defaults cannot be
      # chosen from the desktop; declare the everyday ones. Without these the
      # handler is whichever installed app happens to sort first.
      xdg.mimeApps.defaultApplications =
        {
          "application/pdf" = "org.kde.okular.desktop";
          "inode/directory" = "org.kde.dolphin.desktop";
        }
        // lib.genAttrs [
          "image/png"
          "image/jpeg"
          "image/gif"
          "image/webp"
          "image/bmp"
          "image/tiff"
          "image/avif"
          "image/heif"
          "image/svg+xml"
        ] (_: "org.kde.gwenview.desktop")
        // lib.genAttrs [
          "video/mp4"
          "video/x-matroska"
          "video/webm"
          "video/quicktime"
          "video/x-msvideo"
          "video/mpeg"
          # Audio too: with Elisa excluded above, Haruna, VLC and mpv all
          # claim these and none was the default. Vorbis and Opus files are
          # typed by codec, WAV under both its current and its former name.
          "audio/mpeg"
          "audio/flac"
          "audio/ogg"
          "audio/x-vorbis+ogg"
          "audio/x-opus+ogg"
          "audio/mp4"
          "audio/aac"
          "audio/vnd.wave"
          "audio/x-wav"
          "audio/webm"
          "audio/x-matroska"
        ] (_: "org.kde.haruna.desktop");

      # The panel is built by plasmashell itself while it starts, not by a
      # script sent to it over D-Bus after login.
      #
      # plasma-manager's own way is the second: at the first login after every
      # activation it deletes the layout file under the running plasmashell,
      # removes all panels and adds them again. That is a visible rebuild at
      # best, and no panel at all when the script runs too early or stops
      # half way.
      #
      # Instead: a plasmashell that finds no layout file builds its default
      # layout (ShellCorona::loadDefaultLayout). It first creates a desktop
      # for every screen, then runs the Breeze layout script, which loads the
      # layout template org.kde.plasma.desktop.defaultPanel. Templates are
      # looked up in the user's data directory before the system's, so the
      # one linked here is used in place of the stock panel. Should it ever be
      # rejected, Plasma falls back to its stock panel, not to none.
      xdg.dataFile =
        {
          "plasma/layout-templates/${panelTemplateId}".source = panelTemplate;
          # plasma-manager's panel script and its run-after-login wrapper: the
          # template has replaced them. The other desktop scripts (desktop
          # widgets, wallpaper) still run from the autostart entry below.
          "plasma-manager/${pmStartup.scriptsDir}/${toString pmStartup.desktopScript.panels.priority}_desktop_script_panels.sh".enable = false;
          "plasma-manager/${pmStartup.dataDir}/desktop_script_panels.js".enable = false;
        }
        # Only where desktop widgets are declared (desktop.widgets below).
        // lib.optionalAttrs (machineType == "desktop") {
          "plasma/plasmoids/org.kde.plasma.systemmonitor".source = systemMonitorApplet;
        };
      # startplasma sources ~/.config/plasma-workspace/env/*.sh at every login
      # before it starts anything else, so plasmashell always finds no layout
      # file and builds the declared one. Not done at activation (the reset
      # list): that also runs on a rebuild, under a running plasmashell.
      #
      # The run markers of plasma-manager's remaining desktop scripts go with
      # it. Those scripts put the desktop widgets and the wallpaper into the
      # same file, and would otherwise be skipped at a login that follows no
      # activation (log out and in again without a reboot or rebuild).
      xdg.configFile."plasma-workspace/env/reset-plasma-layout.sh".text = ''
        ${lib.getExe' pkgs.coreutils "rm"} -f ${hmConfig.xdg.configHome}/plasma-org.kde.plasma.desktop-appletsrc ${hmConfig.xdg.dataHome}/plasma-manager/last_run_desktop_script_*
      '';

      # Override plasma-manager autostart to wait for plasmashell DBus interface
      # This fixes the timing issue where scripts run before plasmashell is ready
      # (The panel no longer depends on it, see above: what runs from here is
      # the theme, desktop-widget and wallpaper scripts.)
      #
      # Since plasma-manager#665 its own entry is no longer the file replaced
      # below: it goes through xdg.autostart.entries and lands in
      # ~/.config/autostart under its store name, hash included. Left on, both
      # would run at login, and the unguarded one first: against a plasmashell
      # that has no desktops yet its scripts do nothing, are marked as run,
      # and the wrapper then skips them. plasma-manager only sets the switch
      # as a default, and nothing else here uses xdg.autostart (the other
      # autostart entries are plain files).
      xdg.autostart.enable = false;
      xdg.configFile."autostart/plasma-manager-autostart.desktop" = {
        force = true;
        text = ''
          [Desktop Entry]
          Type=Application
          Name=Plasma Manager theme application
          Exec=${pkgs.writeShellScript "plasma-manager-wait" ''
            # Wait for plasmashell DBus interface to be available
            for i in $(seq 1 30); do
              if ${pkgs.kdePackages.qttools}/bin/qdbus org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript "true" 2>/dev/null; then
                break
              fi
              sleep 1
            done
            # Wait for desktop containment to be fully loaded
            for i in $(seq 1 30); do
              desktops=$(${pkgs.kdePackages.qttools}/bin/qdbus org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript "desktops().length" 2>/dev/null)
              if [ "$desktops" -gt 0 ] 2>/dev/null; then
                break
              fi
              sleep 1
            done
            # Additional delay for widget face initialization
            sleep 2
            # Run the plasma-manager scripts
            ~/.local/share/plasma-manager/run_all.sh
            # Reload all systemmonitor widgets to trigger face initialization
            sleep 1
            ${pkgs.kdePackages.qttools}/bin/qdbus org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript '
              desktops().forEach(function(desktop) {
                desktop.widgets().forEach(function(widget) {
                  if (widget.type === "org.kde.plasma.systemmonitor") {
                    widget.reloadConfig();
                  }
                });
              });
            ' 2>/dev/null || true
          ''}
          X-KDE-autostart-condition=ksmserver
        '';
      };

      # workspace.cursor.theme below names catppuccin-mocha-dark-cursors, but
      # nothing installed a cursor theme by that name — only NixOS's
      # fallback-cursor-theme was in the closure, so Plasma silently fell back
      # to Breeze. This module installs the package and produces exactly that
      # name (catppuccin-<flavor>-<accent>-cursors). The size is the one
      # Plasma is given below (workspace.cursor.size), so GTK and XWayland
      # apps draw the pointer as large as KWin does.
      catppuccin.cursors = {
        enable = true;
        accent = "dark";
      };
      home.pointerCursor = {
        enable = true;
        size = cursorSize;
      };

      # Applies displayScale (see the let block) once KWin is up. A session
      # service because only the running compositor can change an output;
      # retried a few times because the session target can be reached before
      # KWin answers (same pattern as modules/hardware/eizo).
      systemd.user.services.kde-display-scale = {
        Unit = {
          Description = "Set the display scale of this host's own screen";
          After = ["graphical-session.target"];
          PartOf = ["graphical-session.target"];
          StartLimitIntervalSec = 120;
          StartLimitBurst = 5;
        };
        Service = {
          Type = "oneshot";
          ExecStart = "${setDisplayScale}";
          Restart = "on-failure";
          RestartSec = 10;
        };
        Install.WantedBy = ["graphical-session.target"];
      };

      # Okular ignores the "restricted" flags a PDF can carry, so text can be
      # copied from and pages printed of such a file. package = null: Okular
      # itself comes with the plasma6 module.
      programs.okular = {
        enable = true;
        package = null;
        general.obeyDrm = false;
      };

      programs.plasma = {
        enable = true;
        overrideConfig = true;
        # overrideConfig deletes this file at every activation (each boot and
        # each rebuild), and it holds the list of activities: with none left,
        # kactivitymanagerd creates a new "Default" under a new id at the next
        # login. Dolphin's Recent Files and the launcher's recent and frequent
        # lists are kept per activity id, so they started empty every time.
        resetFilesExclude = ["kactivitymanagerdrc"];
        session.sessionRestore.restoreOpenApplicationsOnLogin = "startWithEmptySession";
        input.keyboard = {
          numlockOnStartup = "on";
          layouts = [
            {
              layout = "pl";
              # Standard Polish "programmers" layout - Polish chars via AltGr+letter
            }
          ];
          options = [
            "kpdl:dot" # Numpad decimal key produces dot, not comma
            "compose:rwin" # Right Super as Compose key
            "terminate:ctrl_alt_bksp" # Ctrl+Alt+Backspace kills session
          ];
        };
        workspace = {
          clickItemTo = "select";
          theme = "breeze-dark";
          colorScheme = "BreezeDark";
          wallpaperPictureOfTheDay.provider = "simonstalenhag";
          cursor = {
            theme = "catppuccin-mocha-dark-cursors";
            size = cursorSize;
          };
        };
        # Plasma's own fixed-width font, which KDE apps without a font setting
        # of their own follow (KWrite, for one). Left alone it is Hack 10;
        # this is the font Kate and Konsole are given in their modules.
        fonts.fixedWidth = {
          family = "FiraCode Nerd Font Med";
          pointSize = 10;
        };
        # Minutes of idle before the screen locks (Plasma's default is 5).
        # Locking on wake and the 5-second grace period stay at their
        # defaults.
        kscreenlocker.timeout = 3;
        # The pager in the panel below has nothing to show with one desktop,
        # and desktops added by hand do not survive overrideConfig, which
        # resets kwinrc at login. Ctrl+F1..F4 and Meta+Ctrl+Left/Right switch.
        kwin.virtualDesktops = {
          number = 4;
          rows = 1;
        };
        # Tablet: inside a Plasma session PowerDevil takes the lid switch and
        # the power key over from logind, and its own default is a plain
        # suspend, so the suspend-then-hibernate logind is set up for (see
        # hosts/michal-surface-go/hardware-configuration.nix: hibernate after
        # 30 minutes asleep) has to be asked for here as well. Timeouts are in
        # seconds; the five minutes on battery match logind's IdleActionSec.
        # powerProfile is what PowerDevil asks power-profiles-daemon for in
        # each state: power saving off the charger, and balanced named for AC
        # so that plugging back in leaves power saving again.
        powerdevil =
          lib.optionalAttrs (machineType == "tablet") {
            AC = {
              powerButtonAction = "sleep";
              whenLaptopLidClosed = "sleep";
              whenSleepingEnter = "standbyThenHibernate";
              powerProfile = "balanced";
              dimDisplay = {
                enable = true;
                idleTimeout = 300;
              };
              turnOffDisplay = {
                idleTimeout = 600;
                idleTimeoutWhenLocked = 60;
              };
              autoSuspend = {
                action = "sleep";
                idleTimeout = 1800;
              };
            };
            battery = {
              powerButtonAction = "sleep";
              whenLaptopLidClosed = "sleep";
              whenSleepingEnter = "standbyThenHibernate";
              powerProfile = "powerSaving";
              dimDisplay = {
                enable = true;
                idleTimeout = 60;
              };
              turnOffDisplay = {
                idleTimeout = 120;
                idleTimeoutWhenLocked = 30;
              };
              autoSuspend = {
                action = "sleep";
                idleTimeout = 300;
              };
            };
            # PowerDevil switches to a third profile below the low-battery
            # level. Left undeclared it falls back to its defaults, i.e. a plain
            # suspend on lid close with no hibernate behind it, exactly when
            # there is least charge left to sit asleep on. Same actions as on
            # battery, shorter timeouts.
            lowBattery = {
              powerButtonAction = "sleep";
              whenLaptopLidClosed = "sleep";
              whenSleepingEnter = "standbyThenHibernate";
              powerProfile = "powerSaving";
              dimDisplay = {
                enable = true;
                idleTimeout = 30;
              };
              turnOffDisplay = {
                idleTimeout = 60;
                idleTimeoutWhenLocked = 30;
              };
              autoSuspend = {
                action = "sleep";
                idleTimeout = 120;
              };
            };
            # At the critical level, hibernate rather than sit in suspend
            # until the battery is flat. The low and critical thresholds
            # themselves are left at PowerDevil's defaults.
            batteryLevels.criticalAction = "hibernate";
          }
          # Desktop: PowerDevil's own 6.8 defaults, written down (screen off
          # after 10 minutes idle, sleep after 15). powerdevilrc is reset at
          # every login, so undeclared the idle policy is whatever the
          # installed Plasma ships. Wake-on-LAN (hosts/dinth-nixos-desktop)
          # brings the machine back for KRDP and the local model server. To
          # keep it awake instead, set autoSuspend.action = "nothing" and drop
          # its idleTimeout.
          // lib.optionalAttrs (machineType == "desktop") {
            AC = {
              turnOffDisplay.idleTimeout = 600;
              autoSuspend = {
                action = "sleep";
                idleTimeout = 900;
              };
            };
          };
        spectacle.shortcuts = {
          captureRectangularRegion = "Meta+$";
          captureActiveWindow = "Meta+%";
          captureCurrentMonitor = "Meta+#";
          launch = "Print";
        };
        krunner.shortcuts = {
          launch = "Meta+Space";
        };
        # Meta+Q closes the window, next to Alt+F4. Plasma's default use of
        # the key, the activity switcher, is unbound to free it.
        shortcuts = {
          kwin."Window Close" = ["Alt+F4" "Meta+Q"];
          plasmashell."manage activities" = "none";
        };
        # Applied as plasmashell's default layout, not by plasma-manager's
        # script after login: see xdg.dataFile above.
        panels = [
          {
            location = "bottom";
            # Plasma's own default. plasma-manager's is off, and it always
            # writes the value, so undeclared the panel was pinned to the
            # screen edge.
            floating = true;
            widgets = [
              # --- Applet 3: Application Launcher ---
              {
                name = "org.kde.plasma.kickoff";
                config.General = {
                  favoritesPortedToKAstats = true;
                };
              }

              # --- Applet 4: Pager (Virtual Desktop Switcher) ---
              {name = "org.kde.plasma.pager";}

              # --- Applet 5: Icon-Only Task Manager ---
              {
                name = "org.kde.plasma.icontasks";
                config.General = {
                  launchers = [
                    "applications:systemsettings.desktop"
                    "preferred://filemanager"
                    "applications:google-chrome.desktop"
                  ];
                };
              }

              # --- Applet 6: Margins Separator (Spacer) ---
              {name = "org.kde.plasma.marginsseparator";}

              # --- Applet 7: System Tray ---
              {
                name = "org.kde.plasma.systemtray";
                config.General = {
                  extraItems = [
                    "org.kde.plasma.devicenotifier"
                    "org.kde.plasma.cameraindicator"
                    "org.kde.plasma.mediacontroller"
                    "org.kde.plasma.manage-inputmethod"
                    "org.kde.plasma.notifications"
                    "org.kde.plasma.keyboardindicator"
                    "org.kde.kscreen"
                    "org.kde.plasma.networkmanagement"
                    "org.kde.plasma.volume"
                    "org.kde.plasma.keyboardlayout"
                    "org.kde.plasma.printmanager"
                    "org.kde.kdeconnect"
                    "org.kde.plasma.brightness"
                    "org.kde.plasma.weather"
                    "org.kde.plasma.bluetooth"
                    "org.kde.plasma.battery"
                    "org.kde.plasma.clipboard"
                  ];
                  knownItems = [
                    "org.kde.plasma.devicenotifier"
                    "org.kde.plasma.cameraindicator"
                    "org.kde.plasma.mediacontroller"
                    "org.kde.plasma.manage-inputmethod"
                    "org.kde.plasma.clipboard"
                    "org.kde.plasma.notifications"
                    "org.kde.plasma.keyboardindicator"
                    "org.kde.kscreen"
                    "org.kde.plasma.networkmanagement"
                    "org.kde.plasma.volume"
                    "org.kde.plasma.keyboardlayout"
                    "org.kde.plasma.printmanager"
                    "org.kde.kdeconnect"
                    "org.kde.plasma.battery"
                    "org.kde.plasma.brightness"
                    "org.kde.plasma.weather"
                    "org.kde.plasma.bluetooth"
                  ];
                  shownItems = [
                    "org.kde.plasma.battery"
                    "org.kde.plasma.clipboard"
                  ];
                };
              }
              # --- Applet 19: Digital Clock ---
              {
                name = "org.kde.plasma.digitalclock";
                config.Appearance = {
                  fontWeight = 400;
                };
              }

              # --- Applet 20: Show Desktop ---
              {name = "org.kde.plasma.showdesktop";}
            ];
          }
        ];
        # Systemmonitor widgets - sensors must be JSON array strings
        # Free-floating system-monitor widgets: positioned for the desktop's
        # screen (x=1696) and wired to its specific GPU/NVMe sensor IDs, so on
        # the Surface (different resolution + sensors) they'd be mispositioned
        # and/or permanently empty. Desktop-only.
        desktop.widgets = lib.optionals (machineType == "desktop") [
          # --- CPU ---
          {
            name = "org.kde.plasma.systemmonitor";
            position = {
              horizontal = 1696;
              vertical = 0;
            };
            size = {
              width = 352;
              height = 224;
            };
            config = {
              CurrentPreset = "org.kde.plasma.systemmonitor";
              Appearance = {
                chartFace = "org.kde.ksysguard.linechart";
                title = "CPU";
              };
              Sensors = {
                highPrioritySensorIds = ''["cpu/all/averageFrequency","cpu/all/averageTemperature"]'';
                lowPrioritySensorIds = ''["cpu/loadaverages/loadaverage1","cpu/loadaverages/loadaverage5","cpu/loadaverages/loadaverage15","pressure/cpu/full10Sec"]'';
              };
              SensorColors = {
                "cpu/all/averageFrequency" = "175,61,233";
                "cpu/all/averageTemperature" = "74,61,233";
              };
            };
          }

          # --- Memory ---
          {
            name = "org.kde.plasma.systemmonitor";
            position = {
              horizontal = 1696;
              vertical = 224;
            };
            size = {
              width = 352;
              height = 224;
            };
            config = {
              CurrentPreset = "org.kde.plasma.systemmonitor";
              Appearance = {
                chartFace = "org.kde.ksysguard.piechart";
                title = "Memory";
              };
              Sensors = {
                highPrioritySensorIds = ''["memory/physical/applicationPercent","memory/physical/bufferPercent","memory/physical/cachePercent","memory/swap/usedPercent"]'';
              };
              SensorColors = {
                "memory/physical/applicationPercent" = "61,163,233";
                "memory/physical/bufferPercent" = "233,181,61";
                "memory/physical/cachePercent" = "233,82,61";
                "memory/swap/usedPercent" = "71,61,233";
              };
            };
          }

          # --- GPU ---
          {
            name = "org.kde.plasma.systemmonitor";
            position = {
              horizontal = 1696;
              vertical = 448;
            };
            size = {
              width = 352;
              height = 208;
            };
            config = {
              CurrentPreset = "org.kde.plasma.systemmonitor";
              Appearance = {
                chartFace = "org.kde.ksysguard.linechart";
                title = "GPU";
              };
              Sensors = {
                highPrioritySensorIds = ''["gpu/gpu1/usage","gpu/gpu1/usedVram"]'';
                lowPrioritySensorIds = ''["gpu/gpu1/temp3"]'';
              };
              SensorColors = {
                "gpu/gpu1/usage" = "66,233,61";
                "gpu/gpu1/usedVram" = "61,233,224";
                "gpu/gpu1/temp3" = "233,107,61";
              };
            };
          }

          # --- SSD ---
          {
            name = "org.kde.plasma.systemmonitor";
            position = {
              horizontal = 1696;
              vertical = 656;
            };
            size = {
              width = 352;
              height = 224;
            };
            config = {
              CurrentPreset = "org.kde.plasma.systemmonitor";
              Appearance = {
                chartFace = "org.kde.ksysguard.linechart";
                title = "SSD";
              };
              Sensors = {
                highPrioritySensorIds = ''["disk/nvme0n1/read","disk/nvme0n1/write"]'';
                lowPrioritySensorIds = ''["lmsensors/nvme-pci-0100/temp1"]'';
              };
              SensorColors = {
                "disk/nvme0n1/read" = "186,61,233";
                "disk/nvme0n1/write" = "179,233,61";
                "lmsensors/nvme-pci-0100/temp1" = "134,233,61";
              };
            };
          }

          # --- Network ---
          {
            name = "org.kde.plasma.systemmonitor";
            position = {
              horizontal = 1696;
              vertical = 880;
            };
            size = {
              width = 352;
              height = 224;
            };
            config = {
              CurrentPreset = "org.kde.plasma.systemmonitor";
              Appearance = {
                chartFace = "org.kde.ksysguard.linechart";
                title = "Network";
              };
              Sensors = {
                highPrioritySensorIds = ''["network/all/download","network/all/upload"]'';
              };
              SensorColors = {
                "network/all/download" = "89,233,61";
                "network/all/upload" = "233,61,140";
              };
            };
          }
        ];
        configFile = {
          "spectaclerc" = {
            "GuiConfig"."captureMode" = 0;
            "ImageSave"."translatedScreenshotsFolder" = "Screenshots";
            "VideoSave" = {
              "preferredVideoFormat" = 2;
              "translatedScreencastsFolder" = "Screencasts";
            };
          };
          "kwinrc" =
            {
              "NightColor" = {
                "Active" = true;
                "NightTemperature" = 4800;
              };
            }
            # KWin runs exactly one input method, and the on-screen keyboard is
            # one: on the tablet the slot goes to Plasma Keyboard, so text can
            # be typed with the Type Cover off. Where inputMethod.enable is set
            # (input-method.nix), fcitx5 claims the same key instead; the
            # condition keeps the two from both defining it.
            // lib.optionalAttrs (machineType == "tablet" && !config.inputMethod.enable) {
              "Wayland"."InputMethod" = "${pkgs.kdePackages.plasma-keyboard}/share/applications/org.kde.plasma.keyboard.desktop";
            };
          "ktrashrc" = {
            "/home/${config.primaryUser.name}/.local/share/Trash" = {
              "Days" = 7;
              "LimitReachedAction" = 0;
              "Percent" = 10;
              "UseSizeLimit" = true;
              "UseTimeLimit" = false;
            };
          };
          "krunnerrc"."General"."FreeFloating" = true;
          # Clipboard history: 100 entries instead of 20, and copied images
          # (screenshots from Spectacle) are kept in it too.
          "klipperrc"."General" = {
            "MaxClipItems" = 100;
            "SaveImages" = true;
          };
          "kscreenlockerrc" = {
            "Greeter"."WallpaperPlugin" = "org.kde.potd";
            "Greeter/Wallpaper/org.kde.potd/General"."Provider" = "simonstalenhag";
          };
          "kiorc"."Confirmations" = {
            "ConfirmDelete" = true;
            "ConfirmEmptyTrash" = true;
            "ConfirmTrash" = false;
          };
          "kdeglobals" = {
            "PreviewSettings"."EnableRemoteFolderThumbnail" = false;
            "PreviewSettings"."MaximumRemoteSize" = 2097152;
            "KFileDialog Settings" = {
              "Allow Expansion" = false;
              "Automatically select filename extension" = true;
              "Breadcrumb Navigation" = true;
              "Decoration position" = 2;
              "LocationCombo Completionmode" = 5;
              "PathCombo Completionmode" = 5;
              "Show Bookmarks" = false;
              "Show Full Path" = false;
              "Show Inline Previews" = true;
              "Show Preview" = false;
              "Show Speedbar" = true;
              "Show hidden files" = true;
              "Sort by" = "Name";
              "Sort directories first" = true;
              "Sort hidden files last" = true;
              "Sort reversed" = false;
              "Speedbar Width" = 140;
              "View Style" = "DetailTree";
            };
          };
          "kcminputrc" =
            {
              # KWin takes pointer settings from this file alone
              # (services.libinput.* only ever wrote Xorg config), and the
              # file is reset at login, so they are declared here.
              # Libinput/Defaults/<type> is KWin's own per-type fallback
              # (applyDeviceConfig in src/backends/libinput/connection.cpp),
              # so no per-device vendor/product/name group is needed.
              "Libinput/Defaults/Touchpad" = {
                TapToClick = true;
                NaturalScroll = true;
                DisableWhileTyping = true;
              };
            }
            # Must stay paired with the Touchpad group above: without one, KWin
            # applies the Pointer defaults to touchpads as well.
            // lib.optionalAttrs (config.logitech.enable or false) {
              # 1 = flat (LIBINPUT_CONFIG_ACCEL_PROFILE_FLAT), 2 = adaptive.
              "Libinput/Defaults/Pointer"."PointerAccelerationProfile" = 1;
            };
          "kded6rc" = {
            "Module-browserintegrationreminder"."autoload" = false;
            "Module-device_automounter"."autoload" = false;
          };
          # Dolphin searches through Baloo (dolphinrc Search.SearchTool below),
          # so indexing is pinned on here rather than left to the default.
          "baloofilerc"."Basic Settings"."Indexing-Enabled" = true;
          "baloofilerc"."General" = {
            # Baloo's own record of its index format. overrideConfig strips
            # every key not declared here, and Baloo takes a missing dbVersion
            # for an outdated index: it deleted the index at each login and
            # indexed the home directory from scratch. persistent leaves the
            # key as Baloo wrote it.
            "dbVersion".persistent = true;
            # Tablet: file names only. That is all Dolphin's search needs, and
            # extracting text from every document costs RAM and battery the
            # tablet is short of. The desktop keeps content indexing (false is
            # Baloo's default).
            "only basic indexing" = machineType == "tablet";
            # Game installs and their Wine prefixes (XDG_GAME_DIR): large trees
            # nobody searches by name. An absolute path, so the key needs no
            # [$e] shell-expansion marker.
            "exclude folders" = "${config.users.users.${primaryUsername}.home}/Games/";
            "exclude filters" = "*~,*.part,*.o,*.la,*.lo,*.loT,*.moc,moc_*.cpp,qrc_*.cpp,ui_*.h,cmake_install.cmake,CMakeCache.txt,CTestTestfile.cmake,libtool,config.status,confdefs.h,autom4te,conftest,confstat,Makefile.am,*.gcode,.ninja_deps,.ninja_log,build.ninja,*.csproj,*.m4,*.rej,*.gmo,*.pc,*.omf,*.aux,*.tmp,*.po,*.vm*,*.nvram,*.rcore,*.swp,*.swap,lzo,litmain.sh,*.orig,.histfile.*,.xsession-errors*,*.map,*.so,*.a,*.db,*.qrc,*.ini,*.init,*.img,*.vdi,*.vbox*,vbox.log,*.qcow2,*.vmdk,*.vhd,*.vhdx,*.sql,*.sql.gz,*.ytdl,*.tfstate*,*.class,*.pyc,*.pyo,*.elc,*.qmlc,*.jsc,*.fastq,*.fq,*.gb,*.fasta,*.fna,*.gbff,*.faa,po,CVS,.svn,.git,_darcs,.bzr,.hg,CMakeFiles,CMakeTmp,CMakeTmpQmake,.moc,.obj,.pch,.uic,.npm,.yarn,.yarn-cache,__pycache__,node_modules,node_packages,nbproject,.terraform,.venv,venv,core-dumps,lost+found";
            "exclude filters version" = 9;
          };
          "dolphinrc" = {
            "ContentDisplay" = {
              "DirectorySizeMode" = "ContentSize";
              "RecursiveDirectorySizeLimit" = 20;
              "UsePermissionsFormat" = "CombinedFormat";
            };
            "General" = {
              "BrowseThroughArchives" = true;
              "FilterBar" = true;
              "RememberOpenedTabs" = false;
              "ShowFullPath" = true;
              "ShowFullPathInTitlebar" = true;
              "ShowStatusBar" = "FullWidth";
              "ShowToolTips" = true;
              "ViewPropsTimestamp" = "2025,6,18,13,58,23.231";
            };
            "KFileDialog Settings" = {
              "Places Icons Auto-resize" = false;
              "Places Icons Static Size" = 22;
            };
            "Notification Messages"."warnAboutRisksBeforeActingAsAdmin" = false;
            # Dolphin defaults to SearchTool=Filenamesearch, a live crawler that
            # follows symlinks: every Wine/Proton prefix's dosdevices/z: -> /
            # drags a search in ~ through /proc, /nix/store, kio-fuse (which
            # re-spawns nested searches) and the sshfs NAS, hanging Dolphin in
            # D state on kio-fuse. Baloo answers from its index instead.
            "Search"."SearchTool" = "Baloo";
            # The f3d entries are its .thumbnailer files (modules/apps/OrcaSlicer),
            # named here the way Dolphin stores such thumbnailers: the file name
            # without its extension. Not confirmed on this system. If 3D models
            # get no thumbnail, tick them under Configure Dolphin > Interface >
            # Previews and copy the names Dolphin writes to this key in
            # ~/.config/dolphinrc (before the next login resets the file).
            "PreviewSettings"."Plugins" =
              "appimagethumbnail,audiothumbnail,blenderthumbnail,comicbookthumbnail,cursorthumbnail,djvuthumbnail,ebookthumbnail,exrthumbnail,directorythumbnail,fontthumbnail,imagethumbnail,jpegthumbnail,kraorathumbnail,windowsexethumbnail,windowsimagethumbnail,mobithumbnail,opendocumentthumbnail,gsthumbnail,rawthumbnail,svgthumbnail,ffmpegthumbs"
              + lib.optionalString config.orcaslicer.enable ",f3d-plugin-native,f3d-plugin-assimp,f3d-plugin-occt";
            "VersionControl"."enabledPlugins" = "Git";
          };
        };
      };
    };
  };
}
