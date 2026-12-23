# Toolchain setup for the workflows (release, pages and test).
# Sourced from bash. install_odin expects ODIN_RELEASE, install_glslang
# GLSLANG_RELEASE, and build_sdl3 (Linux) SDL3_RELEASE.

ci_root() {
	local here
	here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
	(cd "$here/../.." && pwd)
}

ci_os() {
	case "$(uname -s)" in
		Linux) echo linux ;;
		MINGW*|MSYS*|CYGWIN*) echo windows ;;
		*)
			echo "unsupported OS: $(uname -s)" >&2
			return 1
			;;
	esac
}

ci_tools_dir() {
	local base="${RUNNER_TEMP:-$ROOT/.tools}"
	if [ "$(ci_os)" = windows ]; then
		base="$(cygpath -u "$base")"
	fi
	printf '%s\n' "$base"
}

install_odin() {
	local tools os asset
	os=$(ci_os)
	tools="$(ci_tools_dir)/odin"
	mkdir -p "$tools/unpack"
	if [ "$os" = linux ]; then
		asset="odin-linux-amd64-${ODIN_RELEASE}.tar.gz"
	else
		asset="odin-windows-amd64-${ODIN_RELEASE}.zip"
	fi
	echo ">> Downloading Odin ${ODIN_RELEASE}"
	curl -fL --retry 3 --retry-delay 2 \
		"https://github.com/odin-lang/Odin/releases/download/${ODIN_RELEASE}/${asset}" \
		-o "$tools/odin-pkg"
	if [ "$os" = windows ]; then
		# Expand-Archive refuses anything whose name does not end in .zip.
		local win_tar
		win_tar="$(cygpath -u "${SYSTEMROOT:-C:/Windows}")/System32/tar.exe"
		"$win_tar" -xf "$(cygpath -w "$tools/odin-pkg")" -C "$(cygpath -w "$tools/unpack")"
	else
		tar -xzf "$tools/odin-pkg" -C "$tools/unpack"
	fi
	ODIN_BIN=$(find "$tools/unpack" -type f \( -name odin -o -name odin.exe \) -print -quit)
	if [ -z "$ODIN_BIN" ]; then
		echo "Odin package did not contain an odin binary" >&2
		return 1
	fi
	chmod +x "$ODIN_BIN" 2>/dev/null || true
	export ODIN_BIN
	export ODIN_ROOT
	ODIN_ROOT=$(dirname "$ODIN_BIN")
	# The browser build has its own stand-in for miniaudio (web/miniaudio), so
	# pages.yml sets ODIN_SKIP_MINIAUDIO.
	if [ "$os" = linux ] && [ -z "${ODIN_SKIP_MINIAUDIO:-}" ] &&
		[ ! -f "$ODIN_ROOT/vendor/miniaudio/lib/miniaudio.a" ]; then
		echo ">> Building miniaudio"
		(cd "$ODIN_ROOT/vendor/miniaudio/src" && bash ./build_miniaudio.sh)
	fi
	"$ODIN_BIN" version
}

install_glslang() {
	local tools os asset
	os=$(ci_os)
	tools="$(ci_tools_dir)/glslang"
	mkdir -p "$tools/unpack"
	if [ "$os" = linux ]; then
		asset="glslang-${GLSLANG_RELEASE}-linux-x86_64-release.tar.gz"
	else
		asset="glslang-${GLSLANG_RELEASE}-windows-x86_64-release.zip"
	fi
	echo ">> Downloading glslang ${GLSLANG_RELEASE}"
	curl -fL --retry 3 --retry-delay 2 \
		"https://github.com/KhronosGroup/glslang/releases/download/${GLSLANG_RELEASE}/${asset}" \
		-o "$tools/glslang-pkg"
	if [ "$os" = windows ]; then
		local win_tar
		win_tar="$(cygpath -u "${SYSTEMROOT:-C:/Windows}")/System32/tar.exe"
		"$win_tar" -xf "$(cygpath -w "$tools/glslang-pkg")" -C "$(cygpath -w "$tools/unpack")"
	else
		tar -xzf "$tools/glslang-pkg" -C "$tools/unpack"
	fi
	# Newer packages name the compiler glslang; older ones glslangValidator.
	GLSLANG=$(find "$tools/unpack" -type f \( -name glslangValidator -o -name glslangValidator.exe \) -print -quit)
	if [ -z "$GLSLANG" ]; then
		GLSLANG=$(find "$tools/unpack" -type f \( -name glslang -o -name glslang.exe \) -print -quit)
	fi
	if [ -z "$GLSLANG" ]; then
		echo "glslang package did not contain a compiler" >&2
		return 1
	fi
	chmod +x "$GLSLANG" 2>/dev/null || true
	export GLSLANG
	"$GLSLANG" --version | head -1
}

# Linux runners have no SDL3 package, so build the shared library from a
# pinned release. The client links against it and ships libSDL3.so.0 beside
# itself. SDL loads X11, Wayland and Vulkan at run time, so the headers below
# are only needed here.
build_sdl3() {
	local tools src
	tools="$(ci_tools_dir)/sdl3"
	src="$tools/SDL3-${SDL3_RELEASE}"
	mkdir -p "$tools"
	echo ">> Downloading SDL ${SDL3_RELEASE}"
	curl -fL --retry 3 --retry-delay 2 \
		"https://github.com/libsdl-org/SDL/releases/download/release-${SDL3_RELEASE}/SDL3-${SDL3_RELEASE}.tar.gz" \
		-o "$tools/sdl3.tar.gz"
	tar -xzf "$tools/sdl3.tar.gz" -C "$tools"
	echo ">> Building SDL ${SDL3_RELEASE}"
	cmake -S "$src" -B "$src/build" -G Ninja \
		-DCMAKE_BUILD_TYPE=Release \
		-DCMAKE_INSTALL_PREFIX="$tools/prefix" -DCMAKE_INSTALL_LIBDIR=lib \
		-DSDL_SHARED=ON -DSDL_STATIC=OFF \
		-DSDL_TESTS=OFF -DSDL_EXAMPLES=OFF
	cmake --build "$src/build"
	cmake --install "$src/build"
	export SDL3_LIB="$tools/prefix/lib"
}
