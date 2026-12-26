{
  config,
  lib,
  pkgs,
  ...
}:
let
  inherit (config) nixflix;
  cfg = nixflix.holyarrs;
  ready = import ../lib/readyTargets.nix { app = "holyarrs"; };
  inherit (import ../lib/mkVirtualHosts.nix { inherit lib config; }) mkVirtualHost;
  hostname = "${cfg.subdomain}.${nixflix.reverseProxy.domain}";
  address = "127.0.0.1:${toString cfg.port}";
  state = "${nixflix.stateDir}/holyarrs";
  yaml = pkgs.formats.yaml { };
  settingsFile = yaml.generate "holyarrs.yaml" ({ version = 1; } // cfg.settings);
  waitForApi = import ../lib/mkWaitForApi.nix { inherit pkgs; } {
    app = "holyarrs";
    name = "HolyArrs";
    url = "http://${address}/";
  };
  # 1.4.15 serves HTTP even when individual YAML entries were refused.
  # It logs the apply result before installing the HTTP routes.
  checkSettings = pkgs.writeShellScript "holyarrs-check-settings" ''
    set -eu
    ${pkgs.systemd}/bin/journalctl --sync
    if ! ${pkgs.systemd}/bin/journalctl -q -o cat --no-pager \
      "_SYSTEMD_INVOCATION_ID=$INVOCATION_ID" |
      ${pkgs.gawk}/bin/awk '
        /config file: [0-9]+ added, [0-9]+ changed, [0-9]+ already right, 0 failed$/ { applied = 1 }
        /config file: could not mark setup done:/ { failed = 1 }
        END { exit !(applied && !failed) }
      '; then
      echo "HolyArrs did not confirm successful configuration; check journalctl -u holyarrs" >&2
      exit 1
    fi
  '';
  credentials = lib.filterAttrs (_: path: path != null) {
    owner = cfg.ownerPasswordFile;
    api = cfg.apiKeyFile;
  };
  secretFile =
    description:
    lib.mkOption {
      type = lib.types.nullOr (lib.types.strMatching "/.*");
      default = null;
      inherit description;
    };
in
{
  options.nixflix.holyarrs = {
    enable = lib.mkEnableOption "HolyArrs as an independent media manager";
    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.callPackage ../pkgs/holyarrs.nix { };
      defaultText = lib.literalExpression "pkgs.callPackage ../pkgs/holyarrs.nix { }";
      description = "HolyArrs package to run.";
    };
    port = lib.mkOption {
      type = lib.types.port;
      default = 6262;
      description = "Loopback port for the HolyArrs web UI and API.";
    };
    writableDirectories = lib.mkOption {
      type = lib.types.listOf lib.types.path;
      default = [ ];
      example = [
        "/srv/trial/movies"
        "/srv/trial/downloads"
      ];
      description = ''
        Existing media or download directories to make writable inside the
        service sandbox. Grant the holyarrs user access separately. This does
        not change ownership, join the media group or register a library.
      '';
    };
    offline = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Disable requests to HolyArrs servers, including metadata and install counts. This does not block connections to configured providers.";
    };
    ownerName = lib.mkOption {
      type = lib.types.str;
      default = "admin";
      description = "Initial owner name when ownerPasswordFile is supplied.";
    };
    ownerPasswordFile = secretFile ''
      Absolute runtime path to the initial owner's password. Without it, complete
      the wizard on localhost. The password is only used to create the owner.
      After setup you may remove this option. On a fresh database HolyArrs
      refuses startup with settings or an API key but no initial owner.
    '';
    apiKeyFile = secretFile ''
      Runtime path to an owner API key (hak_ plus 32 random bytes encoded
      as unpadded base64url). Have the secret manager restart holyarrs.service
      when rotating the file; systemd loads credentials at startup.
    '';
    settings = lib.mkOption {
      inherit (yaml) type;
      default = { };
      example = {
        library_folders = [
          {
            path = "/var/lib/holyarrs/movies";
            kind = "movie";
            label = "Movies";
          }
        ];
      };
      description = ''
        HolyArrs startup YAML, applied on every start. Version defaults to 1.
        Keep secrets out of the Nix store: use from_file references to runtime
        files readable by holyarrs. Create trial library folders under
        nixflix.stateDir/holyarrs, alongside (not inside) its config directory.
        No libraries, downloaders or indexers are inherited from Nixflix.
      '';
    };
    subdomain = lib.mkOption {
      type = lib.types.str;
      default = "holyarrs";
      description = "Subdomain under the Nixflix reverse proxy domain.";
    };
    reverseProxy.expose = lib.mkEnableOption "HolyArrs through the Nixflix reverse proxy";
  };

  config = lib.mkIf (nixflix.enable && cfg.enable) (
    lib.mkMerge [
      (mkVirtualHost {
        inherit hostname;
        inherit (cfg.reverseProxy) expose;
        inherit (cfg) port;
        websocketUpgrade = true;
        disableBuffering = true;
        overwriteForwardedFor = true;
      })
      {
        assertions = [
          {
            assertion =
              cfg.reverseProxy.expose
              -> (cfg.ownerPasswordFile != null || cfg.settings != { } || cfg.apiKeyFile != null);
            message = "Before proxying HolyArrs, supply ownerPasswordFile or require an existing owner through settings or apiKeyFile.";
          }
          {
            assertion = !(builtins.elem "/" cfg.writableDirectories);
            message = "Select individual HolyArrs media or download directories, not the filesystem root.";
          }
        ];

        # Do not join media or let a trial install write to the live libraries.
        users.groups.holyarrs = { };
        users.users.holyarrs = {
          isSystemUser = true;
          group = "holyarrs";
          home = state;
        };
        systemd.tmpfiles.settings."10-holyarrs".${state}.d = {
          user = "holyarrs";
          group = "holyarrs";
          mode = "0700";
        };
        systemd.targets = ready.mkTargets "HolyArrs";
        systemd.services.holyarrs = {
          description = "HolyArrs media manager";
          wantedBy = [ "multi-user.target" ];
          after = nixflix.serviceDependencies;
          requires = nixflix.serviceDependencies;
          environment = {
            HOLYARRS_ADDR = address;
            HOLYARRS_UPDATES = "off";
            HOLYARRS_UPDATE_CHECK = "off";
            HOLYARRS_OFFLINE = if cfg.offline then "on" else "off";
          }
          // lib.optionalAttrs cfg.reverseProxy.expose {
            HOLYARRS_ALLOWED_HOSTS = hostname;
            HOLYARRS_TRUSTED_PROXIES = "127.0.0.1";
          }
          // lib.optionalAttrs (cfg.ownerPasswordFile != null) {
            HOLYARRS_OWNER_NAME = cfg.ownerName;
            HOLYARRS_OWNER_PASSWORD_FILE = "%d/owner";
          }
          // lib.optionalAttrs (cfg.apiKeyFile != null) { HOLYARRS_API_KEY_FILE = "%d/api"; }
          // lib.optionalAttrs (cfg.settings != { }) { HOLYARRS_CONFIG_FILE = settingsFile; };
          serviceConfig = {
            User = "holyarrs";
            Group = "holyarrs";
            WorkingDirectory = state;
            LoadCredential = lib.mapAttrsToList (name: path: "${name}:${path}") credentials;
            ExecStart = "${lib.getExe cfg.package} -config ${lib.escapeShellArg "${state}/config"}";
            # Only the journal reader needs elevated access, not HolyArrs.
            ExecStartPost = [ waitForApi ] ++ lib.optional (cfg.settings != { }) "+${checkSettings}";
            TimeoutStartSec = 180;
            Restart = "on-failure";
            RestartSec = 5;
            UMask = "0077";
            NoNewPrivileges = true;
            PrivateTmp = true;
            ProtectHome = true;
            ProtectSystem = "strict";
            ReadWritePaths = [ state ] ++ cfg.writableDirectories;
          };
        };
      }
    ]
  );
}
