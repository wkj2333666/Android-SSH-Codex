#!/usr/bin/env bash
set -euo pipefail
repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/app/src/main"
printf '%s\n' '<manifest xmlns:android="http://schemas.android.com/apk/res/android">' '<application>' '</application>' '</manifest>' > "$fixture/app/src/main/AndroidManifest.xml"
bash "$repo_root/tool/configure_android_connection_service.sh" "$fixture"
cp "$fixture/app/src/main/AndroidManifest.xml" "$fixture/first.xml"
bash "$repo_root/tool/configure_android_connection_service.sh" "$fixture"
cmp "$fixture/first.xml" "$fixture/app/src/main/AndroidManifest.xml"
for permission in FOREGROUND_SERVICE FOREGROUND_SERVICE_SPECIAL_USE POST_NOTIFICATIONS WAKE_LOCK ACCESS_NETWORK_STATE; do
  grep -Fq "android.permission.$permission\"" "$fixture/first.xml"
done
grep -Fq 'android:exported="false"' "$fixture/first.xml"
grep -Fq 'android:stopWithTask="false"' "$fixture/first.xml"
cmp "$repo_root/tool/android/ConnectionRuntime.kt" "$fixture/app/src/main/kotlin/io/github/wkj2333666/android_ssh_codex/ConnectionRuntime.kt"
cmp "$repo_root/tool/android/ConnectionNetworkBinding.kt" "$fixture/app/src/main/kotlin/io/github/wkj2333666/android_ssh_codex/ConnectionNetworkBinding.kt"
grep -Fq 'PROPERTY_SPECIAL_USE_FGS_SUBTYPE' "$fixture/first.xml"
grep -Fq 'android.permission.FOREGROUND_SERVICE_DATA_SYNC' "$fixture/first.xml"
grep -Fq 'android:foregroundServiceType="specialUse|dataSync"' "$fixture/first.xml"
grep -Fq 'return START_STICKY' "$repo_root/tool/android/ConnectionService.kt"
grep -Fq 'downloadActive' "$repo_root/tool/android/ConnectionRuntime.kt"
grep -Fq 'networkBinding' "$repo_root/tool/android/ConnectionService.kt"
grep -Fq 'requestNetwork' "$repo_root/tool/android/ConnectionNetworkBinding.kt"
cmp "$repo_root/tool/android/MainActivity.kt" "$fixture/app/src/main/kotlin/io/github/wkj2333666/android_ssh_codex/MainActivity.kt"
cmp "$repo_root/tool/android/ConnectionService.kt" "$fixture/app/src/main/kotlin/io/github/wkj2333666/android_ssh_codex/ConnectionService.kt"
test -s "$fixture/app/src/main/res/drawable/ic_connection.xml"
cmp "$repo_root/tool/android/DiagnosticLog.kt" "$fixture/app/src/main/kotlin/io/github/wkj2333666/android_ssh_codex/DiagnosticLog.kt"
cmp "$repo_root/tool/android/AttachmentPicker.kt" "$fixture/app/src/main/kotlin/io/github/wkj2333666/android_ssh_codex/AttachmentPicker.kt"
cmp "$repo_root/tool/android/AttachmentDownloads.kt" "$fixture/app/src/main/kotlin/io/github/wkj2333666/android_ssh_codex/AttachmentDownloads.kt"
cmp "$repo_root/tool/android/PublicDownloads.kt" "$fixture/app/src/main/kotlin/io/github/wkj2333666/android_ssh_codex/PublicDownloads.kt"
cmp "$repo_root/tool/android/ThreadNotifications.kt" "$fixture/app/src/main/kotlin/io/github/wkj2333666/android_ssh_codex/ThreadNotifications.kt"
grep -Fq 'android:name="android.permission.WRITE_EXTERNAL_STORAGE" android:maxSdkVersion="28"' "$fixture/first.xml"
grep -Fq 'PublicDownloads.install(app, created.dartExecutor.binaryMessenger)' "$repo_root/tool/android/ConnectionRuntime.kt"
grep -Fq 'ThreadNotifications.install(app, created.dartExecutor.binaryMessenger)' "$repo_root/tool/android/ConnectionRuntime.kt"
grep -Fq 'override fun onNewIntent(intent: Intent)' "$repo_root/tool/android/MainActivity.kt"
test "$(grep -Fc 'handleNotificationIntent(intent)' "$repo_root/tool/android/MainActivity.kt")" -eq 2
grep -Fq 'ALERT_CHANNEL_ID = "t3_thread_alerts"' "$repo_root/tool/android/ThreadNotifications.kt"
grep -Fq 'NotificationManager.IMPORTANCE_HIGH' "$repo_root/tool/android/ThreadNotifications.kt"
grep -Fq 'MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)' "$repo_root/tool/android/PublicDownloads.kt"
grep -Fq 'put(MediaStore.MediaColumns.IS_PENDING, 0)' "$repo_root/tool/android/PublicDownloads.kt"
cmp "$repo_root/tool/android/VideoPreviewActivity.kt" "$fixture/app/src/main/kotlin/io/github/wkj2333666/android_ssh_codex/VideoPreviewActivity.kt"
grep -Fq 'android:name=".VideoPreviewActivity"' "$fixture/first.xml"
grep -Fq 'android:name=".BrowserPreviewActivity"' "$fixture/first.xml"
grep -Fq 'android:name=".PdfPageService" android:exported="false" android:isolatedProcess="true"' "$fixture/first.xml"
cmp "$repo_root/tool/android/PdfPageService.kt" "$fixture/app/src/main/kotlin/io/github/wkj2333666/android_ssh_codex/PdfPageService.kt"
cmp "$repo_root/tool/android/BrowserPreviewActivity.kt" "$fixture/app/src/main/kotlin/io/github/wkj2333666/android_ssh_codex/BrowserPreviewActivity.kt"
test -s "$fixture/app/src/main/res/xml/preview_network_security.xml"
grep -Fq '<domain includeSubdomains="false">127.0.0.1</domain>' "$fixture/app/src/main/res/xml/preview_network_security.xml"
grep -Fq 'android:networkSecurityConfig="@xml/preview_network_security"' "$fixture/first.xml"
grep -Fq 'allowFileAccess = false' "$repo_root/tool/android/BrowserPreviewActivity.kt"
preview_source="$repo_root/tool/android/BrowserPreviewActivity.kt"
# Only image previews set a custom background; pages keep the WebView default.
if grep -E 'setBackgroundColor\(' "$preview_source" |
    grep -Fv 'if (showingImage)'; then
  echo 'Web previews must not override the default background' >&2
  exit 1
fi
grep -Fq 'if (showingImage) view.setBackgroundColor(Color.BLACK)' "$preview_source"
# The browser chrome should have its own compact controls and current address.
grep -Fq 'createBrowserToolbar()' "$preview_source"
grep -Fq 'override fun doUpdateVisitedHistory' "$preview_source"
grep -Fq 'menu.add("Open in browser")' "$preview_source"
grep -Fq 'status.visibility = if (showingImage) View.VISIBLE else View.GONE' "$preview_source"
# Executable visualization HTML must be served from its own intercepted
# origin, not opened as a device file or loaded with the forwarded page's origin.
grep -Fq '"openVisualization"' "$repo_root/tool/android/MainActivity.kt"
grep -Fq 'UUID.randomUUID()}.visualization.invalid/' "$preview_source"
grep -Fq 'request.url.toString() != visualizationUrl) return blocked()' "$preview_source"
grep -Fq '"Content-Security-Policy" to VISUALIZATION_POLICY' "$preview_source"
grep -Fq "default-src 'none'" "$preview_source"
if grep -q 'addJavascriptInterface\|handler.proceed()' "$repo_root/tool/android/BrowserPreviewActivity.kt"; then
  echo 'Untrusted preview pages must not have an app bridge or bypass TLS' >&2
  exit 1
fi
grep -Fq '"playVideo"' "$repo_root/tool/android/MainActivity.kt"
# Both plain Markdown links and attachment cards use this same native player.
# It must export its existing private file, without a second SSH transfer.
grep -Fq 'text = "Save"' "$repo_root/tool/android/VideoPreviewActivity.kt"
grep -Fq 'exporter.saveVideo(file.absolutePath, name' "$repo_root/tool/android/VideoPreviewActivity.kt"
grep -Fq 'requestCode == AttachmentDownloads.REQUEST' "$repo_root/tool/android/VideoPreviewActivity.kt"
grep -Fq 'override fun finish()' "$repo_root/tool/android/VideoPreviewActivity.kt"
grep -Fq 'closeAfterSave = true' "$repo_root/tool/android/VideoPreviewActivity.kt"
grep -Fq 'downloads?.close()' "$repo_root/tool/android/VideoPreviewActivity.kt"
grep -Fq 'VideoPreviewActivity.previewFile(activity, path)' "$repo_root/tool/android/AttachmentDownloads.kt"
grep -Fq 'Intent.ACTION_CREATE_DOCUMENT' "$repo_root/tool/android/AttachmentDownloads.kt"
grep -Fq 'copyTo(output, 65536)' "$repo_root/tool/android/AttachmentDownloads.kt"
cmp "$repo_root/tool/android/ConnectionDiagnostics.kt" "$fixture/app/src/main/kotlin/io/github/wkj2333666/android_ssh_codex/ConnectionDiagnostics.kt"
grep -Fq 'bash tool/configure_android_connection_service.sh' "$repo_root/tool/prepare_android.sh"
echo 'android_connection_service_test: PASS'
