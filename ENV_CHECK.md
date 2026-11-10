# 環境自查 — 貼回結果給 Tobey 就好

不用用文字回答「Mac 還是 Windows」，直接跑下面對應的一組指令，把輸出全文貼回聊天室，Tobey 會據此告訴你先跑 iOS 還是 Android、缺什麼要先裝。

## Mac（終端機 Terminal）

```bash
sw_vers; echo ---; flutter --version; echo ---; flutter doctor -v; echo ---; xcodebuild -version 2>/dev/null || echo "no Xcode"; echo ---; flutter devices
```

## Windows（PowerShell）

```powershell
flutter --version; flutter doctor -v; flutter devices
```

## 貼回來之後怎麼分流

- **Mac + 有 Xcode** → 先跑 iOS，用你已配對的 iPhone 測（`flutter run` 選 iPhone）
- **Mac 但沒 Xcode / 只有 Windows** → 先跑 Android，接 Android 手機或模擬器
- **還沒裝 Flutter** → 先照 https://docs.flutter.dev/get-started/install 裝 Flutter 3.24+，再跑上面指令
- **`flutter doctor` 有紅色 ✗** → 把那幾行貼回來，Tobey 直接給修法，不用自己研究

## 跑通播放之後

在 `emby_player` 目錄依序跑 `flutter create .` → `flutter pub get` → `flutter run`（先不放原生錄製檔案），登入 Emby 伺服器確認：媒體庫和海報出得來、隨便播一部片起播夠快、播一半退出再進去能續播。詳細安裝與錄製步驟見 `README.md` 和 `native/INSTALL.md`。
