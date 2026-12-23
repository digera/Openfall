#!/usr/bin/env bash
# Release build of the headless server and graphical client.
# Staging matches build.ps1. Writes archives under bin/release/.
#
#   ODIN_BIN   compiler
#   VERSION    0.0.1.0
#   GLSLANG    glslangValidator (client)
#   SDL3_LIB   directory holding libSDL3.so.0 (Linux client)
#
# Usage: release-build.sh [server|client|both]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SRC="$ROOT/src"
TARGET="${1:-both}"
: "${ODIN_BIN:?ODIN_BIN is required}"
: "${VERSION:?VERSION is required}"

case "$(uname -s)" in
	Linux) OS=linux ;;
	MINGW*|MSYS*|CYGWIN*) OS=windows ;;
	*)
		echo "unsupported OS: $(uname -s)" >&2
		exit 1
		;;
esac

if [ "$OS" = windows ]; then
	CLIENT_BIN="nexus_client.exe"
	SERVER_BIN="nexus_server.exe"
else
	CLIENT_BIN="nexus_client"
	SERVER_BIN="nexus_server"
fi

# Each target is the shared game code in src/*.odin plus its own folders.
# Keep in sync with build.ps1.
stage_sources() {
	local dest=$1
	shift
	rm -rf "$dest"
	mkdir -p "$dest"
	cp "$SRC"/*.odin "$dest/"
	local dir
	for dir in "$@"; do
		cp "$SRC/$dir"/*.odin "$dest/"
	done
}

build_server() {
	local staged="$ROOT/bin/server_src"
	local out="$ROOT/bin/$SERVER_BIN"
	echo ">> Building headless server"
	stage_sources "$staged" server
	if [ ! -f "$staged/main_server.odin" ]; then
		echo "staged server sources missing main_server.odin" >&2
		exit 1
	fi
	"$ODIN_BIN" build "$staged" -out:"$out" -o:speed
	rm -rf "$staged"
	pack server "$out" "$SERVER_BIN"
}

# SDL3 + Vulkan client. It needs the SDL3 shared library at run time, which
# ships beside it: SDL3.dll from Odin's vendor folder on Windows, and on
# Linux the libSDL3.so.0 that ci-toolchain.sh built, found through an
# $ORIGIN rpath.
build_client() {
	: "${GLSLANG:?GLSLANG is required to build the client}"
	local staged="$ROOT/bin/vk_client_src"
	local out="$ROOT/bin/$CLIENT_BIN"
	local sdl
	echo ">> Building graphical client"
	stage_sources "$staged" client client/vk
	echo ">> Compiling shaders"
	"$ROOT/shaders/vk/compile.sh" "$staged/spv"
	if [ "$OS" = linux ]; then
		: "${SDL3_LIB:?SDL3_LIB is required to build the Linux client}"
		sdl="$SDL3_LIB/libSDL3.so.0"
		"$ODIN_BIN" build "$staged" -out:"$out" -o:speed \
			-collection:game="$ROOT" \
			-extra-linker-flags:"-L$SDL3_LIB"
		# shellcheck disable=SC2016 # a literal $ORIGIN, for the dynamic loader
		patchelf --set-rpath '$ORIGIN' "$out"
	else
		sdl="$(dirname "$ODIN_BIN")/vendor/sdl3/SDL3.dll"
		"$ODIN_BIN" build "$staged" -out:"$out" -o:speed \
			-collection:game="$ROOT"
	fi
	rm -rf "$staged"
	pack client "$out" "$CLIENT_BIN" "$sdl"
}

# pack KIND BINARY NAME [LIBRARY...]: archive the binary as NAME with the
# license and any shared libraries it loads from its own folder. The client
# also carries the licenses of the typefaces and text engine built into it.
pack() {
	local kind=$1
	local bin=$2
	local name=$3
	shift 3
	local stage archive lib
	local -a files=("$name" LICENSE)
	if [ ! -f "$bin" ]; then
		echo "missing binary: $bin" >&2
		exit 1
	fi
	stage=$(mktemp -d)
	cp "$bin" "$stage/$name"
	cp "$ROOT/LICENSE" "$stage/LICENSE"
	if [ "$kind" = client ]; then
		mkdir "$stage/licenses"
		cp "$ROOT"/assets/fonts/OFL-*.txt "$stage/licenses/"
		cp "$ROOT/third_party/runa/LICENSE" "$stage/licenses/Runa.txt"
		files+=(licenses)
	fi
	for lib in "$@"; do
		if [ ! -f "$lib" ]; then
			echo "missing library: $lib" >&2
			exit 1
		fi
		# -L: libSDL3.so.0 is a symlink to the versioned file.
		cp -L "$lib" "$stage/$(basename "$lib")"
		files+=("$(basename "$lib")")
	done
	mkdir -p "$ROOT/bin/release"
	if [ "$OS" = linux ]; then
		chmod +x "$stage/$name"
		local magic
		magic=$(od -An -tx1 -N4 "$stage/$name" | tr -d ' \n')
		if [ "$magic" != "7f454c46" ]; then
			echo "$name is not a Linux ELF (magic $magic)" >&2
			exit 1
		fi
		archive="$ROOT/bin/release/openfall-${VERSION}-linux-amd64-${kind}.tar.gz"
		tar -C "$stage" -czf "$archive" "${files[@]}"
	else
		archive="$ROOT/bin/release/openfall-${VERSION}-windows-amd64-${kind}.zip"
		rm -f "$archive"
		# Git Bash's tar.exe is GNU tar and treats "C:" as a remote host.
		# Windows bsdtar writes the zip.
		local win_root win_tar
		win_root=$(cygpath -u "${SYSTEMROOT:-C:/Windows}")
		win_tar="$win_root/System32/tar.exe"
		"$win_tar" -a -c -f "$(cygpath -w "$archive")" -C "$(cygpath -w "$stage")" "${files[@]}"
	fi
	rm -rf "$stage"
	echo ">> Packed $archive"
}

mkdir -p "$ROOT/bin"

case "$TARGET" in
	server) build_server ;;
	client) build_client ;;
	both)
		build_server
		build_client
		;;
	*)
		echo "usage: release-build.sh [server|client|both]" >&2
		exit 1
		;;
esac
