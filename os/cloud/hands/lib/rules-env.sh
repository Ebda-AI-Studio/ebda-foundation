# shellcheck shell=sh
# HANDS-RULES-SECRET-1222: the brain passes the owner's shared rules as the HANDS_RULES secret (render-rules-block.sh --hands,
# <= 4.8 KB). Write it to a root-only temp file, point HANDS_RULES_FILE at it (lib/config.mjs reads only that env var) and drop the
# variable itself, so the rules text is not inherited by anything the hands start. Unset/empty = no file, no rules section.
# Sourced by entrypoint.sh; POSIX sh (the image's /bin/sh is dash).
hands_rules_env() {
  [ -n "${HANDS_RULES:-}" ] || { unset HANDS_RULES 2>/dev/null || true; return 0; }
  _old_umask=$(umask)
  umask 077
  _f=$(mktemp "${TMPDIR:-/tmp}/hands-rules.XXXXXX") || { umask "$_old_umask"; echo "hands: cannot write the rules file; running without rules" >&2; unset HANDS_RULES; return 0; }
  printf '%s\n' "$HANDS_RULES" > "$_f"
  umask "$_old_umask"
  HANDS_RULES_FILE="$_f"
  export HANDS_RULES_FILE
  unset HANDS_RULES
}
