# 1種類のTaskPilotで既存データを引き継ぐための安全条件

2026-11-29更新。TaskPilotは1種類だけ開発する。同じ共通コードを修正・自動試験・通常EXEビルドし、安全条件を満たした後に所有者のWindows PCで既存データを引き継いで確認する。開発専用版、別GUI、専用EXE、保存先切替モードを追加しない。LPAC調査は停止中で、VM・専用Windowsユーザー・有料証明書も必須にしない。**現在はNOT_READY。今回も実データへの接続・コピー・変換・GUI起動は行わず、合成データだけで改修を確認する。** mainと一般公開停止は維持する。

以前の「既存データがないユーザーでのみGUI確認」「先に別の保存先指定を実装する」という方針を、今回の既存データ引き継ぎ方針で置き換える。既存データがあること自体を不合格とはしないが、バックアップや起動前確認を省略して使用可能とは判定しない。

## 既存機能でできること

| 対象 | 実装・確認方法 | 限界 |
| --- | --- | --- |
| 旧CSV/JSONの保管 | 移行前にSourceRoot全体を新規フォルダーへ複製し、名前・件数・サイズ・SHA256・空フォルダーを照合 | 内容・更新時刻の保管。ACL・代替データストリーム等を含むWindows全体バックアップではない |
| 旧CSV/JSON → SQLite | 検査時のManifestSha256と再照合し、新DBへトランザクションで取り込み。件数だけでなくID・各項目・関係・原文BLOB・履歴・次IDを検証 | TaskPilot既知形式に対応。不正データは停止、未解決レコードは証跡として保持。任意形式の汎用変換ではない |
| SQLiteのバックアップ | `New-TaskPilotDatabaseBackup`のSQLite `VACUUM main INTO`で確定済みデータを一貫した別DBへ保存。WAL確定分を含む | 開いているDB本体だけのCopy-Itemは代用にならない。処理中トランザクションは拒否 |
| SQLiteの復元 | `Restore-TaskPilotDatabase`で検証したスナップショットを新規DB名へ復元。元DB・バックアップを上書きしない | `AppSwitched=false`。API単体では通常GUIのDBを切り替えない。復元元に回復用副ファイルがあれば停止 |
| 既存SQLiteでの通常起動 | 同じ復元APIを用い、元DBをSQLite接続で開く前に新規の起動前バックアップへ複製・整合性検査する | 閉じた単独DBが対象。回復用副ファイル、未対応スキーマ、バックアップ失敗では書き込み起動しない。外置き設定・ログ等の完全フォルダー保管を代替しない |
| GUIでの復元 | 復元前バックアップ→新DB復元→active-store.json切替→終了/再起動 | タイマーとの競合修正と回帰試験を今回実施。Windows実機の操作は別途必要 |
| 未実装 | SQLiteから旧CSV/JSONへの逆変換、旧フォルダーの自動復元、任意スキーマの自動更新 | 旧版へ戻す場合は保管した旧版データを用いる。SQLite版の変更を旧版へ自動反映する機能ではない |

DBの検証はapplication_id・schema version・必要テーブル/保護トリガー・integrity_check・foreign_key_checkを含む。未知形式を空DBへ置き換えて隠さない。バックアップDBはVACUUMで物理配置が変わり得るため、元DBとのバイト一致だけで判定せず、内容を比較する。復元元スナップショットと復元先はハッシュも照合する。

## 自動試験・移行リハーサルでは検証済みコピーを使う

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

## 1種類の通常EXEで確認する方針

| 方法 | 現状 | 判断 |
| --- | --- | --- |
| 既存の合成データ自動試験・コピーだけのAPI検証 | 実装済み。通常GUIを起動せず、明示した新規検証パスを使う | まず進める方法。GUIや対象PCの成功証明ではない |
| 同じ通常EXEで既存CSV/JSONを引き継ぐ | 読み取り前の承諾、既存の検査・全体バックアップ・新DB変換・照合を使用 | 安全条件確認後の目標。現時点はNOT_READY |
| 同じ通常EXEで既存SQLiteを使う | 起動前の検証済みDB複製を作成してから通常接続へ進む | 安全条件確認後の目標。未対応スキーマや回復副ファイルは原本を残して停止 |
| EXE展開先だけ変更、LOCALAPPDATA差し替え、データRootだけ変更 | ログ・ロック・KnownFolder・旧移行等を分離しない | 使用可能と判定しない。追加実装もしない |
| データ形式・整合性・取得元・対象PCが未確認 | 原本や環境の安全を確認できていない | 使用可能と判定せず停止。別モードやOS保護解除で回避しない |

通常版の確認にPC全体の完全サンドボックスを要求しない。一方、任意ファイル選択、TEMP、通知、外部Excel/Officeの履歴・設定等まで完全隔離できたとも報告しない。将来使用する実データは所有者本人のTaskPilotデータとして範囲を特定し、安全条件を確認する。無関係な個人データを収集しない。

以前のFirstUseIsolation不合格は、既存データを使わない旧初回受入方式での結果として保持する。今後の通常版は既定の保存先で所有者の既存データを引き継ぐため、保存先6つの不存在や任意DB指定機能を必須にしない。旧受入検査を改変して合格にすることもしない。

## 通常GUIを始めるための最小条件

1. Windows 10/11 x64、Windows PowerShell Desktop 5.1、.NET Framework 4.6以上（4.8推奨。既存ビルダーのRelease下限は393295）、通常権限で動作できること。必要DLL・Runtime・GUIアダプター・ImportExcel・Codec・schemaを同梱した、対象コミットと一致する通常版資材を用意する。必要な自動試験・固定依存/ハッシュ検査が成功していること。
2. 取得元・未署名EXE/DLL・外部スクリプトを、既存のOS保護/実行ポリシーのまま許可できること。有料証明書購入は前提にしないが、拒否を無視しない。Defender、SmartScreen、信頼設定、実行ポリシー、取得元情報は変更しない。
3. 実データに触れる前に対象範囲と手順を確認する。安全条件を確認できた後、所有者が新旧アプリ・エディター・同期等を終了し、`TaskPilot`、`TaskPilot4`、`TaskPilot4Logs`、`TaskPilot4LegacyBackups`等の存在するTaskPilot保存領域を**別の新規場所へ全体保管**する。active-store.json、全DB、設定、Backup、Export、ログ、空フォルダー、残っている回復副ファイルも保管し、一覧・サイズ・SHA256・構成を照合する。原本を移動・削除・初期化しない。このPCのTaskPilot保存領域の保管・照合は未実施であり、アプリのDB複製だけで完了と扱わない。
4. 保管用コピーから別の作業用コピーで形式・件数・ID・関連・工数・月次履歴・整合性・復元を確認する。CSV/JSONは既存の移行機能で新DBへ変換する。SQLiteの未知スキーマや回復副ファイルは勝手に変換・削除せず停止する。両形式がある場合は既存SQLiteを優先する現在の動作を維持し、自動的に両方を合算・再取り込みしない。
5. 完全保管とコピーでの照合、資材・対象PCの安全条件が確認された後にだけ、同じ通常EXEで既存データを引き継ぐGUI確認へ進む。原本を残した移行・起動前DB複製が成功しない場合は、通常の書き込み起動へ進まない。通知・Excel・保存・復元/再起動は実機で別に記録する。Excelファイル生成と外部Excel表示も分けて確認する。
6. 既存の起動・配布停止を守った本人限定の実施方法と、対象PCでの起動前確認結果を揃える。旧受入検査は専用パッケージを要求するため、通常版へそのまま流用したり、検査を外してREADYにしたりしない。

資材の基準は通常ビルダーの`FileHashes.json`と`BuildInfo.json`である。`TaskPilot.exe`と生成`.config`、`Runtime`、`Adapters`、`Modules/TaskPilot.Storage`（`System.Data.SQLite.dll`・`x64/SQLite.Interop.dll`等）、`Modules/ImportExcel`、ビルド済みCodec・Runtime DLL、`schema`、ライセンス/対応ソースを一式で扱う。EXEだけのコピーは使わず、全一覧は[通常版ビルド手順](../build/README.md)を参照する。Excelファイル生成にOffice本体は不要で、Excelアプリでの表示確認は別の前提である。

対象PC、完全保管、実データのコピー照合、通常EXEの実行は未確認なのでNOT_READYを維持する。ここではEXEダウンロード・起動・実データ接続コマンドを出さない。既存の合成自動試験は同じ共通コードを使うテストであり、別の開発版TaskPilotではない。

## 必要な作業と、今は不要な作業

必要なのは、共通コードのバックアップ前提・移行・復元の検証、同じ通常EXEのビルド、本人限定資材・対象Windows・完全保管とコピー照合の確認、その後の既存データでのGUI実測である。任意保存先指定、別GUI、開発専用EXEや新しい隔離/認可基盤は今回不要。通常版に必要なデータ保護は維持する。

LPAC完成、機能許可/COM権限の追加、私有プロファイルランチャー、新しい検証製品・認可基盤、有料証明書購入、VM/専用ユーザー新設、無関係な全試験の反復は現在の前提にしない。停止中の独立・受入・ローカル専用版は再開しない。

[LPACの保存先祖先検査失敗・COM終了タイムアウト](SAME-USER-CONFINEMENT-ja.md)と[元JSON証跡](../verification/same-user-confinement-20261129.json)は不合格/未解決のまま履歴として保持する。今回の方針変更で合格扱いにせず、通常版の実機合格とも混同しない。検査を省略したり、権限を広げたりして失敗を消さない。

## 今回の共通コード修正と結果

既存SQLiteは、原本を通常のSQLite接続で開く前に、`Backup/StartupBackup_（日時と識別子）.db`へ同一バイトの複製を作る。既存の復元APIでコピーだけを検証し、結果・元/先のSHA256・サイズを照合してからポインター作成と書き込み接続へ進む。バックアップ失敗、原本/コピーの変更、未対応ヘッダー/スキーマ、履歴ガード欠損、回復用副ファイル等は原本を残して停止する。起動ごとに新規複製を残し自動削除はしないため、容量が必要である。通常利用中の手動バックアップは既存のVACUUM INTO方式を維持する。

旧CSV/JSONは、内容の読み取り・検査用ロック取得の前に承諾を確認する。その後の結果/警告確認、全体バックアップ、新DBへの移行・照合は既存機能を使用する。保存先、スキーマ、SQLite provider、復元API、既存の起動拒否・公開停止は変更していない。

[Windows Server CI 46255531384](https://github.com/daiki0902-chiba/TaskPilot/actions/runs/46255531384)で通常8群、起動/復元23ケース（376検査）、公開停止12、ハンドル8、追加保存/復旧8、共通境界27ケースと80観測/40変更検査が合格。通常群内部の1項目はSKIP。通常EXEビルド1回、別製品0回、GUI起動・実データ接続・EXE/配布ZIP公開なし。[今回の証跡](../verification/single-product-startup-20261129.json)を参照。Linux補助は23件/375検査であり、どちらもWindows 10/11の実機GUI合格とは扱わない。

残るのは対象Windows・資材の取得元/ロード、実ファイル集合の完全保管、作業コピーでの照合、通知・Excel・GUI・再起動の実測である。DB複製は外置きファイルの全体保管を代替せず、協調ロックと最終ハッシュ確認は非協調の別プログラムによる検証後の変更を防げない。したがってNOT_READYを維持し、現段階で実データの接続・変換・GUI起動は行わない。

## 前回の通常版修正の結果（履歴）

[Windows Server CI 46230128225](https://github.com/daiki0902-chiba/TaskPilot/actions/runs/46230128225)は通常版8群、起動/復元15ケース（254検査）、公開停止12、ハンドル8、追加保存/復旧8、共通境界27ケースが合格。通常群内部の1項目はSKIPのままである。通常版内部ビルド1回、専用版0回、アプリ起動・EXE/配布ZIP公開なし。生成XLSXの自動照合は行ったが、実Excelアプリ表示とWindows 10/11 GUIは未検証。

最初のCIでは新規テストのハッシュ取得が開いたSQLiteファイルと共有違反になり、5ケースが実処理前に失敗した。接続を閉じた時点での前後ハッシュ取得に直して再試験した。照合項目や製品の共有権限は変更していない。失敗記録、修正コミット、Linux補助試験、成功したServer証跡は[今回の検証記録](../verification/normal-data-review-20261129.json)にまとめた。実データのバックアップ・移行・照合は実施していない。
