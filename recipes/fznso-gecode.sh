#!/bin/bash
# Build the FZnSO Gecode solver library into $BUILD_ROOT/vendor/fznso-gecode:
#
#   lib/fznso/libgecode.{so,dylib} or gecode.dll   the solver library
#   share/minizinc/fznso-gecode/                   its mznlib
#   share/minizinc/solvers/org.minizinc.fznso.gecode.msc
#
# Gecode is linked in statically, so the library needs nothing that the tarball
# does not hold. On Windows the C runtime is static too: FZnSO passes no
# ownership across the library boundary, so the library may own its own heap.
#
# Env: DEP_VERSION, DEP_COMMIT, MZNARCH, CMAKEARCH, BUILD_ROOT
set -e
set -x

: "${DEP_VERSION:?DEP_VERSION must be set}"
: "${DEP_COMMIT:?DEP_COMMIT must be set}"
: "${BUILD_ROOT:?BUILD_ROOT must be set}"

DIR="fznso-gecode"
SRC="$BUILD_ROOT/fznso-gecode-src"
BUILD="$BUILD_ROOT/build/$DIR"
OUT="$BUILD_ROOT/vendor/$DIR"

if [ ! -d "$SRC/.git" ]; then
	git clone --quiet https://github.com/Dekker1/gecode "$SRC"
fi
git -C "$SRC" fetch --quiet origin "$DEP_COMMIT"
git -C "$SRC" checkout --quiet "$DEP_COMMIT"

mkdir -p "$BUILD" "$OUT"
cd "$BUILD"

# The flags of gecode.sh, with FZnSO on and everything a solver library does not
# need off. Position-independent code, because the static Gecode libraries are
# linked into a shared one.
cmake -G"$CMAKEARCH" "$SRC" \
	-DCMAKE_BUILD_TYPE=Release \
	-DCMAKE_POSITION_INDEPENDENT_CODE=ON \
	-DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreaded \
	-DGECODE_BUILD_SHARED=OFF -DGECODE_BUILD_STATIC=ON \
	-DGECODE_ENABLE_FZNSO=ON -DGECODE_ENABLE_FLATZINC=ON \
	-DGECODE_ENABLE_GIST=FALSE -DGECODE_ENABLE_QT=FALSE \
	-DGECODE_ENABLE_CPPROFILER=FALSE -DGECODE_ENABLE_MPFR=FALSE \
	-DGECODE_ENABLE_EXAMPLES=FALSE -DBUILD_TESTING=OFF \
	-DCMAKE_OSX_ARCHITECTURES="${CMAKE_OSX_ARCHITECTURES:-arm64}"
cmake --build . --config Release --target fznso-gecode fznso-gecode-test

# The base name must stay "gecode" (with "lib" on Unix): FZnSO reads the entry
# point prefix from it. MSVC writes the DLL to the runtime output directory, not
# to lib/fznso, so look for it.
LIB=$(find . -type f \( -name libgecode.so -o -name libgecode.dylib -o -name gecode.dll \) | head -1)
[ -n "$LIB" ] || { echo "fznso-gecode: no library was built" >&2; exit 1; }
LIBNAME=$(basename "$LIB")

mkdir -p "$OUT/lib/fznso" "$OUT/share/minizinc/solvers"
cp "$LIB" "$OUT/lib/fznso/$LIBNAME"
rm -rf "$OUT/share/minizinc/$DIR"
cp -R "$SRC/gecode/flatzinc/mznlib-fznso" "$OUT/share/minizinc/$DIR"

# Paths are relative to the configuration file. No "gecode" or "cp" tag: those
# must still select the normal Gecode.
cat > "$OUT/share/minizinc/solvers/org.minizinc.fznso.gecode.msc" <<EOF
{"id":"org.minizinc.fznso.gecode","name":"Gecode (FZnSO)","version":"${DEP_VERSION#v}","inputType":"FZNSO","executable":"../../../lib/fznso/$LIBNAME","mznlib":"../$DIR","needsSolns2Out":true,"tags":["fznso"],"stdFlags":["-a","-n","-p","-s","-r","-f","-t"]}
EOF

# Show what the packaged library links against, and on Windows refuse anything
# beyond the system DLLs.
case "$LIBNAME" in
*.dylib) otool -L "$OUT/lib/fznso/$LIBNAME" ;;
*.so) ldd "$OUT/lib/fznso/$LIBNAME" || true ;;
*.dll)
	dumpbin -nologo -dependents "$OUT/lib/fznso/$LIBNAME" | tee dependents.txt
	if grep -iE '^ +[^ ]+\.dll' dependents.txt | grep -viE '^ +(kernel32|advapi32|user32|shell32|ole32|oleaut32|ws2_32|bcrypt|ntdll)\.dll'; then
		echo "fznso-gecode: the DLL needs a DLL that the tarball does not hold" >&2
		exit 1
	fi
	;;
esac

# Load the packaged library the way a consumer does, and run the upstream checks.
TEST=$(find . -type f \( -name fznso-gecode-test -o -name fznso-gecode-test.exe \) | head -1)
"$TEST" "$OUT/lib/fznso/$LIBNAME"
