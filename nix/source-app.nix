# The Electron app built from source: no upstream AppImage, no
# appimage-run. The JS bundle comes from `pnpm install --offline` over a
# hash-fixed pnpm store plus `electron-vite build` (a pure JS step, nothing
# fetched at build time); the native pieces are the same yogurtNative
# derivation the AppImage build reuses (whisper-server, the Rust helpers,
# the VAD model, the word list, the tracked resources).
#
# Layout: Electron loads app/<package.json main> from $out/share/yogurt,
# and the app finds its helpers through the __dirname/../../resources
# fallbacks every helperPath() probes (asr/server.ts, capture.ts,
# calendar.ts, mcp/index.ts, vocab.ts, tray.ts), so share/yogurt/resources
# is a plain symlink to yogurtNative — no asar, no extraResources mapping.
{
  lib,
  pkgs,
  self,
  version,
  electron,
  yogurtNative,
}:

let
  # The JS build reads only these: no .git, no native sources (those build
  # separately), no docs, no nix, no existing node_modules.
  jsSource = pkgs.runCommand "yogurt-app-src-${version}" { } ''
    mkdir -p $out
    cp -rT ${self}/catalog $out/catalog
    cp -rT ${self}/packages $out/packages
    # pnpm-workspace.yaml patches node-llama-cpp, so the patch travels with
    # the source the lockfile expects to find it in
    cp -rT ${self}/patches $out/patches
    # pnpm needs the app dir without node_modules, out, dist or resources/bin
    # (whisper-server, the Rust helpers and the VAD model are yogurtNative),
    # so prune what the scripts would have built
    cp -rT ${self}/app $out/app
    cp ${self}/package.json ${self}/pnpm-workspace.yaml ${self}/pnpm-lock.yaml ${self}/tsconfig.base.json $out/
    chmod -R u+w $out
    find $out -name node_modules -prune -exec rm -rf {} +
    find $out \( -path '*/out' -o -path '*/dist' -o -path '*/target' \) -prune -exec rm -rf {} +
  '';

  pnpmDeps = pkgs.fetchPnpmDeps {
    pname = "yogurt-app";
    inherit version;
    src = jsSource;
    hash = "sha256-4MK2gZAnpadErDpY0Rq/scyhOzVGo91dn4v6MlEwJWc=";
    fetcherVersion = 4;
  };
in
pkgs.stdenv.mkDerivation {
  pname = "yogurt-app";
  inherit version;

  src = jsSource;

  nativeBuildInputs = with pkgs; [
    nodejs_24
    pnpm
    pnpmConfigHook
    pnpmBuildHook
  ];

  inherit pnpmDeps;

  # pnpmConfigHook already installs with --offline --ignore-scripts
  # --frozen-lockfile against the hash-fixed store; scripts stay off (the
  # notes engine's platform binaries are ordinary optional deps, already in
  # the store — its postinstall download is unnecessary)
  pnpmWorkspaces = [
    "."
    "@yogurt/app"
    "@yogurt/picker"
  ];
  buildPhase = ''
    runHook preBuild

    # the notes engine's prebuilt binaries ship as optional platform deps;
    # its postinstall (a network download) stays skipped, the packages are
    # already in the store
    pnpm --dir app exec electron-vite build

    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall

    mkdir -p $out/share/yogurt
    cp -r app/out $out/share/yogurt/out
    cp app/package.json $out/share/yogurt/package.json

    # production node_modules as a standalone tree (only the runtime deps of
    # app/package.json, without devDependencies); --filter picks the one
    # project out of the workspace. --ignore-scripts installs the packages
    # without running their build scripts — node-llama-cpp's platform
    # binaries are optional deps, already in the store, and its postinstall
    # would try to download them.
    # deploy writes the project itself plus node_modules into the target; only
    # the dependency tree is wanted next to out/.
    pnpm --filter @yogurt/app deploy --prod --ignore-scripts --optional --os=linux --cpu=x64 $TMPDIR/deployed
    cp -r $TMPDIR/deployed/node_modules $out/share/yogurt/node_modules

    # the helpers, the VAD model, the word list, the tray icons and licenses:
    # the app's ../../resources fallbacks find them next to out/
    ln -s ${yogurtNative} $out/share/yogurt/resources

    mkdir -p $out/bin
    cat > $out/bin/yogurt <<EOF
    #!/bin/sh
    exec ${lib.getExe electron} $out/share/yogurt "\$@"
    EOF
    chmod +x $out/bin/yogurt

    runHook postInstall
  '';

  passthru = {
    inherit pnpmDeps;
  };

  meta = {
    description = "Yogurt built from source on nixpkgs' Electron";
    license = lib.licenses.mit;
    mainProgram = "yogurt";
    platforms = [ "x86_64-linux" ];
  };
}
