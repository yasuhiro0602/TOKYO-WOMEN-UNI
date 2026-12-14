# 東女生のミカタ — ネイティブ土台（アプリ化準備）

作成: 2026-12-13。`mikata-flight-checklist` から新規作成（他大学フォルダの
コピーではない。CampusFence プラグインの Swift のみシリーズ共通コードを
流用し、大学固有の値は東京女子用に置換済み）。

Web版は master4（本番公開中）。ネイティブはその www 同期で動く。

## 未確定（先に決める）

- **bundle ID `com.tokyowomens.mikata` は案（要確認）**。シリーズ命名
  `com.<大学>.mikata` に合わせたが、Apple Developer 未登録。
  ストア提出後は変更不可なので、App ID / Services ID
  （`com.tokyowomens.mikata.service`）/ Firebase iOS アプリ登録の前に確定する。
- アイコン正式版（現行意匠の清書案が推奨。現状は暫定意匠の1024px）。
- テーマ色 #9B1B30 はえんじ色域の近似（公式HEX未確認）。

## 構成

```
native-base/
├─ README.md            このファイル
├─ patch_ios.py         Info.plist/entitlements/ja.lproj/pbxproj 設定（冪等）
└─ native/
   ├─ package.json      Capacitor 8.6.3 + プラグイン（上智と同一バージョン）
   ├─ capacitor.config.ts  appId/appName、SplashScreen保持、FirebaseAuth、
   │                       CapacitorHttp は意図的に未有効化（ログイン破壊防止）
   ├─ sync-www.sh       master4 全アセット→www（除外は sw.js と
   │                    manifest.webmanifest のみ。件数アサーション付き）
   ├─ ci/ios-release.yml  GitHub Actions 案（.github/workflows/ へコピー）
   ├─ assets/           icon.png（1024）/ splash.jpg・png（注記なしイラスト）
   ├─ plugins/campus-fence/  ジオフェンス起床プラグイン（善福寺中心1円は
   │                         Web側 CAMPUS_FENCES で定義済み）
   ├─ www/              生成物（sync-www.sh。手で編集しない）
   ├─ ios/              Capacitor生成 + patch_ios.py 適用済み
   └─ android/          Capacitor生成 + 位置情報権限追加済み
```

## チェックリスト対応状況

- A-1/3: sync-www.sh が全23ファイル（courses-light、rich 1〜9、
  deferred 2件、plan-meta、画像、icons、terms/privacy）をコピーし、
  欠落・空・件数不足・旧Firebase混入で失敗する。
- B-4: 認証は initializeAuth + browserLocalPersistence（master3 既存）。
- B-5: APIキー referrer 制限は未設定。設定時は workers.dev 本番/preview、
  firebaseapp.com、`capacitor://localhost/*`、`https://localhost/*`、
  `http://localhost/*` を全部入れてからプローブ実測（BUILD-REPORT-master3 §3）。
- B-6: GoogleService-Info.plist は**置いていない**（仮ファイル禁止）。
  下記手順で本物を取得し、REVERSED_CLIENT_ID を Info.plist の
  CFBundleURLTypes に入れる。ワークフローにも不在/仮検出ガード入り。
- B-7: entitlements に applesignin 済み。Firebase Apple プロバイダは
  Services ID / Team ID / Key ID / 秘密鍵の保存が未了（所有者作業）。
- B-8: ログインは実機確認まで「動く」と言わない。
- C-9: 修正が main に入ったことを blob で確認してから run 案内
  （Re-run は旧ファイル。新規 Run workflow のみ）。
- C-10: Secrets はファイルから直接登録。ASC_KEY_ID/ISSUER_ID は空白除去。
- C-11: スプラッシュに注記なし（目視確認済み。チャペル線画＋MIKATA）。
- 位置情報: Info.plist 用途文は日本語、CFBundleLocalizations ja、
  developmentRegion ja、ja.lproj あり（許可ダイアログ日本語化）。
  UIBackgroundModes は location のみ（サーバープッシュ全廃のため
  remote-notification / aps-environment なし）。
  設定直リンク・常に許可格上げの Web 側フックは master2 で移植済み。

## 康裕本人作業（順番つき）

1. **bundle ID 確定**（`com.tokyowomens.mikata` でよいか）。
2. **GitHub リポジトリ作成**（東京女子用。Web資産をルート、`native/` を
   その下に置く形。`ci/ios-release.yml` を `.github/workflows/` へ）。
3. **Apple Developer**: App ID（bundle ID、Sign in with Apple 有効化）、
   Services ID `com.tokyowomens.mikata.service`、Sign in with Apple 用
   秘密鍵（.p8）作成、配布用プロビジョニングプロファイル
   「Tokyo Womens Mikata App Store」作成。
4. **Firebase iOS アプリ登録**（プロジェクト tokyo-womens-no-mikata、
   bundle ID 指定。2FAタップあり）→ 本物の GoogleService-Info.plist を
   `native/ios/App/App/` に置き、REVERSED_CLIENT_ID を Info.plist へ。
   あわせて Apple プロバイダに Services ID / Team ID / Key ID / 秘密鍵を保存し、
   値が保存されたことを目視確認。
5. **App Store Connect アプリ作成**（名前「東女生のミカタ」、bundle ID、
   SKU、カテゴリ教育、無料、日本のみ等は他大学と揃える）。
6. **GitHub Secrets 登録**（証明書 .p12、プロファイル、ASC APIキー。
   ファイルから直接。値はチャットに貼らない）。
7. **push → main 確認 → 新規 Run workflow**（VSCode/コンソール）。
8. **実機確認**: Google ログイン、Apple ログイン、起動スプラッシュ→時間割、
   検索・科目追加、位置情報許可ダイアログ日本語、マップ現在地/範囲外、
   締切通知トグル。ここを通るまで完了と言わない。

## こちらで完結する残作業

- GoogleService-Info.plist 受領後の Info.plist URL スキーム追記と再検証。
- APIキー referrer 制限の設定補助とプローブ実測。
- アイコン正式版の生成（案決定後）、ストア掲載文・スクリーンショット
  （位置情報訴求を前面に）。
- master 更新時の sync-www 再実行と差分検証。
