#requires -Version 5.1
# Synthetic CI fixture embedded in the unmodified, pinned normal ps2exe host.
# No TaskPilot application entrypoint or user data is loaded by this probe.
$ErrorActionPreference='Stop'
Set-StrictMode -Version 2.0

# PSScriptRoot is not available for an embedded ps2exe script. The only assembly
# loaded here is the sibling synthetic verifier, before any write or script load.
$image=[Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
$installRoot=[IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($image))
$verifier=[Reflection.Assembly]::LoadFrom([IO.Path]::Combine($installRoot,'LpacProbe.exe'))
$verifierType=$verifier.GetType('LpacProbe',$true,$false)
$gate=$verifierType.GetMethod('IsCurrentSyntheticLpac',([Reflection.BindingFlags]::Public-bor[Reflection.BindingFlags]::Static),$null,[Type[]]@(),$null)
if($null-eq$gate-or$gate.ReturnType-ne[bool]){throw 'The synthetic LPAC verifier is unavailable.'}
$verified=$gate.Invoke($null,[object[]]@())
if($verified-isnot[bool]-or$verified-ne$true){throw 'The kernel token and synthetic image layout were not verified.'}

function ConvertTo-TaskPilotSyntheticIdentifier([string]$Value){
    if($null-eq$Value){return $null}
    if($Value.Length-gt256-or$Value-notmatch'^[A-Za-z0-9_.+`\[\],<>]+$'){return 'REDACTED_IDENTIFIER'}
    return $Value
}
function Get-TaskPilotSyntheticErrorChain([Exception]$Exception){
    for($depth=0;$null-ne$Exception-and$depth-lt8;$depth++){
        $item=[ordered]@{
            Type=ConvertTo-TaskPilotSyntheticIdentifier $Exception.GetType().FullName
            HResult=('0x{0:x8}'-f$Exception.HResult)
        }
        if($Exception-is[TypeInitializationException]){
            $item.InitializerType=ConvertTo-TaskPilotSyntheticIdentifier $Exception.TypeName
        }
        if($null-ne$Exception.TargetSite){
            $declaring=$Exception.TargetSite.DeclaringType
            $method=if($null-ne$declaring){$declaring.FullName+'.'+$Exception.TargetSite.Name}else{$Exception.TargetSite.Name}
            $item.Method=ConvertTo-TaskPilotSyntheticIdentifier $method
        }
        [pscustomobject]$item
        $Exception=$Exception.InnerException
    }
}

$report=[ordered]@{
    FormatVersion=1
    Purpose='SyntheticActualPs2ExeHostOnly'
    CompilerVersion='1.0.17'
    KernelTokenAndImageLayoutVerified=$true
    DotSourceSucceeded=$false
    ModuleImportSucceeded=$false
    PowerShellExternalScriptAndModulePassed=$false
    KernelProfileLookupSucceeded=$false
    KernelPrivateProfileIoPassed=$false
    KernelPrivateProfileAncestorChecksPassed=$false
    FailureChain=@()
    TaskPilotLaunched=$false
    WindowsClientGuiVerified=$false
    ApplicationRunCalled=$false
}
try{
    . ([IO.Path]::Combine($installRoot,'external.ps1'))
    $external=Get-Variable -Name TaskPilotSyntheticExternalFlag -Scope Script -ErrorAction Stop
    $report.DotSourceSucceeded=$external.Value-is[bool]-and$external.Value-eq$true
    Import-Module -Name ([IO.Path]::Combine($installRoot,'synthetic.psm1')) -ErrorAction Stop
    $value=Get-TaskPilotSyntheticValue
    $report.ModuleImportSucceeded=$value-is[string]-and$value-ceq'SYNTHETIC_ONLY'
    $report.PowerShellExternalScriptAndModulePassed=$report.DotSourceSucceeded-and$report.ModuleImportSucceeded
    $profileMethod=$verifierType.GetMethod('GetCurrentSyntheticProfileRoot',([Reflection.BindingFlags]::Public-bor[Reflection.BindingFlags]::Static))
    $privateProfile=[string]$profileMethod.Invoke($null,[object[]]@())
    $report.KernelProfileLookupSucceeded=-not[string]::IsNullOrWhiteSpace($privateProfile)
    $probeDirectory=[IO.Path]::Combine($privateProfile,('TaskPilotSyntheticPath_'+[guid]::NewGuid().ToString('N')))
    $null=[IO.Directory]::CreateDirectory($probeDirectory)
    $privateFile=[IO.Path]::Combine($probeDirectory,'synthetic-only.txt')
    [IO.File]::WriteAllText($privateFile,'SYNTHETIC_ONLY',[Text.UTF8Encoding]::new($false))
    $report.KernelPrivateProfileIoPassed=[IO.File]::ReadAllText($privateFile)-ceq'SYNTHETIC_ONLY'
    $cursor=$probeDirectory
    while($cursor){
        $attributes=[IO.File]::GetAttributes($cursor)
        if(($attributes-band[IO.FileAttributes]::ReparsePoint)-ne0){throw 'A synthetic profile ancestor is a reparse point.'}
        $parent=[IO.Path]::GetDirectoryName($cursor)
        if($parent-eq$cursor){break}
        $cursor=$parent
    }
    $report.KernelPrivateProfileAncestorChecksPassed=$true
}catch{
    # Deliberately exclude Message, StackTrace, InvocationInfo and user paths.
    $report.FailureChain=@(Get-TaskPilotSyntheticErrorChain $_.Exception)
}
$reportPath=[IO.Path]::Combine([IO.Path]::GetDirectoryName($installRoot),'private-data','ActualPs2ExeHostSummary.json')
$json=ConvertTo-Json -InputObject $report -Depth 8 -Compress
$bytes=[Text.UTF8Encoding]::new($false).GetBytes($json)
$stream=[IO.File]::Open($reportPath,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
try{$stream.Write($bytes,0,$bytes.Length);$stream.Flush($true)}finally{$stream.Dispose()}
