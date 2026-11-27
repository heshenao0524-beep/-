# Real-time Wrist Feedback Implementation Plan

> **For agentic workers:** Use Superpowers task-by-task with red/green checks and independent review.

**Goal:** Add continuous Android wrist classification and opt-in Chinese TTS to the seated chest press training session.
**Architecture:** Native CameraX/YOLO same-frame ROI and LiteRT inference publish compact typed events. Dart correlates them with the existing session/trainer, applies episode gating, and owns TTS; SDK payload unchanged.
**Tech Stack:** Kotlin, CameraX, LiteRT, Flutter/Dart, flutter_tts.
**Spec:** docs/superpowers/specs/2026-11-19-realtime-wrist-feedback-design.md

## Global constraints
- Only Android seated chest press, only a single valid locked trainee; 5Hz independent sampling, native single worker with no queue; real-time classifier uses trained E0 FP32 hash recorded in spec.
- Do not change current pose inference, SDK geometry, audible SDK feedback, or migrate unrelated work. The existing in-progress exercise-entry fix is the baseline.
- Shipping artifact defaults off; activate test build using WRIST_FEEDBACK_PILOT=true and explicitly enable during a set. Original tree untouched until isolation validation passes; no destructive cleanup before verified transfer.

## Review Focus
- Raw sensor vs upright ROI, anatomical left/right, edges and minimum crop; Kotlin geometry test and APK contract.
- Same-frame event identity across loss, multiple people, duplicates and delayed/rebound streams; matcher test and counter integration.
- No voice for a raw/stale result; time progression, unknown and recovery tests.
- Stop/disposal/mute while TTS is busy; fake speech tests and counter lifecycle.
- Existing app failures vs new failures, including packaged model, entry route and missing dependencies/device.

## Tasks
- [x] A: Native Kotlin cropper/runtime/worker and typed transport. Write failing crop and scheduling tests; implement same-frame sampling and strict model input contract; host or Gradle tests; review native lifetime.
- [x] B: Implement controller method/events, PosePerson detection index and WristFrameMatcher. Tests for event ingress/order, unknown, rejected frames and TTL; no SDK payload mutation.
- [x] C: WristFeedbackGate and TrainingSpeech, injected monotonic time/fake engine. Tests for persistent evidence, double-side merge, confidence and recovery, dedup, cancellation across epochs/engine completion, cooldown and TTL.
- [x] D: Counter ties A-C together, Android/seat gate, try/stop and lifecycle safe, status/mute & local metrics only. Add opt-in widget integration test. Include trained asset and minimal manifest; hash plus tensor/probability checks. Keep user's already-in-progress entry changes.
- [ ] E: Baseline and feature Flutter analyze/test, SDK checks, Android build + on-device smoke and functional TTS with pilot enabled. Independent diff review. If required tests/real-device gate blocked, preserve isolation and report; otherwise transfer only changed feature files after checking baseline hashes, verify original, then archive managed worktree and remove temporary staging.
