# Android wrist model smoke test

This is a **device/emulator smoke test**, not an accuracy or real-time acceptance result.
No device was attached when these tests were authored.

## What runs

`WristClassifierInstrumentedTest` runs the production `WristClassifier` CPU/LiteRT path:

1. Read `flutter_assets/assets/models/wrist/seed123-75.tflite` from the installed Flutter APK, not a duplicated test model.
2. Verify the pinned SHA-256, actual `serving_default` input `images` FLOAT `[1,224,224,3]`, and output `output_0` FLOAT `[1,3]`.
3. Classify an exact 224×224 RGB fixture: left half red, right half green. RGB `/255` is applied once by production code; no second softmax.
4. Compare all three scores to desktop TensorFlow Lite CPU gold with absolute tolerance `1e-3`:
   `normal=0.2561403214931488`, `dorsiflexion=0.1020539253950119`, `unclear=0.6418057680130005`.
5. Check source pixel identity for crops at 0/90/180/270°, ROI translation, and no preview mirroring.
6. Reject an unsupported model path.

The standalone library test cannot use its own `targetContext` for Flutter assets: those belong to the app APK. It opens the installed app's assets via `createPackageContext`, but uses the test app's **own cache directory** for temporary compiled-model files. `src/androidTest/AndroidManifest.xml` declares visibility of this repository's app package.

## Run after the release APK exists

From the Flutter repository root, with one authorized Android device/emulator connected:

```powershell
adb devices
adb install -r build/app/outputs/flutter-apk/app-release.apk
.\android\gradlew.bat -p android :ultralytics_yolo:connectedDebugAndroidTest `
  '-Pandroid.testInstrumentationRunnerArguments.class=com.ultralytics.yolo.WristClassifierInstrumentedTest' `
  '-Pandroid.testInstrumentationRunnerArguments.wristAssetPackage=com.example.flutter_lina'
```

Use the existing configured JDK/SDK. This resolves the declared Android test dependencies and installs the test APK. Install does not launch training, ask for camera access, or take pictures. The default `wristAssetPackage` is `com.example.flutter_lina`; changing the package also requires matching Android package visibility in the test manifest.

For build-only verification without a device:

```powershell
.\android\gradlew.bat -p android :ultralytics_yolo:assembleDebugAndroidTest
```

A build-only pass confirms the instrumentation fixture compiles/packages; it **does not run LiteRT**.

## What host tests / release build establish

- `tools/run_wrist_host_tests.ps1 -JavaExe <java.exe>` checks deterministic crop geometry, confidence/edge rejection, anatomical side mapping, 5 Hz admission, no waiting frames, session invalidation and monotonic expiry. It does not execute Android Bitmap/Canvas or LiteRT.
- A release APK build validates production Android compilation/linking and Flutter asset packaging. APK ZIP inspection can verify the embedded model hash. Neither proves that the on-device CPU runtime can execute the model or matches desktop scores.
- The smoke test uses the current production classifier source compiled into a test APK plus the actual installed release APK model asset. It is not an execution test of R8-optimized release app code.

Still required separately: three real labeled wrist ROIs, Python/Android resize agreement, front/rear camera same-frame alignment, stop/rebind/background lifecycle behavior, model-failure isolation, FPS/latency/thermal measurements, and independent event-level accuracy/voice calibration.
