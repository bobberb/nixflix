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
    '';
    apiKeyFile = secretFile ''
      Optional runtime path to an owner API key (hak_ followed by 43 base64url characters).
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
              (cfg.reverseProxy.expose || cfg.settings != { } || cfg.apiKeyFile != null)
              -> cfg.ownerPasswordFile != null;
            message = "Set nixflix.holyarrs.ownerPasswordFile before exposing HolyArrs or bootstrapping settings or an API key.";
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
            ExecStartPost = import ../lib/mkWaitForApi.nix { inherit pkgs; } {
              app = "holyarrs";
              name = "HolyArrs";
              url = "http://${address}/";
            };
            TimeoutStartSec = 180;
            Restart = "on-failure";
            RestartSec = 5;
            UMask = "0077";
            NoNewPrivileges = true;
            PrivateTmp = true;
            ProtectHome = true;
            ProtectSystem = "strict";
            ReadWritePaths = [ state ];
          };
        };
      }
    ]
  );
}
