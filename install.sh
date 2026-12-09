#!/usr/bin/env bash
# install.sh — local-whisper installer
# Sets up everything needed for hold-to-dictate on macOS with whisper.cpp
# Architecture: Hammerspoon-only (no Karabiner, no bash scripts at runtime)
set -euo pipefail

# ─── Colors ──────────────────────────────────────────────────────────────────
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
BOLD='\033[1m'
NC='\033[0m'

info()  { echo -e "${BLUE}[*]${NC} $*"; }
ok()    { echo -e "${GREEN}[+]${NC} $*"; }
warn()  { echo -e "${YELLOW}[!]${NC} $*"; }
error() { echo -e "${RED}[x]${NC} $*"; }

# ─── Detect script location (repo root) ─────────────────────────────────────
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# ─── Configurable paths ─────────────────────────────────────────────────────
WHISPER_CPP_DIR="$HOME/whisper.cpp"
# Pinned whisper.cpp release (tag + the commit it must resolve to). Bump both together.
WHISPER_CPP_VERSION="v1.9.6"
WHISPER_CPP_COMMIT="96ec4d9823e9d0211944172da35f9f29134af990"
WHISPER_MODEL="medium"
HAMMERSPOON_DIR="$HOME/.hammerspoon"

# ─── Preflight ───────────────────────────────────────────────────────────────
echo ""
echo -e "${BOLD}local-whisper installer${NC}"
echo -e "Hold a key → speak → release → text at cursor"
echo ""

# Check macOS
if [[ "$(uname)" != "Darwin" ]]; then
    error "This tool is macOS-only."
    exit 1
fi

# Check Apple Silicon
ARCH=$(uname -m)
if [[ "$ARCH" == "arm64" ]]; then
    ok "Apple Silicon detected ($ARCH)"
else
    warn "Intel Mac detected ($ARCH) — will work but transcription will be slower"
fi

# Check Homebrew
if ! command -v brew &>/dev/null; then
    error "Homebrew not found. Install it first: https://brew.sh"
    exit 1
fi
ok "Homebrew found"

# ─── Step 1: Brew dependencies ──────────────────────────────────────────────
echo ""
info "Step 1/6: Installing dependencies via Homebrew..."

BREW_FORMULAE=(ffmpeg cmake git)
for formula in "${BREW_FORMULAE[@]}"; do
    if brew list "$formula" &>/dev/null; then
        ok "$formula already installed"
    else
        info "Installing $formula..."
        brew install "$formula"
        ok "$formula installed"
    fi
done

if brew list --cask hammerspoon &>/dev/null; then
    ok "hammerspoon already installed"
else
    info "Installing hammerspoon..."
    brew install --cask hammerspoon
    ok "hammerspoon installed"
fi

# ─── Step 2: Build whisper.cpp ───────────────────────────────────────────────
echo ""
info "Step 2/6: Building whisper.cpp..."

if [[ -x "$WHISPER_CPP_DIR/build/bin/whisper-cli" ]]; then
    ok "whisper-cli already built at $WHISPER_CPP_DIR/build/bin/whisper-cli"
else
    if [[ ! -d "$WHISPER_CPP_DIR" ]]; then
        info "Cloning whisper.cpp ${WHISPER_CPP_VERSION}..."
        git -c advice.detachedHead=false clone --depth 1 --branch "$WHISPER_CPP_VERSION" \
            https://github.com/ggml-org/whisper.cpp "$WHISPER_CPP_DIR"
        ACTUAL_COMMIT="$(git -C "$WHISPER_CPP_DIR" rev-parse HEAD)"
        if [[ "$ACTUAL_COMMIT" != "$WHISPER_CPP_COMMIT" ]]; then
            error "whisper.cpp ${WHISPER_CPP_VERSION} resolved to ${ACTUAL_COMMIT}, expected ${WHISPER_CPP_COMMIT}"
            error "Refusing to build an unexpected commit. Remove $WHISPER_CPP_DIR and re-run, or update the pin."
            exit 1
        fi
        ok "whisper.cpp ${WHISPER_CPP_VERSION} verified (${ACTUAL_COMMIT:0:12})"
    else
        ok "whisper.cpp repo already at $WHISPER_CPP_DIR"
    fi

    info "Building with cmake (this may take a few minutes)..."
    cd "$WHISPER_CPP_DIR"
    cmake -B build
    cmake --build build -j --config Release
    cd "$SCRIPT_DIR"

    if [[ -x "$WHISPER_CPP_DIR/build/bin/whisper-cli" ]]; then
        ok "whisper-cli built successfully"
    else
        error "Build failed — check output above"
        exit 1
    fi
fi

# ─── Step 3: Download models ────────────────────────────────────────────────
echo ""
info "Step 3/6: Downloading whisper models..."

MODEL_FILE="$WHISPER_CPP_DIR/models/ggml-${WHISPER_MODEL}.bin"
if [[ -f "$MODEL_FILE" ]]; then
    ok "Model already downloaded: ggml-${WHISPER_MODEL}.bin"
else
    info "Downloading ggml-${WHISPER_MODEL}.bin (~1.5 GB)..."
    cd "$WHISPER_CPP_DIR"
    bash ./models/download-ggml-model.sh "$WHISPER_MODEL"
    cd "$SCRIPT_DIR"

    if [[ -f "$MODEL_FILE" ]]; then
        ok "Model downloaded"
    else
        error "Model download failed"
        exit 1
    fi
fi

# Also download tiny model for faster live preview (~75 MB)
TINY_MODEL="$WHISPER_CPP_DIR/models/ggml-tiny.bin"
if [[ -f "$TINY_MODEL" ]]; then
    ok "Tiny model already downloaded (used for fast live preview)"
else
    info "Downloading ggml-tiny.bin for faster live preview (~75 MB)..."
    cd "$WHISPER_CPP_DIR"
    bash ./models/download-ggml-model.sh tiny
    cd "$SCRIPT_DIR"

    if [[ -f "$TINY_MODEL" ]]; then
        ok "Tiny model downloaded"
    else
        warn "Tiny model download failed — live preview will use main model (slower but works)"
    fi
fi

# ─── Step 4: Install Hammerspoon config ─────────────────────────────────────
echo ""
info "Step 4/6: Setting up Hammerspoon..."

mkdir -p "$HAMMERSPOON_DIR"

# Create config directory for user settings
CONFIG_DIR="$HOME/.local-whisper"
mkdir -p "$CONFIG_DIR"
ok "Config directory: $CONFIG_DIR"

if [[ -f "$HAMMERSPOON_DIR/init.lua" ]]; then
    if grep -q "local-whisper" "$HAMMERSPOON_DIR/init.lua"; then
        # Existing local-whisper config — update it but preserve user settings
        # (user settings live in ~/.local-whisper/, not in init.lua)
        cp "$SCRIPT_DIR/hammerspoon/init.lua" "$HAMMERSPOON_DIR/init.lua"
        ok "Hammerspoon config updated"
    else
        warn "Existing init.lua found — backing up to init.lua.backup"
        cp "$HAMMERSPOON_DIR/init.lua" "$HAMMERSPOON_DIR/init.lua.backup"
        cp "$SCRIPT_DIR/hammerspoon/init.lua" "$HAMMERSPOON_DIR/init.lua"
        ok "Hammerspoon config installed (backup saved)"
    fi
else
    cp "$SCRIPT_DIR/hammerspoon/init.lua" "$HAMMERSPOON_DIR/init.lua"
    ok "Hammerspoon config installed"
fi

# Modules required by init.lua (replaced wholesale: no user settings live here)
rm -rf "$HAMMERSPOON_DIR/local_whisper"
cp -R "$SCRIPT_DIR/hammerspoon/local_whisper" "$HAMMERSPOON_DIR/local_whisper"
ok "Modules installed to ~/.hammerspoon/local_whisper/"

# Install example voice commands if user doesn't have a config yet
if [[ ! -f "$HAMMERSPOON_DIR/local_whisper_actions.lua" ]]; then
    if [[ -f "$SCRIPT_DIR/hammerspoon/local_whisper_actions.example.lua" ]]; then
        cp "$SCRIPT_DIR/hammerspoon/local_whisper_actions.example.lua" "$HAMMERSPOON_DIR/local_whisper_actions.lua"
        ok "Voice commands config installed (edit ~/.hammerspoon/local_whisper_actions.lua to customize)"
    fi
fi

# ─── Step 5: Setup (permissions, trigger key, audio device, HS CLI) ─────────
echo ""
info "Step 5/6: Running setup (permissions, trigger key, audio device)..."
echo ""
bash "$SCRIPT_DIR/setup.sh"

# ─── Step 6: Optional — meeting recording mode ───────────────────────────────
echo ""
info "Step 6/6: Meeting recording mode (optional)"
echo ""
echo "  Adds 'Meeting Notes' to the menu bar — a live, speaker-labelled"
echo "  transcript of calls (Zoom, Meet, Teams, etc.): your microphone as"
echo "  'Me', the call audio as 'Them', plus an optional summary."
echo ""
echo "  On macOS 14.4+ call audio is captured natively (Core Audio tap) —"
echo "  nothing else to install. Older macOS uses the BlackHole 2ch driver."
echo ""
echo "  Skip if you only want hold-to-dictate. Re-run this installer later"
echo "  to enable it."
echo ""
read -r -p "  Enable meeting recording mode? [y/N]: " ENABLE_MEETING

# True when macOS is at least $1.$2
macos_at_least() {
    local v major minor
    v=$(sw_vers -productVersion)
    major=${v%%.*}; minor=$(echo "$v" | cut -d. -f2); minor=${minor:-0}
    (( major > $1 || (major == $1 && minor >= $2) ))
}

if [[ "$ENABLE_MEETING" =~ ^[Yy]$ ]]; then
    HELPER_BIN_DIR="$CONFIG_DIR/bin"
    mkdir -p "$HELPER_BIN_DIR"

    if macos_at_least 14 4; then
        # Native system-audio capture: no virtual driver, output device untouched
        SAC_SRC="$SCRIPT_DIR/tools/system-audio-capture.swift"
        SAC_PLIST="$SCRIPT_DIR/tools/system-audio-capture.plist"
        SAC_BIN="$HELPER_BIN_DIR/system-audio-capture"
        info "Building system-audio capture helper (swiftc)..."
        if swiftc -O "$SAC_SRC" -o "$SAC_BIN" \
            -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$SAC_PLIST"; then
            ok "Helper installed at $SAC_BIN"
            echo "  The first meeting may ask to allow 'System Audio Recording'."
        else
            error "Failed to build the capture helper. Is the Xcode Command Line Tools package installed?"
            error "  xcode-select --install"
            exit 1
        fi
    else
        # Fallback: BlackHole + an aggregate output device
        if brew list --cask blackhole-2ch &>/dev/null; then
            ok "BlackHole 2ch already installed"
        else
            info "Installing BlackHole 2ch..."
            brew install --cask blackhole-2ch
            ok "BlackHole 2ch installed"
        fi

        HELPER_SRC="$SCRIPT_DIR/tools/aggregate-audio.swift"
        HELPER_BIN="$HELPER_BIN_DIR/aggregate-audio"
        info "Building audio helper (swiftc)..."
        if swiftc -O "$HELPER_SRC" -o "$HELPER_BIN"; then
            ok "Helper installed at $HELPER_BIN"
        else
            error "Failed to build audio helper. Is the Xcode Command Line Tools package installed?"
            error "  xcode-select --install"
            exit 1
        fi

        info "Creating 'local-whisper Output' Multi-Output Device..."
        if AGG_UID=$("$HELPER_BIN" create 2>&1); then
            ok "Aggregate device ready (UID: $AGG_UID)"
            echo "  Meeting mode will switch your system output to this device only"
            echo "  while a meeting is recording, then switch back when you stop."
        else
            warn "Could not create aggregate device automatically:"
            warn "  $AGG_UID"
            warn "If you just installed BlackHole, you may need to reboot first,"
            warn "then re-run this installer."
        fi
    fi

    # Streaming meeting transcription uses large-v3-turbo (fast + accurate)
    TURBO_MODEL="$WHISPER_CPP_DIR/models/ggml-large-v3-turbo-q5_0.bin"
    if [[ ! -f "$TURBO_MODEL" ]]; then
        info "Downloading ggml-large-v3-turbo-q5_0.bin for live meeting transcription (~550 MB)..."
        (cd "$WHISPER_CPP_DIR" && bash ./models/download-ggml-model.sh large-v3-turbo-q5_0) \
            || warn "Turbo model download failed — meeting mode will use your dictation model"
    fi
    ok "Meeting mode ready — start it from the menu bar"
else
    ok "Skipped — meeting mode disabled. Re-run installer to enable."
fi
