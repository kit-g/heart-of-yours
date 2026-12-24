# askbox

On-device text recognition and language models for Flutter: what the device can do, typed answers checked against a schema, and an eval report to measure a task by. Knows nothing about any app.

- iOS: Vision for text, Foundation Models (`SystemLanguageModel`, iOS 26+; images from iOS 27) for language. Never Private Cloud Compute.
- Android: ML Kit text recognition (bundled Latin), Gemini Nano through the ML Kit GenAI Prompt API.

A spike for now: see `SPIKE.md`.
