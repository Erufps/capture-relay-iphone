# Capture Relay iPhone版

iOS 17以降のiPhone向けのSwiftUIアプリです。Windows版がYouTubeに同期した非公開・限定公開の録画を取得し、ゲーム別に絞り込めます。限定公開で埋め込みが許可された録画は、アプリに組み込んだ公式YouTubeプレーヤーで再生します。キルなどのイベントを選ぶと開始位置を指定できます。非公開や埋め込み不可の録画は公式YouTubeで開きます。同期済みの録画を取得する際はWindows PCの電源やGitHub Pagesを必要としません。

## Macで準備する

1. Macに、使用するiPhoneのiOSバージョンに対応したXcodeをインストールします。ZIPを展開して `CaptureRelay.xcodeproj` を開き、Swift Package ManagerがGoogleSignIn 9.2.0を取得するまで待ちます。 [Xcodeの対応表](https://developer.apple.com/xcode/system-requirements/)
2. Google Cloudの既存プロジェクトで **Google Auth Platform → クライアント → クライアントを作成** を開き、種類として **iOS** を選びます。バンドルIDは `Config.xcconfig` の `PRODUCT_BUNDLE_IDENTIFIER` と一致させます。初期値は `com.capture-relay.ios` です。Xcodeで別のIDを選ぶ場合は、Google側も同じ値を使います。Google側がテスト中なら、使うアカウントをテストユーザーに登録します。
3. `Config.xcconfig` の `GOOGLE_IOS_CLIENT_ID` と `GOOGLE_IOS_CALLBACK_SCHEME` を置き換えます。クライアントIDが `123-example.apps.googleusercontent.com` なら、コールバックは `com.googleusercontent.apps.123-example` です。Windows版のデスクトップOAuth JSONや、PWAのウェブ用クライアントIDは、この設定に使いません。 [GoogleのiOS設定手順](https://developers.google.com/identity/sign-in/ios/start-integrating)

## 自分のiPhoneで試す

1. Xcodeの **Settings → Accounts** でApple Accountにサインインします。アプリターゲットの **Signing & Capabilities** で自分のTeamを指定し、自動署名を有効にします。
2. iPhoneをMacにつなぎ、必要に応じて信頼とデベロッパモードを許可します。Xcodeの実行先にiPhoneを選んで **Run** を押します。無料のPersonal Teamで自分の端末に試験導入できます。プロビジョニングプロファイルは7日で期限が切れ、その後は再ビルド・再インストールが必要になります。 [AppleのPersonal Team案内](https://developer.apple.com/help/account/basics/about-your-developer-account/)
3. iPhoneでCapture Relayを開き **Google に接続** を押します。Windows版で使ったチャンネルのGoogleアカウントを選び、YouTube読み取りを許可します。
4. 同期済みの非公開・限定公開の録画が表示されること、ゲームで絞り込めること、公式YouTubeで通常再生と時刻指定再生ができることを確認します。次にPCをシャットダウンし、iPhone側で一覧を更新して同じ確認を行います。

TestFlightやApp Storeで配布する場合は、Apple Developer Programへの登録と配布手続きが必要です。 [Appleの登録案内](https://developer.apple.com/help/account/membership/program-enrollment/)

## データと確認範囲

アプリはGoogle Sign-In SDKを使い、YouTube Data APIの読み取り権限を要求します。アプリ独自のサーバーにトークンや動画を送らず、取得した一覧はメモリ内で使います。アプリの切断操作でGoogle SDKのローカルセッションを終了できます。

Windows上でXcodeプロジェクトの構造、Swiftソースの構文、Info.plistと共有スキームを検証しました。macOSでのXcodeビルド、署名、実機インストール、iOS版のGoogle認可と再生確認は未実施です。この配布物はソースコードとXcodeプロジェクトを含みます。
