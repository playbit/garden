#!/bin/sh
# Build only surfaceless EGL, GLES2/3 and the Pi 5 V3D driver.
# Use the same Debian arm64 sysroot and CPU as the Dawn service.
set -eu
mkdir -p _build/mesa
cd _build/mesa
sysroot=$(cd ../kms/sysroot && pwd)
version=26.2.8
archive=mesa-$version.tar.xz
digest=58878dbad3a4bf7ec29639f5db8e2905631a52169729282a2f2614adf3cecbcf
if [ ! -f "$archive" ]; then
    curl -fLsS --retry 2 "https://archive.mesa3d.org/$archive" -o "$archive.tmp"
    echo "$digest  $archive.tmp" | shasum -a 256 -c -
    mv "$archive.tmp" "$archive"
fi
echo "$digest  $archive" | shasum -a 256 -c -
if [ ! -d "mesa-$version" ]; then
    dir=$(mktemp -d unpack.XXXXXXXX)
    tar -xf "$archive" -C "$dir"
    mv "$dir/mesa-$version" .
    rmdir "$dir"
fi

if [ ! -x env/bin/python3 ]; then
    python3 -m venv env
fi
export PATH="$PWD/env/bin:/opt/homebrew/opt/bison/bin:/opt/homebrew/opt/llvm/bin:$PATH"
python3 -m pip install --disable-pip-version-check meson==1.11.0 Mako==1.4.3 \
    MarkupSafe==3.0.4 packaging==26.4 ply==3.11 PyYAML==6.0.5

cat > arm64.ini <<EOF
[binaries]
c = ['clang', '--target=aarch64-linux-gnu', '--sysroot=$sysroot', '-mcpu=cortex-a76']
cpp = ['clang++', '--target=aarch64-linux-gnu', '--sysroot=$sysroot', '-mcpu=cortex-a76']
ar = 'llvm-ar'
strip = 'llvm-strip'
pkg-config = 'pkg-config'
[properties]
sys_root = '$sysroot'
pkg_config_libdir = '$sysroot/usr/lib/aarch64-linux-gnu/pkgconfig'
needs_exe_wrapper = true
[host_machine]
system = 'linux'
cpu_family = 'aarch64'
cpu = 'cortex-a76'
endian = 'little'
[built-in options]
c_link_args = ['-fuse-ld=lld']
cpp_link_args = ['-fuse-ld=lld']
EOF
meson setup --reconfigure "build-$version" "mesa-$version" --cross-file arm64.ini \
    --prefix=/usr --libdir=lib --buildtype=release --wrap-mode=nofallback \
    -Db_ndebug=true -Dplatforms= -Dgallium-drivers=v3d -Dvulkan-drivers= \
    -Dllvm=disabled -Dopengl=false -Dglx=disabled -Dgles1=disabled \
    -Dgles2=enabled -Degl=enabled -Degl-native-platform=surfaceless \
    -Dgbm=disabled -Dglvnd=disabled -Dgallium-va=disabled \
    -Dshader-cache=disabled -Dxmlconfig=disabled -Dexpat=disabled \
    -Dzstd=disabled -Dlibunwind=disabled -Dvalgrind=disabled
ninja -C "build-$version" -j12
meson install -C "build-$version" --destdir "$PWD/stage" --strip --no-rebuild

# Mesa links the V3D driver directly into Gallium. Dawn also opens
# libEGL by its unversioned name. Keep the runtime ABI explicit.
syslibs=$sysroot/usr/lib/aarch64-linux-gnu
{
    echo 'dir /lib 0755 0 0'
    echo 'slink /lib/libEGL.so libEGL.so.1 0777 0 0'
    echo 'slink /lib/libGLESv2.so libGLESv2.so.2 0777 0 0'
    for lib in ld-linux-aarch64.so.1 libc.so.6 libm.so.6 libgcc_s.so.1 libstdc++.so.6 libdrm.so.2; do
        echo "file /lib/$lib $syslibs/$lib 0755 0 0"
    done
    for lib in libEGL.so.1 libGLESv2.so.2 libgallium-$version.so; do
        echo "file /lib/$lib $PWD/stage/usr/lib/$lib 0755 0 0"
    done
} > libs.list
../linux/gen_init_cpio libs.list > libs.cpio.tmp
mv libs.cpio.tmp libs.cpio
