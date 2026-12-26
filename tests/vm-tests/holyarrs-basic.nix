{
  system ? builtins.currentSystem,
  pkgs ? import <nixpkgs> { inherit system; },
  nixosModules,
}:
let
  movie = pkgs.runCommand "trial.mkv" { nativeBuildInputs = [ pkgs.ffmpeg-headless ]; } ''
    ffmpeg -f lavfi -i testsrc2=size=320x180:rate=24 -t 2 -c:v mpeg4 -f matroska "$out"
  '';
  rejected = pkgs.writeText "rejected.yaml" ''
    version: 1
    library_folders:
      - path: /data/state/holyarrs/config/movies
        kind: movie
  '';
in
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
        writableDirectories = [
          "/srv/trial/movies"
          "/srv/trial/downloads"
        ];
        settings.settings.import-folders.extra_folders = [ "/srv/trial/downloads" ];
        settings.library_folders = [
          {
            path = "/srv/trial/movies";
            kind = "movie";
            label = "Trial Movies";
          }
        ];
      };
    };
    systemd.tmpfiles.rules = [
      "d /srv/trial/movies 0700 holyarrs holyarrs -"
      "d /srv/trial/downloads 0700 holyarrs holyarrs -"
      "d /srv/trial/other 0700 holyarrs holyarrs -"
    ];
    systemd.services.holyarrs.preStart = ''
      test ! -w /srv/trial/other
      test -w /srv/trial/movies
      cat ${movie} > /srv/trial/downloads/Trial.Movie.2026.720p.mkv
    '';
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
    import json

    start_all()
    machine.wait_for_unit("nginx.service")
    machine.wait_for_unit("holyarrs-ready.target")
    machine.succeed("curl -fsSL http://holyarrs.nixflix/ | grep -i '<title>HolyArrs' >/dev/null")
    machine.fail("id -nG holyarrs | grep -qw media")
    machine.fail("runuser -u holyarrs -- touch /data/media/live")
    machine.fail("curl -fsS http://127.0.0.1:16262/api/v1/library-folders")
    api = "curl -fsS --variable key@/run/holyarrs-test-key --expand-header 'X-Api-Key: {{key:trim}}' http://127.0.0.1:16262/api/v1"
    drop_in = "/run/systemd/system/holyarrs.service.d"
    for attempt in range(2):
        if attempt:
            machine.succeed(
                f"mkdir -p {drop_in}",
                f"printf '[Service]\\nUnsetEnvironment=HOLYARRS_OWNER_NAME HOLYARRS_OWNER_PASSWORD_FILE\\nLoadCredential=\\nLoadCredential=api:/run/holyarrs-test-key\\n' > {drop_in}/owner.conf",
                "systemctl daemon-reload",
                "systemctl restart holyarrs.service",
            )
        folders = machine.succeed(api + "/library-folders")
        assert folders.count("/srv/trial/movies") == 1, folders
        scan = machine.succeed(api + """/manual-import/scan --json '{"path":"/srv/trial/downloads"}'""")
        assert [f["path"] for f in json.loads(scan)["files"]] == ["/srv/trial/downloads/Trial.Movie.2026.720p.mkv"], scan

    # A refused entry still leaves the upstream web UI serving HTTP.
    machine.succeed(
        "systemctl stop holyarrs.service",
        f"printf '[Service]\\nRestart=no\\nEnvironment=HOLYARRS_CONFIG_FILE=${rejected}\\n' > {drop_in}/reject.conf",
        "systemctl daemon-reload",
    )
    machine.fail("systemctl start holyarrs-ready.target")
    machine.fail("systemctl is-active --quiet holyarrs-ready.target")
    machine.succeed("journalctl -u holyarrs.service | grep 'already right, 1 failed'")
  '';
}
