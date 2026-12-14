#!/bin/bash
# Build the FZnSO HiGHS solver library (FZnSO-MIP) into
# $BUILD_ROOT/vendor/fznso-highs:
#
#   lib/fznso/libhighs.{so,dylib} or highs.dll   the solver library
#   share/minizinc/fznso-highs/                  its mznlib
#   share/minizinc/solvers/org.minizinc.fznso.highs.msc
#
# HiGHS is fetched and linked in statically, so the library needs nothing that
# the tarball does not hold. On Windows the C runtime is static too: FZnSO
# passes no ownership across the library boundary. The Gurobi backend is built
# only because the upstream test target depends on it, and is not packaged.
#
# Env: DEP_VERSION (the HiGHS tag), DEP_COMMIT (FZnSO-MIP), FZNSO_COMMIT,
#      MZNARCH, CMAKEARCH, BUILD_ROOT
set -e
set -x

: "${DEP_VERSION:?DEP_VERSION must be set}"
: "${DEP_COMMIT:?DEP_COMMIT must be set}"
: "${FZNSO_COMMIT:?FZNSO_COMMIT must be set}"
: "${BUILD_ROOT:?BUILD_ROOT must be set}"

DIR="fznso-highs"
HIGHS_VERSION="${DEP_VERSION#v}"
# FZnSO-MIP finds the FZnSO headers two directories above itself.
FZNSO="$BUILD_ROOT/fznso-src"
SRC="$FZNSO/solver_impls/fznso-mip"
BUILD="$BUILD_ROOT/build/$DIR"
OUT="$BUILD_ROOT/vendor/$DIR"

checkout() { # repo dir commit
	if [ ! -d "$2/.git" ]; then
		git clone --quiet "$1" "$2"
	fi
	git -C "$2" fetch --quiet origin "$3"
	git -C "$2" checkout --quiet "$3"
}
checkout https://github.com/Dekker1/FZnSO "$FZNSO" "$FZNSO_COMMIT"
checkout https://github.com/Dekker1/FZnSO-MIP "$SRC" "$DEP_COMMIT"

mkdir -p "$BUILD" "$OUT"
cd "$BUILD"

# Never an installed HiGHS: it could be a shared one that the tarball does not
# hold, or another version.
cmake -G"$CMAKEARCH" "$SRC" \
	-DCMAKE_BUILD_TYPE=Release \
	-DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded \
	-DHIGHS_VERSION="$HIGHS_VERSION" \
	-DCMAKE_DISABLE_FIND_PACKAGE_HIGHS=ON \
	-DCMAKE_OSX_ARCHITECTURES="${CMAKE_OSX_ARCHITECTURES:-arm64}"
cmake --build . --config Release --target fznso-highs fznso-mip-test

# The base name must stay "highs" (with "lib" on Unix): FZnSO reads the entry
# point prefix from it. MSVC writes the DLL to the runtime output directory, not
# to lib/fznso, so look for it. HiGHS itself is static, so it adds no file of
# this name.
LIB=$(find . -type f \( -name libhighs.so -o -name libhighs.dylib -o -name highs.dll \) | head -1)
[ -n "$LIB" ] || { echo "fznso-highs: no library was built" >&2; exit 1; }
LIBNAME=$(basename "$LIB")

mkdir -p "$OUT/lib/fznso" "$OUT/share/minizinc/solvers"
cp "$LIB" "$OUT/lib/fznso/$LIBNAME"
rm -rf "$OUT/share/minizinc/$DIR"
cp -R "$SRC/mznlib" "$OUT/share/minizinc/$DIR"

# Paths are relative to the configuration file.
cat > "$OUT/share/minizinc/solvers/org.minizinc.fznso.highs.msc" <<EOF
{"id":"org.minizinc.fznso.highs","name":"HiGHS (FZnSO)","version":"$HIGHS_VERSION","inputType":"FZNSO","executable":"../../../lib/fznso/$LIBNAME","mznlib":"../$DIR","needsSolns2Out":true,"tags":["fznso"],"stdFlags":["-a","-n","-p","-s","-r","-f","-t"]}
EOF

# Show what the packaged library links against, and on Windows refuse anything
# beyond the system DLLs.
case "$LIBNAME" in
*.dylib) otool -L "$OUT/lib/fznso/$LIBNAME" ;;
*.so) ldd "$OUT/lib/fznso/$LIBNAME" || true ;;
*.dll)
	dumpbin -nologo -dependents "$OUT/lib/fznso/$LIBNAME" | tee dependents.txt
	if grep -iE '^ +[^ ]+\.dll' dependents.txt | grep -viE '^ +(kernel32|advapi32|user32|shell32|ole32|oleaut32|ws2_32|bcrypt|ntdll)\.dll'; then
		echo "fznso-highs: the DLL needs a DLL that the tarball does not hold" >&2
		exit 1
	fi
	;;
esac

# Load the packaged library the way a consumer does, and run the upstream checks.
TEST=$(find . -type f \( -name fznso-mip-test -o -name fznso-mip-test.exe \) | head -1)
"$TEST" "$OUT/lib/fznso/$LIBNAME"
