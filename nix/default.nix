{
  self,
  lib,
  system,
  pkgs,
}:

let
  pins = import ./pins.nix { inherit self lib; };
  version = (builtins.fromJSON (builtins.readFile "${self}/app/package.json")).version;

  # ------------------------------------------------------------------ native helpers (from source)

  # whisper.cpp at the commit pinned in app/scripts/native.sh (parsed by
  # pins.nix), with the two patches from app/native/ applied exactly as
  # app/scripts/whisper-build.mjs applies them.
  whisperServer =
    if pkgs.stdenv.isLinux then
      pkgs.stdenv.mkDerivation {
        pname = "whisper-server";
        version = "1.9.5-yogurt";

        src = pkgs.fetchFromGitHub {
          inherit (pins.whisper)
            owner
            repo
            rev
            hash
            ;
        };

        patches = [
          "${self}/app/native/whisper-server.patch"
          "${self}/app/native/whisper-vad-threads.patch"
        ];

        nativeBuildInputs = with pkgs; [
          cmake
          ninja
          pkg-config
        ];
        buildInputs = with pkgs; [
          vulkan-headers
          vulkan-loader
          shaderc
          spirv-headers
        ];

        # The flags mirror app/scripts/whisper-build.mjs exactly (Vulkan on,
        # all CPU variants, OpenMP off, SDL2 and curl off, shared libs).
        cmakeFlags = [
          "-DCMAKE_BUILD_TYPE=Release"
          "-DBUILD_SHARED_LIBS=ON"
          "-DGGML_BACKEND_DL=ON"
          "-DGGML_CPU_ALL_VARIANTS=ON"
          "-DGGML_NATIVE=OFF"
          "-DGGML_VULKAN=ON"
          "-DGGML_OPENMP=OFF"
          "-DWHISPER_BUILD_TESTS=OFF"
          "-DWHISPER_BUILD_SERVER=ON"
          "-DWHISPER_SDL2=OFF"
          "-DWHISPER_CURL=OFF"
          "-DCMAKE_BUILD_WITH_INSTALL_RPATH=ON"
          "-DCMAKE_INSTALL_RPATH=$ORIGIN"
        ];

        # whisper-server and the ggml backend .so files all end up in bin/,
        # sitting next to each other just as resources/bin does upstream. The
        # loader resolves the backend through its SONAME (libwhisper.so.1,
        # libggml.so.X), and RPATH $ORIGIN finds them here — so the .so*
        # glob must take the numbered names too, not only the bare .so links.
        installPhase = ''
          runHook preInstall
          mkdir -p $out/bin
          cp bin/whisper-server $out/bin/
          for so in bin/lib*.so*; do cp -L "$so" "$out/bin/$(basename "$so")"; done
          # the loader asks for the SONAMEs (libwhisper.so.1, libggml.so.0, ...);
          # cmake's build tree names them without the version, so link each one
          cd $out/bin
          for so in lib*.so; do
            soname=$(readelf -d "$so" | sed -n 's/.*Library soname: \[\(.*\)\]/\1/p')
            test -n "$soname" && ln -sf "$so" "$soname"
          done
          runHook postInstall
        '';

        meta.mainProgram = "whisper-server";
      }
    else
      null;

  # The recorder, system helper and MCP relay, built with the same cargo
  # flags the upstream scripts use (--release --locked).
  yogurtHelpers =
    if pkgs.stdenv.isLinux then
      {
        yogurt-audio = pkgs.rustPlatform.buildRustPackage {
          pname = "yogurt-audio";
          version = "0.1.0";
          src = "${self}/app/native/yogurt-audio-linux";
          cargoLock.lockFile = "${self}/app/native/yogurt-audio-linux/Cargo.lock";
          # upstream's .cargo/config.toml forces the *bundled* opus build
          # (LIBOPUS_STATIC/LIBOPUS_NO_PKG): cmake-rs then hardcodes a lib/
          # link path while Nix's CMake installs to lib64. On nix we link the
          # nixpkgs opus dynamically through pkg-config instead, which the
          # crate supports natively when those env overrides are absent.
          postPatch = ''
            rm -f .cargo/config.toml
          '';
          nativeBuildInputs = with pkgs; [
            pkg-config
            rustfmt
          ];
          buildInputs = with pkgs; [
            libpulseaudio
            libopus
          ];
          doCheck = false;
        };

        # only runtime deps are glibc and libpulse (zbus is pure-Rust D-Bus)
        yogurt-system = pkgs.rustPlatform.buildRustPackage {
          pname = "yogurt-system";
          version = "0.1.0";
          src = "${self}/app/native/yogurt-system";
          cargoLock.lockFile = "${self}/app/native/yogurt-system/Cargo.lock";
          nativeBuildInputs = with pkgs; [ pkg-config ];
          buildInputs = with pkgs; [ libpulseaudio ];
          doCheck = false;
        };

        yogurt-mcp = pkgs.rustPlatform.buildRustPackage {
          pname = "yogurt-mcp";
          version = "0.1.0";
          src = "${self}/app/native/yogurt-mcp-relay";
          cargoLock.lockFile = "${self}/app/native/yogurt-mcp-relay/Cargo.lock";
          doCheck = false;
        };
      }
    else
      { };

  # Everything resources/bin|vad|dict hold after scripts/native.mjs runs,
  # assembled from-source: the helpers above, whisper-server, the Silero VAD
  # model, the word list, and the tracked resources (tray icons, licenses).
  yogurtNative =
    if pkgs.stdenv.isLinux then
      pkgs.symlinkJoin {
        name = "yogurt-native-${version}";
        paths = [
          (pkgs.runCommand "yogurt-vad" { } ''
            mkdir -p $out/vad
            cp ${pkgs.fetchurl { inherit (pins.sileroVad) url sha256; }} $out/vad/ggml-silero-v6.2.0.bin
          '')
          (pkgs.runCommand "yogurt-dict" { } ''
            mkdir -p $out/dict
            cp ${pkgs.fetchurl { inherit (pins.words) url sha256; }} $out/dict/words
          '')
          "${self}/app/resources"
        ]
        ++ (lib.mapAttrsToList (_: drv: drv) yogurtHelpers);
        postBuild = ''
          mkdir -p $out/bin
          ln -sf ${whisperServer}/bin/whisper-server $out/bin/
          for so in ${whisperServer}/bin/lib*.so; do ln -sf "$so" $out/bin/; done
        '';
      }
    else
      null;

  # ------------------------------------------------------------------ packaged app

  # Two ways to get the packaged app, deliberately both kept:
  #   yogurt         — the official release AppImage, run through appimage-run
  #   yogurt-source  — the same app built from source on nixpkgs' Electron 44,
  #                    with yogurtNative as its resource tree; no upstream
  #                    binary is involved (independent of release timing, and
  #                    the build picks up local patches like the window-type
  #                    fix at once)
  yogurtSource = import ./source-app.nix {
    inherit
      lib
      pkgs
      self
      version
      ;
    electron = pkgs.electron_44;
    yogurtNative = yogurtNative; # null on darwin; the source build is Linux-only for now
  };

  yogurtApp = import ./app.nix {
    inherit
      lib
      pkgs
      version
      ;
    appimage =
      if pkgs.stdenv.isLinux then
        pkgs.fetchurl { inherit (pins.release.linux-x86_64) url sha256; }
      else
        null;
    macZip =
      if pkgs.stdenv.isDarwin then
        pkgs.fetchurl { inherit (pins.release.darwin-aarch64) url sha256; }
      else
        null;
  };

in
rec {
  packages = {
    yogurt = yogurtApp;
    yogurt-source = yogurtSource;
    default = yogurtApp;
  }
  // lib.optionalAttrs pkgs.stdenv.isLinux {
    inherit yogurtNative whisperServer;
    inherit (yogurtHelpers)
      yogurt-audio
      yogurt-system
      yogurt-mcp
      ;
  };

  devShell = pkgs.mkShell {
    packages =
      with pkgs;
      [
        nodejs_24
        pnpm
        cmake
        ninja
        pkg-config
        rustup
        vulkan-headers
        vulkan-loader
        shaderc
      ]
      ++ lib.optionals stdenv.isLinux [
        libpulseaudio
        libopus
      ];

    shellHook = ''
      echo "yogurt dev shell — see docs/building.md; pnpm install --frozen-lockfile first"
    '';
  };

  checks = {
    # fmt: nixfmt --check on every nix file in the flake
    flake-format = pkgs.runCommand "flake-format-check" { } ''
      ${lib.getExe pkgs.nixfmt-rfc-style} --check ${self}/flake.nix ${self}/nix/*.nix \
        || (echo "ERROR: run nixfmt ${self}/flake.nix ${self}/nix/*.nix" && exit 1)
      touch $out
    '';

    # cheap sanity: every importer in pnpm-lock.yaml must be a real workspace
    # package on disk
    lockfile-consistency = pkgs.runCommand "lockfile-consistency" { } ''
        while read -r importer; do
          test -f "${self}/$importer/package.json" || {
            echo "pnpm-lock.yaml importer $importer has no package.json"
            exit 1
          }
        done <<EOF
      $(awk '/^importers:/{f=1;next} /^[^ ]/{f=0} f && /^  [^ ]/ {sub(/:.*/,""); sub(/^ +/,""); if ($0 != "") print}' ${self}/pnpm-lock.yaml)
      EOF
        touch $out
    '';

    # docs/settings.md is generated by app/scripts/settings-doc.mjs from
    # app/src/main/settings.ts; this check regenerates it and fails when the
    # committed copy is stale (edit settings.ts, rerun the script, commit)
    settings-doc =
      pkgs.runCommand "settings-doc-check"
        {
          nativeBuildInputs = [ pkgs.nodejs_24 ];
        }
        ''
          cp ${self}/app/src/main/settings.ts settings.ts.in
          cp ${self}/app/scripts/settings-doc.mjs settings-doc.mjs.in
          # the script derives repo-relative paths from its own location, so
          # recreate the app/docs layout it expects
          mkdir -p app/src/main app/scripts docs
          mv settings.ts.in app/src/main/settings.ts
          mv settings-doc.mjs.in app/scripts/settings-doc.mjs
          node app/scripts/settings-doc.mjs >/dev/null
          diff -u ${self}/docs/settings.md docs/settings.md \
            || (echo "ERROR: docs/settings.md is out of date; run: node app/scripts/settings-doc.mjs" && exit 1)
          touch $out
        '';

    # evaluation smoke test for the home-manager module: evaluate it with
    # nixpkgs' evalModules and a stub home option, programs.yogurt.enable =
    # true — nothing is built, but a broken option or config path fails here
    hm-module-eval =
      pkgs.runCommand "hm-module-eval"
        {
          inherit (pkgs) path;
          nix = pkgs.nix;
        }
        ''
          mkdir -p $out
          cat > eval.nix <<'EOF'
          let
            lib = import ${pkgs.path}/lib;
            module = import ${self}/nix/hm-module.nix;
            example-package = derivation { name = "example"; system = "builtin"; builder = "builtin"; };
            # home-manager extends nixpkgs lib with .hm (dag etc.); a minimal
            # stub of it lets the module evaluate outside a real hm eval
            libHM = lib // {
              hm = {
                dag = {
                  entry = {
                    after = before: body: { before = before; body = body; };
                  };
                };
              };
            };
            # the module binds home.activation via lib.hm.dag.entry, so give
            # evalModules the stubbed lib through _module.args
            stub = {
              options = {
                home = {
                  packages = lib.mkOption {
                    type = lib.types.listOf lib.types.package;
                    default = [ ];
                  };
                  activation = lib.mkOption {
                    type = lib.types.anything;
                    default = { };
                  };
                };
                xdg.configHome = lib.mkOption {
                  type = lib.types.str;
                  default = "/homeless-shelter/.config";
                };
              };
            };
            ev = lib.evalModules {
              args = {
                lib = libHM;
                pkgs = import ${pkgs.path} { system = "x86_64-linux"; };
              };
              modules = [
                stub
                module
                {
                  programs.yogurt.enable = true;
                  programs.yogurt.package = example-package; # avoids evaluating the real default
                  programs.yogurt.settings.theme = "dark";
                  programs.yogurt.settings.jargon = [ "nix" "home-manager" ];
                }
              ];
            };
          in
          assert (builtins.length ev.config.home.packages) == 1;
          assert ev.config.programs.yogurt.settings.theme == "dark";
          assert builtins.hasAttr "yogurt-settings" ev.config.home.activation;
          "ok"
          EOF
          HOME=$PWD ${lib.getExe pkgs.nix} eval --impure --experimental-features nix-command --expr "$(cat eval.nix)" >/dev/null
        '';
  };
}
