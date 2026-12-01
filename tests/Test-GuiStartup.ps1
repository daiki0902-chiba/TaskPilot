#requires -Version 5.1
[CmdletBinding()]param([string]$TestProviderAssembly)
# Headless: this test never calls Initialize-TPGuiApplication, any dialog or WinForms.
$ErrorActionPreference='Stop'
Set-StrictMode -Version 2
$script:TPStorageModule=Import-Module (Join-Path $PSScriptRoot '../Modules/TaskPilot.Storage/TaskPilot.Storage.psm1') -Force -PassThru
. (Join-Path $PSScriptRoot '../Adapters/TaskPilot.GuiStartup.ps1')
. (Join-Path $PSScriptRoot 'MigrationDomainFixture.ps1')
$providerArgs=@{};if($TestProviderAssembly){$providerArgs.TestProviderAssembly=$TestProviderAssembly}
$startupTestRoot=Join-Path ([IO.Path]::GetTempPath()) ('TaskPilotStartup_'+[guid]::NewGuid().ToString('N'))
$null=New-Item -ItemType Directory -Path $startupTestRoot
$script:startupPassed=0;$script:startupFailed=0;$script:startupChecks=0;$script:startupSkips=0
function Check-Startup($Condition,[string]$Message){$script:startupChecks++;if(-not$Condition){throw $Message}}
function Reject-Startup([scriptblock]$Action,[string]$Message,[string]$ExpectedError=''){$rejected=$false;try{$null=&$Action}catch{$rejected=$true;if($ExpectedError-and$_.Exception.Message-notmatch$ExpectedError){throw}};Check-Startup $rejected $Message}
function Case-Startup([string]$Name,[scriptblock]$Action){try{&$Action;$script:startupPassed++;Write-Output ('PASS: '+$Name)}catch{$script:startupFailed++;Write-Output ('FAIL: '+$Name+' : '+$_.Exception.Message);Write-Output $_.ScriptStackTrace}}
function New-StartupCase([switch]$Empty){
    $root=Join-Path $startupTestRoot ([guid]::NewGuid().ToString('N'));$null=New-Item -ItemType Directory -Path $root
    $f=[pscustomobject]@{Root=$root;Database=(Join-Path $root 'TaskPilot.db');Pointer=(Join-Path $root 'active-store.json')}
    if(-not$Empty){
        $null=New-TaskPilotDatabase -DatabasePath $f.Database @providerArgs
        $s=Open-TaskPilotStore -DatabasePath $f.Database @providerArgs
        try{$null=Add-TaskPilotTask -Store $s -Title '消してはいけない既存タスク' -RegisteredOn '2026-11-16'}finally{Close-TaskPilotStore $s}
    }
    return $f
}
function Write-StartupPointer([string]$Path,[string]$Text){[IO.File]::WriteAllText($Path,$Text,[Text.UTF8Encoding]::new($false))}
function Check-StartupNoStages([string]$Root){Check-Startup (@(Get-ChildItem -LiteralPath $Root -Filter 'active-store.json.*.tmp' -Force).Count-eq0) 'A pointer stage was left behind.'}
function New-StartupSnapshotCase([switch]$FullPayload){
    $f=New-StartupCase -Empty:$FullPayload
    $backup=Join-Path $f.Root 'Backup';$null=[IO.Directory]::CreateDirectory($backup)
    $f|Add-Member -NotePropertyName Backup -NotePropertyValue $backup
    if($FullPayload){
        $legacy=Join-Path $startupTestRoot ('legacy_'+[guid]::NewGuid().ToString('N'))
        $null=[IO.Directory]::CreateDirectory((Join-Path $legacy 'Data'))
        foreach($entry in (New-MigrationDomainFixture).GetEnumerator()){
            [IO.File]::WriteAllText((Join-Path $legacy $entry.Key),$entry.Value,[Text.UTF8Encoding]::new($true))
        }
        $inspection=Test-TaskPilotLegacyData -SourceRoot $legacy
        $legacyBackup=Join-Path $startupTestRoot ('legacy_backup_'+[guid]::NewGuid().ToString('N'))
        $null=Import-TaskPilotLegacyData -SourceRoot $legacy -DatabasePath $f.Database -BackupRoot $legacyBackup -ExpectedManifestSha256 $inspection.ManifestSha256 -Apply -AcknowledgeWarnings @providerArgs
    }
    return $f
}
function Reset-StartupSnapshotTrace($Fixture){
    $script:startupSnapshotSource=$Fixture.Database
    $script:startupSnapshotFault='';$script:startupSnapshotResult=$null
    $script:startupSnapshotEvents=New-Object 'Collections.Generic.List[string]'
}
function Check-StartupSnapshotFailure($Fixture,[string]$OriginalHash,[string]$PointerHash){
    Check-Startup ($script:startupSnapshotEvents-notcontains'writable-open'-and$script:startupSnapshotEvents-notcontains'pointer-read') 'A failed startup snapshot reached the original SQLite provider or pointer publication.'
    Check-Startup ((Get-FileHash -LiteralPath $Fixture.Database -Algorithm SHA256).Hash-ceq$OriginalHash) 'Failed startup changed the original database bytes.'
    if($PointerHash){Check-Startup ((Get-FileHash -LiteralPath $Fixture.Pointer -Algorithm SHA256).Hash-ceq$PointerHash) 'Failed startup changed the active pointer.'}
    else{Check-Startup (-not[IO.File]::Exists($Fixture.Pointer)) 'Failed startup created an active pointer.'}
    Check-StartupNoStages $Fixture.Root
}
function Try-StartupLink([string]$Path,[string]$Target){
    try{$null=New-Item -ItemType SymbolicLink -Path $Path -Target $Target -ErrorAction Stop;return $true}
    catch{$script:startupSkips++;Write-Host 'SKIP: creating a symbolic link requires unavailable platform privileges.';return $false}
}
function Check-StartupRestorePaused {
    Check-Startup ($script:NotificationBusy-and-not$script:NotificationTimer.Enabled-and-not$script:form.Enabled) 'Restore did not pause notifications, timer and mutating UI.'
}
function New-StartupRestoreCase {
    $script:startupRestoreFault=''
    $script:startupRestoreOldStore=$null
    $f=New-StartupCase
    Set-TPGuiActiveDatabasePath -StoreRoot $f.Root -DatabasePath $f.Database @providerArgs
    $script:Root=$f.Root;$script:BackupDir=Join-Path $f.Root 'Backup'
    $null=[IO.Directory]::CreateDirectory($script:BackupDir)
    $script:startupRestoreSource=Join-Path $script:BackupDir 'selected.db'
    $sourceStore=Open-TaskPilotStore -DatabasePath $f.Database @providerArgs
    try{$null=New-TaskPilotDatabaseBackup -Store $sourceStore -DestinationPath $script:startupRestoreSource}finally{Close-TaskPilotStore $sourceStore}
    # Hash the exclusively owned fixture while every SQLite connection is
    # closed. Get-FileHash read sharing conflicts with native SQLite writers.
    $f|Add-Member -NotePropertyName OriginalDatabaseSha256 -NotePropertyValue ((Get-FileHash -LiteralPath $f.Database -Algorithm SHA256).Hash)
    $script:TPGuiStore=Open-TaskPilotStore -DatabasePath $f.Database @providerArgs
    $script:startupRestoreOldStore=$script:TPGuiStore
    $script:TPAppLock=New-Object IO.MemoryStream;$script:TPLegacyLock=New-Object IO.MemoryStream
    $script:NotificationBusy=$false
    $script:startupRestoreFault='';$script:startupRestoreEvents=New-Object 'Collections.Generic.List[string]'
    $script:NotificationTimer=[pscustomobject]@{Enabled=$true}
    $script:NotificationTimer|Add-Member ScriptMethod Stop {$this.Enabled=$false}
    $script:NotificationTimer|Add-Member ScriptMethod Start {$this.Enabled=$true;$script:startupRestoreEvents.Add('timer-start')}
    $script:form=[pscustomobject]@{Enabled=$true;IsDisposed=$false}
    $script:form|Add-Member ScriptMethod Close {
        Check-StartupRestorePaused
        $script:startupRestoreEvents.Add('close')
        if($script:startupRestoreFault-eq'form-close'){throw 'Synthetic form close failure'}
        if($script:startupRestoreFault-ne'form-cancel'){$this.IsDisposed=$true}
    }
    $script:form|Add-Member ScriptMethod Dispose {$script:startupRestoreEvents.Add('dispose');$this.IsDisposed=$true}
    return $f
}
function Check-StartupRestoreStopped($Fixture,[string]$OldHash,[string]$SourceHash){
    Check-StartupRestorePaused
    Check-Startup ($script:startupRestoreOldStore.Closed-and$null-eq$script:TPGuiStore) 'Published restore retained the old active Store.'
    Reject-Startup {Add-TaskPilotTask -Store $script:startupRestoreOldStore -Title 'Stale notification write' -RegisteredOn '2026-11-16'} 'A queued callback wrote through its old Store reference.'
    Check-Startup ($script:form.IsDisposed-and$script:startupRestoreEvents.Contains('close')) 'Published restore failed to request and complete form shutdown.'
    Check-Startup (-not$script:startupRestoreEvents.Contains('timer-start')) 'Published restore resumed the old timer.'
    Check-Startup ($script:TPAppLock.CanRead-and$script:TPLegacyLock.CanRead) 'Restore released process locks before normal application cleanup.'
    Check-Startup ((Get-FileHash -LiteralPath $Fixture.Database -Algorithm SHA256).Hash-ceq$OldHash) 'Restore changed or deleted the previous database.'
    Check-Startup ((Get-FileHash -LiteralPath $script:startupRestoreSource -Algorithm SHA256).Hash-ceq$SourceHash) 'Restore changed the selected backup.'
    Check-Startup (@(Get-ChildItem -LiteralPath $script:BackupDir -Filter '*.db' -File).Count-eq2) 'Restore failed to retain the selected and pre-restore backups.'
}
try{
    Case-Startup 'A missing pointer never creates or guesses an empty database' {
        $f=New-StartupCase -Empty
        Reject-Startup {Get-TPGuiActiveDatabasePath -StoreRoot $f.Root} 'An empty root was silently treated as an existing active store.'
        Check-Startup (-not[IO.File]::Exists($f.Database)) 'Reading a missing pointer created a database.'
        $new=Get-TPGuiActiveDatabasePath -StoreRoot $f.Root -AllowUninitialized
        Check-Startup ($new-ceq$f.Database -and -not[IO.File]::Exists($new)) 'Explicit first-run discovery must only return a new path.'
        $null=New-Item -ItemType Directory -Path (Join-Path $f.Root 'EmptySubdirectory')
        Check-Startup ((Get-TPGuiActiveDatabasePath -StoreRoot $f.Root -AllowUninitialized)-ceq$f.Database) 'Empty directories should not prevent first-run discovery.'
        [IO.File]::WriteAllText((Join-Path $f.Root 'prior-user-state.txt'),'Keep this state')
        Reject-Startup {Get-TPGuiActiveDatabasePath -StoreRoot $f.Root -AllowUninitialized} 'A root with previous state was silently reinitialized.'
        Check-Startup (-not[IO.File]::Exists($f.Database)) 'Prior state was replaced by an empty database.'
        Reject-Startup {Get-TPGuiActiveDatabasePath -StoreRoot (Join-Path $f.Root 'MissingRoot') -AllowUninitialized} 'Missing store root was silently created.'
    }
    Case-Startup 'Atomic pointer replacement retains both databases and the prior pointer' {
        $f=New-StartupCase;$oldHash=(Get-FileHash -LiteralPath $f.Database -Algorithm SHA256).Hash
        Check-Startup ((Get-TPGuiActiveDatabasePath -StoreRoot $f.Root)-ceq$f.Database) 'Single fixed-name pre-pointer DB must remain compatible.'
        Set-TPGuiActiveDatabasePath -StoreRoot $f.Root -DatabasePath $f.Database @providerArgs
        Check-Startup ((Get-TPGuiActiveDatabasePath -StoreRoot $f.Root)-ceq$f.Database) 'Initial pointer was not readable.'
        $oldPointerHash=(Get-FileHash -LiteralPath $f.Pointer -Algorithm SHA256).Hash
        $next=Join-Path $f.Root ('TaskPilot_restored_'+[guid]::NewGuid().ToString('N')+'.db')
        $null=Restore-TaskPilotDatabase -BackupPath $f.Database -DatabasePath $next @providerArgs
        $newHash=(Get-FileHash -LiteralPath $next -Algorithm SHA256).Hash
        Set-TPGuiActiveDatabasePath -StoreRoot $f.Root -DatabasePath $next @providerArgs
        Check-Startup ((Get-TPGuiActiveDatabasePath -StoreRoot $f.Root)-ceq$next) 'Pointer did not select the new verified database.'
        $previous=@(Get-ChildItem -LiteralPath $f.Root -Filter 'active-store.json.previous.*' -File)
        Check-Startup ($previous.Count-eq1 -and (Get-FileHash -LiteralPath $previous[0].FullName -Algorithm SHA256).Hash-ceq$oldPointerHash) 'Previous pointer was not retained exactly.'
        Check-Startup ((Get-FileHash -LiteralPath $f.Database -Algorithm SHA256).Hash-ceq$oldHash) 'Pointer switch changed the old database.'
        Check-Startup ((Get-FileHash -LiteralPath $next -Algorithm SHA256).Hash-ceq$newHash) 'Pointer switch changed the new database.'
        [IO.File]::Delete($f.Pointer)
        Reject-Startup {Get-TPGuiActiveDatabasePath -StoreRoot $f.Root -AllowUninitialized} 'Deleted pointer guessed an older default DB despite restored candidates.'
        Check-Startup ([IO.File]::Exists($f.Database)-and[IO.File]::Exists($next)) 'Missing-pointer failure deleted a database.'
        Check-StartupNoStages $f.Root
    }
    Case-Startup 'Malformed UTF8, duplicate JSON fields and unsupported pointer formats fail closed' {
        $f=New-StartupCase;$hash=(Get-FileHash -LiteralPath $f.Database -Algorithm SHA256).Hash
        $invalid=@(
            '', 'null', '[]', '42', '{',
            '{"format":1,"file":"TaskPilot.db","file":"TaskPilot_missing.db"}',
            '{"format":1,"file":"TaskPilot.db","\u0066ile":"TaskPilot_missing.db"}',
            '{"format":"1","file":"TaskPilot.db"}',
            '{"format":1.0,"file":"TaskPilot.db"}',
            '{"format":2,"file":"TaskPilot.db"}',
            '{"format":1,"File":"TaskPilot.db"}',
            '{"format":1,"file":"TaskPilot.db","unexpected":true}'
        )
        foreach($text in $invalid){
            Write-StartupPointer $f.Pointer $text
            $pointerHash=(Get-FileHash -LiteralPath $f.Pointer -Algorithm SHA256).Hash
            Reject-Startup {Get-TPGuiActiveDatabasePath -StoreRoot $f.Root -AllowUninitialized} 'Malformed pointer was accepted or fell back to the default.'
            Check-Startup ((Get-FileHash -LiteralPath $f.Pointer -Algorithm SHA256).Hash-ceq$pointerHash) 'Inspection changed malformed pointer bytes.'
        }
        [IO.File]::WriteAllBytes($f.Pointer,[byte[]]@(0x7b,0x22,0xc3,0x28,0x22,0x3a,0x31,0x7d))
        Reject-Startup {Get-TPGuiActiveDatabasePath -StoreRoot $f.Root} 'Invalid UTF8 was replaced silently.'
        [IO.File]::WriteAllBytes($f.Pointer,(New-Object byte[] 4097))
        Reject-Startup {Get-TPGuiActiveDatabasePath -StoreRoot $f.Root} 'An oversized pointer was read as a valid format.'
        Check-Startup ((Get-FileHash -LiteralPath $f.Database -Algorithm SHA256).Hash-ceq$hash) 'Bad pointer validation changed existing data.'
        Check-StartupNoStages $f.Root
    }
    Case-Startup 'Pointer file names reject traversal and missing DBs without fallback' {
        $f=New-StartupCase
        foreach($leaf in @('../TaskPilot.db','sub/TaskPilot.db','TaskPilot.db/../TaskPilot.db','TaskPilot.db:stream','C:\TaskPilot.db','/TaskPilot.db','other.db','TaskPilot_missing.db')){
            $json=[ordered]@{format=1;file=$leaf}|ConvertTo-Json
            Write-StartupPointer $f.Pointer $json
            Reject-Startup {Get-TPGuiActiveDatabasePath -StoreRoot $f.Root -AllowUninitialized} ('Invalid or missing active database was accepted: '+$leaf)
        }
        $outside=New-StartupCase
        Reject-Startup {Set-TPGuiActiveDatabasePath -StoreRoot $f.Root -DatabasePath $outside.Database @providerArgs} 'A pointer escaped its store root.'
        Check-Startup (@(Get-ChildItem -LiteralPath $f.Root -Filter '*.db' -File).Count-eq1) 'A missing pointer target was silently created.'
    }
    Case-Startup 'Unsupported DB schema cannot replace a valid pointer or fall back to another DB' {
        $f=New-StartupCase
        Set-TPGuiActiveDatabasePath -StoreRoot $f.Root -DatabasePath $f.Database @providerArgs
        $pointerHash=(Get-FileHash -LiteralPath $f.Pointer -Algorithm SHA256).Hash
        $future=Join-Path $f.Root 'TaskPilot_future.db';$null=New-TaskPilotDatabase -DatabasePath $future @providerArgs
        $s=Open-TaskPilotStore -DatabasePath $future @providerArgs
        try{& $script:TPStorageModule {param($store) $null=Invoke-TPSql $store 'PRAGMA user_version=49999' -Mode NonQuery} $s}finally{Close-TaskPilotStore $s}
        $futureHash=(Get-FileHash -LiteralPath $future -Algorithm SHA256).Hash
        Reject-Startup {Set-TPGuiActiveDatabasePath -StoreRoot $f.Root -DatabasePath $future @providerArgs} 'Unknown schema became the active pointer.'
        Check-Startup ((Get-FileHash -LiteralPath $f.Pointer -Algorithm SHA256).Hash-ceq$pointerHash) 'Failed switch changed a valid pointer.'
        Check-Startup ((Get-TPGuiActiveDatabasePath -StoreRoot $f.Root)-ceq$f.Database) 'Failed switch changed the selected database.'
        Write-StartupPointer $f.Pointer '{"format":1,"file":"TaskPilot_future.db"}'
        Reject-Startup {Get-TPGuiActiveDatabasePath -StoreRoot $f.Root} 'Reading an unsupported active DB fell back to the default.'
        Check-Startup ((Get-FileHash -LiteralPath $future -Algorithm SHA256).Hash-ceq$futureHash) 'Unknown-schema inspection changed source bytes.'
        Check-StartupNoStages $f.Root
    }
    Case-Startup 'Store root, active pointer and DB links are rejected before reading or switching' {
        $f=New-StartupCase;$outside=Join-Path $startupTestRoot ('outside_'+[guid]::NewGuid().ToString('N')+'.json')
        Write-StartupPointer $outside '{"format":1,"file":"TaskPilot.db"}'
        $outsideHash=(Get-FileHash -LiteralPath $outside -Algorithm SHA256).Hash
        if(Try-StartupLink $f.Pointer $outside){
            Reject-Startup {Get-TPGuiActiveDatabasePath -StoreRoot $f.Root} 'A symlink pointer was read.'
            Reject-Startup {Set-TPGuiActiveDatabasePath -StoreRoot $f.Root -DatabasePath $f.Database @providerArgs} 'A symlink pointer was replaced.'
            Check-Startup ((Get-FileHash -LiteralPath $outside -Algorithm SHA256).Hash-ceq$outsideHash) 'External pointer target was changed.'
            [IO.File]::Delete($f.Pointer)
        }
        $linkedRoot=Join-Path $startupTestRoot ('RootLink_'+[guid]::NewGuid().ToString('N'))
        if(Try-StartupLink $linkedRoot $f.Root){
            Reject-Startup {Get-TPGuiActiveDatabasePath -StoreRoot $linkedRoot} 'A symlink store root was read.'
            Reject-Startup {Set-TPGuiActiveDatabasePath -StoreRoot $linkedRoot -DatabasePath (Join-Path $linkedRoot 'TaskPilot.db') @providerArgs} 'A symlink store root was changed.'
            [IO.Directory]::Delete($linkedRoot)
        }
        $linked=New-StartupCase -Empty
        if(Try-StartupLink $linked.Database $f.Database){
            Reject-Startup {Get-TPGuiActiveDatabasePath -StoreRoot $linked.Root} 'A symlink active DB was selected.'
            Reject-Startup {Set-TPGuiActiveDatabasePath -StoreRoot $linked.Root -DatabasePath $linked.Database @providerArgs} 'A symlink DB became active.'
            [IO.File]::Delete($linked.Database)
        }
        $legacyLocal=[Environment]::GetFolderPath('LocalApplicationData')
        if($legacyLocal){Reject-Startup {Get-TPGuiValidatedStartupPath (Join-Path $legacyLocal 'TaskPilot/TaskPilot.db')} 'The original LocalAppData TaskPilot path guard was bypassed.'}
    }
    Case-Startup 'Existing active stores require schema tables, history guards and the migration ledger' {
        foreach($damage in @('DROP TRIGGER monthly_revision_no_update','DROP TABLE notification_history','DELETE FROM schema_migrations')){
            $f=New-StartupCase
            Set-TPGuiActiveDatabasePath -StoreRoot $f.Root -DatabasePath $f.Database @providerArgs
            $s=Open-TaskPilotStore -DatabasePath $f.Database @providerArgs
            try{
                $script:TPGuiStore=$s
                Assert-TPGuiStoreIntegrity
                & $script:TPStorageModule {param($store,$sql) $null=Invoke-TPSql $store $sql -Mode NonQuery} $s $damage
            }finally{Close-TPGuiApplication}
            $databaseHash=(Get-FileHash -LiteralPath $f.Database -Algorithm SHA256).Hash
            $pointerHash=(Get-FileHash -LiteralPath $f.Pointer -Algorithm SHA256).Hash
            $script:TPGuiStore=Open-TaskPilotStore -DatabasePath (Get-TPGuiActiveDatabasePath -StoreRoot $f.Root) @providerArgs
            try{
                $sqliteIntegrity=& $script:TPStorageModule {param($store) Invoke-TPSql $store 'PRAGMA integrity_check' -Mode Scalar} $script:TPGuiStore
                Check-Startup ($sqliteIntegrity-ceq'ok') 'Fixture must retain a valid SQLite file despite its incomplete app schema.'
                Reject-Startup {Assert-TPGuiStoreIntegrity} ('An existing active store bypassed required app structure validation: '+$damage)
            }finally{Close-TPGuiApplication}
            Check-Startup ((Get-FileHash -LiteralPath $f.Database -Algorithm SHA256).Hash-ceq$databaseHash) 'Failed startup validation modified existing database bytes.'
            Check-Startup ((Get-FileHash -LiteralPath $f.Pointer -Algorithm SHA256).Hash-ceq$pointerHash) 'Failed startup validation changed the active pointer.'
            Check-StartupNoStages $f.Root
        }
    }
    Case-Startup 'Retained diagnostics and migration backups do not block initialization retry' {
        $f=New-StartupCase -Empty
        $diagnostics=Join-Path $startupTestRoot ('Diagnostics_'+[guid]::NewGuid().ToString('N'))
        $backupParent=Join-Path $startupTestRoot ('LegacyBackups_'+[guid]::NewGuid().ToString('N'))
        $null=[IO.Directory]::CreateDirectory($diagnostics)
        $null=[IO.Directory]::CreateDirectory((Join-Path $backupParent 'LegacyBackup_partial/Data'))
        [IO.File]::WriteAllText((Join-Path $diagnostics 'MigrationInspection_test.json'),'{}')
        [IO.File]::WriteAllText((Join-Path $diagnostics 'errors.log'),'Synthetic cancelled migration')
        [IO.File]::WriteAllText((Join-Path $backupParent 'LegacyBackup_partial/Data/TaskList.csv'),'retained backup bytes')
        $before=(Get-FileHash -LiteralPath (Join-Path $backupParent 'LegacyBackup_partial/Data/TaskList.csv')).Hash
        Check-Startup ((Get-TPGuiActiveDatabasePath -StoreRoot $f.Root -AllowUninitialized)-ceq$f.Database) 'External migration evidence blocked an otherwise empty new DB root.'
        Check-Startup (-not[IO.File]::Exists($f.Database)) 'Retry discovery created an empty database.'
        Check-Startup ((Get-FileHash -LiteralPath (Join-Path $backupParent 'LegacyBackup_partial/Data/TaskList.csv')).Hash-ceq$before) 'Retry discovery changed the retained backup.'
        [IO.File]::WriteAllText((Join-Path $f.Root 'unknown-data.json'),'preserve')
        Reject-Startup {Get-TPGuiActiveDatabasePath -StoreRoot $f.Root -AllowUninitialized} 'Actual state inside the DB root must still block empty initialization.'
    }
    Case-Startup 'Cleanup is safe before initialization and releases partial stores and locks' {
        foreach($name in @('TPGuiStore','TPAppLock','TPLegacyLock')){Remove-Variable -Name $name -Scope Script -ErrorAction SilentlyContinue}
        Close-TPGuiApplication
        Close-TPGuiApplication
        Check-Startup ($null-eq$script:TPGuiStore -and $null-eq$script:TPAppLock -and $null-eq$script:TPLegacyLock) 'Cleanup did not initialize safe empty globals.'
        $f=New-StartupCase;$s=Open-TaskPilotStore -DatabasePath $f.Database @providerArgs
        $appLock=New-Object IO.MemoryStream;$legacyLock=New-Object IO.MemoryStream
        $script:TPGuiStore=$s;$script:TPAppLock=$appLock;$script:TPLegacyLock=$legacyLock
        Close-TPGuiApplication
        Check-Startup ($s.Closed -and -not$appLock.CanRead -and -not$legacyLock.CanRead) 'Partial initialization resources were not closed.'
        Close-TPGuiApplication
    }
    # These wrappers trace only the public original-file open. The storage
    # module still performs real copy, hashing and private-stage validation.
    $startupOriginalOpen=(Get-Command Open-TaskPilotStore).ScriptBlock
    $startupOriginalRestore=(Get-Command Restore-TaskPilotDatabase).ScriptBlock
    try{
        function Open-TaskPilotStore {
            param([string]$DatabasePath,[switch]$ReadOnly,[string]$TestProviderAssembly)
            if($DatabasePath-ceq$script:startupSnapshotSource){
                if($ReadOnly){$script:startupSnapshotEvents.Add('pointer-read')}
                else{
                    Check-Startup ($null-ne$script:startupSnapshotResult-and$script:startupSnapshotResult.Verified) 'Original was opened writable before a verified snapshot.'
                    Check-Startup ((Get-FileHash -LiteralPath $script:startupSnapshotResult.DatabasePath -Algorithm SHA256).Hash.ToLowerInvariant()-ceq$script:startupSnapshotResult.Sha256) 'Original was opened writable without retained snapshot bytes.'
                    $script:startupSnapshotEvents.Add('writable-open')
                }
            }
            $arguments=@{};foreach($key in $PSBoundParameters.Keys){$arguments[$key]=$PSBoundParameters[$key]}
            & $script:TPStorageModule {param($a) Open-TaskPilotStore @a} $arguments
        }
        function Restore-TaskPilotDatabase {
            param([string]$BackupPath,[string]$DatabasePath,[string]$TestProviderAssembly)
            $script:startupSnapshotEvents.Add('snapshot')
            if($script:startupSnapshotFault-eq'copy'){throw [IO.IOException]::new('Synthetic startup snapshot copy failure')}
            $arguments=@{};foreach($key in $PSBoundParameters.Keys){$arguments[$key]=$PSBoundParameters[$key]}
            $result=& $script:TPStorageModule {param($a) Restore-TaskPilotDatabase @a} $arguments
            $script:startupSnapshotResult=$result
            switch($script:startupSnapshotFault){
                'unverified'{$result.Verified=$false}
                'metadata-hash'{$result.Sha256=('0'*64)}
                'snapshot-changed'{[IO.File]::AppendAllText($DatabasePath,'Synthetic changed copy')}
                'source-changed'{[IO.File]::AppendAllText($BackupPath,'Synthetic external source change')}
            }
            return $result
        }
        Case-Startup 'Ordinary existing startup retains the entire cold database before pointer creation and writable open' {
            $f=New-StartupSnapshotCase -FullPayload
            $before=(Get-FileHash -LiteralPath $f.Database -Algorithm SHA256).Hash
            Reset-StartupSnapshotTrace $f
            $s=Open-TPGuiExistingDatabaseForStartup -StoreRoot $f.Root -DatabasePath $f.Database -BackupDirectory $f.Backup @providerArgs
            try{
                Check-Startup (($script:startupSnapshotEvents-join',')-ceq'snapshot,pointer-read,writable-open') 'Startup did not verify its backup before pointer creation and writable open.'
                $backup=$script:startupSnapshotResult
                Check-Startup ($backup.Verified-and$backup.Sha256-ceq$before.ToLowerInvariant()-and-not$backup.ExistingDatabaseModified-and-not$backup.AppSwitched) 'Snapshot success metadata is incomplete.'
                Check-Startup ($s.Path-ceq$f.Database-and-not$s.ReadOnly) 'Startup did not return the existing database as the ordinary writable store.'
                $payload=& $script:TPStorageModule {
                    param($store)
                    Assert-TPProtectionStoreIntegrity $store
                    [pscustomobject]@{Sources=[long](Invoke-TPSql $store 'SELECT COUNT(*) FROM import_source_files' -Mode Scalar);History=[long](Invoke-TPSql $store 'SELECT COUNT(*) FROM monthly_snapshot_revisions' -Mode Scalar);HighWater=[long](Invoke-TPSql $store "SELECT seq FROM sqlite_sequence WHERE name='tasks'" -Mode Scalar)}
                } $s
                Check-Startup ($payload.Sources-gt10-and$payload.History-gt0-and$payload.HighWater-eq900) 'Startup lost raw imported files, monthly history or the reserved next ID.'
            }finally{Close-TaskPilotStore $s}
            Check-Startup ((Get-FileHash -LiteralPath $f.Database -Algorithm SHA256).Hash-ceq$before) 'Startup changed the cold source database.'
            Check-Startup ((Get-FileHash -LiteralPath $backup.DatabasePath -Algorithm SHA256).Hash-ceq$before) 'Startup snapshot is not byte-identical to the full original database.'
            Check-Startup ((Get-TPGuiActiveDatabasePath -StoreRoot $f.Root)-ceq$f.Database) 'Startup changed the selected database.'
        }
        Case-Startup 'A pre-existing pointer remains byte-identical after startup protection' {
            $f=New-StartupSnapshotCase;Reset-StartupSnapshotTrace $f
            Set-TPGuiActiveDatabasePath -StoreRoot $f.Root -DatabasePath $f.Database @providerArgs
            $pointerHash=(Get-FileHash -LiteralPath $f.Pointer -Algorithm SHA256).Hash
            Reset-StartupSnapshotTrace $f
            $s=Open-TPGuiExistingDatabaseForStartup -StoreRoot $f.Root -DatabasePath $f.Database -BackupDirectory $f.Backup @providerArgs
            Close-TaskPilotStore $s
            Check-Startup (($script:startupSnapshotEvents-join',')-ceq'snapshot,writable-open') 'Existing pointer was republished or opened before backup.'
            Check-Startup ((Get-FileHash -LiteralPath $f.Pointer -Algorithm SHA256).Hash-ceq$pointerHash) 'Startup rewrote the previous active pointer.'
        }
        Case-Startup 'Snapshot failure or untrusted verification metadata stops before pointer creation and original open' {
            foreach($fault in @('copy','unverified','metadata-hash','snapshot-changed')){
                foreach($hasPointer in @($false,$true)){
                    $f=New-StartupSnapshotCase;Reset-StartupSnapshotTrace $f
                    if($hasPointer){Set-TPGuiActiveDatabasePath -StoreRoot $f.Root -DatabasePath $f.Database @providerArgs}
                    $before=(Get-FileHash -LiteralPath $f.Database -Algorithm SHA256).Hash
                    $pointerHash=if($hasPointer){(Get-FileHash -LiteralPath $f.Pointer -Algorithm SHA256).Hash}else{''}
                    Reset-StartupSnapshotTrace $f;$script:startupSnapshotFault=$fault
                    Reject-Startup {Open-TPGuiExistingDatabaseForStartup -StoreRoot $f.Root -DatabasePath $f.Database -BackupDirectory $f.Backup @providerArgs} ('Startup accepted snapshot failure: '+$fault)
                    Check-StartupSnapshotFailure $f $before $pointerHash
                    $expectedCopies=if($fault-eq'copy'){0}else{1}
                    Check-Startup (@(Get-ChildItem -LiteralPath $f.Backup -Filter 'StartupBackup_*.db' -File).Count-eq$expectedCopies) 'Startup deleted a retained snapshot after verification failure.'
                }
            }
        }
        Case-Startup 'An external source change after snapshot is retained and stops startup before original open' {
            $f=New-StartupSnapshotCase;Reset-StartupSnapshotTrace $f
            $before=(Get-FileHash -LiteralPath $f.Database -Algorithm SHA256).Hash
            $script:startupSnapshotFault='source-changed'
            Reject-Startup {Open-TPGuiExistingDatabaseForStartup -StoreRoot $f.Root -DatabasePath $f.Database -BackupDirectory $f.Backup @providerArgs} 'Startup ignored source change after snapshot.'
            $changed=(Get-FileHash -LiteralPath $f.Database -Algorithm SHA256).Hash
            Check-Startup ($changed-cne$before) 'Synthetic external source change was overwritten.'
            Check-StartupSnapshotFailure $f $changed ''
            Check-Startup ((Get-FileHash -LiteralPath $script:startupSnapshotResult.DatabasePath -Algorithm SHA256).Hash-ceq$before) 'Original pre-change snapshot was not retained.'
        }
        Case-Startup 'Cold recovery sidecars, unsupported headers and damaged app schemas preserve original and pointer' {
            foreach($damage in @('-journal','-wal','-shm','header','schema','history-guard','corrupt')){
                $f=New-StartupSnapshotCase;Reset-StartupSnapshotTrace $f
                Set-TPGuiActiveDatabasePath -StoreRoot $f.Root -DatabasePath $f.Database @providerArgs
                if($damage-in@('-journal','-wal','-shm')){[IO.File]::WriteAllText(($f.Database+$damage),'Preserve recovery evidence')}
                elseif($damage-eq'header'){[IO.File]::WriteAllText($f.Database,'Unsupported source')}
                elseif($damage-eq'corrupt'){$bytes=[IO.File]::ReadAllBytes($f.Database);[IO.File]::WriteAllBytes($f.Database,[byte[]]$bytes[0..4095])}
                else{
                    $s=& $script:TPStorageModule {param($path,$a) Open-TaskPilotStore -DatabasePath $path @a} $f.Database $providerArgs
                    try{& $script:TPStorageModule {param($store,$damage) $sql=if($damage-eq'schema'){'PRAGMA user_version=49999'}else{'DROP TRIGGER monthly_revision_no_update'};$null=Invoke-TPSql $store $sql -Mode NonQuery} $s $damage}finally{Close-TaskPilotStore $s}
                }
                $before=(Get-FileHash -LiteralPath $f.Database -Algorithm SHA256).Hash
                $pointerHash=(Get-FileHash -LiteralPath $f.Pointer -Algorithm SHA256).Hash
                Reset-StartupSnapshotTrace $f
                Reject-Startup {Open-TPGuiExistingDatabaseForStartup -StoreRoot $f.Root -DatabasePath $f.Database -BackupDirectory $f.Backup @providerArgs} ('Startup accepted damaged source: '+$damage)
                Check-StartupSnapshotFailure $f $before $pointerHash
                if($damage-in@('-journal','-wal','-shm')){Check-Startup ([IO.File]::ReadAllText($f.Database+$damage)-ceq'Preserve recovery evidence') 'Startup changed a recovery sidecar.'}
            }
        }
        Case-Startup 'Missing backup directories and linked backup paths stop before original open' {
            $f=New-StartupSnapshotCase;Reset-StartupSnapshotTrace $f
            $before=(Get-FileHash -LiteralPath $f.Database -Algorithm SHA256).Hash
            $missing=Join-Path $f.Root 'MissingBackup'
            Reject-Startup {Open-TPGuiExistingDatabaseForStartup -StoreRoot $f.Root -DatabasePath $f.Database -BackupDirectory $missing @providerArgs} 'Startup accepted a missing backup directory.'
            Check-StartupSnapshotFailure $f $before ''
            $linked=Join-Path $f.Root 'LinkedBackup'
            if(Try-StartupLink $linked $f.Backup){
                Reject-Startup {Open-TPGuiExistingDatabaseForStartup -StoreRoot $f.Root -DatabasePath $f.Database -BackupDirectory $linked @providerArgs} 'Startup followed a linked backup directory.'
                Check-StartupSnapshotFailure $f $before ''
                [IO.Directory]::Delete($linked)
            }
        }
        Case-Startup 'Startup directly inspects legacy data and releases its cooperative source lock' {
            $startupAst=(Get-Command Initialize-TPGuiApplication).ScriptBlock.Ast
            $calls=@($startupAst.FindAll({param($node) $node-is[Management.Automation.Language.CommandAst]-and$node.GetCommandName()-ceq'Test-TaskPilotLegacyData'},$true))
            Check-Startup ($calls.Count-eq1) 'Ordinary startup must directly inspect the legacy source once.'
            $assignment=$calls[0].Parent.Parent
            Check-Startup ($assignment-is[Management.Automation.Language.AssignmentStatementAst]-and$assignment.Left.Extent.Text-ceq'$inspection') 'Startup did not retain the direct inspection result.'
            $parent=Join-Path $startupTestRoot ('inspection_'+[guid]::NewGuid().ToString('N'))
            $source=Join-Path $parent 'legacy';$null=[IO.Directory]::CreateDirectory((Join-Path $source 'Data'))
            foreach($entry in (New-MigrationDomainFixture -CoreOnly).GetEnumerator()){[IO.File]::WriteAllText((Join-Path $source $entry.Key),$entry.Value,[Text.UTF8Encoding]::new($true))}
            $LegacyRoot=$source
            . ([scriptblock]::Create($assignment.Extent.Text))
            Check-Startup ($inspection.CanImport-and$inspection.Counts.tasks-eq3) 'Startup did not inspect the actual synthetic legacy fixture.'
            $lockPath=Join-Path $parent 'TaskPilot.storage.lock'
            Check-Startup ([IO.File]::Exists($lockPath)) 'Direct inspection did not take the existing source lock.'
            $lock=[IO.File]::Open($lockPath,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None);$lock.Dispose()
        }
    }finally{
        Set-Item Function:\Open-TaskPilotStore -Value $startupOriginalOpen
        Set-Item Function:\Restore-TaskPilotDatabase -Value $startupOriginalRestore
    }
    Case-Startup 'Legacy conversion retains one summary confirmation before verified backup and import' {
        # Run the actual legacy-startup branch; replace only its two WinForms
        # messages and enum arguments so the conversion flow remains headless.
        $startupAst=(Get-Command Initialize-TPGuiApplication).ScriptBlock.Ast
        $inspectionCall=@($startupAst.FindAll({param($node) $node-is[Management.Automation.Language.CommandAst]-and$node.GetCommandName()-ceq'Test-TaskPilotLegacyData'},$true))[0]
        $legacyBlock=$inspectionCall.Parent.Parent.Parent
        $branchText=$legacyBlock.Extent.Text
        $dialogs=@($legacyBlock.FindAll({param($node) $node-is[Management.Automation.Language.InvokeMemberExpressionAst]-and$node.Expression.Extent.Text-ceq'[System.Windows.Forms.MessageBox]'-and$node.Member.Value-ceq'Show'},$true))
        Check-Startup ($dialogs.Count-eq2) 'Legacy startup must retain its conversion summary and completion message.'
        foreach($dialog in @($dialogs|Sort-Object {$_.Extent.StartOffset} -Descending)){
            $start=$dialog.Extent.StartOffset-$legacyBlock.Extent.StartOffset
            $argumentsText=@($dialog.Arguments|ForEach-Object {$_.Extent.Text})-join' '
            $branchText=$branchText.Remove($start,$dialog.Extent.Text.Length).Insert($start,('$(Show-StartupMigrationMessage '+$argumentsText+')'))
        }
        $branchText=$branchText.Replace('[System.Windows.Forms.MessageBoxButtons]::YesNo',"'YesNo'").Replace('[System.Windows.Forms.MessageBoxIcon]::Question',"'Question'").Replace('[System.Windows.Forms.DialogResult]::Yes',"'Yes'")
        $legacyBranch=[scriptblock]::Create($branchText.Substring(1,$branchText.Length-2))
        function Test-TaskPilotLegacyData {
            param([string]$SourceRoot)
            $script:startupMigrationEvents.Add('inspection')
            $script:startupMigrationInspection=& $script:TPStorageModule {param($source) Test-TaskPilotLegacyData -SourceRoot $source} $SourceRoot
            return $script:startupMigrationInspection
        }
        function Show-StartupMigrationMessage {
            param([string]$Text,[string]$Caption,[string]$Buttons,[string]$Icon)
            if($Buttons-ceq'YesNo'){
                $script:startupMigrationEvents.Add('confirmation')
                Check-Startup (-not[IO.File]::Exists($database)-and-not[IO.Directory]::Exists((Join-Path $LocalAppData 'TaskPilot4LegacyBackups'))) 'Conversion created a DB or backup before confirmation.'
                Check-Startup ($Text.Contains(('タスク: '+$script:startupMigrationInspection.Counts.tasks)) -and $Text.Contains(('警告: '+$script:startupMigrationInspection.WarningCount)) -and $Text.Contains($reportPath)) 'Conversion confirmation omitted inspection counts, warnings or the report path.'
                return $script:startupMigrationAnswer
            }
            $script:startupMigrationEvents.Add('completion')
            Check-Startup ($script:startupMigrationResult.BackupVerified-and[IO.File]::Exists($database)) 'Completion preceded verified backup and database publication.'
        }
        function Import-TaskPilotLegacyData {
            param([string]$SourceRoot,[string]$DatabasePath,[string]$BackupRoot,[string]$ExpectedManifestSha256,[switch]$Apply,[switch]$AcknowledgeWarnings)
            Check-Startup (($script:startupMigrationEvents-join',')-ceq'inspection,confirmation'-and$script:startupMigrationAnswer-ceq'Yes') 'Import ran without the single approved conversion summary.'
            Check-Startup ($Apply-and$AcknowledgeWarnings-and$ExpectedManifestSha256-ceq$script:startupMigrationInspection.ManifestSha256) 'Import lost the reviewed manifest or explicit warning acknowledgement.'
            $script:startupMigrationEvents.Add('import')
            $arguments=@{};foreach($key in $PSBoundParameters.Keys){$arguments[$key]=$PSBoundParameters[$key]}
            foreach($key in $providerArgs.Keys){$arguments[$key]=$providerArgs[$key]}
            $script:startupMigrationResult=& $script:TPStorageModule {param($a) Import-TaskPilotLegacyData @a} $arguments
            return $script:startupMigrationResult
        }
        foreach($scenario in @('decline','inspection-error','approve')){
            $LocalAppData=Join-Path $startupTestRoot ('conversion_'+[guid]::NewGuid().ToString('N'))
            $LegacyRoot=Join-Path $LocalAppData 'legacy';$LogDir=Join-Path $LocalAppData 'logs';$database=Join-Path $LocalAppData 'TaskPilot.db'
            $null=[IO.Directory]::CreateDirectory((Join-Path $LegacyRoot 'Data'));$null=[IO.Directory]::CreateDirectory($LogDir)
            foreach($entry in (New-MigrationDomainFixture -CoreOnly).GetEnumerator()){[IO.File]::WriteAllText((Join-Path $LegacyRoot $entry.Key),$entry.Value,[Text.UTF8Encoding]::new($true))}
            [IO.File]::WriteAllText((Join-Path $LegacyRoot 'Data/unknown.txt'),'Preserve this warning-bearing legacy file')
            if($scenario-ceq'inspection-error'){[IO.File]::WriteAllText((Join-Path $LegacyRoot 'Data/NextId.txt'),'invalid')}
            $before=& $script:TPStorageModule {param($source) Test-TaskPilotLegacyData -SourceRoot $source} $LegacyRoot
            $script:startupMigrationEvents=New-Object 'Collections.Generic.List[string]'
            $script:startupMigrationAnswer=if($scenario-ceq'decline'){'No'}else{'Yes'}
            $script:startupMigrationResult=$null
            if($scenario-ceq'approve'){
                . $legacyBranch
                Check-Startup (($script:startupMigrationEvents-join',')-ceq'inspection,confirmation,import,completion') 'Approved conversion changed inspection, confirmation, import or completion ordering.'
                Check-Startup ($script:startupMigrationResult.BackupVerified-and-not$script:startupMigrationResult.LegacyFilesModified-and$script:startupMigrationResult.Counts.tasks-eq3) 'Approved conversion did not retain its full verified legacy backup and task data.'
            }else{
                $expectedError=if($scenario-ceq'decline'){'引き継ぎを中止'}else{'旧データの検査で'}
                Reject-Startup {. $legacyBranch} ('Conversion proceeded after '+$scenario) $expectedError
                $expectedEvents=if($scenario-ceq'decline'){'inspection,confirmation'}else{'inspection'}
                Check-Startup (($script:startupMigrationEvents-join',')-ceq$expectedEvents) 'Declined or invalid conversion reached import or an unnecessary confirmation.'
                Check-Startup (-not[IO.File]::Exists($database)-and-not[IO.Directory]::Exists((Join-Path $LocalAppData 'TaskPilot4LegacyBackups'))) 'Declined or invalid conversion created output data.'
            }
            $after=& $script:TPStorageModule {param($source) Test-TaskPilotLegacyData -SourceRoot $source} $LegacyRoot
            Check-Startup ($before.ManifestSha256-ceq$after.ManifestSha256) 'Legacy startup changed the inspected source files.'
        }
    }
    # Exercise the confirmed restore coordinator with real synthetic SQLite
    # snapshots and pointer writes. Only dialogs, forms and timer are replaced.
    $script:startupRestoreBackup=(Get-Command Backup-Data).ScriptBlock
    $script:startupRestorePointer=(Get-Command Set-TPGuiActiveDatabasePath).ScriptBlock
    function Backup-Data {
        Check-StartupRestorePaused
        $script:startupRestoreEvents.Add('backup')
        if($script:startupRestoreFault-eq'backup'){throw 'Synthetic backup failure'}
        & $script:startupRestoreBackup
    }
    function Set-TPGuiActiveDatabasePath {
        param([string]$StoreRoot,[string]$DatabasePath,[string]$TestProviderAssembly)
        if($script:startupRestoreFault-eq'pointer-before'){throw 'Synthetic prepublication pointer failure'}
        if($script:startupRestoreFault-eq'pointer-unknown'){[IO.File]::WriteAllText((Join-Path $StoreRoot 'active-store.json'),'{');throw 'Synthetic uncertain pointer failure'}
        $arguments=@{};foreach($key in $PSBoundParameters.Keys){$arguments[$key]=$PSBoundParameters[$key]}
        if(-not$arguments.ContainsKey('TestProviderAssembly')-and$providerArgs.ContainsKey('TestProviderAssembly')){$arguments.TestProviderAssembly=$providerArgs.TestProviderAssembly}
        & $script:startupRestorePointer @arguments
        if($script:startupRestoreFault-eq'pointer-after'){throw 'Synthetic postpublication pointer failure'}
    }
    function Restore-TaskPilotDatabase {
        param([string]$BackupPath,[string]$DatabasePath)
        & $script:TPStorageModule {param($backup,$database,$arguments) Restore-TaskPilotDatabase -BackupPath $backup -DatabasePath $database @arguments} $BackupPath $DatabasePath $providerArgs
    }
    function Close-TaskPilotStore {
        param($Store)
        if($script:startupRestoreFault-eq'store-close'-and[object]::ReferenceEquals($Store,$script:startupRestoreOldStore)){throw 'Synthetic old store close failure'}
        & $script:TPStorageModule {param($s) Close-TaskPilotStore -Store $s} $Store
    }
    function Write-ActionLog {
        param([string]$Action,[string]$Detail)
        Check-StartupRestorePaused
        Check-Startup ($script:startupRestoreOldStore.Closed-and$null-eq$script:TPGuiStore) 'Logging began before retiring the old Store.'
        $script:startupRestoreEvents.Add('log')
        if($script:startupRestoreFault-eq'log'){throw 'Synthetic log failure'}
    }
    function Show-TPGuiRestoreComplete {
        Check-StartupRestorePaused
        Check-Startup ($script:startupRestoreOldStore.Closed-and$null-eq$script:TPGuiStore) 'Success dialog began before retiring the old Store.'
        $script:startupRestoreEvents.Add('message')
        if($script:startupRestoreFault-eq'message'){throw 'Synthetic notification dialog failure'}
    }
    Case-Startup 'Confirmed restore pauses before backup and retires the old Store before modal completion' {
        $f=New-StartupRestoreCase
        try{
            $oldHash=$f.OriginalDatabaseSha256;$sourceHash=(Get-FileHash -LiteralPath $script:startupRestoreSource).Hash
            Invoke-TPGuiBackupRestore -BackupPath $script:startupRestoreSource
            Check-StartupRestoreStopped $f $oldHash $sourceHash
            $active=Get-TPGuiActiveDatabasePath -StoreRoot $f.Root
            Check-Startup ($active-cne$f.Database-and(Get-FileHash -LiteralPath $active).Hash-ceq$sourceHash) 'The verified restored snapshot was not selected.'
            Check-Startup (($script:startupRestoreEvents-join',')-ceq'backup,log,message,close') 'Restore completion ran out of order.'
        }finally{Close-TPGuiApplication}
    }
    Case-Startup 'Backup, restore and prepublication pointer failures resume only the prior UI and timer state' {
        foreach($fault in @('backup','restore','pointer-before')){
            foreach($enabled in @($true,$false)){
                $f=New-StartupRestoreCase
                try{
                    $script:startupRestoreFault=$fault
                    $script:form.Enabled=$enabled;$script:NotificationTimer.Enabled=$enabled
                    $oldHash=$f.OriginalDatabaseSha256;$pointerHash=(Get-FileHash -LiteralPath $f.Pointer).Hash
                    $source=$script:startupRestoreSource
                    if($fault-eq'restore'){$source=Join-Path $f.Root 'invalid.bin';[IO.File]::WriteAllText($source,'Invalid snapshot')}
                    $expectedError=switch($fault){'backup'{'Synthetic backup failure'};'restore'{'SQLite'};'pointer-before'{'Synthetic prepublication pointer failure'}}
                    Reject-Startup {Invoke-TPGuiBackupRestore -BackupPath $source} ('Expected restore failure: '+$fault) $expectedError
                    Check-Startup ($script:form.Enabled-eq$enabled-and$script:NotificationTimer.Enabled-eq$enabled-and-not$script:NotificationBusy) 'Prepublication failure changed the prior paused/enabled state.'
                    Check-Startup (-not$script:startupRestoreOldStore.Closed-and[object]::ReferenceEquals($script:TPGuiStore,$script:startupRestoreOldStore)) 'Prepublication failure retired the still-active Store.'
                    Check-Startup (-not$script:form.IsDisposed-and-not$script:startupRestoreEvents.Contains('close')) 'Prepublication failure shut down the unchanged application.'
                    # Recovery must retain the live Store above; close it only
                    # after those checks, before the native-safe byte comparison.
                    Close-TPGuiApplication
                    Check-Startup ((Get-FileHash -LiteralPath $f.Pointer).Hash-ceq$pointerHash-and(Get-FileHash -LiteralPath $f.Database).Hash-ceq$oldHash) 'Prepublication failure changed the old selection or database.'
                    $expectedBackups=if($fault-eq'backup'){1}else{2}
                    Check-Startup (@(Get-ChildItem -LiteralPath $script:BackupDir -Filter '*.db' -File).Count-eq$expectedBackups) 'A failed restore deleted a retained backup.'
                }finally{Close-TPGuiApplication}
            }
        }
    }
    Case-Startup 'Postpublication pointer, log, dialog, Store close and form close failures still shut down safely' {
        foreach($fault in @('pointer-after','log','message','store-close','form-close')){
            $f=New-StartupRestoreCase
            try{
                $script:startupRestoreFault=$fault
                $oldHash=$f.OriginalDatabaseSha256;$sourceHash=(Get-FileHash -LiteralPath $script:startupRestoreSource).Hash
                Reject-Startup {Invoke-TPGuiBackupRestore -BackupPath $script:startupRestoreSource} ('Expected completion failure: '+$fault) 'Synthetic '
                Check-StartupRestoreStopped $f $oldHash $sourceHash
                Check-Startup ((Get-TPGuiActiveDatabasePath -StoreRoot $f.Root)-cne$f.Database) 'Postpublication failure reverted the verified pointer.'
            }finally{Close-TPGuiApplication}
        }
    }
    Case-Startup 'An uncertain pointer result shuts down without resuming writes to the old Store' {
        $f=New-StartupRestoreCase
        try{
            $script:startupRestoreFault='pointer-unknown'
            $oldHash=$f.OriginalDatabaseSha256;$sourceHash=(Get-FileHash -LiteralPath $script:startupRestoreSource).Hash
            Reject-Startup {Invoke-TPGuiBackupRestore -BackupPath $script:startupRestoreSource} 'An uncertain selection resumed the application.' 'Synthetic uncertain pointer failure'
            Check-StartupRestoreStopped $f $oldHash $sourceHash
        }finally{Close-TPGuiApplication}
    }
    Case-Startup 'A cancelled form close after publication disposes the paused main window' {
        $f=New-StartupRestoreCase
        try{
            $script:startupRestoreFault='form-cancel'
            $oldHash=$f.OriginalDatabaseSha256;$sourceHash=(Get-FileHash -LiteralPath $script:startupRestoreSource).Hash
            Invoke-TPGuiBackupRestore -BackupPath $script:startupRestoreSource
            Check-StartupRestoreStopped $f $oldHash $sourceHash
            Check-Startup ($script:startupRestoreEvents.Contains('dispose')) 'Cancelled FormClosing left the restored application running.'
        }finally{Close-TPGuiApplication}
    }
    Case-Startup 'An open notification prevents restore before any backup or UI changes' {
        $f=New-StartupRestoreCase
        try{
            $script:NotificationBusy=$true
            Reject-Startup {Invoke-TPGuiBackupRestore -BackupPath $script:startupRestoreSource} 'Restore interrupted an existing notification callback.'
            Check-Startup ($script:form.Enabled-and$script:NotificationTimer.Enabled-and$script:NotificationBusy-and-not$script:startupRestoreOldStore.Closed) 'Rejected restore changed the existing notification/UI state.'
            Check-Startup ($script:startupRestoreEvents.Count-eq0-and@(Get-ChildItem -LiteralPath $script:BackupDir -Filter '*.db' -File).Count-eq1) 'Rejected restore created an output or entered completion.'
        }finally{Close-TPGuiApplication}
    }
    Write-Output ('Result: {0} GUI startup cases passed, {1} failed; {2} assertions; {3} privilege skips; no WinForms invoked.'-f$script:startupPassed,$script:startupFailed,$script:startupChecks,$script:startupSkips)
    if($script:startupFailed-gt0){throw 'Headless GUI startup tests failed.'}
}finally{
    try{Close-TPGuiApplication}catch{}
    Remove-Item -LiteralPath $startupTestRoot -Recurse -Force -ErrorAction SilentlyContinue
}
