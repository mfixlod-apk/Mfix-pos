#!/usr/bin/env bash
set -euo pipefail
APP_DIR="$(cd "$(dirname "$0")" && pwd)"
WORK_DIR="${APP_DIR}/.flutter_build_work"
rm -rf "$WORK_DIR"
flutter create --platforms=android --org com.mfix --project-name mfix_z92_print_bridge "$WORK_DIR"
cp "$APP_DIR/pubspec.yaml" "$WORK_DIR/pubspec.yaml"
mkdir -p "$WORK_DIR/lib"
cp "$APP_DIR/lib/main.dart" "$WORK_DIR/lib/main.dart"
cp "$APP_DIR/android/app/src/main/AndroidManifest.xml" "$WORK_DIR/android/app/src/main/AndroidManifest.xml"
cd "$WORK_DIR"
flutter pub get
flutter build apk --release --target-platform android-arm,android-arm64
mkdir -p "$APP_DIR/build-output"
cp build/app/outputs/flutter-apk/app-release.apk "$APP_DIR/build-output/MFIX_Z92_Print_Bridge.apk"
echo "Built: $APP_DIR/build-output/MFIX_Z92_Print_Bridge.apk"
