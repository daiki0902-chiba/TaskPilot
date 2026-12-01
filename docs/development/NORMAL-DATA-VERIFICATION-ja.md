# Windows 11で同じTaskPilotを改修・実機確認する

2026-12-01。所有者は、現在のTaskPilotデータが開発用テストデータであり、参照・編集・削除・追加・DB接続・構造変更・移行・必要な初期化を許可した。この許可はTaskPilotに限定する。他のアプリや個人ファイル、OSの保護設定は変更しない。

TaskPilotは`TaskPilot.ps1`から生成する**1種類の通常TaskPilot.exe**だけを開発する。VM・専用Windowsユーザー・LPAC・別GUI・開発専用EXEは不要。改修→必要な自動試験→同じ通常EXEのビルド→所有者のWindows 11でテストデータを操作→不具合修正、と進める。

**所有者のテストデータを使う実機確認は許可されている。** 過去の「実データへの接続禁止」「完全な隔離と別コピーでの全照合が終わるまでGUIも起動禁止」は現在の前提ではない。一般販売・一般向けEXE/ZIPの公開は引き続き停止し、Windows 11 GUIの結果は実測まで「未検証」とする。

## 今回の変更で解消する点と残す保護

| 項目 | 扱い |
| --- | --- |
| 既存データが存在するため実機確認できない | 解消。既定のTaskPilot保存先をそのまま使う |
| 旧CSV/JSONの読み取り前に別の承諾が必要 | 追加した読み取り確認を撤去。既存の移行内容・警告の確認は残す |
| 空ユーザー、VM、LPAC、任意保存先指定が必要 | 不要。新しいモードや隔離基盤は作らない |
| 全フォルダー保管と別コピー照合を毎回の起動許可にする | 撤去。大きな変更・初期化の前にはバックアップを取る。通常の移行/復元の保護は自動実行 |
| DBの識別、スキーマ、整合性、外部キー、履歴保護 | 維持。テストデータでも壊れた状態を正常とは扱わない |
| トランザクション、競合検出、二重起動、バックアップ・復元 | 維持 |
| DLL・依存のハッシュ、取得元、OSの実行許可 | 維持。ビルド入力の取得元情報はコピー/展開前にも確認する |
| Windows 11の実操作、通知、外部Excel | 所有者のPCで測定する。Server自動試験から合格に読み替えない |

このCloud作業環境はLinuxで、所有者のWindows PCや現在登録中のDBは接続されていない。ここではソース・合成データの自動試験・Windows Server CIを扱い、実機操作は以下を所有者のPCで行う。既存データをGitHubへアップロードする必要はない。

## 1. ソースを開く

Windows 11 x64で、スタートから**Windows PowerShell**を開く。管理者起動は不要。PowerShell Desktop 5.1 x64と.NET Framework 4.6以上（4.8推奨）を使う。Python・SQLite・ImportExcelの手動インストールは不要。

対象はDraft PR #1の`development/sqlite-commercial-20261116`ブランチ一式。STEP3の単独ファイルや過去のZIPを混ぜない。既にこのブランチのソースがある場合は、そのフォルダーを開く。

Git for Windowsを使用できる場合、新しいフォルダーへの取得例:

```powershell
Set-Location $env:USERPROFILE
$tpSourceFolder = 'TaskPilot-source-' + [guid]::NewGuid().ToString('N')
git clone --branch development/sqlite-commercial-20261116 --single-branch `
    https://github.com/daiki0902-chiba/TaskPilot.git $tpSourceFolder
if ($LASTEXITCODE -ne 0) { throw 'ソース取得に失敗しました。' }
Set-Location $tpSourceFolder
git rev-parse HEAD
```

Gitがない場合は、承認した方法で取得した同ブランチのソース一式を使う。ダウンロード由来のスクリプト/DLLが拒否されたら停止し、エラーを報告する。取得元情報の削除、Unblock-File、実行ポリシー変更、Defender/SmartScreen/信頼ストア変更で通過させない。取得元のチェックは破損検知や発行者認証の代替ではなく、信頼するソース・固定依存と合わせて使う。

## 2. 初回の自動試験と通常EXEのビルド

ソースのルートで以下をまとめて実行する。新規のTaskPilotビルド作業フォルダーだけを作り、既存のアプリ/データ/依存キャッシュを上書きしない。出力先をOneDrive・ネットワーク共有・既存データフォルダーに変更しない。

```powershell
$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSEdition -ne 'Desktop' -or
    $PSVersionTable.PSVersion.Major -ne 5 -or
    $PSVersionTable.PSVersion.Minor -ne 1 -or
    -not [Environment]::Is64BitProcess) {
    throw '64ビットのWindows PowerShell 5.1で実行してください。'
}
$tpWork = Join-Path (Split-Path $PWD.Path -Parent) ('TaskPilotBuild_' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $tpWork
$tpDeps = Join-Path $tpWork 'Dependencies'
$tpPrepared = .\tools\Get-TaskPilotBuildDependencies.ps1 -DestinationRoot $tpDeps
if (-not $tpPrepared.Verified) { throw '依存ファイルの確認に失敗しました。' }
powershell.exe -NoProfile -NonInteractive -File .\Test-TaskPilotCommercial.ps1 -DependencyRoot $tpDeps
if ($LASTEXITCODE -ne 0) { throw '自動試験が失敗しました。ここで停止します。' }
$tpBuildOutputs = @(.\tools\Build-TaskPilot.ps1 -Version '0.4.0.2' `
    -DependencyRoot $tpDeps -OutputRoot (Join-Path $tpWork 'Build'))
$tpBuild = @($tpBuildOutputs | Where-Object { $null -ne $_.PSObject.Properties['ReleaseRoot'] })
if ($tpBuild.Count -ne 1 -or -not $tpBuild[0].ExecutableGenerated) {
    throw '通常EXEの生成結果を確認できません。'
}
$tpExe = Join-Path $tpBuild[0].ReleaseRoot 'TaskPilot\TaskPilot.exe'
Write-Host ('通常EXE: ' + $tpExe)
```

初回は全8群を実行し、失敗・SKIPを区別する。以後は変更範囲に応じて既存の`-Suite`を選ぶ。同じソースの試験を目的なく繰り返さない。依存を再利用するときも固定ハッシュの検査はビルダーが行う。`tools/Invoke-TaskPilotWindowsVerification.ps1`はCI専用なのでPC上では使わない。

未署名でビルドできる構成だが、OSが起動を許可する保証ではない。警告・ウイルス対策の検知・ロード拒否が出たら停止する。ローカルビルドは本人の実機確認用であり、EXE/ZIPを一般公開しない。

## 3. 起動して既存のテストデータを確認する

旧TaskPilotや別のTaskPilotを終了する。大きな変更、初期化、手動の構造変更を予定する場合は、その前にTaskPilotのデータをバックアップして場所を控える。初回に残しておきたいテストデータがある場合もバックアップを推奨する。別コピーの準備を毎回の通常起動条件にはしない。

同じPowerShellウィンドウでビルドを終えたら、次で**生成した通常EXEを引数なし**で起動する:

```powershell
Start-Process -FilePath $tpExe -WorkingDirectory ([IO.Path]::GetDirectoryName($tpExe))
```

次回以降は表示された場所のTaskPilot.exeをダブルクリックできる。EXEと同梱フォルダーは一式で保管し、EXEだけを移動しない。`-TestMode`や旧受入入口は使わない。

- 既存SQLiteがあれば、そのDBを使う。現在の起動前保護は、閉じた単独DBを`Backup/StartupBackup_*.db`へ複製して検証してから開く。
- 旧CSV/JSONだけの場合は検査結果を表示する。内容と警告を確認して引き継ぎを承諾すると、旧保存先全体をバックアップし、新DBへ変換・照合する。元ファイルは残す。
- SQLiteと旧CSV/JSONが両方ある場合、現在はSQLiteを優先する。自動マージや重複取り込みは行わない。想定したデータと違う場合は、その画面と保存先情報を報告する。
- 壊れたDB、未知スキーマ、回復用`-journal/-wal/-shm`、リンク、使用中のロック、バックアップ失敗では停止する。特に現在の起動前保護はWAL回復を行わない。副ファイルを削除して起動させず、バックアップを残して原因を確認する。

## 4. 最初に確認する項目

| 操作 | 確認すること |
| --- | --- |
| 起動・再起動 | 既存のテストタスクが表示され、終了後も保持される |
| タスク・サブタスク | 追加、編集、状態変更、削除、検索、進捗が反映される |
| 工数 | 日別記録と完了実績が別に保存され、0.01時間を保持する |
| 定期・月次 | 定期タスクが重複生成されず、月次確定値と修正履歴が保持される |
| 通知 | 設定した内容をアプリ起動中に表示し、履歴・既読が保持される |
| Excel | XLSX/グラフが生成される。外部Excelでの表示は生成とは別に結果を書く |
| バックアップ・復元 | 手動バックアップ後、値を変えて復元し、新DBに戻る。旧DBと復元前バックアップが残る |

初期化や構造変更は許可されているが、必要な不具合調査・実装がある場合に行う。今回、所有者のPCの初期化や構造変更は実施していない。TaskPilot以外のフォルダーを操作対象にしない。

## 5. エラー報告と次の改修

操作、期待した結果、実際の結果、表示エラー、Windowsのバージョン、ソースコミット/BuildIdを記録する。必要な画面とTaskPilotの該当エラー行を報告すればよい。DB全体、他アプリのログ、プロファイル全体の提出は不要。通常ログは`%LOCALAPPDATA%\TaskPilot4Logs`。

大きな変更前の保管対象は、存在する`TaskPilot`、`TaskPilot4`、`TaskPilot4Logs`、`TaskPilot4LegacyBackups`。アプリを終了して別の新規場所へコピーし、DB・設定・ポインター・Backup・Export・回復副ファイルを含めて保管する。SQLiteスナップショットと全フォルダー保管の範囲は異なる。復元は新DBへ行い、元DBを残す現在の機能を使用する。

LPACや旧FirstUseの不合格、以前のNOT_READY記録は履歴として保持する。今回の許可変更で過去の試験を合格にせず、今後の所有者テストの許可と、一般販売の合否を分けて管理する。

## 今回の検証結果

[Windows Server CI 46577300189](https://github.com/daiki0902-chiba/TaskPilot/actions/runs/46577300189)で通常8群、起動/復元23件（393検査）、配布214検査、公開停止12、ハンドル8、追加保存/復旧8、共通境界27件（80観測/40変更検査）が合格。通常群内部の1項目はSKIP。同じ通常EXEビルド1回、別製品0回。Windows取得元検査はネイティブ環境で実行済み。CIはGUIを起動せず、所有者の登録データにも接続していない。

新規テストのWindows専用ロック作成と前ケースの異常データ使い回しによる2回の失敗も、修正とともに[証跡](../verification/owner-test-cycle-20261201.json)へ保存した。検査を削除・無効化して合格にはしていない。Linux補助は起動23件/392検査と配布181検査が合格し、Windows取得元検査は未実行として区別している。
