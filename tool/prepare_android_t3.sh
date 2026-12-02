#!/usr/bin/env bash
set -euo pipefail

# Keep the shared Kotlin namespace and skip Flutter's example widget test.
flutter create \
  --platforms=android \
  --org io.github.wkj2333666 \
  --project-name android_ssh_codex \
  --empty \
  --no-pub \
  .

gradle_file="android/app/build.gradle.kts"
manifest="android/app/src/main/AndroidManifest.xml"

require_setting() {
  local file=$1 pattern=$2 setting=$3
  if ! grep -Eq "$pattern" "$file"; then
    echo "Expected $setting in $file" >&2
    exit 1
  fi
}

require_setting "$gradle_file" '^[[:space:]]*namespace = "io\.github\.wkj2333666\.android_ssh_codex"[[:space:]]*$' 'the shared Kotlin namespace'
sed -i -E \
  -e 's/^([[:space:]]*)applicationId = "io\.github\.wkj2333666\.android_ssh_codex"[[:space:]]*$/\1applicationId = "io.github.wkj2333666.android_ssh_t3"/' \
  -e 's/^([[:space:]]*)minSdk = flutter\.minSdkVersion[[:space:]]*$/\1minSdk = 26/' \
  "$gradle_file"
require_setting "$gradle_file" '^[[:space:]]*applicationId = "io\.github\.wkj2333666\.android_ssh_t3"[[:space:]]*$' 'the T3 applicationId'
require_setting "$gradle_file" '^[[:space:]]*minSdk = 26[[:space:]]*$' 'minSdk = 26'

sed -i -E \
  -e 's/android:label="(android_ssh_codex|Android SSH Codex)"/android:label="Android SSH T3"/' \
  -e 's/android:allowBackup="true"/android:allowBackup="false"/' \
  "$manifest"
require_setting "$manifest" 'android:label="Android SSH T3"' 'the Android SSH T3 label'

internet_permission='<uses-permission android:name="android\.permission\.INTERNET"'
if ! grep -Eq "$internet_permission" "$manifest"; then
  sed -i '/^[[:space:]]*<manifest[[:space:]].*>[[:space:]]*$/a\    <uses-permission android:name="android.permission.INTERNET" />' "$manifest"
fi
if ! grep -Fq 'android:allowBackup=' "$manifest"; then
  sed -i '/^[[:space:]]*<application[[:space:]]*$/a\        android:allowBackup="false"' "$manifest"
fi
require_setting "$manifest" "$internet_permission" 'the INTERNET permission'
require_setting "$manifest" 'android:allowBackup="false"' 'android:allowBackup="false"'

bash tool/configure_android_signing.sh "$gradle_file"
require_setting "$gradle_file" '^[[:space:]]*signingConfig = if \(keystorePropertiesFile\.exists\(\)\) signingConfigs\.getByName\("release"\) else signingConfigs\.getByName\("debug"\)[[:space:]]*$' 'the shared release signing configuration'
bash tool/configure_android_connection_service.sh
require_setting "$manifest" '<service android:name="\.ConnectionService" android:exported="false" android:stopWithTask="false" android:foregroundServiceType="specialUse\|dataSync">' 'the connection service declaration'
