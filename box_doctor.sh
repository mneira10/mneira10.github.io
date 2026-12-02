#!/usr/bin/env bash
# Checks that everything box_setup.sh installs and configures is in place and working:
# the tools in ~/.local/bin, the managed shell config, zsh plugins, agent skills, the
# git identity, the CLIProxyAPI setup and LazyVim. Read-only: it never changes anything
# and makes no network requests. Exits non-zero when a check fails.
# Set NO_COLOR=1 or pass --no-color for plain output.
#
#   curl -fsSL https://mneira10.github.io/box_doctor.sh | bash
#   curl -fsSL https://mneira10.github.io/box_doctor.sh | bash -s -- --no-color
#
# Keep the names and paths below in step with box_setup.sh.
set -uo pipefail

SETUP_COMMAND="curl -fsSL https://mneira10.github.io/box_setup.sh | bash"
TOOLS=(zsh starship nvim btop rg fd bat lazygit fzf zoxide jq herdr)
SKILLS=(upcodes-pr-review grill-me)
PROXY_URL="https://sweep-jawed-captivate.ngrok-free.dev"
RERUN="re-run box_setup.sh"

usage() {
  cat <<'USAGE'
Usage: box_doctor.sh [--no-color]

Checks that everything box_setup.sh sets up is in place and working. Read-only.

  --no-color   Plain output (also when NO_COLOR is set or output isn't a terminal)
  -h, --help   Show this help
USAGE
}

COLOR=1
[ -t 1 ] || COLOR=0
[ -z "${NO_COLOR:-}" ] || COLOR=0

FAILURES=0
WARNINGS=0
PASSED=0

set_colors() {
  if [ "$COLOR" = 1 ]; then
    GREEN=$'\e[32m' YELLOW=$'\e[33m' RED=$'\e[31m' BOLD=$'\e[1m' DIM=$'\e[2m' RESET=$'\e[0m'
  else
    GREEN="" YELLOW="" RED="" BOLD="" DIM="" RESET=""
  fi
}

# Shows paths under $HOME as ~/...
tilde() {
  case "$1" in
    "$HOME" | "$HOME"/*) printf '~%s' "${1#"$HOME"}" ;;
    *) printf '%s' "$1" ;;
  esac
}

section() { printf '\n%s%s%s\n' "$BOLD" "$1" "$RESET"; }
ok() {
  PASSED=$((PASSED + 1))
  printf '  %s✓%s %s\n' "$GREEN" "$RESET" "$1"
}
# warn/fail MESSAGE [FIX]
warn() {
  WARNINGS=$((WARNINGS + 1))
  printf '  %s!%s %s\n' "$YELLOW" "$RESET" "$1"
  [ -z "${2:-}" ] || printf '      %sfix: %s%s\n' "$DIM" "$2" "$RESET"
}
fail() {
  FAILURES=$((FAILURES + 1))
  printf '  %s✗%s %s\n' "$RED" "$RESET" "$1"
  [ -z "${2:-}" ] || printf '      %sfix: %s%s\n' "$DIM" "$2" "$RESET"
}

plural() { if [ "$1" = 1 ]; then printf '1 %s' "$2"; else printf '%s %ss' "$1" "$2"; fi; }

# Runs a command with a time limit when `timeout` is available.
limited() {
  if command -v timeout >/dev/null 2>&1; then timeout 10 "$@"; else "$@"; fi
}

file_mode() { stat -Lc '%a' "$1" 2>/dev/null; }

first_line() {
  local line="${1%%$'\n'*}"
  # Drop terminal escapes (btop bolds its version).
  printf '%s' "$line" | sed $'s/\e\\[[0-9;]*m//g'
}

check_tools() {
  section "Tools in $(tilde "$BIN_DIR")"
  local tool path output status recorded number
  for tool in "${TOOLS[@]}"; do
    path="$BIN_DIR/$tool"
    if [ -L "$path" ] && [ ! -e "$path" ]; then
      fail "$tool: $(tilde "$path") is a broken symlink to $(readlink "$path")" "$RERUN"
      continue
    elif [ ! -e "$path" ]; then
      fail "$tool: not installed ($(tilde "$path") is missing)" "$RERUN"
      continue
    elif [ ! -x "$path" ]; then
      fail "$tool: $(tilde "$path") is not executable" "$RERUN"
      continue
    fi
    output="$(cd / && limited "$path" --version 2>&1)"
    status=$?
    if [ "$status" != 0 ]; then
      fail "$tool: \`$tool --version\` exited with $status: $(first_line "$output")" "$RERUN"
      continue
    fi
    recorded="$(cat "$VERSIONS_DIR/$tool" 2>/dev/null)"
    if [ -z "$recorded" ]; then
      warn "$tool: runs ($(first_line "$output")), but box_setup.sh has no recorded version" \
        "$RERUN"
    elif [ "$tool" = zsh ]; then
      # The recorded tag is the zsh-bin release, not the zsh version inside it.
      ok "zsh: $(first_line "$output" | awk '{print $2}') (zsh-bin $recorded)"
    else
      # Tags look like v1.2.3, 1.2.3 or jq-1.2.3.
      number="${recorded##*[!0-9.]}"
      if [ -n "$number" ] && [[ $output == *"$number"* ]]; then
        ok "$tool $number"
      else
        warn "$tool: reports \"$(first_line "$output")\", but box_setup.sh recorded $recorded" \
          "$RERUN"
      fi
    fi
  done

  case ":$PATH:" in
    *":$BIN_DIR:"* | *":$BIN_DIR/:"*)
      ok "$(tilde "$BIN_DIR") is on PATH"
      local shadowed=() resolved
      for tool in "${TOOLS[@]}"; do
        [ -x "$BIN_DIR/$tool" ] || continue
        resolved="$(type -P "$tool")"
        [ "$resolved" = "$BIN_DIR/$tool" ] || shadowed+=("$tool → $resolved")
      done
      if [ "${#shadowed[@]}" = 0 ]; then
        ok "every tool resolves to its $(tilde "$BIN_DIR") copy"
      else
        warn "found earlier on PATH: $(printf '%s; ' "${shadowed[@]}" | sed 's/; $//')" \
          "put $(tilde "$BIN_DIR") first on PATH (new terminals do this)"
      fi
      ;;
    *)
      warn "$(tilde "$BIN_DIR") is not on PATH in this shell" \
        "open a new terminal, or run: source ~/.bashrc"
      ;;
  esac
}

check_shell_config() {
  section "Shell config"
  local file name rc pattern
  for name in bashrc zshrc zsh_plugins.txt; do
    file="$DEVTOOLS_CONFIG/$name"
    if [ -s "$file" ]; then
      ok "$(tilde "$file") exists"
    else
      fail "$(tilde "$file") is missing or empty" "$RERUN"
    fi
  done
  if [ -s "$DEVTOOLS_CONFIG/bashrc" ]; then
    bash -n "$DEVTOOLS_CONFIG/bashrc" 2>/dev/null \
      || fail "$(tilde "$DEVTOOLS_CONFIG/bashrc") has a syntax error" "$RERUN"
  fi
  if [ -s "$DEVTOOLS_CONFIG/zshrc" ] && [ -x "$BIN_DIR/zsh" ]; then
    "$BIN_DIR/zsh" -n "$DEVTOOLS_CONFIG/zshrc" 2>/dev/null \
      || fail "$(tilde "$DEVTOOLS_CONFIG/zshrc") has a syntax error" "$RERUN"
  fi

  # The same patterns box_setup.sh uses to decide whether the lines are there.
  for rc in .bashrc:.config/devtools/bashrc .zshrc:.config/devtools/zshrc \
      .zshenv:.config/devtools/secrets; do
    file="$HOME/${rc%%:*}"
    pattern="${rc#*:}"
    if grep -qsF "$pattern" "$file"; then
      ok "~/${rc%%:*} sources ~/$pattern"
    elif [ -e "$file" ]; then
      fail "~/${rc%%:*} doesn't source ~/$pattern" "$RERUN"
    else
      fail "~/${rc%%:*} is missing" "$RERUN"
    fi
  done

  if grep -qsF '.config/devtools.bash' "$HOME/.bashrc" || [ -e "$HOME/.config/devtools.bash" ]; then
    warn "~/.config/devtools.bash from an older box_setup.sh is still referenced or present" \
      "$RERUN"
  fi

  if [ -e "$HOME/.config/starship.toml" ]; then
    ok "~/.config/starship.toml exists"
  else
    warn "~/.config/starship.toml is missing, so starship uses its default prompt" "$RERUN"
  fi
}

check_zsh_plugins() {
  section "zsh plugins (antidote)"
  local antidote="$HOME/.local/share/antidote"
  local plugins="$DEVTOOLS_CONFIG/zsh_plugins.txt"
  local static="$DEVTOOLS_CONFIG/zsh_plugins.zsh"
  local path missing=() output
  if [ -f "$antidote/antidote.zsh" ]; then
    ok "antidote is installed in $(tilde "$antidote")"
    [ -d "$antidote/.git" ] \
      || warn "$(tilde "$antidote") is not a git clone, so box_setup.sh can't update it" \
        "delete $(tilde "$antidote"), then $RERUN"
  else
    fail "antidote is not installed ($(tilde "$antidote/antidote.zsh") is missing)" "$RERUN"
  fi

  # antidote load compiles zsh_plugins.txt into zsh_plugins.zsh, which zsh sources.
  # Source that file directly: `antidote load` itself may clone or regenerate files.
  if [ ! -s "$static" ]; then
    fail "the plugins were never loaded ($(tilde "$static") is missing)" "$RERUN"
    return
  fi
  if [ "$plugins" -nt "$static" ]; then
    warn "$(tilde "$static") is older than $(tilde "$plugins")" \
      "open a new zsh terminal to regenerate it"
  fi
  while IFS= read -r path; do
    path="${path//\$HOME/$HOME}"
    [ -e "$path" ] || missing+=("$(tilde "$path")")
  done < <(grep -o '"[^"]*"' "$static" | tr -d '"')
  if [ "${#missing[@]}" != 0 ]; then
    fail "plugin files are missing: ${missing[*]}" "$RERUN"
    return
  fi
  if [ ! -x "$BIN_DIR/zsh" ]; then
    fail "can't test loading the plugins without $(tilde "$BIN_DIR/zsh")" "$RERUN"
    return
  fi
  # Checks one thing from each plugin: completions, git aliases, autosuggestions and
  # syntax highlighting.
  # shellcheck disable=SC2016
  if output="$(cd / && limited "$BIN_DIR/zsh" -f -c '
      source "$1" || exit 1
      (( $+functions[run-compinit] )) || print -u2 "ez-compinit did not load"
      (( $+aliases[gst] )) || print -u2 "the ohmyzsh git plugin did not load"
      (( $+functions[_zsh_autosuggest_start] )) || print -u2 "zsh-autosuggestions did not load"
      (( $+functions[_zsh_highlight] )) || print -u2 "zsh-syntax-highlighting did not load"
    ' zsh "$static" 2>&1)" && [ -z "$output" ]; then
    ok "the zsh plugins load"
  else
    fail "the zsh plugins don't load: $(first_line "$output")" "$RERUN"
  fi
}

check_skills() {
  section "Agent skills"
  local skills_dir="$HOME/.local/share/devtools/skills" skill agent link target problems
  for skill in "${SKILLS[@]}"; do
    target="$skills_dir/$skill"
    if [ ! -f "$target/SKILL.md" ]; then
      fail "$skill: not installed ($(tilde "$target/SKILL.md") is missing)" "$RERUN"
      continue
    fi
    problems=0
    for agent in claude codex; do
      link="$HOME/.$agent/skills/$skill"
      if [ -L "$link" ] && [ "$(readlink "$link")" = "$target" ]; then
        continue
      fi
      problems=1
      if [ -L "$link" ]; then
        fail "$skill: $(tilde "$link") links to $(readlink "$link") instead" "$RERUN"
      elif [ -e "$link" ]; then
        fail "$skill: $(tilde "$link") is a separate copy, not a link to $(tilde "$target")" \
          "$RERUN (it backs up the copy)"
      else
        fail "$skill: $(tilde "$link") is missing" "$RERUN"
      fi
    done
    [ "$problems" = 1 ] || ok "$skill: installed and linked for Claude Code and Codex"
  done
}

check_git() {
  section "git"
  if ! command -v git >/dev/null 2>&1; then
    fail "git is not installed" "install git, then $RERUN"
    return
  fi
  local key value
  for key in user.name user.email; do
    value="$(cd / && git config --global --get "$key" 2>/dev/null)"
    if [ -n "$value" ]; then
      ok "$key is $value"
    else
      fail "$key is not set globally" "$RERUN"
    fi
  done
}

check_proxy() {
  section "CLIProxyAPI proxy"
  local secrets="$DEVTOOLS_CONFIG/secrets"
  local settings="$HOME/.claude/settings.json"
  local config="$HOME/.codex/config.toml"
  local jq key mode value toml_key block stamp runtime_id

  if [ ! -e "$secrets" ]; then
    if grep -qsF "$PROXY_URL" "$settings" "$config"; then
      fail "Claude Code or Codex points at the proxy, but $(tilde "$secrets") is missing" \
        "$RERUN and enter the key when asked"
    else
      warn "not set up (box_setup.sh skips it when no key is given)" \
        "to set it up, $RERUN and enter the key when asked"
    fi
    return
  fi

  mode="$(file_mode "$secrets")"
  if [ "$mode" = 600 ]; then
    ok "$(tilde "$secrets") exists with mode 600"
  else
    fail "$(tilde "$secrets") has mode $mode instead of 600" "chmod 600 $(tilde "$secrets")"
  fi
  # Read the key in a child shell and never print it.
  key="$(env -u CLIPROXY_API_KEY bash -c \
    'source "$1" >/dev/null 2>&1; printf %s "${CLIPROXY_API_KEY:-}"' bash "$secrets" 2>/dev/null)"
  if [ -n "$key" ]; then
    ok "$(tilde "$secrets") sets CLIPROXY_API_KEY"
  else
    fail "$(tilde "$secrets") doesn't set CLIPROXY_API_KEY" "$RERUN and enter the key when asked"
  fi

  if [ -x "$BIN_DIR/jq" ]; then
    jq="$BIN_DIR/jq"
  elif command -v jq >/dev/null 2>&1; then
    jq=jq
  else
    jq=""
  fi
  if [ ! -f "$settings" ]; then
    fail "Claude Code: $(tilde "$settings") is missing" "$RERUN"
  elif [ -z "$jq" ]; then
    fail "Claude Code: can't check $(tilde "$settings") without jq" "$RERUN"
  elif ! "$jq" -e . "$settings" >/dev/null 2>&1; then
    fail "Claude Code: $(tilde "$settings") is not valid JSON" "fix the file, then $RERUN"
  else
    value="$("$jq" -r '.env.ANTHROPIC_BASE_URL // empty' "$settings")"
    if [ "$value" = "$PROXY_URL" ]; then
      ok "Claude Code: env.ANTHROPIC_BASE_URL is the proxy"
    elif [ -z "$value" ]; then
      fail "Claude Code: env.ANTHROPIC_BASE_URL is not set in $(tilde "$settings")" "$RERUN"
    else
      fail "Claude Code: env.ANTHROPIC_BASE_URL is $value, not $PROXY_URL" "$RERUN"
    fi
    if [ -z "$("$jq" -r '.env.ANTHROPIC_AUTH_TOKEN // empty' "$settings")" ]; then
      fail "Claude Code: env.ANTHROPIC_AUTH_TOKEN is not set in $(tilde "$settings")" "$RERUN"
    elif [ -n "$key" ] && ! DOCTOR_KEY="$key" "$jq" -e \
        '.env.ANTHROPIC_AUTH_TOKEN == env.DOCTOR_KEY' "$settings" >/dev/null; then
      fail "Claude Code: env.ANTHROPIC_AUTH_TOKEN differs from the saved key" "$RERUN"
    else
      ok "Claude Code: env.ANTHROPIC_AUTH_TOKEN is set"
    fi
    mode="$(file_mode "$settings")"
    [ "$mode" = 600 ] \
      || fail "Claude Code: $(tilde "$settings") has mode $mode instead of 600" \
        "chmod 600 $(tilde "$settings")"
  fi

  if [ ! -f "$config" ]; then
    fail "Codex: $(tilde "$config") is missing" "$RERUN"
  else
    # model_provider is a top-level key, so it must come before the first table.
    # Known limits: these checks treat any line starting with "[" as a table header,
    # unlike box_setup.sh, which follows multi-line strings and arrays. That holds for
    # files box_setup.sh wrote, because its block comes first. Profiles that set their
    # own model_provider aren't checked.
    if awk '/^[[:space:]]*\[/ { exit }
        /^[[:space:]]*model_provider[[:space:]]*=[[:space:]]*"cliproxy"/ { found = 1 }
        END { exit !found }' "$config"; then
      ok "Codex: model_provider is cliproxy"
    else
      fail "Codex: $(tilde "$config") doesn't set model_provider = \"cliproxy\" at the top" \
        "$RERUN"
    fi
    block="$(awk '/^[[:space:]]*\[/ { inside = /^[[:space:]]*\[model_providers\.cliproxy\]/ }
      inside' "$config")"
    if [ -z "$block" ]; then
      fail "Codex: $(tilde "$config") has no [model_providers.cliproxy] table" "$RERUN"
    else
      if grep -qxF "base_url = \"$PROXY_URL/v1\"" <<<"$block"; then
        ok "Codex: [model_providers.cliproxy] points at the proxy"
      else
        fail "Codex: [model_providers.cliproxy] base_url is not $PROXY_URL/v1" "$RERUN"
      fi
      if ! grep -q '^experimental_bearer_token = ' <<<"$block"; then
        fail "Codex: [model_providers.cliproxy] has no experimental_bearer_token" "$RERUN"
      elif [ -n "$key" ] && [ -n "$jq" ]; then
        # box_setup.sh writes the key as a JSON string, which is also valid TOML.
        toml_key="$(DOCTOR_KEY="$key" "$jq" -rn 'env.DOCTOR_KEY | tojson')"
        if grep -qxF "experimental_bearer_token = $toml_key" <<<"$block"; then
          ok "Codex: experimental_bearer_token matches the saved key"
        else
          fail "Codex: experimental_bearer_token differs from the saved key" "$RERUN"
        fi
      else
        ok "Codex: experimental_bearer_token is set"
      fi
    fi
    mode="$(file_mode "$config")"
    [ "$mode" = 600 ] \
      || fail "Codex: $(tilde "$config") has mode $mode instead of 600" \
        "chmod 600 $(tilde "$config")"

    # box_setup.sh restarts the Codex daemon after the proxy config changes, and once
    # per boot or container. Mirror its test so a pending restart shows up here.
    stamp="$VERSIONS_DIR/codex-proxy-restarted"
    runtime_id="$(cat /proc/sys/kernel/random/boot_id 2>/dev/null) $(readlink /proc/self/ns/pid 2>/dev/null)"
    if command -v codex >/dev/null 2>&1; then
      if [ ! -f "$stamp" ] || [ "$(cat "$stamp")" != "$runtime_id" ] \
          || [ "$secrets" -nt "$stamp" ] || [ "$config" -nt "$stamp" ]; then
        warn "Codex: the daemon may not have loaded the current proxy config" \
          "$RERUN, or restart Codex"
      else
        ok "Codex: the daemon was restarted after the last proxy change"
      fi
    fi
  fi
}

check_lazyvim() {
  section "Neovim (LazyVim)"
  local nvim_dir="$HOME/.config/nvim"
  local managed="$nvim_dir/lua/plugins/devtools.lua"
  local lazy_dir="${XDG_DATA_HOME:-$HOME/.local/share}/nvim/lazy"
  if [ ! -d "$nvim_dir" ]; then
    fail "$(tilde "$nvim_dir") is missing" "$RERUN"
    return
  fi
  if grep -qsF LazyVim "$nvim_dir/lua/config/lazy.lua"; then
    ok "$(tilde "$nvim_dir") is a LazyVim config"
  else
    warn "$(tilde "$nvim_dir") doesn't look like the LazyVim starter" \
      "box_setup.sh leaves an existing config alone; move it aside and $RERUN for LazyVim"
  fi
  if grep -qsF 'folke/snacks.nvim' "$managed"; then
    ok "$(tilde "$managed") exists"
  else
    fail "$(tilde "$managed") is missing or changed" "$RERUN"
  fi
  if [ -d "$lazy_dir/lazy.nvim" ] && [ -d "$lazy_dir/LazyVim" ]; then
    ok "the LazyVim plugins are downloaded"
  else
    warn "the LazyVim plugins aren't downloaded yet ($(tilde "$lazy_dir"))" \
      "start nvim once, or $RERUN"
  fi
}

main() {
  local arg
  for arg in "$@"; do
    case "$arg" in
      --no-color) COLOR=0 ;;
      -h | --help) usage; exit 0 ;;
      *) printf 'box_doctor.sh: unknown option: %s\n\n' "$arg" >&2; usage >&2; exit 2 ;;
    esac
  done
  set_colors

  if [ -z "${HOME:-}" ]; then
    printf 'box_doctor.sh: HOME is not set\n' >&2
    exit 2
  fi
  BIN_DIR="$HOME/.local/bin"
  VERSIONS_DIR="$HOME/.local/share/devtools/versions"
  DEVTOOLS_CONFIG="$HOME/.config/devtools"

  printf '%sChecking the box_setup.sh install in %s%s\n' "$BOLD" "$HOME" "$RESET"
  check_tools
  check_shell_config
  check_zsh_plugins
  check_skills
  check_git
  check_proxy
  check_lazyvim

  printf '\n'
  if [ "$FAILURES" = 0 ] && [ "$WARNINGS" = 0 ]; then
    printf '%sAll %s checks passed.%s\n' "$GREEN" "$PASSED" "$RESET"
  elif [ "$FAILURES" = 0 ]; then
    printf '%sNo problems, %s.%s\n' "$YELLOW" "$(plural "$WARNINGS" warning)" "$RESET"
  else
    printf '%s%s, %s.%s\n' "$RED" "$(plural "$FAILURES" problem)" \
      "$(plural "$WARNINGS" warning)" "$RESET"
  fi
  if [ "$FAILURES" != 0 ] || [ "$WARNINGS" != 0 ]; then
    printf '\nTo re-run box_setup.sh:\n\n    %s\n' "$SETUP_COMMAND"
  fi
  [ "$FAILURES" = 0 ] || exit 1
  exit 0
}

# Everything above is only definitions, so bash has read the whole script before
# anything runs. Under `curl | bash` stdin is the script itself; keep commands off it.
main "$@" </dev/null
