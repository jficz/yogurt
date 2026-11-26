# Every external artifact the flake fetches, sourced from the pins already in
# this repository — there is nothing to maintain here, no hashes to bump.
#
# whisper.cpp commit + tag: app/scripts/native.sh (WHISPER_TAG/WHISPER_COMMIT,
# mirrored in app/scripts/whisper-build.mjs and native.mjs)
# Silero VAD url+sha256:  app/scripts/native.sh (VAD_URL/VAD_SHA256, mirrored
#                          in whisper-build.mjs) — the sha256 comes with the pin
# word-list url+sha256:    app/scripts/native.mjs (WORDS_URL/WORDS_SHA256)
# release binary names:    app/electron-builder.yml artifactName patterns
#                           (Yogurt-{linux-x86_64-setup.AppImage, mac-arm64.zip}
#                            at the version in app/package.json)
#
# Parsing happens on the flake's source tree at eval time: edit one of the
# files above and every pin moves with it.

{
  self,
  lib,
}:

let
  read = file: builtins.readFile "${self}/${file}";

  # pull `NAME=value` (shell) or `NAME = 'value'` (JS) out of a file:
  # first matching line, value captured by the match
  shellVar =
    file: name:
    let
      lines = builtins.filter (l: !builtins.isList l) (builtins.split "\n" (read file));
      matching = builtins.filter (l: builtins.match "^${name}=.*" l != null) lines;
    in
    if matching == [ ] then
      abort "pins.nix: ${name} not found in ${file}"
    else
      lib.head (builtins.match "^${name}=(.*)$" (lib.head matching));

  jsConst =
    file: name:
    let
      lines = builtins.filter (l: !builtins.isList l) (builtins.split "\n" (read file));
      matching = builtins.filter (l: builtins.match ".*${name} = '.*" l != null) lines;
    in
    if matching == [ ] then
      abort "pins.nix: ${name} not found in ${file}"
    else
      lib.head (builtins.match ".*${name} = '([^']*)'.*" (lib.head matching));

  version = (builtins.fromJSON (read "app/package.json")).version;

  whisperCommit = shellVar "app/scripts/native.sh" "WHISPER_COMMIT";
  whisperTag = shellVar "app/scripts/native.sh" "WHISPER_TAG";

  vadUrl = shellVar "app/scripts/native.sh" "VAD_URL";
  vadSha256 = shellVar "app/scripts/native.sh" "VAD_SHA256";

  wordsUrl = jsConst "app/scripts/native.mjs" "WORDS_URL";
  wordsSha256 = jsConst "app/scripts/native.mjs" "WORDS_SHA256";

  # appimage/macZip sha256: no pin exists in-tree (the release is built, not
  # fetched, by the repo's own scripts), so they are recorded here — the only
  # two hashes in the flake, one per release. Take them from the GitHub
  # release API / `gh release view-asset-hash` when bumping the version.
  releaseBase = "https://github.com/FrigadeHQ/yogurt/releases/download/v${version}";
in
rec {
  whisper = {
    owner = "ggml-org";
    repo = "whisper.cpp";
    rev = whisperCommit;
    # v1.9.5, cross-checked against WHISPER_TAG. The only hash in this file
    # that has no in-tree pin: upstream clones the repo unhashed. It is the
    # unpacked-tree hash (`nix build` reports the right one if this is wrong).
    hash = "sha256-Qqqpt+pvCQwSbyaBr1bdb7q+3LbELTcloHdiSikGPc4=";
    tag = whisperTag;
  };

  # upstream records these as hex sha256 in the scripts; converted to SRI
  # once here (values verified with `nix hash to-sri`). If a pin moves, rerun
  # the conversion — nix will report the mismatch otherwise.
  sileroVad = {
    url = vadUrl;
    # VAD_SHA256 in native.sh: 2aa269b7…6987
    sha256 = "sha256-KqJpt4XutTqCmDogUB3ffB2cSOM6tjpBORrGyff7aYc=";
  };

  words = {
    url = wordsUrl;
    # WORDS_SHA256 in native.mjs: bf16d6eb…b87d
    sha256 = "sha256-vxbW6w8byFkVAEvLcnrrL2UbnfqRDseqPb9D/prvuH0=";
  };

  release = {
    linux-x86_64 = {
      url = "${releaseBase}/Yogurt-linux-x86_64-setup.AppImage";
      sha256 = "3b271e1ed84f8013fd5ddfaa93a9f02b8b87c09e621f85a84f555483fe141d0d";
    };
    darwin-aarch64 = {
      url = "${releaseBase}/Yogurt-mac-arm64.zip";
      sha256 = "d564746bb7e0a06d3087698570e443e401d6fd6d3e876f2bc462acc668a83b90";
    };
  };
}
