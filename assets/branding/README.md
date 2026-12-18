# Better Watch icon

The icon is **Progress Ring**: a play button inside an unfinished ring, echoing the resume bar on film cards. `progress-ring.svg` is the single artwork source. It uses the native UI's amber accent `#F0BE6A` on ink `#0D0D0F`.

Run `PATH="$HOME/.local/share/better-watch-media/bin:$PATH" node scripts/build-icons.mjs` on Asahi. It needs `rsvg-convert` and FFmpeg, and exports the Mac ICNS, opaque iPad asset, transparent Android adaptive foreground, Android TV banner, and web favicon. Android's launcher applies its own shape over the `icon_background` color. Sync only the Apple outputs to the Mac. Build and install each app to ship icon changes.

Platform references: [Apple asset catalogs](https://developer.apple.com/documentation/xcode/configuring-your-app-icon), [Android adaptive icons](https://developer.android.com/develop/ui/compose/system/icon_design_adaptive).
