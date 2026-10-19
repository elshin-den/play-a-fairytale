# Verification

## Automated, no API

Four command-line suites compile production Swift with platform or network doubles.
They cover persistence and migration, job identity and cancellation, complete
transcripts, multimodal payloads, strict response parsing, character-reference
storage, bounded corrections, disk failures and recovery from completed caches.

These checks do not prove story quality or the absence of image-model errors.
Background transfer tests use a local URLProtocol double; they do not exercise
the iOS network daemon's suspension behavior.

Publication build verification: all four suites passed (424 lifecycle assertions,
399 response checks, 35 transport checks and 76 transcription checks). The
unsigned iOS Simulator build succeeded. One selected portfolio UI test passed
and its screenshot was visually checked. These are local results; the remote
workflow reports its own execution status.

## UI

UI tests cover saved stories, voice-first setup, draft persistence and local
waiting activities. The portfolio screenshots use a simulator-only preview with
fictional content. The existing mascot illustration is used as a sample cover.
Screenshots do not imply that a paid API request ran during the capture.

## Device verification

During development, a real iPhone was used to verify creation, background recovery
after a long interruption and local restoration of a completed picture. Private
device identifiers, API response IDs and user data from those checks are excluded
from the public repository.

Real API checks are separate, opt-in and billable. CI never supplies a real key
or starts an API generation. A public CI result applies to the checks it actually
runs, not to model quality or App Store approval.

