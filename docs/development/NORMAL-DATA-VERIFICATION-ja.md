# 通常版のデータ保護と最小限のWindows実機確認

2026-11-29。通常版TaskPilotの完成を優先し、LPACの追加調査・実装は停止する。VM・専用Windowsユーザー・LPAC・有料証明書は必須にしない。新しい検証製品や基盤は増やさない。**現在のWindows 10/11 GUI開始判定はNOT_READY。** main・実ユーザーデータ・公開停止措置は変更しない。

## 既存機能でできること

| 対象 | 実装・確認方法 | 限界 |
| --- | --- | --- |
| 旧CSV/JSONの保管 | 移行前にSourceRoot全体を新規フォルダーへ複製し、名前・件数・サイズ・SHA256・空フォルダーを照合 | 内容・更新時刻の保管。ACL・代替データストリーム等を含むWindows全体バックアップではない |
| 旧CSV/JSON → SQLite | 検査時のManifestSha256と再照合し、新DBへトランザクションで取り込み。件数だけでなくID・各項目・関係・原文BLOB・履歴・次IDを検証 | TaskPilot既知形式に対応。不正データは停止、未解決レコードは証跡として保持。任意形式の汎用変換ではない |
| SQLiteのバックアップ | `New-TaskPilotDatabaseBackup`のSQLite `VACUUM main INTO`で確定済みデータを一貫した別DBへ保存。WAL確定分を含む | 開いているDB本体だけのCopy-Itemは代用にならない。処理中トランザクションは拒否 |
| SQLiteの復元 | `Restore-TaskPilotDatabase`で検証したスナップショットを新規DB名へ復元。元DB・バックアップを上書きしない | `AppSwitched=false`。API単体では通常GUIのDBを切り替えない。復元元に回復用副ファイルがあれば停止 |
| GUIでの復元 | 復元前バックアップ→新DB復元→active-store.json切替→終了/再起動 | タイマーとの競合修正と回帰試験を今回実施。Windows実機の操作は別途必要 |
| 未実装 | SQLiteから旧CSV/JSONへの逆変換、旧フォルダーの自動復元、任意スキーマの自動更新 | 旧版へ戻す場合は保管した旧版データを用いる。SQLite版の変更を旧版へ自動反映する機能ではない |

DBの検証はapplication_id・schema version・必要テーブル/保護トリガー・integrity_check・foreign_key_checkを含む。未知形式を空DBへ置き換えて隠さない。バックアップDBはVACUUMで物理配置が変わり得るため、元DBとのバイト一致だけで判定せず、内容を比較する。復元元スナップショットと復元先はハッシュも照合する。

## 原本を使わず、検証済みコピーを移行する手順

今回は合成データだけを使用する。実データの閲覧・バックアップ・照合は、所有者が対象と読取範囲を明示的に許可した場合に限る。バックアップがあること自体を原本操作の許可とは扱わない。

1. 許可された元データの変更を止め、所有者が確認した方法で保管用コピーを作る。旧アプリ・エディター・同期等の同時更新がある状態は使わない。ファイル一覧、全ファイルのサイズ/SHA256、空フォルダーを照合する。ハッシュ一致はその時点の内容確認であり、OSによる不変化の保証ではない。
2. 保管用コピーから別の作業用コピーを作り、同じ照合を行う。保管用と作業用のディレクトリ構成も一致させる。確認できないコピーは移行しない。
3. **検査・移行のSourceRootは作業用コピーだけ**にする。既存コーディネーターはSourceRootから捕捉したバイト列を変換するため、単にBackupRootを指定しても「コピーだけの検証」にはならない。
4. `Inspect-TaskPilotLegacyData.ps1`をSourceRoot明示で実行する。省略すると旧保存先を探すため省略しない。検査だけでもSourceRootの親に`TaskPilot.storage.lock`を開く/作成するので、親も新規検証領域にする。このロックを原本・保管用コピーの横に作らない。
5. CanImport、エラー、警告、ManifestSha256を確認する。エラーは停止。警告は理由と保持される未解決データを確認してから明示的に承認する。自動承認や不正行の削除で通過させない。
6. 未使用のDB・移行バックアップ・結果ファイル名を指定して取り込む。作業用コピーも全体バックアップされ、照合完了後だけ新DBが公開される。失敗・途中バックアップは残し、再試行では新しい出力先を使う。
7. 移行結果の件数・ID・関連・工数・月次確定/履歴・原文ハッシュを照合する。保管用コピー、作業用コピーの前後一覧/ハッシュも確認する。SQLiteバックアップ→新DB復元を別途試す。通常GUIのactive-store.jsonは変更しない。

ManifestSha256はファイルの相対名・サイズ・内容ハッシュをまとめた値であり、空フォルダー一覧やACLを含む全属性の証明ではない。空フォルダー構成は別に比較する。検査レポートのFilesは取り込み証跡の対象で、バックアップする全ファイル一覧と同一ではない。

配置例（すべて新規の架空データ。通常のLocalAppDataを使わない）:

```text
case-001/
  Master/Legacy/       保管用コピー
  Work/Legacy/         検査・移行のSourceRoot
  Work/TaskPilot.storage.lock   既存APIが管理する検証用ロック
  Output/              新DB・SQLiteスナップショット・復元先
  Evidence/            一覧・ハッシュ・検査/移行結果
  MigrationBackup/     移行処理が新規作成する全体コピー
```

閉じていないSQLite DBの本体だけをコピーしない。回復用の`-journal/-wal/-shm`が残る原本はすべて保管し、削除して検査を通さない。一貫性が確認できるスナップショットを所有者が準備できない場合は停止する。復元APIは回復作業の代替ではない。DBスナップショットには外置きExcel・ログ・旧データフォルダーは含まれないため、それらの保管は別に行う。

### 準備済みの合成コピーで使う既存コマンド

以下は作業用コピー・Output・Evidenceを準備した場合の例であり、GUI起動許可ではない。未作成の一意の出力名を使う。既存データのパスに置き換えて試さない。実行ポリシーや取得元検査で拒否されたら停止する。

```powershell
$tpCase = 'C:\TaskPilotReview\case-001'
$tpSource = Join-Path $tpCase 'Work\Legacy'
$tpInspection = .\Inspect-TaskPilotLegacyData.ps1 -SourceRoot $tpSource `
    -ReportPath (Join-Path $tpCase 'Evidence\inspection.json')
if (-not $tpInspection.CanImport -or $tpInspection.RequiresWarningAcknowledgement) {
    throw '検査結果を確認してください。取り込みは実行していません。'
}
.\Import-TaskPilotLegacyData.ps1 -SourceRoot $tpSource `
    -DatabasePath (Join-Path $tpCase 'Output\migrated.db') `
    -BackupRoot (Join-Path $tpCase 'MigrationBackup') `
    -ExpectedManifestSha256 $tpInspection.ManifestSha256 -Apply `
    -ReportPath (Join-Path $tpCase 'Evidence\migration.json')
```

警告がある場合、確認済みの内容に限って別途`-AcknowledgeWarnings`を指定する。失敗後に同じ出力を上書きしない。

```powershell
Import-Module .\Modules\TaskPilot.Storage\TaskPilot.Storage.psm1 -Force
$tpStore = Open-TaskPilotStore -DatabasePath (Join-Path $tpCase 'Output\migrated.db') -ReadOnly
try {
    $tpSnapshot = New-TaskPilotDatabaseBackup -Store $tpStore `
        -DestinationPath (Join-Path $tpCase 'Output\snapshot.db')
} finally { Close-TaskPilotStore $tpStore }
$tpRestored = Restore-TaskPilotDatabase -BackupPath $tpSnapshot.BackupPath `
    -DatabasePath (Join-Path $tpCase 'Output\restored.db')
$tpSnapshot.Verified
$tpRestored.Verified
$tpRestored.AppSwitched   # False。通常アプリの起動先は変わらない
```

これは既存APIの操作例であり、全照合を自動実行する新ツールではない。既存Migration・Protectionテストには全行/BLOB/次IDの照合や失敗時検査がある。実ユーザーデータや検証DBをGitHubへ添付しない。

## VM・専用ユーザー・LPACを必須にしない方法の比較

| 方法 | 現状 | 判断 |
| --- | --- | --- |
| 既存の合成データ自動試験・コピーだけのAPI検証 | 実装済み。通常GUIを起動せず、明示した新規検証パスを使う | まず進める方法。GUIや対象PCの成功証明ではない |
| 現在のWindowsユーザーで通常版GUI。既知保存先が未作成 | 通常版の既定保存先を使えるが、対象PCと資材の安全確認が必要 | 条件付き候補。現在はNOT_READY |
| 現在ユーザーに旧版/通常版の実データや出所不明の状態がある | 起動時にその保存先を使い、旧データを承諾画面より先に検査し得る | 今回の通常GUI確認には使用しない。コピーAPI検証に留める |
| 通常版の共通コードに保存先選択と旧データ自動参照の抑止を追加する | 現在は未実装。DBだけでなく設定・ログ・ロック・TEMP・移行等の一貫した指定と回帰試験が必要 | 実データのある現在ユーザーでGUI確認を続ける場合の設計候補。今回追加せず、使用可能とは判定しない |
| EXE展開先だけ変更、LOCALAPPDATA差し替え、データRootだけ変更 | ログ・ロック・KnownFolder・旧移行等を分離しない | 使用可能と判定しない。追加実装もしない |
| 別の既存実PCの通常ユーザーで架空データを使う | そのPCに実データがなく、同じ起動前条件を確認できる場合の候補 | VMやアカウント新設は不要だが、実機・取得元等の確認なしに許可しない |

通常版の確認にPC全体の完全サンドボックスを要求しない。一方、任意ファイル選択、TEMP、通知、外部Excel/Officeの履歴・設定等まで完全隔離できたとも報告しない。既存個人データへのアクセスが避けられない条件なら、その方法は使わない。

以前のWindows 11報告では既存TaskPilotデータがあり、FirstUseIsolationが停止した。この状態が続くなら、未作成の保存先を使う候補をそのPCで利用できるとは判断しない。現行の通常GUIは作業用コピーの任意DBを指定して起動できないため、同じPC/ユーザーでGUIを行うには上記の通常版保存先設計の評価が別途必要である。既存データを退避・消去して解決しない。

## 通常GUIを始めるための最小条件

1. Windows 10/11 x64、Windows PowerShell Desktop 5.1、.NET Framework 4.6以上（4.8推奨。既存ビルダーのRelease下限は393295）、通常権限で動作できること。必要DLL・Runtime・GUIアダプター・ImportExcel・Codec・schemaを同梱した、対象コミットと一致する通常版資材を用意する。必要な自動試験・固定依存/ハッシュ検査が成功していること。
2. 取得元・未署名EXE/DLL・外部スクリプトを、既存のOS保護/実行ポリシーのまま許可できること。有料証明書購入は前提にしないが、拒否を無視しない。Defender、SmartScreen、信頼設定、実行ポリシー、取得元情報は変更しない。
3. **初回のみ**、実KnownFolder配下の`TaskPilot`、`TaskPilot4`、`TaskPilot4Logs`、`TaskPilot4LegacyBackups`、`TaskPilot.storage.lock`、`TaskPilot4.storage.lock`が未作成であることを、内容を開かず存在/属性だけで確認する。アクセス拒否は「存在しない」と扱わない。既存状態があれば移動・削除・初期化して通過させない。
4. 継続試験は、前回作成した架空データの保存先・DB・資材との対応を確認する。通常起動が残すフォルダー/ロックを削除して毎回「初回」に戻さない。出所不明の状態を合成データと推測しない。
5. 自動移行・復元・ファイル選択で実データを指定せず、通知・Excelも架空の内容だけで行う。未知の共有/Office環境等によって個人データに触れるおそれが解消しない場合は停止する。Excelファイル生成と外部Excel表示は別項目にする。
6. 既存の起動・配布停止を守った本人限定の実施方法と、対象PCでの起動前確認結果を揃える。旧受入検査は専用パッケージを要求するため、通常版へそのまま流用したり、検査を外してREADYにしたりしない。

資材の基準は通常ビルダーの`FileHashes.json`と`BuildInfo.json`である。`TaskPilot.exe`と生成`.config`、`Runtime`、`Adapters`、`Modules/TaskPilot.Storage`（`System.Data.SQLite.dll`・`x64/SQLite.Interop.dll`等）、`Modules/ImportExcel`、ビルド済みCodec・Runtime DLL、`schema`、ライセンス/対応ソースを一式で扱う。EXEだけのコピーは使わず、全一覧は[通常版ビルド手順](../build/README.md)を参照する。Excelファイル生成にOffice本体は不要で、Excelアプリでの表示確認は別の前提である。

対象PCの上記条件・通常EXEの実行は未確認なのでNOT_READYを維持する。ここではEXEダウンロード・起動手順を出さない。既存の合成自動試験には保存先6つの不存在や通常GUIの起動を要求しない。

## 必要な作業と、今は不要な作業

必要なのは、復元中の通知/書込停止の修正・既存回帰試験、コピー照合と復元の確認、通常版の本人限定資材と対象Windowsの起動前条件の確認、条件成立後のGUI・保存・通知・Excel・復元/再起動の実測である。通常版に必要なデータ保護は維持する。

LPAC完成、機能許可/COM権限の追加、私有プロファイルランチャー、新しい検証製品・認可基盤、有料証明書購入、VM/専用ユーザー新設、無関係な全試験の反復は現在の前提にしない。停止中の独立・受入・ローカル専用版は再開しない。

[LPACの保存先祖先検査失敗・COM終了タイムアウト](SAME-USER-CONFINEMENT-ja.md)と[元JSON証跡](../verification/same-user-confinement-20261129.json)は不合格/未解決のまま履歴として保持する。今回の方針変更で合格扱いにせず、通常版の実機合格とも混同しない。検査を省略したり、権限を広げたりして失敗を消さない。

## 今回の結果

[Windows Server CI 46230128225](https://github.com/daiki0902-chiba/TaskPilot/actions/runs/46230128225)は通常版8群、起動/復元15ケース（254検査）、公開停止12、ハンドル8、追加保存/復旧8、共通境界27ケースが合格。通常群内部の1項目はSKIPのままである。通常版内部ビルド1回、専用版0回、アプリ起動・EXE/配布ZIP公開なし。生成XLSXの自動照合は行ったが、実Excelアプリ表示とWindows 10/11 GUIは未検証。

最初のCIでは新規テストのハッシュ取得が開いたSQLiteファイルと共有違反になり、5ケースが実処理前に失敗した。接続を閉じた時点での前後ハッシュ取得に直して再試験した。照合項目や製品の共有権限は変更していない。失敗記録、修正コミット、Linux補助試験、成功したServer証跡は[今回の検証記録](../verification/normal-data-review-20261129.json)にまとめた。実データのバックアップ・移行・照合は実施していない。
