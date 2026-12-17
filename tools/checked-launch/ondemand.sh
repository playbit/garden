set -e
mkdir -p _build/prep _build/OnDemand.app/Contents/MacOS
sed 's/"add": SOURCE_ADD/"add": SOURCE_ON_DEMAND/' host/macos/cli/source.swift > _build/prep/source.swift
cat > _build/prep/ondemand.mk <<'MAKE'
ondemand: $(filter-out host/macos/cli/source.swift,$(wildcard host/macos/cli/*.swift)) _build/prep/source.swift host/macos/profileboot.swift
	swiftc -target arm64-apple-macos$(MACOS_MIN) $(CLI_ASSET_FLAGS) $^ -o _build/OnDemand.app/Contents/MacOS/garden
MAKE
gmake -s -f Makefile -f _build/prep/ondemand.mk ondemand
