#!/bin/bash
#
# run-kibot-diff.sh -- local visual diff for hw-openmower-sabo (KiBot inside docker)
#
# Compares the CURRENT working tree (including uncommitted changes!) against a git revision
# and produces PDF diffs (schematic + PCB, with and without zone fills) plus an HTML index
# with PNG previews:  diff/index.html
#
# Usage:
#   ./run-kibot-diff.sh                     # working tree vs. HEAD (last commit)
#   ./run-kibot-diff.sh -r HEAD~1           # vs. the commit before that
#   ./run-kibot-diff.sh -r version/v0.6     # vs. branch/tag/commit hash
#   ./run-kibot-diff.sh -l                  # without docker (needs local: kibot + kicad-cli)
#   ./run-kibot-diff.sh -k                  # keep the generated config (debugging)
#   ./run-kibot-diff.sh -z                  # additionally the variant without zone fills
#   KIBOT_IMAGE=ghcr.io/inti-cmnb/kicad9_auto:latest ./run-kibot-diff.sh
#
set -euo pipefail

BOARD="hw-openmower-sabo"
CFG_SRC="${BOARD}-diff.kibot.yaml"
CFG_RUN=".kibot-diff.run.yaml"
DIFF_DIR="diff"
REF="HEAD"
USE_DOCKER=1
KEEP_CFG=0
WITH_NO_FILLS=0
IMAGE="${KIBOT_IMAGE:-ghcr.io/inti-cmnb/kicad10_auto:latest}"

usage() {
    # Print the leading header comment block (everything from line 3 that starts with '#').
    awk 'NR>2 && /^#/ { sub(/^# ?/, ""); if (length) print; next } NR>2 { exit }' "$0"
    exit "${1:-0}"
}

while getopts ":r:lkzh" opt; do
    case "$opt" in
        r) REF="$OPTARG" ;;
        l) USE_DOCKER=0 ;;
        k) KEEP_CFG=1 ;;
        z) WITH_NO_FILLS=1 ;;
        h) usage 0 ;;
        *) echo "Unbekannte Option: -$OPTARG" >&2; usage 1 ;;
    esac
done

# Always work from the repo root: KiBot resolves the 'dir:' settings relative to the project.
cd "$(dirname "$(readlink -f "$0")")"

# ---------- Preconditions ----------
[ -f "$CFG_SRC" ] || { echo "ERROR: $CFG_SRC is missing." >&2; exit 1; }
[ -f "${BOARD}.kicad_pcb" ] || { echo "ERROR: ${BOARD}.kicad_pcb is missing." >&2; exit 1; }
[ -f "${BOARD}.kicad_sch" ] || { echo "ERROR: ${BOARD}.kicad_sch is missing." >&2; exit 1; }
git rev-parse --verify --quiet "${REF}^{commit}" >/dev/null \
    || { echo "ERROR: git ref '$REF' does not exist." >&2; exit 1; }
if [ "$USE_DOCKER" = "1" ]; then
    command -v docker >/dev/null || { echo "ERROR: docker not found (or use '-l' for local mode)." >&2; exit 1; }
fi

REF_SHA="$(git rev-parse --short "${REF}^{commit}")"
echo "==> Diff: working tree  vs  ${REF} (${REF_SHA})"

# ---------- Generate the config with the requested reference ----------
cleanup() { [ "$KEEP_CFG" = "1" ] || rm -f "$CFG_RUN"; }
trap cleanup EXIT
sed -E "s|^([[:space:]]*old: ).*# DIFF_REF.*$|\1'${REF}'|" "$CFG_SRC" > "$CFG_RUN"
if ! grep -q "old: '${REF}'" "$CFG_RUN"; then
    echo "ERROR: marker '# DIFF_REF' not found in $CFG_SRC." >&2
    exit 1
fi

# ---------- Drop previous results ----------
rm -rf "$DIFF_DIR"
mkdir -p "$DIFF_DIR"

# ---------- Run KiBot ----------
KIBOT_ARGS=(kibot -c "$CFG_RUN" -b "${BOARD}.kicad_pcb" -e "${BOARD}.kicad_sch" -v)
if [ "$WITH_NO_FILLS" = "1" ]; then
    # The output is off via run_by_default; request it explicitly (KiBot wants positional TARGETs)
    KIBOT_ARGS+=(diff_sch diff_pcb diff_pcb_no_fills)
fi
if [ "$USE_DOCKER" = "1" ]; then
    echo "==> KiBot in docker image ${IMAGE}"
    docker run \
        -u "$(id -u):$(id -g)" \
        --rm \
        -e HOME=/tmp \
        --workdir /project \
        -v "$(pwd):/project" \
        "$IMAGE" "${KIBOT_ARGS[@]}"
else
    echo "==> KiBot (local installation)"
    command -v kibot >/dev/null || { echo "ERROR: no local kibot found (pip install kibot)." >&2; exit 1; }
    "${KIBOT_ARGS[@]}"
fi

# ---------- PDFs -> PNG (for the browser view) ----------
if ! command -v pdftoppm >/dev/null; then
    echo "WARNING: pdftoppm not found (package poppler-utils) -> PDFs only, no HTML index." >&2
    echo "==> PDFs are in: $(pwd)/${DIFF_DIR}"
    exit 0
fi
mapfile -t PDFS < <(find "$DIFF_DIR" -name '*.pdf' | sort)
if [ "${#PDFS[@]}" -eq 0 ]; then
    echo "==> No differences vs. ${REF} - nothing to render."
    rmdir --ignore-fail-on-non-empty "$DIFF_DIR"
    exit 0
fi
for pdf in "${PDFS[@]}"; do
    pdftoppm -r 150 -png "$pdf" "${pdf%.pdf}"
done

# ---------- Build the HTML index ----------
python3 - "$DIFF_DIR" "$REF" "$REF_SHA" <<'PY'
import html
import os
import subprocess
import sys
from datetime import datetime

diff_dir, ref, ref_sha = sys.argv[1], sys.argv[2], sys.argv[3]
groups = [
    ("sch", "Schematic"),
    ("pcb", "PCB (zones filled)"),
    ("pcb_no_fills", "PCB (zones unfilled)"),
]


def rel(path):
    return html.escape(os.path.relpath(path, diff_dir).replace(os.sep, "/"))


sections = []
for key, title in groups:
    folder = os.path.join(diff_dir, key)
    if not os.path.isdir(folder):
        continue
    pngs = sorted(f for f in os.listdir(folder) if f.lower().endswith(".png"))
    if not pngs:
        continue
    imgs = "\n".join(
        '<figure><a href="{0}"><img loading="lazy" src="{0}" alt="{0}"></a>'
        "<figcaption>{1}</figcaption></figure>".format(
            rel(os.path.join(folder, f)), html.escape(f)
        )
        for f in pngs
    )
    sec = '<h2 id="{0}">{1} <span class="cnt">({2} page(s))</span></h2>'.format(
        key, html.escape(title), len(pngs)
    )
    if key != "sch":
        sec += ('<p class="hint">Red = only in the new version, '
                'Green = only in the reference version.</p>')
    sec += '<div class="grid">{}</div>'.format(imgs)
    sections.append(sec)

try:
    head = subprocess.check_output(
        ["git", "log", "-1", "--format=%h %ad %s", "--date=short", ref],
        text=True, stderr=subprocess.DEVNULL).strip()
except Exception:
    head = ref_sha

doc = """<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8">
<title>KiBot Diff vs {ref}</title>
<style>
 body{{font-family:system-ui,-apple-system,Segoe UI,sans-serif;margin:1.5rem;background:#fafafa;color:#222}}
 h1{{font-size:1.3rem;margin:0 0 .3rem}}
 h2{{font-size:1.05rem;margin:1.8rem 0 .6rem;border-bottom:1px solid #ddd;padding-bottom:.3rem}}
 .meta{{color:#666;font-size:.85rem;margin-bottom:1rem}}
 .cnt{{color:#999;font-weight:400;font-size:.85rem}}
 .hint{{color:#666;font-size:.85rem;margin:.2rem 0 .8rem}}
 .grid{{display:grid;grid-template-columns:repeat(auto-fit,minmax(420px,1fr));gap:1rem}}
 figure{{margin:0;background:#fff;border:1px solid #e2e2e2;border-radius:6px;padding:.5rem}}
 img{{width:100%;height:auto;display:block}}
 figcaption{{font-size:.75rem;color:#666;margin-top:.3rem;word-break:break-all}}
 a{{color:#0366d6;text-decoration:none}}
</style></head><body>
<h1>KiBot Diff &ndash; hw-openmower-sabo</h1>
<p class="meta">Working tree (including uncommitted changes) vs <code>{ref}</code>
 ({head}) &middot; generated {now}</p>
{body}
</body></html>
""".format(ref=html.escape(ref), head=html.escape(head),
           now=datetime.now().strftime("%Y-%m-%d %H:%M"),
           body="".join(sections) if sections else "<p>No differences.</p>")

out = os.path.join(diff_dir, "index.html")
with open(out, "w", encoding="utf-8") as fh:
    fh.write(doc)
print("==> HTML index: " + os.path.abspath(out))
PY

echo "==> Done. PDFs + PNGs in: $(pwd)/${DIFF_DIR}"
echo "    View:  xdg-open ${DIFF_DIR}/index.html   (or open the file in VS Code)"

