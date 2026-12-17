#!/bin/bash
# notchpilot modunu ~/.claude/mods altına kurar ve her Claude oturumunda yüklenmesini sağlar.
# ~/.claude/settings.json değişecekse önce yedeği alınır; diğer ayarlara dokunulmaz.
set -euo pipefail
cd "$(dirname "$0")"
HEDEF="$HOME/.claude/mods/notchpilot"
mkdir -p "$HEDEF"
ditto mod/notchpilot "$HEDEF"
python3 - "$HOME/.claude/settings.json" <<'PY'
import json, os, shutil, sys, time
yol, mod = sys.argv[1], "~/.claude/mods/notchpilot"
ayar = json.load(open(yol)) if os.path.exists(yol) else {}
env = ayar.setdefault("env", {})
klasorler = [k for k in env.get("CLAUDE_CODE_PLUGIN_DIRS", "").split(":") if k]
if mod in klasorler:
    print("Ayar zaten var.")
else:
    if os.path.exists(yol):
        shutil.copy2(yol, f"{yol}.yedek-{time.strftime('%Y%m%d-%H%M%S')}")
    env["CLAUDE_CODE_PLUGIN_DIRS"] = ":".join(klasorler + [mod])
    with open(yol, "w") as f:
        json.dump(ayar, f, ensure_ascii=False, indent=2)
        f.write("\n")
    print("Ayar eklendi:", yol)
PY
echo "Mod kuruldu: $HEDEF. Açık Claude oturumlarını kapatıp yeniden aç."
