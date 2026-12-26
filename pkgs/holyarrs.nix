{
  lib,
  stdenvNoCC,
  fetchurl,
}:
let
  platform = {
    x86_64-linux = {
      arch = "amd64";
      hash = "sha256-23fCqOgxsJFA4cgrG+e2ZvVTMrtKlQrp+4KfvqRbL/Q=";
    };
    aarch64-linux = {
      arch = "arm64";
      hash = "sha256-86QL+rjRR6DXn85Qi5cQk1hisRVtJuR1XWQc12cSUFs=";
    };
  };
  release = platform.${stdenvNoCC.hostPlatform.system};
in
stdenvNoCC.mkDerivation (finalAttrs: {
  pname = "holyarrs";
  version = "1.4.15";
  src = fetchurl {
    url = "https://github.com/HolyArrs/HolyArrs/releases/download/${finalAttrs.version}/holyarrs_${finalAttrs.version}_linux_${release.arch}";
    inherit (release) hash;
  };

  dontUnpack = true;
  dontStrip = true;
  installPhase = ''
    runHook preInstall
    install -Dm755 "$src" "$out/bin/holyarrs"
    runHook postInstall
  '';

  meta = {
    description = "Media library manager with an embedded web interface";
    homepage = "https://github.com/HolyArrs/HolyArrs";
    license = lib.licenses.agpl3Only;
    sourceProvenance = [ lib.sourceTypes.binaryNativeCode ];
    platforms = builtins.attrNames platform;
    mainProgram = "holyarrs";
  };
})
