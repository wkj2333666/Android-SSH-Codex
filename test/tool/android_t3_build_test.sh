#!/usr/bin/env bash
set -euo pipefail

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
test -x "$repo_root/tool/prepare_android_t3.sh"

# Stand in for Flutter's generated Android templates so this test runs offline.
template="$fixture/android-template"
mkdir -p "$fixture/bin" "$fixture/project" "$template/app/src/main"
ln -s "$repo_root/tool" "$fixture/project/tool"
cat > "$fixture/bin/flutter" <<'FLUTTER'
#!/usr/bin/env bash
set -euo pipefail
[[ "$*" == 'create --platforms=android --org io.github.wkj2333666 --project-name android_ssh_codex --empty --no-pub .' ]]
if [[ ! -e android ]]; then
  cp -R "${0%/*}/../android-template" android
fi
FLUTTER
chmod +x "$fixture/bin/flutter"
cat > "$template/app/build.gradle.kts" <<'GRADLE'
plugins {
    id("com.android.application")
}
android {
    namespace = "io.github.wkj2333666.android_ssh_codex"
    defaultConfig {
        applicationId = "io.github.wkj2333666.android_ssh_codex"
        minSdk = flutter.minSdkVersion
    }
    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}
GRADLE
cat > "$template/app/src/main/AndroidManifest.xml" <<'MANIFEST'
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <application
        android:label="android_ssh_codex"
        android:name="${applicationName}"
        android:icon="@mipmap/ic_launcher">
        <activity android:name=".MainActivity" android:exported="true"/>
    </application>
</manifest>
MANIFEST

for density in mdpi hdpi xhdpi xxhdpi xxxhdpi; do
  mipmap_dir="$template/app/src/main/res/mipmap-$density"
  mkdir -p "$mipmap_dir"
  printf 'Flutter launcher icon fixture for %s\n' "$density" > "$mipmap_dir/ic_launcher.png"
done

prepare_t3() (
  cd "$fixture/project"
  PATH="$fixture/bin:$PATH" bash tool/prepare_android_t3.sh
)

prepare_t3
android="$fixture/project/android"
gradle_file="$android/app/build.gradle.kts"
manifest="$android/app/src/main/AndroidManifest.xml"
main_src="$android/app/src/main"
grep -Fxq '    namespace = "io.github.wkj2333666.android_ssh_codex"' "$gradle_file"
grep -Fxq '        applicationId = "io.github.wkj2333666.android_ssh_t3"' "$gradle_file"
grep -Fxq '        minSdk = 26' "$gradle_file"
grep -Fq 'create("release")' "$gradle_file"
grep -Fq 'signingConfig = if (keystorePropertiesFile.exists()) signingConfigs.getByName("release") else signingConfigs.getByName("debug")' "$gradle_file"
grep -Fq 'android:label="Android SSH T3"' "$manifest"
grep -Fq 'android:icon="@mipmap/ic_launcher"' "$manifest"
grep -Fq 'android:allowBackup="false"' "$manifest"
grep -Fq '<uses-permission android:name="android.permission.INTERNET" />' "$manifest"
grep -Fq 'android:name=".MainActivity"' "$manifest"
grep -Fq 'android:name=".ConnectionService" android:exported="false" android:stopWithTask="false"' "$manifest"
for kotlin_source in "$repo_root"/tool/android/*.kt; do
  cmp "$kotlin_source" "$main_src/kotlin/io/github/wkj2333666/android_ssh_codex/${kotlin_source##*/}"
done
test ! -e "$main_src/kotlin/io/github/wkj2333666/android_ssh_t3"
for icon_file in mipmap-anydpi-v26/ic_launcher.xml \
    drawable/ic_launcher_{background,foreground,monochrome}.xml \
    mipmap-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/ic_launcher.png; do
  cmp "$repo_root/tool/android/t3_icon/$icon_file" "$main_src/res/$icon_file"
done

cp -R "$android" "$fixture/first-pass"
prepare_t3
diff -r "$fixture/first-pass" "$android"

expect_prepare_failure() {
  local source=$1 change=$2 diagnostic=$3
  cp "$template/$source" "$android/$source"
  sed -i "$change" "$android/$source"
  if prepare_t3 > "$fixture/prepare.log" 2>&1; then
    echo "Android preparation unexpectedly accepted a missing setting ($diagnostic)" >&2
    exit 1
  fi
  grep -Fq "$diagnostic" "$fixture/prepare.log"
  cp "$template/$source" "$android/$source"
}
cp "$template/app/build.gradle.kts" "$gradle_file"
cp "$template/app/src/main/AndroidManifest.xml" "$manifest"
expect_prepare_failure app/build.gradle.kts '/applicationId/d' 'Expected the T3 applicationId'
expect_prepare_failure app/build.gradle.kts 's/minSdk = flutter.minSdkVersion/minSdk = 24/' 'Expected minSdk = 26'
expect_prepare_failure app/build.gradle.kts '/namespace/d' 'Expected the shared Kotlin namespace'
expect_prepare_failure app/src/main/AndroidManifest.xml 's/android:label="android_ssh_codex"/android:label="unexpected"/' 'Expected the Android SSH T3 label'
expect_prepare_failure app/src/main/AndroidManifest.xml 's|@mipmap/ic_launcher|@mipmap/unexpected|' 'Expected the launcher icon reference'
expect_prepare_failure app/src/main/AndroidManifest.xml 's/<manifest xmlns/<manifest\n    xmlns/' 'Expected the INTERNET permission'
expect_prepare_failure app/src/main/AndroidManifest.xml 's/<application$/<application android:name="Example"/; /android:name="${applicationName}"/d' 'Expected android:allowBackup="false"'
expect_prepare_failure app/src/main/AndroidManifest.xml '/<\/application>/d' 'Expected the connection service declaration'

workflow_job() {
  awk -v job="$1" '
    $0 == "  " job ":" { in_job = 1; next }
    in_job && /^  [^ ]/ { exit }
    in_job { print }
  ' "$repo_root/.github/workflows/build.yml"
}

workflow_step() {
  workflow_job "$1" | awk -v step="$2" '
    $0 == "      - name: " step { in_step = 1; print; next }
    in_step && /^      - / { exit }
    in_step { print }
  '
}

workflow_job android-t3 > "$fixture/android-t3.yml"
job="$fixture/android-t3.yml"
grep -Fq 'name: Android SSH T3 APK and AAB' "$job"
grep -Fq 'run: bash tool/prepare_android_t3.sh' "$job"
grep -Fq 'run: flutter build apk --release --split-per-abi -t lib/main_t3.dart' "$job"
grep -Fq 'run: flutter build appbundle --release -t lib/main_t3.dart' "$job"
grep -Fq 'name: android-t3-release' "$job"
grep -Fq 'path: dist/android-t3' "$job"
trusted_ref="if: github.ref == 'refs/heads/main' || startsWith(github.ref, 'refs/tags/v')"
signing_step=$(workflow_step android-t3 'Restore Android signing identity')
[[ "$signing_step" == *"$trusted_ref"* ]]
[[ "$signing_step" == *'secrets.ANDROID_KEYSTORE_BASE64'* ]]
for step in 'Restore Android signing identity' 'Verify Android APK signatures' 'Remove Android signing material'; do
  diff -u <(workflow_step android "$step") <(workflow_step android-t3 "$step")
done
grep -Fq '"$apksigner" verify --verbose --print-certs "$apk"' "$job"
grep -Fq 'jarsigner -verify "$aab"' "$job"
grep -Fq 'needs: [android, android-t3, ohos]' <<< "$(workflow_job release)"
grep -Fq 'working-directory: dist' <<< "$(workflow_step release 'Create combined checksums')"
grep -Fq 'bash test/tool/android_t3_build_test.sh' "$repo_root/.github/workflows/ci.yml"

# Run the workflow's collection steps on distinct fixture contents.
(
  cd "$fixture"
  apk_dir=build/app/outputs/flutter-apk
  bundle_dir=build/app/outputs/bundle/release
  mkdir -p "$apk_dir" "$bundle_dir"
  for abi in armeabi-v7a arm64-v8a x86_64; do
    printf '%s\n' "$abi" > "$apk_dir/app-$abi-release.apk"
  done
  printf 'T3 bundle\n' > "$bundle_dir/app-release.aab"
  workflow_step android-t3 'Collect Android T3 artifacts' | sed -n 's/^          //p' | bash -e
  for abi in armeabi-v7a arm64-v8a x86_64; do
    cmp "$apk_dir/app-$abi-release.apk" "dist/android-t3/android-ssh-t3-$abi-release.apk"
  done
  cmp "$bundle_dir/app-release.aab" dist/android-t3/android-ssh-t3-release.aab
  cd dist/android-t3
  sha256sum --check SHA256SUMS-android-t3.txt
  cd ..
  mv android-t3/* .
  touch app-arm64-v8a-release.apk app-release.aab android-ssh-codex-ohos-arm64-unsigned.hap
  workflow_step release 'Create combined checksums' | sed -n 's/^          //p' | bash -eo pipefail
  sha256sum --check SHA256SUMS.txt
  test "$(wc -l < SHA256SUMS.txt)" -eq 7
)

connection_service="$repo_root/tool/android/ConnectionService.kt"
grep -Fq 'get() = if (packageName == "io.github.wkj2333666.android_ssh_t3")' "$connection_service"
grep -Fq '"T3 connection active"' "$connection_service"
grep -Fq '"Codex connection active"' "$connection_service"
test "$(grep -Fc '.setContentTitle(notificationTitle)' "$connection_service")" -eq 2
grep -Fq 'runApp(const T3App())' "$repo_root/lib/main_t3.dart"
grep -Fq "title: 'Android SSH T3'" "$repo_root/lib/src/t3/ui/t3_app.dart"

echo 'android_t3_build_test: PASS'
