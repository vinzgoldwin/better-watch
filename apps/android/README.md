# Better Watch for Android

Native Kotlin/Jetpack Compose interface with Media3 ExoPlayer. No browser or WebView. Uses the same server library, profile, previews, and playback endpoints as Mac and iPad. See the [cross-platform map](../../CROSS_PLATFORM.md).

The same APK also includes a dedicated **Google TV / Android TV** interface. See [TV installation, remote controls, and verification](../tv/README.md). Phone and TV share LibraryModel, filtering, and PlaybackSession; their Compose interfaces and launcher activities are separate.

This directory owns the Gradle build, shared manifest, phone UI, library model, and playback. TV's UI, banner, and tests live in `../tv/` and are included by the app's Gradle source sets.

During playback, tap the video to toggle controls. Double-tap the left or right half, or use keyboard left/right arrows, to seek five seconds without revealing controls or extending their timer. Space and media keys control playback; Escape returns to the library. Controls hide after three seconds even while paused. Description/audio/subtitle panels and timeline scrubbing keep them available. Play/pause and five-second buttons sit below the timeline; the info button opens the description, or indicates when the film has none. Playback reads up to ten minutes ahead and keeps one minute behind, capped at half the app's large-heap limit, so skips and short jumps play from memory.

Phone and TV use the same query implementation for natural sorting, title/filename search, category OR matching including Uncategorized, and saved lists. The [shared native behavior contract](../../CROSS_PLATFORM.md#shared-contract) documents matching Apple behavior and intentional input differences. Selecting the current preview moment explicitly replays it.

Continue Watching is available in the sidebar with remaining time and a progress line. Pick for me uses the current filters, excludes Watched films, and opens details with Play/Resume and Pick again. Finishing a film removes it from Continue Watching through the existing shared profile.

## Build and install

Build and test on M1 Asahi. The local toolchain is in `~/.local/share/better-watch-android`: ARM64 JDK 17, SDK 36, Gradle 8.13, native ADB, and an ARM64 AAPT2 override. The Mac is only needed for Apple apps.

```sh
cd apps/android
source ./asahi-env.sh
./gradlew assembleDebug
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

For manual installation, copy the APK to the phone, open it, and allow installation from that file source when Android asks. Keep the same signing key when producing updates so installed data is retained. The original signing key has been copied to `~/.android/debug.keystore` on Asahi, so local builds update the existing installation without erasing data. Keep this file private and backed up; it is not in Git.

Install/open Tailscale on the phone and connect to the same tailnet as the server. The app defaults to `http://100.84.91.81:3300`, the same direct Tailscale address as the Mac; the sidebar’s Server screen can change this. The Mac can be off while watching. Shared server changes apply immediately; native UI changes require installing a rebuilt APK.

## End-to-end tests

Start `PATH="$HOME/.local/share/better-watch-media/bin:$PATH" node scripts/mobile-fixture.js` from the repository root. Tests use the USB-connected phone, `adb reverse`, and a separate test profile. They cover Quick Look, synced favorites, filtering, direct/HLS playback, audio selection, seeking, resume, and opening the movie description during playback across rotation.

For the USB-connected phone, build both APKs and run tests on Asahi:

```sh
source ./asahi-env.sh
./gradlew assembleDebug assembleDebugAndroidTest
adb install -r app/build/outputs/apk/debug/app-debug.apk
adb install -r app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk
adb reverse tcp:3399 tcp:3399
adb shell am instrument -w -r -e server http://127.0.0.1:3399 \
  local.kego.betterwatch.test/androidx.test.runner.AndroidJUnitRunner
```

The instrumented tests replace the app’s server preference with the fixture address. Use Server settings to reconnect to the real server after testing. Remove the test package with `adb uninstall local.kego.betterwatch.test` and the forward with `adb reverse --remove tcp:3399`. Test screenshots are saved in the app’s external files directory and can be pulled with `adb`.

For an explicit live Tailscale playback check, run the `local.kego.betterwatch.LiveLibraryTest` class with `-e live true`. It sets the real server address, plays briefly, and restores the tested film's prior resume position. The live test is skipped by default.

## Asahi toolchain

`asahi-env.sh` selects a dedicated Gradle home whose local `gradle.properties` points to the ARM64 resource compiler. Google’s Linux AAPT2 binary targets x86-64; this host uses [Commit451’s AOSP ARM64 build](https://github.com/Commit451/android-arm-build-tools), pinned to `platform-tools-36.0.0` and verified against its published SHA256SUMS. JDK is Temurin 17; SDK platform 36 and build tools 35 come from Google. ADB comes from Fedora’s ARM64 android-tools package.

Use the physical phone for end-to-end tests on Asahi. The previous Mac emulator’s configuration, APKs, and test reports are archived in `~/.local/share/better-watch-android/archive/`. Its virtual device and system image are not needed for the USB workflow.
