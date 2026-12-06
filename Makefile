DERIVED := DerivedData

.PHONY: check clean app install

# Without Xcode: the Command Line Tools are enough. `app` leaves build/Verba.app,
# `install` puts it in /Applications and opens it. See scripts/build_app.sh for
# what the signature means for the Accessibility and Microphone grants.
app:
	scripts/build_app.sh

install: app
	scripts/install_app.sh

# Pure-logic self-check: WAV header, per-app prompt routing, Scribe prompt order, the one-key hold, spacing, vocabulary correction. No test target, no framework.
check:
	@mkdir -p $(DERIVED)
	swiftc -O -o $(DERIVED)/selfcheck \
		Sources/Verba/Audio/WAV.swift \
		Sources/Verba/Audio/LiveScribe.swift \
		Sources/Verba/AppSupport.swift \
		Sources/Verba/Context/StyleRules.swift \
		Sources/Verba/Context/FocusContext.swift \
		Sources/Verba/Context/Vocabulary.swift \
		Sources/Verba/Context/CorrectionLearner.swift \
		Sources/Verba/Context/TermRescue.swift \
		Sources/Verba/Context/SpokenNumbers.swift \
		Sources/Verba/Groq/GroqClient.swift \
		Sources/Verba/Input/HoldKey.swift \
		Sources/Verba/Output/Spacing.swift \
		Sources/Verba/Output/FullStop.swift \
		Sources/Verba/Output/SegmentCapitals.swift \
		Sources/Verba/UI/ControlPlacement.swift \
		Sources/Verba/UI/RadialLayout.swift \
		Sources/Verba/UI/EdgeGlowArt.swift \
		Sources/Verba/UI/Accent.swift \
		Sources/Verba/Audio/SpeechBand.swift \
		Sources/Verba/Context/Replacements.swift \
		Sources/Verba/Output/Delivery.swift \
		Sources/Verba/RunLog.swift \
		Sources/Verba/History.swift \
		Sources/Verba/Settings/Portable.swift \
		Tests/main.swift
	./$(DERIVED)/selfcheck

clean:
	rm -rf $(DERIVED) .build build
