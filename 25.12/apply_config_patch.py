#!/usr/bin/env python3
"""只改配置的一次性补丁（由 zz-config-patch 工作流调用，运行后自删除）。"""

CFG = "25.12/mt7981-25.12-umi-uax3000e.config"
SELF = "25.12/apply_config_patch.py"

RULES = [
    ("#CONFIG_PACKAGE_honk=y", "CONFIG_PACKAGE_honk=y"),
    (
        "CONFIG_PACKAGE_luci-app-daeuniverse_INCLUDE_honk=y",
        "CONFIG_DAEU_WITH_HONK=y",
    ),
    (
        "CONFIG_PACKAGE_luci-app-daeuniverse_INCLUDE_dae=y",
        "CONFIG_DAEU_WITH_DAE=y",
    ),
    ("CONFIG_PACKAGE_dae=n", "CONFIG_PACKAGE_dae=y"),
]

src = open(CFG, encoding="utf-8").read()
changed = []
for old, new in RULES:
    if new in src and old not in src:
        print(f"[i] 已是 {new}，跳过")
        continue
    if src.count(old) != 1:
        print(f"[!] 未命中（{src.count(old)} 次）: {old}")
        continue
    src = src.replace(old, new)
    changed.append(f"{old} -> {new}")
    print(f"[i] {old} -> {new}")

open(CFG, "w", encoding="utf-8").write(src)

import os

if os.path.exists(SELF):
    os.remove(SELF)
    print(f"[i] 已删除 {SELF}")

LINES = {l.strip() for l in src.splitlines()}
for want in (
    "CONFIG_DAEU_WITH_HONK=y",
    "CONFIG_DAEU_WITH_DAE=y",
    "CONFIG_PACKAGE_honk=y",
    "CONFIG_PACKAGE_dae=y",
):
    assert want in LINES, f"缺少 {want}"
    print(f"[i] 确认 {want}")
print(f"[i] 完成，共改动 {len(changed)} 处")
