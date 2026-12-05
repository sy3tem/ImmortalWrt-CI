#!/usr/bin/env python3
# Hide LuCI's standard "Wireless" menu on vendor-mtwifi builds: the vendor driver
# does not speak nl80211, so that page only shows "Generic unknown". Keep the
# MTK page (luci-app-zte-mtwifi -> admin/network/mtwifi) as the only wifi menu.
#
# Run with CWD = OpenWrt tree root (reads/writes feeds/luci/**/menu.d/*.json).

import json
import sys
from pathlib import Path

KEY = "admin/network/wireless"
changed = 0
seen = 0

for path in Path("feeds/luci").rglob("menu.d/*.json"):
    seen += 1
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except Exception:
        continue
    if not isinstance(data, dict) or KEY not in data:
        continue
    del data[KEY]
    path.write_text(json.dumps(data, indent="\t", ensure_ascii=False) + "\n", encoding="utf-8")
    changed += 1
    print(f"  hide {KEY}: {path}")

print(f"post-config: scanned {seen} menu.d files, removed {KEY} from {changed}")
if changed == 0:
    print("post-config: no standard wireless menu found (ok, maybe already hidden)")
sys.exit(0)