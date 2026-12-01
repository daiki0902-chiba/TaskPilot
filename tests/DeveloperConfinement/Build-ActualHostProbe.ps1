#requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$DependencyRoot,
    [Parameter(Mandatory=$true)][Alias('NewOutputRoot')][string]$OutputRoot
)
$ErrorActionPreference='Stop'
Set-StrictMode -Version 2.0
if([Environment]::OSVersion.Platform-ne[PlatformID]::Win32NT-or$PSVersionTable.PSEdition-ne'Desktop'-or$PSVersionTable.PSVersion.Major-ne5-or$PSVersionTable.PSVersion.Minor-ne1-or-not[Environment]::Is64BitProcess){throw 'This fixture builder requires Windows PowerShell Desktop 5.1 x64.'}
if($env:GITHUB_ACTIONS-cne'true'-or$env:RUNNER_OS-cne'Windows'-or-not$env:RUNNER_TEMP){throw 'This fixture builder is restricted to the disposable Windows CI runner.'}
$os=Get-CimInstance -ClassName Win32_OperatingSystem -Property ProductType -ErrorAction Stop
if([int]$os.ProductType-notin@(2,3)){throw 'Client Windows and personal PCs are not authorized for this experimental fixture builder.'}

$repo=[IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot,'..','..'))
. ([IO.Path]::Combine($repo,'tools','TaskPilot.BuildSupport.ps1'))
Add-Type -AssemblyName System.IO.Compression.FileSystem
$dependency=Get-TPBuildFullPath $DependencyRoot
$output=Get-TPBuildFullPath $OutputRoot
$runnerTemp=Get-TPBuildFullPath $env:RUNNER_TEMP
Assert-TPBuildNoLinks $output
Assert-TPBuildNoLinks $runnerTemp
if($output.Equals($runnerTemp,[StringComparison]::OrdinalIgnoreCase)-or-not(Test-TPBuildBelow $output $runnerTemp)){throw 'OutputRoot must be a new directory below CI RUNNER_TEMP.'}
if((Test-TPBuildBelow $output $dependency)-or(Test-TPBuildBelow $dependency $output)-or(Test-TPBuildBelow $output $repo)-or(Test-TPBuildBelow $repo $output)){throw 'Fixture output must be separate from dependency and repository directories.'}
if(Test-TPBuildPathExists $output){throw 'OutputRoot already exists; no existing output is used or overwritten.'}
$lock=Get-TPBuildLock ([IO.Path]::Combine($repo,'build','dependencies.lock.json'))
Assert-TPBuildDependencyTree $dependency $lock
$source=[IO.Path]::Combine($PSScriptRoot,'ActualHostProbe.ps1')
Assert-TPBuildNoLinks $source
Assert-TPBuildPowerShell $source
$sourceSha=Get-TPBuildSha $source

# All compiler input copies, generated files and CodeDom scratch stay in this
# new CI directory. This does not compile or invoke the TaskPilot application.
$null=[IO.Directory]::CreateDirectory($output)
$compilerTemp=[IO.Path]::Combine($output,'compiler-temp')
$null=[IO.Directory]::CreateDirectory($compilerTemp)
$sourceCopy=[IO.Path]::Combine($output,'ActualHostProbe.ps1')
Copy-TPBuildNewFile $source $sourceCopy $sourceSha
$savedTemp=[Environment]::GetEnvironmentVariable('TEMP','Process')
$savedTmp=[Environment]::GetEnvironmentVariable('TMP','Process')
$savedCache=[Environment]::GetEnvironmentVariable('PSModuleAnalysisCachePath','Process')
try{
    [Environment]::SetEnvironmentVariable('TEMP',$compilerTemp,'Process')
    [Environment]::SetEnvironmentVariable('TMP',$compilerTemp,'Process')
    [Environment]::SetEnvironmentVariable('PSModuleAnalysisCachePath',([IO.Path]::Combine($compilerTemp,'ModuleAnalysisCache')),'Process')
    $compiler=Import-Module -Name ([IO.Path]::Combine($dependency,'ps2exe','1.0.17','ps2exe.psd1')) -Force -PassThru -ErrorAction Stop
    if([string]$compiler.Version-cne'1.0.17'){throw 'Unexpected compiler version.'}
    $command=$compiler.ExportedFunctions['Invoke-ps2exe']
    if($null-eq$command){throw 'The pinned compiler did not export Invoke-ps2exe.'}
    $exe=[IO.Path]::Combine($output,'ActualPs2ExeHostProbe.exe')
    # Match the normal builder's host switches. The upstream config is used
    # unchanged; no policy, authorization manager or trust setting is changed.
    $compile=@{inputFile=$sourceCopy;outputFile=$exe;noConsole=$true;STA=$true;x64=$true;DPIAware=$true;configFile=$true;title='TaskPilot synthetic host probe';product='TaskPilot synthetic host probe';version='0.0.0.1'}
    $null=@(& $command @compile)
    if(-not[IO.File]::Exists($exe)-or([IO.FileInfo]$exe).Length-lt512){throw 'The compiler did not produce a non-empty fixture EXE.'}
    Assert-TPBuildWindowsX64GuiExe $exe
    if((Get-TPBuildSha $source)-cne$sourceSha-or(Get-TPBuildSha $sourceCopy)-cne$sourceSha){throw 'Synthetic source changed during compilation.'}
    $config=$exe+'.config'
    if(-not[IO.File]::Exists($config)){throw 'The pinned compiler did not produce its normal requested config.'}
    [pscustomobject][ordered]@{
        HostExePath=$exe
        HostConfigPath=$config
        SourceSha256=$sourceSha
        CompilerVersion=[string]$compiler.Version
    }
}finally{
    [Environment]::SetEnvironmentVariable('TEMP',$savedTemp,'Process')
    [Environment]::SetEnvironmentVariable('TMP',$savedTmp,'Process')
    [Environment]::SetEnvironmentVariable('PSModuleAnalysisCachePath',$savedCache,'Process')
}
