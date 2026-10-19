# Data flow

This repository contains application source, synthetic test fixtures, an illustrated
mascot and screenshots made with demonstration data. It does not include a user's
API credentials, signing identity, photo library, voice recordings or story archive.

## On the iPhone

- A user enters their own API key in settings. It is stored in iOS Keychain with
  device-only accessibility after first unlock.
- Story state, images, optional photos, audio answers and pending jobs are stored
  in the app's local container. The library is not uploaded to a developer backend.
- Imported photos are resized and re-encoded as JPEG without source EXIF metadata.
- The camera and microphone are used after iOS permission prompts. Photo selection
  does not request unrestricted access to the user's photo library.

## Requests to OpenAI

- Recorded audio is sent for transcription when the user submits an audio answer.
- Story text and selected photos are sent when generating a story or continuation.
- Family reference photos, generated character reference images and the current
  scene are used when creating and inspecting illustrations.
- API authorization is sent to OpenAI in request headers. The background URLSession
  needs those headers to execute its uploads.
- Text generation uses Responses background mode with server storage, preserving
  the response ID for recovery. After a successful local commit the app requests
  deletion. Failed cleanup is retried on later foreground entry.
- If the app never returns, provider retention applies. Consult the current
  [OpenAI data controls documentation](https://developers.openai.com/api/docs/guides/your-data).

The source does not add analytics, advertising or a separate account system.
API processing and billing are governed by the account whose key is entered.

