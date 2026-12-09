# SpellType developer build and verification targets.

PROJECT = SpellType.xcodeproj
PROJECT_FILE = $(PROJECT)/project.pbxproj
SCHEME = SpellTypeApp
LIVE_DEBUG_DERIVED_DATA = .build
DERIVED_DATA ?= $(LIVE_DEBUG_DERIVED_DATA)
VERIFY_DERIVED_DATA ?= $(LIVE_DEBUG_DERIVED_DATA)-verify-all
DEBUG_STAGING_DERIVED_DATA ?= $(DERIVED_DATA)-debug-staging
VERIFY_DEBUG_STAGING_DERIVED_DATA ?= $(VERIFY_DERIVED_DATA)-debug-staging
XCODE_DESTINATION ?= platform=macOS,arch=arm64
DEBUG_APP = $(DERIVED_DATA)/Build/Products/Debug/SpellType.app
DEBUG_STAGED_APP = $(DEBUG_STAGING_DERIVED_DATA)/Build/Products/Debug/SpellType.app
PROJECT_INPUTS = project.yml Package.resolved $(shell find Sources Tests \( -type d -o -name '*.swift' \) 2>/dev/null)
PACKAGE_RESOLUTION = $(PROJECT)/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
PACKAGE_CHECKOUTS = $(CURDIR)/.build-packages
XCODE_BUILD_OPTIONS = -clonedSourcePackagesDirPath "$(PACKAGE_CHECKOUTS)" \
	-onlyUsePackageVersionsFromResolvedFile COMPILER_INDEX_STORE_ENABLE=NO -quiet
RG ?= rg
CODESIGN_IDENTITY ?= -
override BUILD_WORKFLOW_LOCK := $(CURDIR)/.spelltype-build-workflow.lock
override BUILD_RECOVERY_DIR := $(CURDIR)/.spelltype-build-recovery

.DEFAULT_GOAL := build
.PHONY: build build-debug-locked build-debug-unlocked sign-debug-app \
	require-isolated-debug-staging require-isolated-verification verify-architecture \
	verify-debug-app verify-all test-app test-autocomplete run clean clean-unlocked generate \
	ax-probe codex-quality-eval chatgpt-quality-eval

$(PROJECT_FILE): $(PROJECT_INPUTS)
	$(MAKE) generate

build: $(PROJECT_FILE) require-isolated-debug-staging
	/usr/bin/lockf -t 300 "$(BUILD_WORKFLOW_LOCK)" \
		$(MAKE) build-debug-locked \
		SPELLTYPE_BUILD_WORKFLOW_LOCK_HELD=1 \
		SPELLTYPE_DEBUG_BUILD_LOCK_HELD=1 \
		DERIVED_DATA="$(DERIVED_DATA)" \
		DEBUG_STAGING_DERIVED_DATA="$(DEBUG_STAGING_DERIVED_DATA)"

# A fresh random DerivedData directory means xcodebuild never mutates a bundle
# left by a prior invocation. The directory is quarantined before removal.
build-debug-locked:
	@test "$$SPELLTYPE_BUILD_WORKFLOW_LOCK_HELD" = "1" || { \
		echo "build-debug-locked is internal; run make build so the bundle lock is held." >&2; \
		exit 1; \
	}
	@mkdir -p "$(DEBUG_STAGING_DERIVED_DATA)"
	@invocation_root="$$(/usr/bin/mktemp -d "$(abspath $(DEBUG_STAGING_DERIVED_DATA))/invocation.XXXXXX")" || exit $$?; \
		$(MAKE) build-debug-unlocked \
			SPELLTYPE_BUILD_WORKFLOW_LOCK_HELD=1 \
			SPELLTYPE_DEBUG_BUILD_LOCK_HELD=1 \
			DERIVED_DATA="$(DERIVED_DATA)" \
			DEBUG_STAGING_DERIVED_DATA="$$invocation_root"; \
		build_exit=$$?; \
		SPELLTYPE_BUILD_WORKFLOW_LOCK_HELD=1 scripts/remove_build_output_tree.sh \
			"$$invocation_root" "$(BUILD_RECOVERY_DIR)" "$(CURDIR)"; \
		cleanup_exit=$$?; \
		if [ $$build_exit -ne 0 ]; then exit $$build_exit; fi; \
		exit $$cleanup_exit

# Xcode and codesign touch only the staging bundle. Installation moves the
# intact old bundle aside before exposing the fully signed replacement.
build-debug-unlocked:
	@test "$$SPELLTYPE_BUILD_WORKFLOW_LOCK_HELD" = "1" \
		-a "$$SPELLTYPE_DEBUG_BUILD_LOCK_HELD" = "1" || { \
		echo "build-debug-unlocked is internal; run make build so the bundle lock is held." >&2; \
		exit 1; \
	}
	@mkdir -p "$(DERIVED_DATA)"
	xcodebuild -project "$(PROJECT)" -scheme $(SCHEME) -configuration Debug \
		build -destination '$(XCODE_DESTINATION)' -derivedDataPath "$(DEBUG_STAGING_DERIVED_DATA)" \
		$(XCODE_BUILD_OPTIONS)
	$(MAKE) sign-debug-app \
		SPELLTYPE_BUILD_WORKFLOW_LOCK_HELD=1 \
		SPELLTYPE_DEBUG_BUILD_LOCK_HELD=1 \
		DERIVED_DATA="$(DERIVED_DATA)" \
		DEBUG_STAGING_DERIVED_DATA="$(DEBUG_STAGING_DERIVED_DATA)"
	SPELLTYPE_BUILD_WORKFLOW_LOCK_HELD=1 scripts/install_debug_app_bundle.sh \
		"$(abspath $(DEBUG_STAGED_APP))" \
		"$(abspath $(DEBUG_APP))" \
		"$(BUILD_RECOVERY_DIR)"

sign-debug-app:
	@test "$$SPELLTYPE_BUILD_WORKFLOW_LOCK_HELD" = "1" \
		-a "$$SPELLTYPE_DEBUG_BUILD_LOCK_HELD" = "1" || { \
		echo "sign-debug-app is internal; run make build so the bundle lock is held." >&2; \
		exit 1; \
	}
	@scripts/build_path_guard.sh build-root \
		"$(CURDIR)" "$(abspath $(DERIVED_DATA))"
	@scripts/build_path_guard.sh build-root \
		"$(CURDIR)" "$(abspath $(DEBUG_STAGING_DERIVED_DATA))"
	@scripts/build_path_guard.sh disjoint \
		"$(abspath $(DERIVED_DATA))" "$(abspath $(DEBUG_STAGING_DERIVED_DATA))"
	@scripts/build_path_guard.sh contains \
		"$(abspath $(DEBUG_STAGING_DERIVED_DATA))" "$(abspath $(DEBUG_STAGED_APP))"
	@staged_app="$$(cd "$(DEBUG_STAGED_APP)" && pwd -P)"; \
		scripts/app_bundle_process_guard.sh check "$$staged_app" || exit $$?; \
		if [ "$(CODESIGN_IDENTITY)" != "-" ]; then \
			/usr/bin/codesign --force --sign "$(CODESIGN_IDENTITY)" --options runtime \
				--entitlements Resources/SpellType.entitlements "$$staged_app" || exit $$?; \
		fi; \
		/usr/bin/codesign --verify --deep --strict "$$staged_app"

require-isolated-debug-staging:
	@scripts/build_path_guard.sh build-root \
		"$(CURDIR)" "$(abspath $(DERIVED_DATA))"
	@scripts/build_path_guard.sh build-root \
		"$(CURDIR)" "$(abspath $(DEBUG_STAGING_DERIVED_DATA))"
	@scripts/build_path_guard.sh disjoint \
		"$(abspath $(DERIVED_DATA))" "$(abspath $(DEBUG_STAGING_DERIVED_DATA))"

verify-architecture: generate ## Reproducible architecture formatting gate
	@command -v "$(RG)" >/dev/null 2>&1 || { echo "ripgrep (rg) is required for verify-architecture. Install rg or run make RG=/path/to/rg verify-architecture." >&2; exit 1; }
	@if "$(RG)" -n '\b(?i:Slack|Teams|Messages|WhatsApp|Outlook|Gmail|GoogleDocs|Chrome|Safari|Notes|Codex|Claude|ChatGPT)\b|\bAX[A-Za-z_]*\b|\bkAX[A-Za-z_]*\b|^\s*(?:@[_A-Za-z0-9() .,:"-]+\s+)*(?:(?:public|package|internal|fileprivate|private|open)\s+)?import\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?(AppKit|ApplicationServices|SpellType)' Sources/SpellType/SuggestionHandoff; then \
			echo "SuggestionHandoff must stay app-neutral: no host-app names, AX/AppKit imports, or higher-layer SpellType module imports." >&2; \
			exit 1; \
		fi
	@if "$(RG)" -n '\b(surfaceSettling|requiresRefit|definitiveContradiction|SuggestionRenderRejectionDisposition)\b' Sources/SpellType/SuggestionHandoff; then \
			echo "SuggestionHandoff must not own render-recovery or candidate-lifetime policy; keep that policy in AutoComplete." >&2; \
			exit 1; \
		fi
	@if "$(RG)" -n '\b(?i:Slack|Teams|Messages|WhatsApp|Outlook|Gmail|GoogleDocs|Chrome|Safari|Notes|Codex|Claude|ChatGPT)\b|\bAX[A-Za-z_]*\b|\bkAX[A-Za-z_]*\b|^\s*(?:@[_A-Za-z0-9() .,:"-]+\s+)*(?:(?:public|package|internal|fileprivate|private|open)\s+)?import\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?(AppKit|ApplicationServices|SpellTypeAccessibility|SpellTypeModel|SpellTypeProductAdapters|SpellTypeProductWritingContracts|SpellTypeSurfaceAdapters|SpellTypeSurfaceProductContracts|SpellTypeWritingAdapters)' Sources/SpellType/AutoComplete; then \
			echo "AutoComplete must stay app-neutral: no host-app names, AX/AppKit imports, model runtime imports, or adapter/product contract imports." >&2; \
			exit 1; \
		fi
	@if "$(RG)" -n '\bAX[A-Za-z_]*\b|\bkAX[A-Za-z_]*\b|^\s*(?:@[_A-Za-z0-9() .,:"-]+\s+)*(?:(?:public|package|internal|fileprivate|private|open)\s+)?import\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?(AppKit|ApplicationServices|SpellTypeAccessibility|SpellTypeAutoComplete|SpellTypeSurfaceAdapters|SpellTypeWritingAdapters|SpellTypeSuggestionHandoff)' Sources/SpellType/ProductAdapters; then \
			echo "ProductAdapters must own product semantics only: no AX/AppKit imports, autocomplete/session imports, surface adapter imports, writing adapter imports, or suggestion handoff imports." >&2; \
			exit 1; \
		fi
	@if "$(RG)" -n '\bAX[A-Za-z_]*\b|\bkAX[A-Za-z_]*\b|^\s*(?:@[_A-Za-z0-9() .,:"-]+\s+)*(?:(?:public|package|internal|fileprivate|private|open)\s+)?import\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?(AppKit|ApplicationServices|SpellTypeAccessibility|SpellTypeAutoComplete|SpellTypeProductAdapters|SpellTypeSurfaceAdapters|SpellTypeSurfaceProductContracts|SpellTypeSuggestionHandoff)' Sources/SpellType/WritingAdapters; then \
			echo "WritingAdapters must only format product-writing contracts: no AX/AppKit imports, autocomplete/session imports, product adapter imports, surface imports, or suggestion handoff imports." >&2; \
			exit 1; \
		fi
	@if "$(RG)" -n '^\s*(?:@[_A-Za-z0-9() .,:"-]+\s+)*(?:(?:public|package|internal|fileprivate|private|open)\s+)?import\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?(SpellTypeAutoComplete|SpellTypeProductAdapters|SpellTypeProductWritingContracts|SpellTypeWritingAdapters)' Sources/SpellType/SurfaceAdapters; then \
			echo "SurfaceAdapters must own host I/O only: no autocomplete/session, product adapter, product-writing, or writing adapter imports." >&2; \
			exit 1; \
		fi
	@if "$(RG)" -n '\bCGEventSource\s*\.\s*buttonState\b' Sources/SpellType/SurfaceAdapters; then \
			echo "SurfaceAdapters must consume typed pointer-state facts from SpellTypeInputEvents; raw CoreGraphics button polling belongs in the low-level input module." >&2; \
			exit 1; \
		fi
	@if "$(RG)" -n '\bAX[A-Za-z_]*\b|\bkAX[A-Za-z_]*\b|\bOpenAIDesktopRouteRead\b|\bbridge(?:WasEnabled|IsEnabled|AttributeCount)\b|\brouteWasRetried\b|^\s*import\s+(AppKit|ApplicationServices|SpellTypeAccessibility)\b' Sources/SpellType/RuntimeAdapters/OpenAIDesktopRuntimeRouteResolver.swift; then \
			echo "OpenAI desktop runtime routing must consume typed SurfaceAdapters route truth; live AX reads, bridge facts/diagnostics, and AX imports belong in SurfaceAdapters." >&2; \
			exit 1; \
		fi
	@if "$(RG)" -n '\bkAX[A-Za-z_]*\b|\bAXUIElement(?:Create|Copy|Set|Perform|Post|Get)[A-Za-z_]*\b|\bAXValue[A-Za-z_]*\b|\b(?:LiveAXHostAccessibilityBridgeActivator|AXHostAccessibilityBridgeActivationReport|RuntimeAXProcessTarget|hostAccessibilityBridgeActivator)\b|\bCodex(?:FocusedEditableFinder|TranscriptExtractor|ResponseSelectionCaptureReader|ResponseAnnotationActivationTargetReader|DraftNormalizer|ComposeFacts)\b|^\s*import\s+(AppKit|SpellTypeAccessibility)\b' Sources/SpellType/RuntimeAdapters/CodexRuntimeAdapter.swift; then \
			echo "Codex Runtime may wire an injected host root, but AX root construction, Chromium bridge activation, host reads, extraction, geometry, and AX actions belong in SurfaceAdapters." >&2; \
			exit 1; \
		fi
	@if "$(RG)" -n '\bkAX[A-Za-z_]*\b|\bAXUIElement(?:Create|Copy|Set|Perform|Post|Get)[A-Za-z_]*\b|\bAXValue[A-Za-z_]*\b|\b(?:LiveAXHostAccessibilityBridgeActivator|AXHostAccessibilityBridgeActivationReport|RuntimeAXProcessTarget|hostAccessibilityBridgeActivator)\b|^\s*import\s+(AppKit|SpellTypeAccessibility)\b' Sources/SpellType/RuntimeAdapters/ChatGPTRuntimeAdapter.swift; then \
			echo "Unified ChatGPT Runtime may wire an injected host root, but AX root construction, Chromium bridge activation, host reads, geometry, and AX actions belong in SurfaceAdapters." >&2; \
			exit 1; \
		fi
	@if "$(RG)" -n 'routeResolver: OpenAIDesktopRuntimeRouteResolver = OpenAIDesktopRuntimeRouteResolver\(\)' Sources/SpellType/RuntimeAdapters/CodexRuntimeAdapter.swift Sources/SpellType/RuntimeAdapters/ChatGPTRuntimeAdapter.swift; then \
			echo "Unified OpenAI Desktop adapters must require explicit shared route-resolver injection; independent default resolvers can disagree within one event." >&2; \
			exit 1; \
		fi
	@if "$(RG)" -n '\b(?:ChromeHostAppIdentity|SafariHostAppIdentity)\b' Sources/SpellType/Application/Runtime/InputGateway/InputController.swift; then \
			echo "InputGateway must consume typed adapter timing policy instead of hardcoding browser identities." >&2; \
			exit 1; \
		fi
	@if "$(RG)" -n 'DevelopmentDiagnostics\.shared' Sources/SpellType/Application/Runtime/Pipeline --glob '!**/Diagnostics/**'; then \
			echo "Runtime pipeline files must use their local diagnostics reporter instead of calling DevelopmentDiagnostics directly." >&2; \
			exit 1; \
		fi
	@if "$(RG)" -n '\b(?i:Slack|Teams|Messages|WhatsApp|Outlook|Gmail|GoogleDocs|Chrome|Safari|Notes|Codex|Claude|ChatGPT)\b|\bAX[A-Za-z_]*\b|\bkAX[A-Za-z_]*\b|^\s*(?:@[_A-Za-z0-9() .,:"-]+\s+)*(?:(?:public|package|internal|fileprivate|private|open)\s+)?import\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?(ApplicationServices|SpellTypeProductAdapters|SpellTypeProductWritingContracts|SpellTypeSurfaceAdapters|SpellTypeSurfaceProductContracts|SpellTypeWritingAdapters)' Sources/SpellType/Application/Runtime/Pipeline/RuntimePipelineRouter.swift Sources/SpellType/Application/Runtime/Pipeline/Diagnostics/RuntimePipelineDiagnostics.swift; then \
			echo "Common runtime pipeline/router diagnostics must stay app-neutral: no host-app names, AX/ApplicationServices imports, or app adapter/product/surface imports." >&2; \
			exit 1; \
		fi
	@if "$(RG)" -n '\.(?:processUnavailable|processLaunchIdentityUnavailable|processBundleMismatch|focusedElementMissing|focusedWindowMissing|focusedWebAreaMissing|focusedIdentityUnavailable|routeURLMissing)\b' Sources/SpellType/Application/Runtime/Pipeline/RuntimePipelineRouter.swift; then \
			echo "Common runtime routing must consume typed adapter acquisition state instead of interpreting browser-specific publication reasons." >&2; \
			exit 1; \
		fi
	@if "$(RG)" -n 'DevelopmentDiagnostics\.shared|DevelopmentDiagnosticTrace' Sources/SpellType/Application/Runtime/InputGateway --glob '!**/Diagnostics/**'; then \
			echo "Input gateway files must use their local diagnostics reporter instead of calling DevelopmentDiagnostics directly." >&2; \
			exit 1; \
		fi
	@if "$(RG)" -n 'DevelopmentDiagnostics\.shared' Sources/SpellType/SurfaceAdapters --glob '!**/Diagnostics/**'; then \
			echo "Surface adapter files must use adapter-local diagnostics reporters instead of calling DevelopmentDiagnostics directly." >&2; \
			exit 1; \
		fi
	@if "$(RG)" -ni '\b(chrome|safari)\b' Sources/SpellType/RuntimeAdapters/GoogleDocs/Core Sources/SpellType/SurfaceAdapters/GoogleDocs/Core; then \
			echo "Google Docs Core must stay browser-neutral; put concrete Chrome and Safari behavior in their browser folders." >&2; \
			exit 1; \
		fi
	@if "$(RG)" -n 'GoogleDocsSafari|com\.apple\.Safari|\.safari\b' Sources/SpellType/RuntimeAdapters/GoogleDocs/Chrome Sources/SpellType/SurfaceAdapters/GoogleDocs/Chrome Sources/SpellType/Application/AppCatalog/Identities/GoogleDocsChromeAppIdentity.swift; then \
			echo "Google Docs Chrome files must not depend on Safari identities or implementations." >&2; \
			exit 1; \
		fi
	@if "$(RG)" -n 'GoogleDocsChrome|com\.google\.Chrome|\.chrome\b' Sources/SpellType/RuntimeAdapters/GoogleDocs/Safari Sources/SpellType/SurfaceAdapters/GoogleDocs/Safari Sources/SpellType/Application/AppCatalog/Identities/GoogleDocsSafariAppIdentity.swift; then \
			echo "Google Docs Safari files must not depend on Chrome identities or implementations." >&2; \
			exit 1; \
		fi
	@if "$(RG)" -n '\b(allowsStructuralDiscovery|requiresHostSettledRead)\b' Sources/SpellType/RuntimeAdapters/GoogleDocs Sources/SpellType/SurfaceAdapters/GoogleDocs; then \
			echo "Google Docs reads must use typed discovery and host-settlement contracts instead of ambiguous Boolean policy." >&2; \
			exit 1; \
		fi
	git diff --check

# Verification must never replace or re-sign the Debug bundle that the
# development launcher may already have running. Keep its build products in a
# separate DerivedData tree and reject an override that collapses the boundary.
require-isolated-verification:
	@scripts/build_path_guard.sh build-root \
		"$(CURDIR)" "$(abspath $(LIVE_DEBUG_DERIVED_DATA))"
	@scripts/build_path_guard.sh build-root \
		"$(CURDIR)" "$(abspath $(VERIFY_DERIVED_DATA))"
	@scripts/build_path_guard.sh build-root \
		"$(CURDIR)" "$(abspath $(VERIFY_DEBUG_STAGING_DERIVED_DATA))"
	@scripts/build_path_guard.sh disjoint \
		"$(abspath $(LIVE_DEBUG_DERIVED_DATA))" "$(abspath $(VERIFY_DERIVED_DATA))"
	@scripts/build_path_guard.sh disjoint \
		"$(abspath $(LIVE_DEBUG_DERIVED_DATA)-debug-staging)" "$(abspath $(VERIFY_DERIVED_DATA))"
	@scripts/build_path_guard.sh disjoint \
		"$(abspath $(VERIFY_DERIVED_DATA))" "$(abspath $(VERIFY_DEBUG_STAGING_DERIVED_DATA))"

verify-debug-app: require-isolated-verification
	$(MAKE) build \
		DERIVED_DATA="$(VERIFY_DERIVED_DATA)" \
		DEBUG_STAGING_DERIVED_DATA="$(VERIFY_DEBUG_STAGING_DERIVED_DATA)"

test-app: $(PROJECT_FILE) require-isolated-verification
	xcodebuild -project "$(PROJECT)" -scheme $(SCHEME) -configuration Debug \
		test -destination '$(XCODE_DESTINATION)' -derivedDataPath "$(VERIFY_DERIVED_DATA)" \
		$(XCODE_BUILD_OPTIONS)

# Synthetic input only. No application capture or model inference is needed.
test-autocomplete: $(PROJECT_FILE) require-isolated-verification
	$(MAKE) codex-quality-eval DERIVED_DATA="$(VERIFY_DERIVED_DATA)" ARGS="validate"
	"$(VERIFY_DERIVED_DATA)/Build/Products/Debug/spelltype-codex-quality-eval" replay
	"$(VERIFY_DERIVED_DATA)/Build/Products/Debug/spelltype-codex-quality-eval" interaction-replay
	$(MAKE) chatgpt-quality-eval DERIVED_DATA="$(VERIFY_DERIVED_DATA)" ARGS=""

# Verification builds in an isolated tree and never starts the live app.
verify-all: verify-architecture
	$(MAKE) verify-debug-app
	$(MAKE) test-app
	$(MAKE) test-autocomplete
	git diff --check

run:
	./script/build_and_run.sh

clean:
	/usr/bin/lockf -t 300 "$(BUILD_WORKFLOW_LOCK)" \
		$(MAKE) clean-unlocked \
		SPELLTYPE_BUILD_WORKFLOW_LOCK_HELD=1 \
		SPELLTYPE_BUILD_CLEAN_LOCK_HELD=1 \
		DERIVED_DATA="$(DERIVED_DATA)" \
		DEBUG_STAGING_DERIVED_DATA="$(DEBUG_STAGING_DERIVED_DATA)" \
		VERIFY_DERIVED_DATA="$(VERIFY_DERIVED_DATA)" \
		VERIFY_DEBUG_STAGING_DERIVED_DATA="$(VERIFY_DEBUG_STAGING_DERIVED_DATA)"

clean-unlocked:
	@test "$$SPELLTYPE_BUILD_WORKFLOW_LOCK_HELD" = "1" \
		-a "$$SPELLTYPE_BUILD_CLEAN_LOCK_HELD" = "1" || { \
		echo "clean-unlocked is internal; run make clean so the bundle lock is held." >&2; \
		exit 1; \
	}
	@scripts/build_path_guard.sh disjoint \
		"$(abspath $(DERIVED_DATA))" "$(BUILD_RECOVERY_DIR)"
	@scripts/build_path_guard.sh disjoint \
		"$(abspath $(DEBUG_STAGING_DERIVED_DATA))" "$(BUILD_RECOVERY_DIR)"
	@scripts/build_path_guard.sh disjoint \
		"$(abspath $(VERIFY_DERIVED_DATA))" "$(BUILD_RECOVERY_DIR)"
	@scripts/build_path_guard.sh disjoint \
		"$(abspath $(VERIFY_DEBUG_STAGING_DERIVED_DATA))" "$(BUILD_RECOVERY_DIR)"
	@SPELLTYPE_BUILD_WORKFLOW_LOCK_HELD=1 scripts/remove_build_output_tree.sh \
		"$(abspath $(DERIVED_DATA))" "$(BUILD_RECOVERY_DIR)" "$(CURDIR)"
	@SPELLTYPE_BUILD_WORKFLOW_LOCK_HELD=1 scripts/remove_build_output_tree.sh \
		"$(abspath $(DEBUG_STAGING_DERIVED_DATA))" "$(BUILD_RECOVERY_DIR)" "$(CURDIR)"
	@SPELLTYPE_BUILD_WORKFLOW_LOCK_HELD=1 scripts/remove_build_output_tree.sh \
		"$(abspath $(VERIFY_DERIVED_DATA))" "$(BUILD_RECOVERY_DIR)" "$(CURDIR)"
	@SPELLTYPE_BUILD_WORKFLOW_LOCK_HELD=1 scripts/remove_build_output_tree.sh \
		"$(abspath $(VERIFY_DEBUG_STAGING_DERIVED_DATA))" "$(BUILD_RECOVERY_DIR)" "$(CURDIR)"

# Local development AX encyclopedia tool. Pass command arguments with ARGS.
# Example: make ax-probe ARGS="seed-fixture --fixture slack"
ax-probe: $(PROJECT_FILE)
	xcodebuild -project "$(PROJECT)" -scheme SpellTypeAXProbeTool -configuration Debug \
		build -destination '$(XCODE_DESTINATION)' -derivedDataPath "$(DERIVED_DATA)" \
		$(XCODE_BUILD_OPTIONS)
	@"$(DERIVED_DATA)/Build/Products/Debug/spelltype-axprobe" $(ARGS)

# Synthetic, content-free Codex prompt benchmark. Exact-prefix scores measure
# literal keystrokes, not semantic equivalence. Pass `validate`, `list`, `run`,
# `replay`, or `incremental` through ARGS.
# Prompt/corpus gate: ARGS="validate"
# Production AutoComplete policy replay: ARGS="replay"
# Example: make codex-quality-eval ARGS="run --variant unlabeled-live-user"
# Annotation ablation: ARGS="run --case annotation-comment-selected-prose --variant no-selected-text"
# Incremental cache example: ARGS="incremental --case annotation-comment-selected-prose"
codex-quality-eval: $(PROJECT_FILE)
	xcodebuild -project "$(PROJECT)" -scheme SpellTypeCodexQualityEvalTool -configuration Debug \
		build -destination '$(XCODE_DESTINATION)' -derivedDataPath "$(DERIVED_DATA)" \
		$(XCODE_BUILD_OPTIONS)
	@"$(DERIVED_DATA)/Build/Products/Debug/spelltype-codex-quality-eval" $(ARGS)

# ChatGPT host-context and prompt replay through the production adapters.
chatgpt-quality-eval: $(PROJECT_FILE)
	xcodebuild -project "$(PROJECT)" -scheme SpellTypeChatGPTQualityEvalTool -configuration Debug \
		build -destination '$(XCODE_DESTINATION)' -derivedDataPath "$(DERIVED_DATA)" \
		$(XCODE_BUILD_OPTIONS)
	@"$(DERIVED_DATA)/Build/Products/Debug/spelltype-chatgpt-quality-eval" $(ARGS)

generate:
	xcodegen generate
	@mkdir -p "$(dir $(PACKAGE_RESOLUTION))"
	@cp "Package.resolved" "$(PACKAGE_RESOLUTION)"
