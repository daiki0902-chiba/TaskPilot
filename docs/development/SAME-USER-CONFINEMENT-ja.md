# 同じWindowsユーザーでの検証：調査結果と安全上の停止理由

2026-11-29更新。VM・専用Windowsユーザー・有料証明書を前提にせず、通常版を唯一の製品とする。**現状はNOT_READY。同じユーザーでTaskPilotを安全に起動できる実装は未完成で、起動は案内しない。** ユーザーの「完全なデータ隔離を保証できない場合は無理に実装しない」という条件に従い、通常版へ保存先切替だけを追加する変更は行わなかった。

## 実装した合成検証

WindowsのAppContainerは、ログインユーザーを増やさずにプロセスへアプリ固有SIDとOSのアクセス制限を付ける。通常のAppContainerではALL APPLICATION PACKAGESに許可された資源も利用できるため、今回はさらに制限したLPACを調べた。

`tests/DeveloperConfinement/`はWindows Server CIでだけ動く小型の検査プログラムであり、TaskPilotの追加製品・独立モード・受入専用版ではない。通常版と同じ固定ps2exe 1.0.17、x64/STA等のビルド設定を使った**合成スクリプトのホスト**も作成した。TaskPilot本体・実Excelを起動せず、実ユーザーデータも開いていない。

- 新規GUID名のAppContainerだけを作成し、既存プロファイルを再利用・削除しない。合成通常領域と専用領域を新規作成する。
- 子プロセスを停止状態で作り、同じログインユーザーSID、AppContainer SID、LPACの実効アクセス権、指定した機能許可の完全一致をカーネル情報で確認してから実行する。通常プロセスへのフォールバックはない。
- LPAC判定はメモリ上の記述子へのAccessCheckを用いる。LPACは権利ビット2だけ、停止状態の通常AppContainer対照は1と2を取得することを確認し、対照は一度も実行せず破棄する。TokenInformationクラス46はServer上で取得できなかったため、取得失敗も証跡に残している。
- 子への環境変数は許可リストとし、CI資格情報や既存ファイルのハンドルを渡さない。終了管理のJobを使い、タイムアウトは失敗として記録する。
- 4種類の合成領域（通常ACL、ALL APPLICATION PACKAGES許可、Everyone許可、別私有領域）で読取・書込・削除・名前変更・新規作成の20拒否と、シンボリックリンク経由の読取・書込の2拒否を測定する。元ファイルのバイト列・名前・件数の前後一致も確認する。
- OS・Defender・実行ポリシー・信頼ストア・既存データのACLを変更しない。新規合成領域のACLだけを設定する。検査プログラム・EXE・配布ZIPはアップロードせず、内容を限定したJSONだけをActionsへ保存する。

## Windows Server CIの実測結果

対象コードは`5abb7f778a57bd70bc0aea65e9d598ffbff4d423`。[CI 46227000855](https://github.com/daiki0902-chiba/TaskPilot/actions/runs/46227000855)の**全体結果はfailure**。4つの機能許可構成を独立した合成ケースとして明示指定した。拒否時に権限を自動追加して再起動する製品実装ではない。

| 合成ケース | 実測結果 | 判定範囲・失敗 |
| --- | --- | --- |
| 機能許可なし | LPACのカーネル検査成立。CLRが`0x80131702`で停止 | マネージド子は未起動。ファイル拒否検査も未実行 |
| `registryRead` | CLR・私有領域I/O・22拒否・WinForms生成/破棄を確認 | PowerShellのETW初期化がWin32エラー5で失敗 |
| 上記 + `lpacInstrumentation` | 私有領域I/O・22拒否を確認 | PowerShell外部読み込みがCOMエラー`0x800401f0`。終了も45秒でタイムアウトし、このケースは失敗 |
| 上記 + `lpacCom` | 固定ps2exeホストの合成PS1/PSM1読み込み、SDKが返す自分の私有領域でのI/Oに成功。22拒否を確認 | 私有領域から祖先へ遡る属性検査は`UnauthorizedAccessException / 0x80070005`。通常版の保存境界には未接続 |

4ケースとも合成通常領域の内容・構成に変化なし、新規プロファイルの終了後削除成功、実行ポリシーの前後一致を確認した。生の親/子入口を拒否する2検査は**LpacProbe.exeに対する検査**であり、通常TaskPilot.exeの誤起動防止の証明ではない。

検査自身のファイル操作は合成領域に限定しているが、依存ランタイムやCOMが行う全レジストリーアクセスを監査したわけではない。CI上の観測から個人PC全体へのアクセス不能を保証しない。

`ActualPs2ExeHostCompatible=true`は合成の外部PS1/PSM1読み込みと正常終了だけを意味する。同じレポートの`KernelPrivateProfileAncestorChecksPassed=false`を無視して保存・GUI・製品全体の互換性と解釈しない。ファイル名や合成配置の確認も、製品用の信頼できる起動許可の代わりにはならない。

無害な内容のAMSIスキャンは制限付き子・制限外の対照親ともに`0x80070015`で成功しなかった。隔離だけが原因とは判断できず、このCI環境ではウイルス対策プロバイダーとの正常連携は未確認。検査を無効化して通過させない。

[保存したJSON証跡・Artifact識別子とSHA256](../verification/same-user-confinement-20261129.json)を参照。これらはWindows Server 2022 / PowerShell Desktop 5.1 x64の結果であり、Windows 10/11のGUI合格ではない。

## 通常版への接続を止めている点と必要な修正

1. **保存境界。** 通常版はKnownFolder LocalApplicationDataからRoot・ログ等を決定するが、LPAC合成子ではこのKnownFolderが空だった。SDKから自分の私有領域は取得できるものの、通常Storageの祖先リンク検査と互換でない。信頼できる親側での所有権・ACL・リンク検査と保持ハンドル、子側でのカーネル識別と私有領域内の検査を接続し、すり替えを拒否する設計が必要。祖先の検査を単に削除したり、アクセス権を広げたりして解決しない。
2. **保存先以外の経路。** 新旧ロック、旧データの承諾前検査、自動移行、設定、ログ、TEMP、Excel、バックアップ・復元まで共通の私有ProfileRootへ接続する必要がある。通常版のRootだけの変更やLOCALAPPDATAの差し替えは採用しない。通常版のSQLite・競合検出・二重起動・復旧は共用し、販売時の既定動作を変えない設計とする。
3. **機能許可と外部プロセス。** `registryRead`・ETW・COMが許可する資源の範囲、COMブローカー、任意ファイル選択、外部Excelへの引き渡しは安全性未検証。22件の合成ファイル拒否だけで、レジストリー、共有資源、ジャンクション、全リンクすり替え、Officeの既存セッション・履歴・アドインまで隔離されたとは言えない。Excelファイル生成と外部Excelによる表示は区別して検証する。
4. **誤起動と資材。** 開発用の補助起動入口が必要になっても、製品GUIは通常版と共通にする。通常EXEを直接ダブルクリックすると本番保存先へ進む構成は配布できない。カーネルの識別・対象ファイルの完全性・資材の用途を保存先決定より先に検証し、不明時は通常保存先へ戻らず停止させる必要がある。有料署名証明書を不要とすることは、取得元・ポリシー検査の省略を意味しない。
5. **実証。** 通常SQLite・移行抑止・保存/失敗時復旧・バックアップ/復元・全永続パス・リンク/競合に対する合成回帰検査が必要。その後、既存保護設定でのWindows 10/11 GUI、通知、Excel、終了/再起動を別に確認する。現在はいずれもこの方式では未検証。

製品ソースは今回の調査前`a163792`から未変更。通常版の直近[Server回帰CI 45198457293](https://github.com/daiki0902-chiba/TaskPilot/actions/runs/45198457293)は通常8群・公開停止12・ハンドル8・追加保存8・共通27件が合格し、通常群内部の1項目はSKIPだった。これは既存コードの証跡であり、今回のLPAC方式で通常アプリが動く証明には転用しない。製品変更がないため同じ全回帰を繰り返していない。

## 今、開発者がWindowsで行うこと

**TaskPilotの新しいEXEを取得・起動する操作はまだない。** 専用ユーザーやVMの準備、既存データの移動・初期化、OS保護の解除も要求しない。PR #1の変更と上記のCIレポートを確認できる段階である。実機開始には上記の接続・監査・自動試験を先に完了する必要がある。

一般版・独立モード・既存受入版の公開停止は維持する。試作を販売可能なビルドと判定しない。安全条件が満たされた後にだけ、本人限定資材の取得→自動起動前検査→通常版GUIで架空データを操作→必要最小限のエラー報告という手順を提示する。

参考: [Microsoft: Launch an AppContainer](https://learn.microsoft.com/en-us/windows/win32/secauthz/implementing-an-appcontainer)、[GetAppContainerFolderPath](https://learn.microsoft.com/en-us/windows/win32/api/userenv/nf-userenv-getappcontainerfolderpath)、[ChromiumのLPAC AccessCheck対照](https://github.com/chromium/chromium/blob/90ebe709881f7572f250d30e9ec77a39b5d8a482/sandbox/win/src/app_container_test.cc#L133)。
