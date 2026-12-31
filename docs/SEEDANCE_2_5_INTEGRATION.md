# Seedance 2.5 integration decision

Status: approved contract change for Issue #306 on 2026-08-14.

The owner explicitly approved the locked-contract changes for Issue #306 on 2026-08-14. The approved
change replaces the Seedance 15-second code assumption with versioned capability data and keeps
executable provider parameters in the host model catalog.

## Authority split

- `catalog/models.json` is authoritative per model ID for remotely refreshed executable model
  capabilities, pricing, and provider offers.
- `FalModelRegistry` is the offline fallback and owns fal request dialects that cannot be expressed by
  the generic catalog.
- The Sanity check reads limits only from the capability snapshot of the route bound to a shot.

## Approved observable behavior

- Video duration supports discrete values, inclusive ranges, and automatic selection.
- Seedance 2.5 accepts `auto` or 4–30 seconds and advertises only 480p/720p.
- fal text-to-video, image-to-video, and reference-to-video endpoints are available. Image-to-video
  accepts a required start frame and optional end frame. Reference mode accepts up to 30 images, 10
  videos, and 10 audio inputs, capped at 50 total.
- A 30-second Seedance 2.5 shot is valid in musicvideo Sanity; limits are read from the bound route.

Build, release, and live generation remain separately authorized actions and are not approved here.

## Seedance 2.6

Added 2026-12-21, provider schemas and prices last read 2026-12-30; no paid generation was run.

| Route | Models | Executable in NexGenVideo |
| --- | --- | --- |
| fal API | `bytedance/seedance-2.6/{text,image,reference}-to-video` | 720p, 1080p, 4K; `auto` or 4–30 s; start and end frame; 30 images, 10 videos and 10 audio files, 50 in total, 30.2 s per modality. fal has no 2.6 US or draft endpoint. |
| fal API | `bytedance/seedance-2.6/flash/{text,image,reference}-to-video` | Discovered at runtime: 720p and 1080p, `auto` or 4–30 s, 10 images, 5 videos and 5 audio files. |
| Higgsfield MCP | `seedance_2_6`, `seedance_2_6_flash` | Discovered at runtime with their stated limits (30/10/10 and 10/5/5). Requests with frames or references name the `omni_reference` mode. |
| Runway API | `seedance2_6` | Forward extension of an approved take, 4–30 s, as for 2.5. |

- 2.6 has no 480p and no Draft mode. Drafts run at 720p and the production take is a new generation with its own approval.
- 2.6 compiles in the Seedance dialect: ByteDance publishes no 2.6 prompt guide and refers to the 2.5 one.
- `catalog/models.json` derives the 16:9 prices per second from fal's token price: width × height × 24 / 1024 tokens per second at $0.0234 (720p), $0.0256 (1080p) and $0.0104 (4K) per 1,000 tokens.
- The vendor's quality claims for 2.6 are not measured.
