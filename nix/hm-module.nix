# home-manager module: programs.yogurt
#
#   programs.yogurt.enable = true;                 — installs Yogurt
#   programs.yogurt.package = pkgs.yogurt;         — override the package
#   programs.yogurt.settings = {                   — declarative settings,
#     theme = "dark";                                merged into the app's own
#     stopWhenCallEnds = true;                      settings.json, never
#     jargon = [ "k9s" "nix" ];                     clobbering runtime state
#   };
#
# The app reads ~/.config/Yogurt/settings.json as a sparse object: every
# missing key falls back to a built-in default (mostly `key !== false`), so
# only the declared keys are ever written (app/src/main/settings.ts). It also
# *writes* the file at runtime (welcome state, calendar links, mic pick …),
# which is why this module merges on activation instead of shipping a
# read-only file: an immutable settings.json would fight the app.
#
# Import with the flake in scope, e.g.:
#   imports = [ inputs.yogurt.homeManagerModules.yogurt ];

{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.programs.yogurt;

  # subset of the app's Settings type (app/src/main/settings.ts) that makes
  # sense to manage declaratively; runtime-only state (welcomed,
  # calendarLinks, notifications*, axAsked, lastUpdateCheck …) stays out
  settingsType = lib.types.attrsOf (
    lib.types.nullOr (
      lib.types.oneOf [
        lib.types.bool
        lib.types.int
        lib.types.str
        (lib.types.listOf lib.types.str)
      ]
    )
  );

  json = pkgs.formats.json { };

  # only the declared, non-null keys; null removes the key, mirroring the
  # app's own updateSettings (undefined deletes)
  declaredSettings = lib.filterAttrs (_: v: v != null) cfg.settings;
  settingsFile = json.generate "yogurt-settings.json" declaredSettings;

  settingsPath = "${cfg.userDataDir}/settings.json";
in
{
  options.programs.yogurt = {
    enable = lib.mkEnableOption "Yogurt, private AI meeting notes";

    package = lib.mkPackageOption pkgs "yogurt" { };

    userDataDir = lib.mkOption {
      type = lib.types.str;
      default = "${config.xdg.configHome}/Yogurt";
      defaultText = "~/.config/Yogurt";
      description = ''
        Directory holding settings.json. The app itself honors
        YOGURT_USER_DATA to relocate it, but only at startup. Upstream
        documents the default locations in docs/README.md (Your data):
        https://github.com/FrigadeHQ/yogurt/blob/main/docs/README.md
      '';
    };

    settings = lib.mkOption {
      type = settingsType;
      default = { };
      example = lib.literalExpression ''
        {
          theme = "dark";
          stopWhenCallEnds = true;
          jargon = [ "nix" "home-manager" ];
        }
      '';
      description = ''
        Settings merged into settings.json on activation. Only declared
        keys are managed — everything the app stores at runtime (welcome
        state, calendar links, …) survives the merge. A `null` value
        removes the key, like the app's own updateSettings.

        There is no standalone schema doc upstream; the authoritative list
        of keys, types and defaults is the Settings type documented at
        https://github.com/FrigadeHQ/yogurt/blob/main/app/src/main/settings.ts
        (one comment per key) — also reverse-engineered into the repo's
        docs/settings.md. The folder itself is documented in
        https://github.com/FrigadeHQ/yogurt/blob/main/docs/README.md#your-data
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    home.packages = [ cfg.package ];

    # merge, never overwrite: the app owns this file at runtime, so an
    # immutable settings.json from home-manager would be clobbered on its
    # first write. jq shallow-merges declared keys over the live file,
    # exactly like the app's own updateSettings spread.
    home.activation.yogurt-settings =
      (lib.hm.dag.entry.after or (before: body: body)) [ "writeBoundary" ]
        ''
          mkdir -p "${cfg.userDataDir}"
          touch "${settingsPath}"
          if [ -s "${settingsPath}" ] && ! ${lib.getExe pkgs.jq} -e . "${settingsPath}" >/dev/null 2>&1; then
            echo "yogurt-settings: ${settingsPath} is corrupt; leaving it alone" >&2
          else
            tmp="''${settingsPath}.hm.tmp"
            ${lib.getExe pkgs.jq} -n \
              --slurpfile current "${settingsPath}" \
              --slurpfile declared "${settingsFile}" \
              '($current[0] // {}) * ($declared[0] // {})' > "$tmp"
            mv "$tmp" "${settingsPath}"
          fi
        '';
  };
}
