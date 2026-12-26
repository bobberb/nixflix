{
  system ? builtins.currentSystem,
  pkgs ? import <nixpkgs> { inherit system; },
  nixosModules,
}:
pkgs.testers.runNixOSTest {
  name = "holyarrs-basic";
  nodes.machine = {
    imports = [ nixosModules ];
    virtualisation.diskSize = 3072;
    nixflix = {
      enable = true;
      mediaDir = "/data/media";
      stateDir = "/data/state";
      nginx = {
        enable = true;
        addHostsEntries = true;
      };
      holyarrs = {
        enable = true;
        port = 16262;
        reverseProxy.expose = true;
        ownerPasswordFile = "${pkgs.writeText "owner-password" "test-only-password"}";
        apiKeyFile = "/run/holyarrs-test-key";
        settings.library_folders = [
          {
            path = "/data/state/holyarrs/movies";
            kind = "movie";
            label = "Trial Movies";
          }
        ];
      };
    };
    systemd.tmpfiles.rules = [ "d /data/state/holyarrs/movies 0700 holyarrs holyarrs -" ];
    # HolyArrs rejects printable or repeating fixtures. Keep the same
    # disposable credential across both starts of the service.
    systemd.services.holyarrs-test-key = {
      requiredBy = [ "holyarrs.service" ];
      before = [ "holyarrs.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        umask 077
        { printf hak_; head -c 32 /dev/urandom | base64 | tr '+/' '-_' | tr -d '='; } > /run/holyarrs-test-key
      '';
    };
  };

  testScript = ''
    start_all()
    machine.wait_for_unit("nginx.service")
    machine.wait_for_unit("holyarrs-ready.target")
    machine.succeed("curl -fsSL http://holyarrs.nixflix/ | grep -i '<title>HolyArrs' >/dev/null")
    machine.fail("id -nG holyarrs | grep -qw media")
    machine.fail("runuser -u holyarrs -- touch /data/media/live")
    machine.fail("curl -fsS http://127.0.0.1:16262/api/v1/library-folders")
    query = "curl -fsS --variable key@/run/holyarrs-test-key --expand-header 'X-Api-Key: {{key:trim}}' http://127.0.0.1:16262/api/v1/library-folders"
    for attempt in range(2):
        if attempt:
            machine.succeed("systemctl restart holyarrs.service")
        folders = machine.succeed(query)
        assert folders.count("/data/state/holyarrs/movies") == 1, folders
  '';
}
