# UTUVO Type 0.1.3 for macOS

- Listening now uses a floating light orb that responds to microphone volume. Processing has its own motion, and Reduce Motion keeps the orb still.
- Six optional professional vocabulary packs are available in Dictionary settings. Packs are disabled by default; personal spellings take priority.
- Smart Cleanup supports Gemini, Groq, Bailian, and custom compatible providers using your own API key. Cleanup is optional and applies only when the original insertion target and text remain unchanged.
- Dictionary cloud synchronization starts with the app. This release does not claim a verified two-device round trip.

Requires an Apple silicon Mac running macOS 14 or later. Existing settings and dictionary data remain in their normal locations.

Validation: isolated app/core and microphone-level tests, synthetic Accessibility insertion cases, release build, and visual checks of the orb in light/dark appearance and Reduce Motion. Packaging additionally verifies Developer ID signatures, Apple notarization, and the mounted DMG app.
