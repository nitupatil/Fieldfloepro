# Aquanic Android App

A lightweight Android WebView wrapper that opens https://www.aquanic.space/.

## Build
From this folder, run:

```bash
gradle assembleDebug
```

APK output:
`app/build/outputs/apk/debug/app-debug.apk`

The GitHub Actions workflow also builds this APK automatically when these files change and uploads it as the artifact **Aquanic-Android-APK**. This is a debug-signed APK suitable for direct testing/sideloading. A Play Store release should use a separately managed release signing key.
