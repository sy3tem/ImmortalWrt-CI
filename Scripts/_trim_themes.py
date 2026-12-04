#!/usr/bin/env python3
# Drop unused LuCI themes from a ZTE build: keep luci-theme-vantage only.
# Run with CWD = OpenWrt tree root (reads/writes ./.config).
#
# Removed packages:
#   luci-theme-design     (upstream ZTE default, unused since the vantage switch)
#   luci-theme-bootstrap  (LuCI fallback theme; vantage replaces it)
#
# Safety: the script refuses to remove anything unless luci-theme-vantage is
# already selected, so a build can never end up with no theme at all.

import re
import sys

DROP_NAMES = {"luci-theme-design", "luci-theme-bootstrap"}
LINE = re.compile(r'^(\s*)(CONFIG_TARGET_DEVICE_PACKAGES_[A-Za-z0-9_-]+=")(.*)("\s*)$')

with open('.config', encoding='utf-8') as fh:
    text = fh.read()
lines = text.splitlines(keepends=True)

has_vantage = bool(re.search(r'^CONFIG_PACKAGE_luci-theme-vantage=y$', text, re.M)) or any(
    'luci-theme-vantage' in l for l in lines if l.startswith('CONFIG_TARGET_DEVICE_PACKAGES_')
)
if not has_vantage:
    print("post-defconfig: luci-theme-vantage not selected, theme trim skipped")
    sys.exit(0)

out = []
dropped_dev = 0
dropped_pkg = 0
for raw in lines:
    ln = raw.rstrip('\n')
    m = LINE.match(ln)
    if m:
        indent, key, val, tail = m.groups()
        pkgs = val.split()
        kept = [p for p in pkgs if p not in DROP_NAMES]
        if len(kept) != len(pkgs):
            dropped_dev += len(pkgs) - len(kept)
            label = key.replace('CONFIG_TARGET_DEVICE_PACKAGES_', '').rstrip('="')
            print(f"  {label}: dropped {' '.join(p for p in pkgs if p in DROP_NAMES)}")
        out.append(f"{indent}{key}{' '.join(kept)}{tail}\n")
        continue
    dm = re.match(r'^CONFIG_PACKAGE_(luci-theme-(?:design|bootstrap))=y$', ln)
    if dm:
        dropped_pkg += 1
        out.append(f"# CONFIG_PACKAGE_{dm.group(1)} is not set\n")
        continue
    out.append(raw)

with open('.config', 'w', encoding='utf-8', newline='\n') as fh:
    fh.writelines(out)

print(f"post-defconfig: themes trimmed (device list -{dropped_dev}, package lines -{dropped_pkg}); kept luci-theme-vantage")