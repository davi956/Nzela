set -e
flutter create --platforms=android --org com.nzela nzela_build
mkdir nzela
mv nzela_build/* nzela/
mv nzela_build/.[!.]* nzela/ 2>/dev/null || true
cp pubspec.yaml nzela/pubspec.yaml
rm -rf nzela/lib nzela/test
cp -r lib nzela/lib
cp -r assets nzela/assets
cd nzela
sed -i 's#android:label="[^"]*"#android:label="Nzela"#' android/app/src/main/AndroidManifest.xml
sed -i 's#<application#<uses-permission android:name="android.permission.INTERNET"/>\n    <uses-permission android:name="android.permission.ACCESS_FINE_LOCATION"/>\n    <uses-permission android:name="android.permission.ACCESS_COARSE_LOCATION"/>\n    <application#' android/app/src/main/AndroidManifest.xml
flutter pub get
dart run flutter_launcher_icons
flutter build apk --release
