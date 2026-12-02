# SPDX-License-Identifier: BUSL-1.1
.PHONY: coverage

coverage:
	forge coverage --ir-minimum

.PHONY: build

build:
	forge build

.PHONY: sync-production

sync-production:
	./script/sync-production-artifacts.sh

.PHONY: deploy-readers-if-needed

deploy-readers-if-needed:
	bash script/deploy-readers-if-needed.sh

.PHONY: deploy-prodreader1-if-needed

deploy-prodreader1-if-needed:
	./script/deploy-prodreader1-if-needed.sh

.PHONY: deploy-prodreader2-if-needed

deploy-prodreader2-if-needed:
	./script/deploy-prodreader2-if-needed.sh

.PHONY: check-size

check-size:
	./script/check-contract-sizes.sh

.PHONY: check-viewer-isolation

# Viewer contracts must access Protector through ProtectorBridge.
# A direct import can violate this boundary while compilation and tests still pass.
# The cost becomes apparent when a change to a Protector field forces a redeploy
# of fifteen contracts. This check catches the dependency at build time.
#
# Keeping the check in the Makefile avoids a separate file and an executable bit.
# It also avoids mixing up the contents of the script and the Makefile during setup.
#
# Only the bridge and the conversion library it inlines may depend directly on Protector.
check-viewer-isolation:
	@bad=$$(grep -rlE '^[[:space:]]*import[^;]*(ProtectorV2\.sol|IProtocolReaderV2\.sol)' \
		src/Viewer.sol src/libraries/protector-viewer --include='*.sol' \
		| grep -vE '/(ProtectorBridge|TokenConversionLib)\.sol$$' || true); \
	if [ -n "$$bad" ]; then \
		echo "Семейство вьювера снова знает Протектора или ридера напрямую:" >&2; \
		echo "$$bad" | sed 's/^/  /' >&2; \
		echo "" >&2; \
		echo "Вместо импорта — методы IProtectorBridge:" >&2; \
		echo "  корзина, цены, конверсии  -> basketTokens, basketPriceUsd, tokenToUsd," >&2; \
		echo "                               toMainTokenByIndex, usdToMainToken" >&2; \
		echo "  слоты, адреса, сверка     -> locateLibrary, activeSlots, slotData," >&2; \
		echo "                               readerAddressAt, foldToIndexes, compareWithReaders" >&2; \
		echo "  нужного метода нет        -> добавить его В МОСТ, а не импорт сюда" >&2; \
		exit 1; \
	fi; \
	echo "check-viewer-isolation: ok — Протектора знают только ProtectorBridge.sol и TokenConversionLib.sol"

.PHONY: build-production

build-production: build sync-production

.PHONY: setup-hooks

setup-hooks:
	lefthook install
	@echo "Lefthook hooks installed."

.PHONY: test-rate-limited

test-rate-limited:
	./script/test-rate-limited.sh

# ---------------------------------------------------------------------------
#  Viewer build and artifact staging
#
#  The bridge pulls in ProtectorV2 and the reader libraries, so solc compiles
#  the entire project. This target depends on build to keep the artifacts
#  in sync with the source files.
#
#  All viewer artifacts, including Viewer.json, live in public/v2/viewer.
#  sync-production-artifacts.sh removes JSON files in public/v2 that are absent
#  from [profile.production].artifacts. Its -maxdepth 1 keeps the viewer
#  subdirectory outside that cleanup, so the Foundry configuration can stay as is.
# ---------------------------------------------------------------------------

VIEWER_DESTINATION := public/v2/viewer

# List the artifacts explicitly. A glob could miss a renamed module or match an unrelated artifact.
#
# Viewer deploys BalanceCalculator in its constructor and exposes its address.
# The frontend needs its ABI to read the balance breakdown.
#
# The bridge needs artifacts for both the router and the implementation.
# All thirteen modules and the calculator hold the permanent router address as an immutable.
# A change to the Protector or reader ABI requires a new implementation. Each generation can have its own.
# The deployment script needs both artifacts.
VIEWER_ARTIFACTS := \
	out/Viewer.sol/Viewer.json \
	out/BalanceCalculator.sol/BalanceCalculator.json \
	out/ProtectorBridge.sol/ProtectorBridgeV1.json \
	out/ProtectorBridgeRouter.sol/ProtectorBridgeRouter.json \
	out/AaveViewModule.sol/AaveViewModule.json \
	out/AerodromeViewModule.sol/AerodromeViewModule.json \
	out/CompoundViewModule.sol/CompoundViewModule.json \
	out/CurveViewModule.sol/CurveViewModule.json \
	out/EulerViewModule.sol/EulerViewModule.json \
	out/FluidViewModule.sol/FluidViewModule.json \
	out/GmxViewModule.sol/GmxViewModule.json \
	out/MorphoViewModule.sol/MorphoViewModule.json \
	out/PancakeV3ViewModule.sol/PancakeV3ViewModule.json \
	out/PendleViewModule.sol/PendleViewModule.json \
	out/UniswapV2ViewModule.sol/UniswapV2ViewModule.json \
	out/UniswapV3ViewModule.sol/UniswapV3ViewModule.json \
	out/DexPoolsViewModule.sol/DexPoolsViewModule.json \
	out/UniswapV4ViewModule.sol/UniswapV4ViewModule.json \
	out/CurveFoldHelper.sol/CurveFoldHelper.json

.PHONY: sync-viewer

# Stage artifacts from an up-to-date out/ directory.
sync-viewer:
	@mkdir -p "$(VIEWER_DESTINATION)"
	@for artifact in $(VIEWER_ARTIFACTS); do \
		if [ ! -f "$$artifact" ]; then \
			echo "viewer sync: нет артефакта '$$artifact'. Сначала 'make build'." >&2; \
			exit 1; \
		fi; \
		cp "$$artifact" "$(VIEWER_DESTINATION)/"; \
		echo "viewer sync: $$artifact -> $(VIEWER_DESTINATION)/$$(basename $$artifact)"; \
	done
	@echo "viewer sync: скопировано артефактов $(words $(VIEWER_ARTIFACTS))."

.PHONY: build-viewer

build-viewer: check-viewer-isolation build sync-viewer
