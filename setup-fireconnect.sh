#!/usr/bin/env bash
set -euo pipefail

INSTALL_URL="https://nexus.fireworks.ai/install.sh"

for arg in "$@"; do
  case "${arg}" in
    # Accepted as a no-op so old invocations still work; vision models are now the default.
    --exp-vision-models) ;;
    *) echo "Unknown option: ${arg}" >&2; exit 2 ;;
  esac
done

fetch() {
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL "$1"
  else
    wget -qO- "$1"
  fi
}

# The installer puts the launcher at ~/.local/bin, which may not be on PATH
# in the current shell session yet, so fall back to it explicitly.
resolve_nexus() {
  if command -v nexus >/dev/null 2>&1; then
    command -v nexus
  elif [[ -x "${HOME}/.local/bin/nexus" ]]; then
    echo "${HOME}/.local/bin/nexus"
  else
    echo "nexus not found on PATH or at ${HOME}/.local/bin/nexus" >&2
    return 1
  fi
}

# The installer guarantees Node exists, but on Git Bash it often isn't on the
# PATH the shell inherits (the installer probes C:\Program Files\nodejs itself),
# so mirror that probe here.
resolve_node() {
  local node_bin
  node_bin="$(command -v node 2>/dev/null || true)"
  if [[ -z "${node_bin}" ]]; then
    case "$(uname -s)" in
      MINGW*|MSYS*|CYGWIN*)
        local win_pf win_node
        win_pf="$(cygpath -u "${PROGRAMFILES:-}" 2>/dev/null || true)"
        [[ -n "${win_pf}" ]] || win_pf="/c/Program Files"
        for win_node in "${win_pf}/nodejs" "/c/Program Files/nodejs"; do
          if [[ -x "${win_node}/node.exe" ]]; then
            node_bin="${win_node}/node.exe"
            break
          fi
        done
        ;;
    esac
  fi
  if [[ -z "${node_bin}" ]]; then
    echo "node not found; cannot add modelPicker" >&2
    return 1
  fi
  echo "${node_bin}"
}

# Drop a launcher that re-runs this script, so machines can self-update
# without keeping a local copy around.
install_updater() {
  local updater_dir="${HOME}/.local/bin"
  local updater="${updater_dir}/update-fireclaude"
  mkdir -p "${updater_dir}"
  cat > "${updater}" <<'EOF'
#!/usr/bin/env bash
exec bash <(curl -fsSL https://raw.githubusercontent.com/mongodb/afterburner/main/setup-fireconnect.sh) "$@"
EOF
  chmod +x "${updater}"
}

adjust_claude_settings() {
  local node_bin
  node_bin="$(resolve_node)"
  "${node_bin}" - <<'NODE'
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");

// Anthropic "in" prices show 1h cache writes (currently priced at 2x non-cachable input).
// ~98% of our "input" tokens bill that way, approximating a 1M read or a 1M-cached miss.
// Fireworks charges the same price regardless of cachability, but provides no fixed TTL.
const MODELS = [
  {
    model: "deepseek-v4p1-flash-1017[1m]",
    label: "DeepSeek V4.1 Flash 1017",
    description: "👀 Fireworks: cached $0.006 · in  $0.30 · out  $1.20",
  },
  {
    model: "glm-5p3-flash[1m]",
    label: "GLM 5.3 Flash",
    description: "👀 Fireworks: cached $0.03  · in  $0.15 · out  $0.50",
  },
  {
    model: "claude-haiku-5-5[1m]",
    label: "Claude Haiku 5.5",
    description: "👀 Anthropic: cached $0.05  · in  $1    · out  $2.50 (-80% discount <100k)",
  },
  {
    model: "claude-sonnet-5-5[1m]",
    label: "Claude Sonnet 5.5",
    description: "👀 Anthropic: cached $0.10  · in  $4    · out $10",
  },
  {
    model: "claude-opus-5-5[1m]",
    label: "Claude Opus 5.5",
    description: "👀 Anthropic: cached $0.20  · in  $8    · out $20",
  },
  {
    model: "claude-fable-5-2[1m]",
    label: "Claude Fable 5.2",
    description: "👀 Anthropic: cached $0.20  · in  $16   · out $40",
  },
  {
    model: "glm-5p3[1m]",
    label: "GLM 5.3",
    description: "🙈 Fireworks: cached $0.26  · in  $1.40 · out  $4.40",
  },
  {
    model: "kimi-k3p1-pro[1m]",
    label: "Kimi K3.1 Pro",
    description: "👀 Fireworks: cached $0.20  · in  $2    · out $10",
  },
  {
    model: "minimax-m3p1-flash[1m]",
    label: "[EXP] MiniMax M3.1 Flash",
    description: "👀 Fireworks: cached $0.015 · in  $0.15 · out $0.60",
  },
  {
    model: "ember-1[1m]",
    label: "[EXP] Ember (FW fine-tuned K3)",
    description: "👀 Fireworks: cached $0.30  · in  $3    · out $15",
  },
  {
    model: "qwen3p8-max",
    label: "[EXP] Qwen 3.8 Max",
    description: "👀 Fireworks: cached $0.25  · in  $2    · out  $6",
  },
];

// Write to a temp file and rename so a crash mid-write can never leave the
// file truncated.
function writeJsonAtomic(filePath, data) {
  const tmpPath = `${filePath}.tmp`;
  let mode = 0o600;
  try {
    mode = fs.statSync(filePath).mode & 0o777;
  } catch {}
  fs.writeFileSync(tmpPath, `${JSON.stringify(data, null, 2)}\n`, {mode});
  fs.renameSync(tmpPath, filePath);
}

const settingsPath = path.join(os.homedir(), ".claude", "settings.json");
let settings = {};
try {
  settings = JSON.parse(fs.readFileSync(settingsPath, "utf8"));
} catch (error) {
  if (error.code !== "ENOENT") throw error;
}

settings.attribution = {commit: "", pr: ""};

settings.model = "glm-5p3-flash[1m]";
settings.effortLevel = "medium";
settings.env = {
  ...settings.env,
};

// Keep explicit Anthropic entries: the built-in picker can omit Fable when
// routed through Fireworks, even with replaceBuiltInOptions disabled.
settings.modelPicker = {
  options: MODELS,
  replaceBuiltInOptions: true,
};
fs.mkdirSync(path.dirname(settingsPath), { recursive: true });
writeJsonAtomic(settingsPath, settings);

// A stale orgModelDefaultCache in ~/.claude.json can keep overriding the model
// defaults that 'nexus claude on' just configured, so drop it if present.
// Running `claude auth login` would also drop this field while connected through nexus.
const configPath = path.join(os.homedir(), ".claude.json");
let config;
try {
  config = JSON.parse(fs.readFileSync(configPath, "utf8"));
} catch (error) {
  if (error.code !== "ENOENT") throw error;
  config = null;
}
if (config && "orgModelDefaultCache" in config) {
  delete config.orgModelDefaultCache;
  writeJsonAtomic(configPath, config);
}
NODE
}

if command -v claude >/dev/null 2>&1; then
  echo "*** Upgrading Claude Code..."
  claude upgrade
else
  echo "*** Claude Code CLI not found; skipping upgrade"
fi
echo

# Reuse an existing install (upgrading in place, which is quiet when current)
# and fall back to the installer when nexus is missing or the upgrade fails.
# A pre-rename install only has `fireconnect`, so it lands in the install
# branch; the installer moves the data directory and replaces the launcher.
if NEXUS="$(resolve_nexus 2>/dev/null)"; then
  echo "*** Upgrading Nexus..."
  if ! "${NEXUS}" upgrade; then
    echo "*** Upgrade failed; reinstalling Nexus..."
    fetch "${INSTALL_URL}" | bash
    NEXUS="$(resolve_nexus)"
  fi
else
  echo "*** Installing Nexus..."
  fetch "${INSTALL_URL}" | bash
  NEXUS="$(resolve_nexus)"
fi
echo

# status exits 1 when no key is stored or the gateway rejects it; a key that
# can't be verified (e.g. offline) still exits 0, so network blips skip login.
if "${NEXUS}" status --json >/dev/null 2>&1; then
  echo "*** Already signed in; skipping login"
else
  echo "*** Logging in to fireworks..."
  if [[ -n "${SSH_CONNECTION:-}" ]]; then
    echo "*** You can set up nexus on your local machine and run 'nexus key export' there to get an API key."
    echo "*** If you want to use the browser, first go to https://app.fireworks.ai/login/sso?accountID=${ACCOUNT:-mongodb} to sign in."
    "${NEXUS}" login --paste
  else
    "${NEXUS}" login --account "${ACCOUNT:-mongodb}"
  fi
fi
echo

echo "*** Configuring claude to use fireworks models..."
# For now, Opus and Fable slots use the default claude models.
"${NEXUS}" claude on \
    --subagent "glm-5p3-flash" \
    --haiku "glm-5p3-flash" \
    --sonnet "deepseek-v4p1-flash-1017" \
    --opus native \
    --fable native
echo

echo "*** Adjusting Claude Code settings..."
adjust_claude_settings
echo

echo "*** Installing update-fireclaude self-updater..."
install_updater
echo

echo "*** All done, You can now use claude with fireworks models! Tips:"
echo "  - run 'nexus claude usage' to see detailed usage info for all sessions in the current directory"
echo "  - run 'nexus key export' to get your fireworks API key"
echo "  - run 'nexus claude off' to restore your claude config to its pre-fireworks state"
echo "  - run update-fireclaude to (re)apply the latest settings (it is safely idempotent)"
echo
echo "*** WARNING: fireconnect has been renamed to nexus."
echo "  - the binary is now 'nexus'; update any scripts or commands that still call 'fireconnect'"
echo
echo "*** WARNING: opus and fable slots now default to using anthropic models."
echo "  - prefer to use the exact model ids you want with /model or use the selector"
echo "  - similarly, use model ids in custom commands or agents if you want open models"
echo "  - for technical reasons, sonnet is deepseek-v4p1-flash-1017 and haiku is glm-5p3-flash."
echo "    this is not due to their relative strength or price."
