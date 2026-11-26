# The packaged Yogurt application for one platform: the official release
# binary at the version in app/package.json (pins in nix/pins.nix).
# Linux: the AppImage, runnable through appimage-run, with a desktop entry
# and hicolor icons. macOS: the Yogurt.app bundle from the release zip.
{
  lib,
  pkgs,
  version,
  appimage,
  macZip,
  icons ? ../app/build/icons,
}:

if pkgs.stdenv.isLinux then
  pkgs.stdenv.mkDerivation {
    name = "yogurt-${version}";
    dontUnpack = true;
    buildCommand = ''
      mkdir -p $out/bin
      cat > $out/bin/yogurt <<'EOF'
      #!/bin/sh
      exec ${lib.getExe pkgs.appimage-run} ${appimage} "$@"
      EOF
      chmod +x $out/bin/yogurt

      # the same desktop entry electron-builder ships (app/electron-builder.yml:
      # executableName yogurt, syncDesktopName, category Office), so the window's
      # WM_CLASS ("yogurt") matches StartupWMClass and docks map to the icon
      mkdir -p $out/share/applications
      cat > $out/share/applications/yogurt.desktop <<EOF
      [Desktop Entry]
      Type=Application
      Version=1.5
      Name=Yogurt
      Comment=Private AI meeting notes, with no bot in your call
      Exec=yogurt
      Icon=yogurt
      Terminal=false
      Categories=Office;
      StartupWMClass=yogurt
      StartupNotify=true
      EOF

      # hicolor icons, one PNG per size as electron-builder installs them
      for png in ${icons}/*.png; do
        size="$(basename "$png" .png)"
        mkdir -p "$out/share/icons/hicolor/$size/apps"
        cp "$png" "$out/share/icons/hicolor/$size/apps/yogurt.png"
      done
    '';
    passthru = {
      inherit appimage;
    };
    meta = {
      description = "Yogurt — private AI meeting notes, with no bot in your call";
      homepage = "https://yogurt.so";
      license = lib.licenses.mit;
      mainProgram = "yogurt";
      platforms = [ "x86_64-linux" ];
    };
  }
else
  pkgs.stdenv.mkDerivation {
    name = "yogurt-${version}";
    src = macZip;
    sourceRoot = ".";
    installPhase = ''
      runHook preInstall
      mkdir -p $out/Applications
      cp -R Yogurt.app $out/Applications/
      runHook postInstall
    '';
    meta = {
      description = "Yogurt — private AI meeting notes, with no bot in your call";
      homepage = "https://yogurt.so";
      license = lib.licenses.mit;
      platforms = [ "aarch64-darwin" ];
    };
  }
