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
# 两个包的 Makefile 都是 `build_xxx_core.sh --if-needed`：只有 files/ 下的二进制
# 带着内容完全匹配的 .stamp（源码 revision、target、构建脚本 hash、二进制 sha256
# 等元数据）时才复用并跳过源码编译；没有 .stamp 或元数据对不上，一律判定为
# stale 并回退源码编译（honk 需要 zig，runner 上没有，必然失败）。
# 上游 .ipk 里不含 .stamp，所以这里放置二进制后必须按上游 build 脚本的
# artifact_metadata 公式补写 .stamp，并立刻用 --if-needed 自检确认会被复用。

RELEASES_REPO="QiuSimons/luci-app-daeuniverse"    # 原 QiuSimons/luci-app-honk，已改名

# 按上游 build_<name>_core.sh 的 artifact_metadata 公式生成 .stamp。
# 公式字段必须与上游脚本逐字一致（包括 RUSTFLAGS/GOFLAGS 等环境变量的取值），
# 否则 --if-needed 校验不过、回退源码编译。工作流里已把这些变量在
# Prepare 与 Compile 两个步骤固定为相同取值，避免两步环境不一致导致 stamp 失效。
# 用法：write_prebuilt_stamp <honk|dae> <pkgdir> <out文件名>
write_prebuilt_stamp() {
	local name="$1" pkgdir="$2" out="$3"
	local src_url revision target recipe bin_sha
	bin_sha=$(sha256sum "$pkgdir/files/$out" | cut -d' ' -f1)
	case "$name" in
	honk)
		src_url=$(sed -n 's/^[[:space:]]*HONK_SRC_URL:=//p' "$pkgdir/Makefile" | head -n 1)
		revision=$(sed -n 's/^[[:space:]]*HONK_SRC_VERSION:=//p' "$pkgdir/Makefile" | head -n 1)
		target="aarch64-unknown-linux-musl"
		recipe=$(sha256sum "$pkgdir/build_honk_core.sh" | cut -d' ' -f1)
		local toolchain_recipe
		toolchain_recipe=$(sha256sum "$pkgdir/honk_toolchain.sh" | cut -d' ' -f1)
		[ -n "$src_url" ] && [ -n "$revision" ] || return 1
		printf '%s\n' 'format=2' "core=$name" \
			"source_url=$src_url" "revision=$revision" \
			"target=$target" "recipe=$recipe" \
			"toolchain_recipe=$toolchain_recipe" \
			"RUSTFLAGS=${RUSTFLAGS:-}" \
			"CARGO_ENCODED_RUSTFLAGS=${CARGO_ENCODED_RUSTFLAGS:-}" \
			"sha256=$bin_sha" > "$pkgdir/files/$out.stamp"
		;;
	dae)
		src_url=$(sed -n 's/^[[:space:]]*DAE_SRC_URL:=//p' "$pkgdir/Makefile" | head -n 1)
		revision=$(sed -n 's/^[[:space:]]*DAE_SRC_VERSION:=//p' "$pkgdir/Makefile" | head -n 1)
		target="aarch64-linux"
		recipe=$(sha256sum "$pkgdir/build_dae_core.sh" | cut -d' ' -f1)
		[ -n "$src_url" ] && [ -n "$revision" ] || return 1
		printf '%s\n' 'format=2' "core=$name" \
			"source_url=$src_url" "revision=$revision" \
			"target=$target" "recipe=$recipe" \
			"GOFLAGS=${GOFLAGS:-}" "GOAMD64=${GOAMD64:-v1}" \
			"sha256=$bin_sha" > "$pkgdir/files/$out.stamp"
		;;
	*)
		return 1
		;;
	esac
}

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
			# 必须与 Makefile 的 PKG_VERSION 完全一致：.stamp 会声明该二进制
			# 对应 Makefile 锁定的源码 revision，版本对不上的包不能拿来冒充。
			url=$(printf '%s\n' "$assets" | grep -F "/${name}_" | grep -F 'aarch64_generic' \
				| grep -F 'openwrt-24.10' | grep -F "$ver_dot" | head -n 1)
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
	# 补写 .stamp：没有它（或元数据对不上）上游 --if-needed 会判定 stale
	# 并回退源码编译，honk 需要 zig、dae 需要 Go 工具链，runner 上都没有。
	if ! write_prebuilt_stamp "$name" "$pkgdir" "$out"; then
		echo "❌ 生成 ${name} 的 .stamp 失败（Makefile 缺少源码 URL/revision？）"
		return 1
	fi
	echo "✅ 已放置预编译 ${name} → $pkgdir/files/$out（含 .stamp）"
	file "$pkgdir/files/$out"
	# 立刻自检：让上游脚本亲自确认这个二进制会被复用。校验不过时它会
	# 尝试源码重建并在这里就失败，好过编译 30 分钟后才在 Compile 步骤报错。
	echo "🔎 自检 ${name} 预编译复用（build_${name}_core.sh --if-needed）..."
	if ! bash "$pkgdir/build_${name}_core.sh" --if-needed aarch64 "$pkgdir/files/$out"; then
		echo "❌ ${name} 预编译自检失败：上游脚本不认可该二进制/.stamp（上游元数据公式可能已变更，需同步 write_prebuilt_stamp）"
		return 1
	fi
	echo "✅ ${name} 预编译自检通过，构建时将跳过源码编译"
}
