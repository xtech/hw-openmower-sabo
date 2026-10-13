#!/bin/bash
#
# run-kibot-docker.sh -- generate the standard outputs (release/) via KiBot in the docker image
#
# Usage:
#   ./run-kibot-docker.sh                    # all outputs defined in .kibot.yaml
#   ./run-kibot-docker.sh -o bom -o gerbers  # single outputs only (names from '.kibot.yaml')
#   ./run-kibot-docker.sh -c my.kibot.yaml   # use another config file
#   KIBOT_IMAGE=ghcr.io/inti-cmnb/kicad9_auto:latest ./run-kibot-docker.sh
#
set -euo pipefail

BOARD="hw-openmower-sabo"
IMAGE="${KIBOT_IMAGE:-ghcr.io/inti-cmnb/kicad10_auto:latest}"
CFG=".kibot.yaml"
ONLY=()

while getopts ":c:o:h" opt; do
    case "$opt" in
        c) CFG="$OPTARG" ;;
        o) ONLY+=("$OPTARG") ;;   # KiBot expects the selection as positional TARGETs
        h) awk 'NR>2 && /^#/ { sub(/^# ?/, ""); if (length) print; next } NR>2 { exit }' "$0"; exit 0 ;;
        *) echo "Unknown option" >&2; exit 1 ;;
    esac
done

cd "$(dirname "$(readlink -f "$0")")"
rm -rf "$(pwd)/release"

docker run \
    -u "$(id -u):$(id -g)" \
    --rm \
    -e HOME=/tmp \
    --workdir /project \
    -v "$(pwd):/project" \
    "$IMAGE" kibot -c "$CFG" -b "${BOARD}.kicad_pcb" -e "${BOARD}.kicad_sch" "${ONLY[@]}"

echo "==> Outputs in: $(pwd)/release"

