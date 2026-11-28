#!/usr/bin/env bash
# 取出上游预编译好的 honk-core / dae 二进制，放进源码树，避免在 Actions 里现编
# （honk 需要 zig + nightly Rust，dae 需要完整 Go 工具链，都很慢且容易踩网络问题）。
#
# 用法（必须先 cd 到 openwrt 源码目录）：
#   . "$GITHUB_WORKSPACE/25.12/prepare-prebuilt-core.sh"
#   prepare_core honk
#   prepare_core dae
#
# 说明：immortalwrt 25.12 的固件包格式是 apk，但这里只是把上游的 .ipk 当作“容器”
# 解开，取出其中的静态 aarch64 二进制；固件里的 honk / dae 仍由 buildroot 重新打包成 .apk。
# 两个包的 Makefile 都是 `build_xxx_core.sh --if-needed`，只要 files/ 下已有二进制
# 且没有 .stamp，就直接复用、跳过源码编译。

RELEASES_REPO="QiuSimons/luci-app-daeuniverse"    # 原 QiuSimons/luci-app-honk，已改名

prepare_core() {
	local name="$1" flag pkgdir binname out
	case "$name" in
	honk)
		flag="CONFIG_PACKAGE_honk"
		pkgdir="package/custom/daeuniverse/honk"
		binname="honk-core"
		out="honk-core.bin"
		;;
	dae)
		flag="CONFIG_PACKAGE_dae"
		pkgdir="package/custom/daeuniverse/dae"
		binname="dae"
		out="dae.bin"
		;;
	*)
		echo "❌ 未知目标: $name（只支持 honk / dae）"
		return 1
		;;
	esac

	if ! grep -q "^${flag}=y" .config 2>/dev/null; then
		echo "ℹ️ 未选中 ${name}，跳过预编译 ${name}"
		return 0
	fi

	if [ ! -f "$pkgdir/Makefile" ]; then
		echo "❌ 未找到 $pkgdir/Makefile（检查 25.12/diy-part1.sh 是否 clone 了 luci-app-daeuniverse）"
		return 1
	fi

	local ver rel ver_dot
	ver=$(sed -n 's/^PKG_VERSION:=//p' "$pkgdir/Makefile" | head -n 1)
	rel=$(sed -n 's/^PKG_RELEASE:=//p' "$pkgdir/Makefile" | head -n 1)
	ver_dot=${ver//\~/.}
	echo "${name} 版本: ${ver} (release ${rel})"

	local tag url=""
	# 1) 先走最稳的路径：releases/latest 会 302 到真实 tag，再从 tag 拼资产名
	tag=$(curl -sI --max-time 30 "https://github.com/${RELEASES_REPO}/releases/latest" \
		| tr -d '\r' | awk 'tolower($1)=="location:"{print $2}' | sed 's#.*/tag/##')
	if [ -n "$tag" ]; then
		echo "上游最新 tag: $tag"
		local base="https://github.com/${RELEASES_REPO}/releases/download/${tag}"
		local cand
		for cand in \
			"${name}_${ver_dot}-r${rel}_aarch64_generic-openwrt-24.10.8.ipk" \
			"${name}_${ver_dot}-r${rel}_aarch64_generic-openwrt-24.10.ipk"; do
			if [ "$(curl -sIL --max-time 30 "$base/$cand" -o /dev/null -w '%{http_code}')" = "200" ]; then
				url="$base/$cand"
				break
			fi
		done
	fi

	# 2) 兜底：让 API 列资产（需要 GH_TOKEN，Actions 里由 secrets.GITHUB_TOKEN 提供）
	if [ -z "$url" ]; then
		echo "⚠️ 直链未命中，改用 API 查找资产..."
		local assets
		assets=$(gh api "repos/${RELEASES_REPO}/releases?per_page=30" \
			--jq '.[].assets[]?.browser_download_url' 2>/dev/null || true)
		if [ -n "$assets" ]; then
			url=$(printf '%s\n' "$assets" | grep -F "/${name}_" | grep -F 'aarch64_generic' \
				| grep -F 'openwrt-24.10' | grep -F "$ver_dot" | head -n 1)
			[ -n "$url" ] || url=$(printf '%s\n' "$assets" | grep -F "/${name}_" | grep -F 'aarch64_generic' \
				| grep -F 'openwrt-24.10' | head -n 1)
		fi
	fi

	if [ -z "$url" ]; then
		echo "❌ 没能找到 ${name} 的 aarch64 预编译包"
		return 1
	fi
	echo "下载: $url"

	local pkg="/tmp/${name}.pkg" dir="/tmp/${name}-extract"
	rm -rf "$dir"; mkdir -p "$dir"
	curl -fsSL --retry 5 --retry-delay 5 -o "$pkg" "$url" || {
		echo "❌ 下载失败: $url"
		return 1
	}

	# 兼容两种包格式：标准 ar/ipk，或“tar.gz 外壳里包 data.tar.gz”
	if ar t "$pkg" >/dev/null 2>&1; then
		echo "包格式: ar/ipk"
		( cd "$dir" && ar x "$pkg" data.tar.gz )
	else
		echo "包格式: tar.gz"
		tar -xzf "$pkg" -C "$dir"
	fi
	local data
	data=$(find "$dir" -name data.tar.gz | head -n 1)
	if [ -z "$data" ]; then
		echo "❌ 预编译包里没有 data.tar.gz"
		return 1
	fi
	tar -xzf "$data" -C "$dir"

	local bin
	bin=$(find "$dir" -type f -name "$binname" | head -n 1)
	if [ -z "$bin" ]; then
		echo "❌ 预编译包里没有 ${binname}"
		return 1
	fi
	if ! file "$bin" | grep -q 'aarch64'; then
		echo "❌ ${binname} 不是 aarch64 二进制:"
		file "$bin"
		return 1
	fi

	install -Dm755 "$bin" "$pkgdir/files/$out"
	rm -f "$pkgdir/files/$out.stamp"
	echo "✅ 已放置预编译 ${name} → $pkgdir/files/$out（构建时会跳过源码编译）"
	file "$pkgdir/files/$out"
}
