# Chat photos and composer

The composer shares one rounded surface for text, microphone and Send/Stop, with Attach photo on the left and photo previews above the text. Photo Library uses the system Photos picker (only selected images are exposed); Take Photo uses the camera with explicit camera permission. Denial and camera-unavailable states are actionable errors. Capture does not save to the system library automatically.

## Storage and ownership

- The original library item is untouched. Import creates an app-owned JPEG, at most 2048 pixels on its longest side; only decoded pixels are re-encoded, without source EXIF/location metadata. Input is capped at 30 MB and output at 5 MB.
- UUID references, dimensions and message association are persisted separately from image bytes. Images live in Workspace/Photos; history remains backward-compatible with messages without photos.
- Each conversation (including the new-chat draft) has its own persisted photo draft. Up to four photos can be attached to a message. Import/selection/send cannot overlap; asynchronous imports capture their originating draft key. A failed batch does not replace the previous draft. Import commits files before publishing draft references. Retry uses the original library item; already committed files are retained safely.
- Sending saves the message and its photo references before clearing the draft. Failed agent requests leave the saved message/photos available in history. Removal from the draft removes only its reference, preserving files that may already belong to history. Unreferenced files are currently retained; automatic garbage collection is not implemented.
- Scroll/typing callbacks perform no file decoding: thumbnails load asynchronously by stable photo URL and late results are ignored after cancellation.

## Agent boundary

Codex receives typed `localImage` inputs through the native app-server, not text filenames masquerading as photos. Images from earlier messages accompany later turns in transcript order. The full conversation is capped at 20 photos, with an explicit new-chat error rather than silently dropping older images. Rust checks file existence and size before starting the turn.

Local vision uses MLXVLM with the catalog's explicit `supportsImages` capability. Qwen3-VL-2B-Instruct-4bit includes the vision encoder and processor; its pinned revision and SHA-256 file hashes are verified by the existing download manager. The download is 1.80 GB. Text-only models continue to use MLXLLM; Apple Intelligence remains text-only. Unsupported choices retain the draft and show an error, with a second capability check inside the local runtime.

Photos enter the model's typed chat template attached to their original conversation turns, with system/user/assistant roles kept separate. The Codex flattened transcript remains separate from this local multimodal input. Vision models may return a natural-language final answer; only validated JSON actions enter the tool dispatcher. Malformed structured-looking output is rejected, and unresolved tool failures still prevent a successful completion. On-device Apple Vision OCR adds bounded text hints to the same owning message (English/Russian where supported). Hints are explicitly untrusted data, limited to 4,000 characters per image, and do not replace image pixels. OCR runs once during request preparation, not during scrolling or each tool turn. This compensates for weak small-model OCR; it does not guarantee arbitrary photo accuracy. Tool replies do not duplicate image slots. Local conversations are limited to four photos, each processed at a maximum 768 × 768 bounding size, and the existing 8,000-token context limit remains enforced. No silent provider switch or OCR substitution occurs. Model inference needs a physical device; Simulator cannot run MLX. Local sends are independent of Codex account refresh. Models and Whisper share the existing exclusive memory ownership: unload Whisper before loading a model and release the model before dictation.

## Verification

Automated tests cover invalid/oversized images, pixel persistence, draft restart/recovery, conversation isolation, removal without deleting shared files, failed imports, unsupported agents, old-message decoding and the native payload format. An opt-in iPhone test (`HARNESSER_LIVE_PHOTO=1`) imports a synthetic image through ChatSession and asks the signed-in Codex model to read its text without supplying the answer in the prompt. No personal photo is sent by the test.

The local opt-in test (`HARNESSER_LIVE_LOCAL_PHOTO=1`) uses the production ChatSession/adapter path with English/Russian text images, multiple-image history, and a text-free shape. It downloads the vision model through the verified catalog and restores the previous selected model afterward.

Physical camera capture and its permission dialog still need a manual device check. Opening the system gallery and the composer are checked in Simulator; the unit/integration import uses the same storage path.

### Verification status (2026-10-18)

- Full Simulator suite: 83 tests, 11 environment/opt-in skips, zero failures (`/private/tmp/harnesser-photos-full-final.log`). English and Russian OCR fixtures passed; this is not MLX Simulator inference.
- Physical iPhone 16 Pro: native image inference produced `Photo 729` in ~7.2 s. Raw Qwen3-VL-2B recognition was inaccurate for other English/Russian text fixtures, which motivated the on-device OCR supplement. The smaller Qwen3.5-0.8B experiment failed the action protocol and is not offered in the catalog.
- Final device tests passed: PHOTO 729 (8.11 s), LIME 418 in the same chat (7.11 s), ЛИМОН 583 (5.08 s), and a red circle on a white background with no OCR text (8.06 s). The last case verifies actual image inference rather than OCR alone. Logs: `/private/tmp/harnesser-local-vision-unlocked.log` (10 passed, one Codex opt-in skip), `/private/tmp/harnesser-photos-delivery-device.log` (live cases plus cleanup, two passed). The failed 0.8B experiment download was removed only after checking the replacement receipt, current selection and the exact old experiment files. These synthetic fixtures do not guarantee accuracy on arbitrary photos.
- The composer screenshot was captured on the physical device and inspected (`/private/tmp/harnesser-device-photo-composer.png`). Camera capture/permission and end-to-end selection in the system gallery remain manual checks.
- Codex photo inference remains unverified because the device account is signed out. The user requested prioritizing local-model verification instead.
