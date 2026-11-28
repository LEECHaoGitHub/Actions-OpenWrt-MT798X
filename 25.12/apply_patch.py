#!/usr/bin/env python3
"""一次性补丁脚本（由 zz-apply-patch 工作流调用，运行后自删除）。

目的：修复 AI 分支 25.12-umi-uax3000e 固件流水线
  1) 上游包已经由 luci-app-honk 改名为 luci-app-daeuniverse，
     工作流里写死的 package/custom/daed-honk/honk 不再存在 → 必然失败；
  2) honk / dae 的源码编译依赖 zig + nightly Rust 与 Go 工具链，改为
     注入上游同版本预编译 aarch64 静态二进制（见 25.12/prepare-prebuilt-core.sh）；
  3) 配置文件里失效的 CONFIG_PACKAGE_luci-app-daeuniverse_INCLUDE_* 开关，
     换成当前包真正使用的 CONFIG_DAEU_WITH_HONK / CONFIG_DAEU_WITH_DAE。
"""
import os
import sys

WF = ".github/workflows/25.12-umi-uax3000e.yml"
CFG = "25.12/mt7981-25.12-umi-uax3000e.config"
SELF = "25.12/apply_patch.py"
TRIGGER = ".github/workflows/zz-apply-patch.yml"

NEW_STEP = """    # =========================================================
    # 5.56 预置 honk-core / dae 预编译二进制
    #      上游包已改名 luci-app-daeuniverse（原 luci-app-honk）。
    #      honk 源码编译需要 zig + nightly Rust，dae 需要完整 Go 工具链，
    #      这里直接取上游同版本 Release 的 aarch64 静态二进制注入 files/，
    #      Makefile 里的 --if-needed 会跳过源码编译。
    #      注意：25.12 固件最终仍是 apk 包，这里只把上游 .ipk 当“容器”解二进制。
    # =========================================================
    - name: Prepare prebuilt honk-core
      env:
        GH_TOKEN: ${{ secrets.GITHUB_TOKEN }}
      run: |
        cd openwrt
        . "$GITHUB_WORKSPACE/25.12/prepare-prebuilt-core.sh"
        prepare_core honk

    - name: Prepare prebuilt dae
      env:
        GH_TOKEN: ${{ secrets.GITHUB_TOKEN }}
      run: |
        cd openwrt
        . "$GITHUB_WORKSPACE/25.12/prepare-prebuilt-core.sh"
        prepare_core dae

"""


def patch_workflow() -> None:
    src = open(WF, encoding="utf-8").read()
    if "package/custom/daed-honk" not in src:
        print("[i] 工作流已是修复后的状态，跳过")
        return

    start = src.index("    # 5.56 预置 honk-core")
    # 回退到注释块的起始分隔线，避免留下重复的 ==== 行
    line_start = src.rindex("\n", 0, start) + 1
    prev_start = src.rindex("\n", 0, line_start - 1) + 1
    if src[prev_start:line_start].strip().startswith("# ===="):
        start = prev_start

    end = src.index("    # 5.6 生成 Toolchain 缓存 Key")
    end_line = src.rindex("\n", 0, end) + 1
    end_prev = src.rindex("\n", 0, end_line - 1) + 1
    if src[end_prev:end_line].strip().startswith("# ===="):
        end = end_prev
    removed = src[start:end]

    dst = src[:start] + NEW_STEP + src[end:]
    assert "package/custom/daed-honk" not in dst, "旧路径仍在"
    assert dst.count("- name: Prepare prebuilt honk-core") == 1
    assert dst.count("- name: Prepare prebuilt dae") == 1
    print(f"[i] 工作流替换 {len(removed.splitlines())} 行 → {len(NEW_STEP.splitlines())} 行")
    open(WF, "w", encoding="utf-8").write(dst)


def patch_config() -> None:
    src = open(CFG, encoding="utf-8").read()
    rules = [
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
    for old, new in rules:
        if new in src and old not in src:
            continue
        if src.count(old) != 1:
            print(f"[!] 未命中（{src.count(old)} 次），跳过: {old}")
            continue
        src = src.replace(old, new)
        print(f"[i] config: {old} → {new}")
    open(CFG, "w", encoding="utf-8").write(src)


def main() -> int:
    patch_workflow()
    patch_config()

    try:
        import yaml

        yaml.safe_load(open(WF, encoding="utf-8").read())
        print("[i] 工作流 YAML 校验通过")
    except ImportError:
        print("[i] 无 pyyaml，跳过 YAML 校验")
    except Exception as exc:  # noqa: BLE001
        print(f"[x] YAML 校验失败: {exc}")
        return 1

    # 自删除，避免补丁长期留在仓库里反复触发
    for path in (TRIGGER, SELF):
        if os.path.exists(path):
            os.remove(path)
            print(f"[i] 已删除 {path}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
