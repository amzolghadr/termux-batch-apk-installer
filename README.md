# termux-batch-apk-installer

Batch-installs APKs from a folder via Shizuku (`rish`) in Termux. Uses `aapt` to read the package, versionCode and versionName, skips or flags files that are not newer than what is installed, installs in batches, deletes installed files and reports to Telegram.

Setup:
```bash
cp .apk_installer.env.example ~/.apk_installer.env   # fill BOT_TOKEN and CHAT_ID
chmod +x install_apks.sh && ./install_apks.sh
```
Edit `SRC` at the top of the script to point at your APK folder. Shizuku and Wireless debugging must be running. Not fully tested after the last versionName-check change.
