PROJECT := Detta.xcodeproj
SCHEME  := Detta
DERIVED := DerivedData

.PHONY: build release run check clean app install

# Without Xcode: the Command Line Tools are enough. `app` leaves build/Verba.app,
# `install` puts it in /Applications and opens it. See scripts/build_app.sh for
# what the signature means for the Accessibility and Microphone grants.
app:
	scripts/build_app.sh

install: app
	scripts/install_app.sh

build:
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -configuration Debug -derivedDataPath $(DERIVED) build

release:
	xcodebuild -project $(PROJECT) -scheme $(SCHEME) -configuration Release -derivedDataPath $(DERIVED) build

run: build
	-killall Detta 2>/dev/null || true
	open $(DERIVED)/Build/Products/Debug/Detta.app

# Pure-logic self-check: WAV header, per-app prompt routing, Scribe prompt order, the one-key hold, spacing, vocabulary correction. No test target, no framework.
check:
	@mkdir -p $(DERIVED)
	swiftc -O -o $(DERIVED)/selfcheck \
		Detta/Audio/WAV.swift \
		Detta/Audio/LiveScribe.swift \
		Detta/AppSupport.swift \
		Detta/Context/StyleRules.swift \
		Detta/Context/FocusContext.swift \
		Detta/Context/Vocabulary.swift \
		Detta/Context/CorrectionLearner.swift \
		Detta/Context/TermRescue.swift \
		Detta/Context/SpokenNumbers.swift \
		Detta/Groq/GroqClient.swift \
		Detta/Input/HoldKey.swift \
		Detta/Output/Spacing.swift \
		Detta/Output/FullStop.swift \
		Detta/Output/SegmentCapitals.swift \
		Detta/UI/ControlPlacement.swift \
		Detta/UI/RadialLayout.swift \
		Detta/UI/EdgeGlowArt.swift \
		Detta/UI/Accent.swift \
		Detta/Audio/SpeechBand.swift \
		Detta/Context/Replacements.swift \
		Detta/Output/Delivery.swift \
		Detta/RunLog.swift \
		Detta/History.swift \
		Detta/Settings/Portable.swift \
		Tests/main.swift
	./$(DERIVED)/selfcheck

clean:
	rm -rf $(DERIVED) .build build
