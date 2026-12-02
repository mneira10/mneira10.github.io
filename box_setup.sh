#!/usr/bin/env bash
# Installs personal tools into $HOME so they survive Dev Container rebuilds
# (/home/ubuntu is a named volume; anything installed with apt is lost on rebuild).
# Safe to re-run: each run checks for updates, but unchanged tools, skills and managed
# configuration stay in place. Codex restarts only when its proxy setup needs applying.
# Points Claude Code and Codex at the CLIProxyAPI proxy; uses $CLIPROXY_API_KEY or the
# saved key, and asks only when neither is available.
# Sets the git user name and email when they are not configured yet.
# Terminals start in zsh; set DEVTOOLS_NO_ZSH=1 to stay in bash.
#
#   curl -fsSL https://mneira10.github.io/box_setup.sh | bash
#
# To check later that everything is in place, without changing anything:
#
#   curl -fsSL https://mneira10.github.io/box_doctor.sh | bash
set -euo pipefail

BIN_DIR="$HOME/.local/bin"
OPT_DIR="$HOME/.local/opt"
VERSIONS_DIR="$HOME/.local/share/devtools/versions"
mkdir -p "$BIN_DIR" "$OPT_DIR" "$VERSIONS_DIR" "$HOME/.config"
export PATH="$BIN_DIR:$PATH"

# Release assets don't agree on architecture names:
#   {arch}  x86_64 / aarch64   (Rust-style targets)
#   {goarch} amd64 / arm64     (Go-style)
#   {mixed} x86_64 / arm64     (Neovim, lazygit)
case "$(uname -m)" in
  x86_64 | amd64) ARCH=x86_64 GOARCH=amd64 MIXED_ARCH=x86_64 ;;
  aarch64 | arm64) ARCH=aarch64 GOARCH=arm64 MIXED_ARCH=arm64 ;;
  *) echo "Unsupported architecture: $(uname -m)" >&2; exit 1 ;;
esac

log() { printf '\n==> %s\n' "$*"; }

# Preserve existing files (including permissions and timestamps) when their generated
# contents haven't changed. Read stdin completely before opening the destination.
write_if_changed() {
  local file="$1" tmp
  tmp="$(mktemp)"
  cat >"$tmp"
  if ! cmp -s "$tmp" "$file"; then
    cat "$tmp" >"$file"
  fi
  rm -f "$tmp"
}

ensure_private_file() {
  if [ "$(stat -Lc '%a' "$1")" != 600 ]; then
    chmod 600 "$1"
  fi
}

# Succeeds if `name` should be (re)installed: `path` is missing, or it was installed from
# a release other than `version`. Call mark_installed after installing it.
needs_update() {
  local name="$1" version="$2" path="$3"
  if [ -e "$path" ] && [ "$(cat "$VERSIONS_DIR/$name" 2>/dev/null)" = "$version" ]; then
    log "$name is up to date ($version)"
    return 1
  fi
}

mark_installed() {
  echo "$2" >"$VERSIONS_DIR/$1"
}

# Prints the latest release tag of a GitHub repo, e.g. `v10.5.0`. Follows the
# /releases/latest redirect instead of using the API, which is rate limited.
latest_tag() {
  local url
  url="$(curl -fsSLI -o /dev/null -w '%{url_effective}' "https://github.com/$1/releases/latest")"
  echo "${url##*/}"
}

# Downloads the latest release of a GitHub repo and copies the named binary into
# $BIN_DIR. `asset` is either a tarball containing the binary or the binary itself, and
# may use {tag}, {version} (the tag without a leading `v`), {arch}, {goarch} and {mixed}.
install_github_binary() {
  local repo="$1" asset="$2" binary="$3" tag tmp
  tag="$(latest_tag "$repo")"
  needs_update "$binary" "$tag" "$BIN_DIR/$binary" || return 0
  log "Installing $binary $tag"
  asset="${asset//\{tag\}/$tag}"
  asset="${asset//\{version\}/${tag#v}}"
  asset="${asset//\{arch\}/$ARCH}"
  asset="${asset//\{goarch\}/$GOARCH}"
  asset="${asset//\{mixed\}/$MIXED_ARCH}"
  tmp="$(mktemp -d)"
  if [[ $asset == *.tar.gz ]]; then
    curl -fsSL "https://github.com/$repo/releases/download/$tag/$asset" | tar -xz -C "$tmp"
  else
    curl -fsSL -o "$tmp/$binary" "https://github.com/$repo/releases/download/$tag/$asset"
  fi
  install -m 0755 "$(find "$tmp" -type f -name "$binary" | head -1)" "$BIN_DIR/$binary"
  rm -rf "$tmp"
  mark_installed "$binary" "$tag"
}

# Keep one installed copy, shared by Codex and Claude. A local checkout supplies the
# files directly; curl | bash downloads them from this repo, like the tools above.
install_agent_skills() (
  local setup_script="${1:-}" source_dir="" tmp="" skill agent target link backup
  local skills_dir="$HOME/.local/share/devtools/skills"
  local backups_dir="$HOME/.local/share/devtools/skill-backups"
  local skills=(upcodes-pr-review grill-me)
  trap '[ -z "$tmp" ] || rm -rf "$tmp"' EXIT

  if [ -n "$setup_script" ] && [ -d "$(dirname "$setup_script")/skills" ]; then
    source_dir="$(cd "$(dirname "$setup_script")/skills" && pwd)"
  fi

  if [ -z "$source_dir" ]; then
    log "Downloading agent skills"
    tmp="$(mktemp -d)"
    curl -fsSL https://github.com/mneira10/mneira10.github.io/archive/refs/heads/master.tar.gz \
      | tar -xz -C "$tmp" --strip-components=1
    source_dir="$tmp/skills"
  fi
  # Check the bundle before replacing any installed skills.
  for skill in "${skills[@]}"; do
    if [ ! -f "$source_dir/$skill/SKILL.md" ]; then
      echo "Missing skill: $source_dir/$skill/SKILL.md" >&2
      exit 1
    fi
  done

  mkdir -p "$skills_dir" "$HOME/.codex/skills" "$HOME/.claude/skills"
  for skill in "${skills[@]}"; do
    target="$skills_dir/$skill"
    if [ -d "$target" ] && diff -qr "$source_dir/$skill" "$target" >/dev/null; then
      log "$skill skill is up to date"
    else
      log "Installing $skill skill"
      rm -rf "$target"
      cp -R "$source_dir/$skill" "$target"
    fi

    for agent in codex claude; do
      link="$HOME/.$agent/skills/$skill"
      if [ -L "$link" ] && [ "$(readlink "$link")" = "$target" ]; then
        continue
      fi
      # Keep pre-existing copies and links outside the discovery directories, so they
      # don't appear as duplicate skills. Unrelated skills are never touched.
      if [ -e "$link" ] || [ -L "$link" ]; then
        mkdir -p "$backups_dir"
        backup="$(mktemp -d "$backups_dir/$agent-$skill.XXXXXX")"
        mv "$link" "$backup/$skill"
        log "Backed up $link to $backup/$skill"
      fi
      ln -sfnT "$target" "$link"
    done
  done
)

install_agent_skills "${BASH_SOURCE[0]:-}"

NVIM_TAG="$(latest_tag neovim/neovim)"
if needs_update nvim "$NVIM_TAG" "$BIN_DIR/nvim"; then
  log "Installing Neovim $NVIM_TAG"
  rm -rf "$OPT_DIR/nvim"
  mkdir -p "$OPT_DIR/nvim"
  curl -fsSL "https://github.com/neovim/neovim/releases/download/$NVIM_TAG/nvim-linux-${MIXED_ARCH}.tar.gz" \
    | tar -xz -C "$OPT_DIR/nvim" --strip-components=1
  ln -sf "$OPT_DIR/nvim/bin/nvim" "$BIN_DIR/nvim"
  mark_installed nvim "$NVIM_TAG"
fi

install_github_binary aristocratos/btop "btop-{arch}-unknown-linux-musl.tar.gz" btop
install_github_binary BurntSushi/ripgrep "ripgrep-{version}-{arch}-unknown-linux-musl.tar.gz" rg
install_github_binary sharkdp/fd "fd-{tag}-{arch}-unknown-linux-musl.tar.gz" fd
install_github_binary sharkdp/bat "bat-{tag}-{arch}-unknown-linux-musl.tar.gz" bat
install_github_binary jesseduffield/lazygit "lazygit_{version}_linux_{mixed}.tar.gz" lazygit
install_github_binary junegunn/fzf "fzf-{version}-linux_{goarch}.tar.gz" fzf
install_github_binary ajeetdsouza/zoxide "zoxide-{version}-{arch}-unknown-linux-musl.tar.gz" zoxide
install_github_binary starship/starship "starship-{arch}-unknown-linux-musl.tar.gz" starship
install_github_binary jqlang/jq "jq-linux-{goarch}" jq

# The installer downloads whatever release this manifest names.
HERDR_VERSION="$(curl -fsSL https://herdr.dev/latest.json | jq -r .version)"
if needs_update herdr "$HERDR_VERSION" "$BIN_DIR/herdr"; then
  log "Installing herdr $HERDR_VERSION"
  curl -fsSL https://herdr.dev/install.sh | HERDR_INSTALL_DIR="$BIN_DIR" sh
  mark_installed herdr "$HERDR_VERSION"
fi

# A static zsh build, since zsh from apt would be lost on every Dev Container rebuild. The
# shell config below runs ~/.local/bin/zsh, so a zsh elsewhere on PATH doesn't count.
ZSH_BIN_TAG="$(latest_tag romkatv/zsh-bin)"
if needs_update zsh "$ZSH_BIN_TAG" "$BIN_DIR/zsh"; then
  log "Installing zsh $ZSH_BIN_TAG"
  sh -c "$(curl -fsSL https://raw.githubusercontent.com/romkatv/zsh-bin/master/install)" \
    -- -q -d "$HOME/.local" -e no
  mark_installed zsh "$ZSH_BIN_TAG"
fi

ANTIDOTE_DIR="$HOME/.local/share/antidote"
if [ -d "$ANTIDOTE_DIR/.git" ]; then
  log "Updating antidote (zsh plugin manager)"
  git -C "$ANTIDOTE_DIR" pull --quiet --ff-only
else
  log "Installing antidote (zsh plugin manager)"
  git clone --quiet --depth 1 https://github.com/mattmc3/antidote "$ANTIDOTE_DIR"
fi

log "Configuring bash and zsh"
# The files under ~/.config/devtools/ are managed by this script. Put your own additions
# in ~/.bashrc and ~/.zshrc instead.
mkdir -p "$HOME/.config/devtools"
rm -f "$HOME/.config/devtools.bash"  # Moved into ~/.config/devtools/.

write_if_changed "$HOME/.config/devtools/bashrc" <<'RC'
export PATH="$HOME/.local/bin:$PATH"
[ -f "$HOME/.config/devtools/secrets" ] && source "$HOME/.config/devtools/secrets"
# Terminals start bash, so hand interactive sessions over to zsh. Skip `bash -c`
# (editors and agents run commands that way) and set DEVTOOLS_NO_ZSH=1 to stay in bash.
if [[ $- == *i* && -z ${BASH_EXECUTION_STRING:-} && -t 0 && -z ${DEVTOOLS_NO_ZSH:-} \
      && -x $HOME/.local/bin/zsh ]]; then
  export SHELL="$HOME/.local/bin/zsh"
  exec "$SHELL" -l
fi
if [[ $- == *i* ]]; then
  eval "$(fzf --bash)"         # Ctrl-R history search, Ctrl-T file search, Alt-C cd
  eval "$(zoxide init bash)"   # `z <dir>` jumps to frequently used directories
fi
RC

write_if_changed "$HOME/.config/devtools/zsh_plugins.txt" <<'PLUGINS'
# Defers compinit until all plugins have added their completions.
mattmc3/ez-compinit
zsh-users/zsh-completions kind:fpath path:src
# Git aliases like gst, gco, gcmsg, gp (see `alias | grep git`).
ohmyzsh/ohmyzsh path:lib/git.zsh
ohmyzsh/ohmyzsh path:plugins/git
zsh-users/zsh-autosuggestions
# Must be last so it can highlight what the other plugins define.
zsh-users/zsh-syntax-highlighting
PLUGINS

write_if_changed "$HOME/.config/devtools/zshrc" <<'RC'
export PATH="$HOME/.local/bin:$PATH"
export SHELL="$HOME/.local/bin/zsh"

HISTFILE=~/.zsh_history
HISTSIZE=32768
SAVEHIST=32768
setopt APPEND_HISTORY SHARE_HISTORY HIST_IGNORE_ALL_DUPS HIST_IGNORE_SPACE \
  HIST_REDUCE_BLANKS HIST_VERIFY
setopt COMPLETE_IN_WORD ALWAYS_TO_END AUTO_LIST AUTO_MENU
zstyle ':completion:*' menu select
zstyle ':completion:*' matcher-list 'm:{a-z}={A-Za-z}'

source "$HOME/.local/share/antidote/antidote.zsh"
antidote load "$HOME/.config/devtools/zsh_plugins.txt"

# The oh-my-zsh git plugin's `gl` is `git pull`; use a compact log graph instead.
alias gl="git log --graph --pretty=format:'%Cred%h%Creset -%C(auto)%d%Creset %s %Cgreen(%cd) %C(bold blue)<%an>%Creset' --date=short"

eval "$(fzf --zsh)"            # Ctrl-R history search, Ctrl-T file search, Alt-C cd
eval "$(zoxide init zsh)"      # `z <dir>` jumps to frequently used directories
eval "$(starship init zsh)"
RC

# Adds `line` to `file` unless something already matches `pattern`.
ensure_line() {
  local file="$1" pattern="$2" line="$3"
  grep -qsF "$pattern" "$file" || echo "$line" >>"$file"
}
# Earlier versions of this script sourced ~/.config/devtools.bash.
if grep -qsF '.config/devtools.bash' "$HOME/.bashrc"; then
  sed -i '/\.config\/devtools\.bash/d' "$HOME/.bashrc"
fi
ensure_line "$HOME/.bashrc" '.config/devtools/bashrc' 'source "$HOME/.config/devtools/bashrc"'
ensure_line "$HOME/.zshrc" '.config/devtools/zshrc' 'source "$HOME/.config/devtools/zshrc"'
# ~/.zshenv is read by every zsh, including non-interactive ones that agents start.
ensure_line "$HOME/.zshenv" '.config/devtools/secrets' \
  '[ -f "$HOME/.config/devtools/secrets" ] && source "$HOME/.config/devtools/secrets"'

if [ ! -e "$HOME/.config/starship.toml" ]; then
  cat >"$HOME/.config/starship.toml" <<'TOML'
add_newline = true
command_timeout = 200
format = "[$directory$git_branch$git_status]($style)$character"

[character]
error_symbol = "[✗](bold cyan)"
success_symbol = "[❯](bold cyan)"

[directory]
truncation_length = 2
truncation_symbol = "…/"
repo_root_style = "bold cyan"
repo_root_format = "[$repo_root]($repo_root_style)[$path]($style)[$read_only]($read_only_style) "

[git_branch]
format = "[$branch]($style) "
style = "italic cyan"

[git_status]
format     = '[$all_status]($style)'
style      = "cyan"
ahead      = "⇡${count} "
diverged   = "⇕⇡${ahead_count}⇣${behind_count} "
behind     = "⇣${count} "
conflicted = " "
up_to_date = " "
untracked  = "? "
modified   = " "
stashed    = ""
staged     = ""
renamed    = ""
deleted    = ""
TOML
fi

# Download and update the zsh plugins now so the first terminal doesn't have to.
"$BIN_DIR/zsh" -c "source '$ANTIDOTE_DIR/antidote.zsh' \
  && antidote load '$HOME/.config/devtools/zsh_plugins.txt' && antidote update --bundles"

# Sets the commit identity unless one is already configured, so a different identity
# set by hand (or forwarded by the Dev Container) is kept.
log "Configuring git"
for setting in "user.name=Mauro Neira" "user.email=mauro@up.codes"; do
  if [ -z "$(git config --global "${setting%%=*}" || true)" ]; then
    git config --global "${setting%%=*}" "${setting#*=}"
  fi
done

PROXY_URL="https://sweep-jawed-captivate.ngrok-free.dev"
SECRETS_FILE="$HOME/.config/devtools/secrets"
PROXY_RESTART_STAMP="$VERSIONS_DIR/codex-proxy-restarted"
# HOME survives container rebuilds, but a new runtime is a fresh daemon setup.
# The boot ID and PID namespace identify host reboots and new containers.
PROXY_RUNTIME_ID="$(cat /proc/sys/kernel/random/boot_id) $(readlink /proc/self/ns/pid)"
AGENT_PROXY_CONFIGURED=0

# Copies ~/.codex/config.toml without the devtools blocks, commenting out the user lines
# they replace: top-level model and model_provider, and any cliproxy provider. It
# follows strings and multi-line values, so only real keys and table headers count.
# Known limits, all rare, since it is not a full TOML parser:
# - A quoted top-level key ("model" = ...), an inline provider table
#   (model_providers = { cliproxy = {...} }) or a multi-line string closed by extra
#   quotes ("""") isn't recognized, so the result can contain duplicate keys.
# - Sub-tables such as [model_providers.cliproxy.http_headers] are kept, so they merge
#   into the managed cliproxy provider.
# - Tested with GNU awk, including --posix, but not with mawk.
CODEX_CONFIG_AWK="$(cat <<'AWK'
# Updates ml (the open multi-line string delimiter) and depth (open brackets) after line.
function scan(line,   i, n, c) {
  n = length(line)
  for (i = 1; i <= n; i++) {
    c = substr(line, i, 1)
    if (ml != "") {
      if (ml == "\"\"\"" && c == "\\") i++
      else if (substr(line, i, 3) == ml) { ml = ""; i += 2 }
    } else if (substr(line, i, 3) == "\"\"\"" || substr(line, i, 3) == "'''") {
      ml = substr(line, i, 3); i += 2
    } else if (c == "\"") {
      for (i++; i <= n && substr(line, i, 1) != "\""; i++)
        if (substr(line, i, 1) == "\\") i++
    } else if (c == "'") {
      for (i++; i <= n && substr(line, i, 1) != "'"; i++) {}
    } else if (c == "#") {
      break
    } else if (c == "[" || c == "{") {
      depth++
    } else if (c == "]" || c == "}") {
      depth--
    }
  }
  if (depth < 0) depth = 0
}
BEGIN {
  s = "[[:space:]]*"
  cliproxy = s "(cliproxy|\"cliproxy\"|'cliproxy')" s
  provider_header = "^" s "\\[" s "model_providers" s "\\." cliproxy "\\]"
  providers_header = "^" s "\\[" s "model_providers" s "\\]"
  providers_key = "^" cliproxy "[.=]"
}
/^# >>> devtools cliproxy >>>/ { managed = 1; next }
managed { if (/^# <<< devtools cliproxy <<</) managed = 0; next }
{
  # Lines inside a multi-line value keep the decision made for their key.
  starts_entry = ml == "" && depth == 0
  if (starts_entry && /^[[:space:]]*\[/) {
    table = 1
    in_provider = $0 ~ provider_header
    in_providers = $0 ~ providers_header
    replaced = in_provider
  } else {
    if (starts_entry) {
      replaced = in_provider || (!table && $0 ~ ("^" s "(model|model_provider)" s "=")) \
        || (!table && $0 ~ ("^" s "model_providers" s "\\." cliproxy "[.=]")) \
        || (in_providers && $0 ~ providers_key)
    }
    scan($0)
  }
  if (replaced && $0 !~ /^[[:space:]]*(#|$)/) $0 = "# Replaced by devtools cliproxy: " $0
}
# Drop leading and trailing blank lines, so reruns do not add more.
/^[[:space:]]*$/ { blanks = blanks "\n"; next }
{ if (printed) printf "%s", blanks; blanks = ""; printed = 1; print }
END { if (printed) print "" }
AWK
)"

# Points Claude Code and Codex at the CLIProxyAPI proxy. The key is saved in
# $SECRETS_FILE, which bash and zsh source, in Claude Code's settings, and in Codex's
# config.toml. Uses $CLIPROXY_API_KEY or the saved key; asks on a terminal only if
# neither is available.
configure_agent_proxy() {
  local key="${CLIPROXY_API_KEY:-}" input settings config toml_key tmp
  if [ -z "$key" ] && [ -f "$SECRETS_FILE" ]; then
    key="$(source "$SECRETS_FILE" && printf '%s' "${CLIPROXY_API_KEY:-}")"
  fi
  # curl | bash uses stdin for the script, so read the key from the terminal.
  if [ -z "$key" ] && { : </dev/tty; } 2>/dev/null; then
    printf 'CLIProxyAPI key (Enter skips the proxy setup): ' >/dev/tty
    IFS= read -rs input </dev/tty || true
    printf '\n' >/dev/tty
    [ -z "$input" ] || key="$input"
  fi
  if [ -z "$key" ]; then
    log "No CLIProxyAPI key, skipping the Claude Code and Codex proxy setup"
    return 0
  fi

  log "Pointing Claude Code and Codex at $PROXY_URL"
  (umask 077 && printf 'export CLIPROXY_API_KEY=%q\n' "$key" | write_if_changed "$SECRETS_FILE")
  ensure_private_file "$SECRETS_FILE"

  # Merge the two env entries into the existing settings; everything else is kept. An
  # empty file counts as {}, and a file jq can't merge stops setup instead of being lost.
  settings="$HOME/.claude/settings.json"
  mkdir -p "$HOME/.claude"
  [ -e "$settings" ] || (umask 077 && touch "$settings")
  ensure_private_file "$settings"
  tmp="$(mktemp)"
  if ! jq -n --arg url "$PROXY_URL" --arg key "$key" '
      [inputs] | (.[0] // {})
      | if type != "object" then error("the top level is not an object")
        elif (.env // {} | type) != "object" then error("env is not an object")
        else .env.ANTHROPIC_BASE_URL = $url | .env.ANTHROPIC_AUTH_TOKEN = $key end
    ' "$settings" >"$tmp"; then
    rm -f "$tmp"
    echo "Can't merge the proxy settings into $settings; fix it, then rerun." >&2
    return 1
  fi
  write_if_changed "$settings" <"$tmp"
  rm "$tmp"

  # Rewrite the managed blocks between the markers and keep everything else. The
  # top-level keys must come before any table. User settings they replace are commented
  # out rather than deleted, so they can be restored and TOML sees no duplicate keys.
  # Known limits:
  # - Only the top-level provider is set. A profile with its own model_provider or
  #   model still wins when it is active (a top-level profile = "..." or --profile).
  # - The top-level model is always gpt-6.1-sol. An uncommented user model is
  #   commented out again on the next run.
  # - Nothing removes the managed blocks or restores the commented lines when the
  #   proxy is no longer wanted; that is a manual edit.
  # - experimental_bearer_token is an experimental Codex setting and may change.
  config="$HOME/.codex/config.toml"
  mkdir -p "$HOME/.codex"
  [ -e "$config" ] || (umask 077 && touch "$config")
  ensure_private_file "$config"
  # A JSON string from jq is also a valid TOML basic string.
  toml_key="$(jq -rn --arg key "$key" '$key | tojson')"
  tmp="$(mktemp)"
  {
    cat <<'TOML'
# >>> devtools cliproxy >>>
model_provider = "cliproxy"
model = "gpt-6.1-sol"
# <<< devtools cliproxy <<<

TOML
    awk "$CODEX_CONFIG_AWK" "$config"
    cat <<TOML
# >>> devtools cliproxy >>>
[model_providers.cliproxy]
name = "CLIProxyAPI"
base_url = "$PROXY_URL/v1"
wire_api = "responses"
experimental_bearer_token = $toml_key
# <<< devtools cliproxy <<<
TOML
  } >"$tmp"
  write_if_changed "$config" <"$tmp"
  rm "$tmp"
  AGENT_PROXY_CONFIGURED=1
}

configure_agent_proxy

log "Installing LazyVim"
if [ -e "$HOME/.config/nvim" ]; then
  echo "~/.config/nvim already exists, leaving it alone."
else
  git clone --depth 1 https://github.com/LazyVim/starter "$HOME/.config/nvim"
  rm -rf "$HOME/.config/nvim/.git"
fi
# This file is managed by the script; put your own plugin config in other files.
mkdir -p "$HOME/.config/nvim/lua/plugins"
write_if_changed "$HOME/.config/nvim/lua/plugins/devtools.lua" <<'LUA'
-- Show dotfiles like .github in the explorer and pickers. Gitignored files like .venv
-- stay hidden; toggle them with `I` in the explorer or Alt-i in pickers.
return {
  "folke/snacks.nvim",
  opts = {
    picker = {
      sources = {
        explorer = { hidden = true },
        files = { hidden = true },
        grep = { hidden = true },
      },
    },
  },
}
LUA
# Download plugins now so the first `nvim` doesn't have to.
nvim --headless "+Lazy! sync" +qa

log "Installed"
for tool in zsh starship nvim btop rg fd bat lazygit fzf zoxide jq herdr; do
  printf '%-8s %s\n' "$tool" "$("$tool" --version 2>&1 | head -1)"
done

# Restart only after setup succeeds and proxy files have changed since the last
# successful restart. Leaving the stamp untouched on failure makes the next run retry.
# An absent stamp also applies existing proxy settings on the first run after upgrading.
if [ "$AGENT_PROXY_CONFIGURED" = 1 ] && command -v codex >/dev/null 2>&1 \
    && { [ ! -f "$PROXY_RESTART_STAMP" ] \
      || [ "$(cat "$PROXY_RESTART_STAMP")" != "$PROXY_RUNTIME_ID" ] \
      || [ "$SECRETS_FILE" -nt "$PROXY_RESTART_STAMP" ] \
      || [ "$HOME/.codex/config.toml" -nt "$PROXY_RESTART_STAMP" ]; }; then
  if codex app-server daemon restart --help >/dev/null 2>&1; then
    log "Restarting the Codex daemon to load the proxy config"
    codex app-server daemon restart
    printf '%s\n' "$PROXY_RUNTIME_ID" >"$PROXY_RESTART_STAMP"
  else
    log "This Codex version cannot restart its daemon; restart Codex to load the proxy config"
  fi
fi

# This script runs in its own process, so it can't change the shell that launched it.
log "Done. To switch this shell to zsh with the new tools, run:"
echo
echo "    source ~/.bashrc"
echo
echo "New terminals start in zsh automatically."
