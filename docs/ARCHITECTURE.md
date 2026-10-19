# Architecture

## Modules

| File | Responsibility |
|---|---|
| `PlayFairytaleApp.swift` | SwiftUI navigation, story cards, waiting activities, local speech playback and settings |
| `StoryModels.swift` | Codable story state, character passports, local library, transactional image storage |
| `StoryGeneration.swift` | Persistent job queue, dependencies, cancellation, stale-result guards and foreground recovery |
| `OpenAIService.swift` | Strict structured outputs, multimodal requests, image inspection and durable response polling |
| `StoryBackgroundTransport.swift` | File-backed background URLSession, receipts and completed-response cache |
| `StoryAudio.swift` | Recording, playback, replacement and appended answers |
| `StoryTranscription.swift` | Complete audio uploads, transcription parsing and failure handling |
| `StoryPhotos.swift` | Camera/library selection, resizing and metadata-free JPEG storage |

## Story progression

A plan creates the opening and two alternative routes. Later episodes are generated
after the family's input. Continuations receive the initial request, visited scenes,
answers and accumulated facts. They are not prewritten before the child's action.
Changing an answer invalidates its downstream scenes and images. Unchanged saved
stories remain readable.

## Reliable jobs

Each job has a durable identity and an attempt token. The identity ties cached
responses and a remote response ID to the same operation. The token prevents a late
callback from an earlier local waiter from committing over the current attempt.

Backgrounding stops local waiting and preserves the operation. Foreground entry
retrieves the existing response. An ambiguous generation POST is not silently
repeated. Explicit retries receive new identities unless they resume a known
remote response.

Pictures of one story run sequentially, allowing later frames to use the first
verified character reference. Different stories can make progress independently.

## Character consistency

Stable character IDs unify names and aliases. Passports fix appearance, clothing
and distinctive details. Each scene lists its expected visible IDs. Explicit outfit
changes need a reason grounded in already available story/family input.

Image inspection compares counts and visible details with passports and pinned
reference JPEGs. One correction may follow. A finished picture is still displayed
if the checker objects again or becomes unavailable. Only verified pictures become
canonical references; the checker is not a guarantee of visual correctness.

## Persistence

Stories, pending jobs, media references and response receipts are separate files.
Images are written before their library record is committed. Failed commits remove
new files and retain the previous visible image. Reference images have separate
immutable files, so replaying a card does not delete a character's design sample.

