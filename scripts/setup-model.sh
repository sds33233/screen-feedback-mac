#!/bin/bash
# Opt-in install of the multilingual Whisper base model for local transcription.
set -euo pipefail
umask 077

revision=fb5ed9369c26eaf08392504d8446da431e0fffb9
# SHA-256 published in the upstream file's Xet pointer details
# https://huggingface.co/ggerganov/whisper.cpp/blob/fb5ed9369c26eaf08392504d8446da431e0fffb9/ggml-base.bin
sha256=60ed5bc3dd14eea856493d334349b405782ddcaf0028d4b5df4088345fba2efe
url="https://huggingface.co/ggerganov/whisper.cpp/resolve/$revision/ggml-base.bin"
support="${HOME:?}/Library/Application Support/ScreenFeedbackMac"
destination="$support/ggml-base.bin"

if [[ $# -gt 1 || ( $# -eq 1 && "$1" != "--check" ) ]]; then
    echo "Usage: $0 [--check]" >&2
    exit 2
fi

verify_model() {
    local digest
    digest="$(/usr/bin/shasum -a 256 < "$1")"
    [[ "${digest%% *}" == "$sha256" ]]
}

if [[ -e "$destination" || -L "$destination" ]]; then
    if [[ ! -f "$destination" || -L "$destination" ]] || ! verify_model "$destination"; then
        echo "Existing file is not the verified base model. Left untouched: $destination" >&2
        exit 1
    fi
    echo "Verified $destination"
    exit 0
fi
if [[ $# -eq 1 ]]; then
    echo "No base model installed at $destination" >&2
    exit 1
fi

mkdir -p "$support"
download="$(mktemp "$support/.ggml-base.XXXXXXXX")"
trap 'rm -f "$download"' EXIT
echo "Downloading the multilingual Whisper base model (148 MB) from huggingface.co…"
/usr/bin/curl -q --fail --location --proto '=https' --proto-redir '=https' \
    --retry 3 --connect-timeout 20 --max-filesize 148000000 --output "$download" "$url"
if ! verify_model "$download"; then
    echo "Model checksum mismatch. Download discarded." >&2
    exit 1
fi
# Publish a verified file atomically without replacing a concurrent installation.
ln "$download" "$destination"
echo "Verified and installed $destination"
