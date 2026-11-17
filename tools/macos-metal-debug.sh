#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

# export MTL_DEBUG_LAYER=1
# export MTL_SHADER_VALIDATION=1
export MTL_HUD_ENABLED=1
export MTL_HUD_SCALE=0.25
export MTL_HUD_ALIGNMENT=12
export MTL_HUD_ENCODER_TIMING_ENABLED=1
export MTL_HUD_ELEMENTS=memory,device,layersize,layerscale,fps,frameinterval,gputime,thermal,frameintervalgraph,presentdelay,frameintervalhistogram,metalcpu,gputimeline,shaders,framenumber,disk,fpsgraph,toplabeledcommandbuffers,toplabeledencoders

mkdir -p _build/metal-debug.app/Contents/MacOS _build/metal-debug.app/Contents/Resources
cp _archive/pbapp.icns _build/metal-debug.app/Contents/Resources/icon.icns
cp _build/vzrun _build/metal-debug.app/Contents/MacOS/vzrun
cat <<END > _build/metal-debug.app/Contents/Info.plist
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>                  <string>vzrun</string>
    <key>CFBundleExecutable</key>            <string>vzrun</string>
    <key>CFBundleIdentifier</key>            <string>playbit.vzrun</string>
    <key>CFBundleShortVersionString</key>    <string>0.1.0</string>
    <key>CFBundleVersion</key>               <string>0.1.0</string>
    <key>CFBundleIconFile</key>              <string>icon.icns</string>
    <key>CFBundleDevelopmentRegion</key>     <string>en</string>
    <key>CFBundleInfoDictionaryVersion</key> <string>6.0</string>
    <key>CFBundlePackageType</key>           <string>APPL</string>
    <key>CFBundleSupportedPlatforms</key>    <array><string>MacOSX</string></array>
    <key>LSMinimumSystemVersion</key>        <string>27.0</string>
    <key>NSHumanReadableCopyright</key>      <string>Copyright © 2020-$(date +%Y) Playbit, inc. All rights reserved.</string>
    <!-- <key>NSMainNibFile</key>            <string>MainMenu</string> -->
    <!-- <key>LSSupportsGameMode</key>       <true/> -->
    <key>MetalCaptureEnabled</key>           <true/>
</dict>
</plist>
END

binaries=""
for arg; do
    [ -f "$arg" ] || _err "$arg: no such file"
    binaries="$binaries /garden/$arg"
done
[ -n "$binaries" ] || _err "no binary to run"

mem=2048
ncpu=4
display=${display:-800x600}
cmdline="console=hvc0 share=garden thp_anon=2M:always driver_async_probe=virtio-pci srcutree.convert_to_big=1 compositor=0 --$binaries"

set -x
exec _build/metal-debug.app/Contents/MacOS/vzrun \
    _build/linux/Image \
    _build/initramfs.cpio \
    "$cmdline" $mem $ncpu share="$PWD" disk=_build/store.img display=$display
