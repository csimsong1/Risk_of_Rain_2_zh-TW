# Record the language strings a mod registers by executing its token methods.
# Rec.cs rewrites a copy of the mod DLL with Mono.Cecil: calls whose callee FullName matches -Record
# (static, 2 or 3 string args) go to Rec.R.Add/Add3, calls matching -Stub (regex on Type::Method)
# pop their arguments and push a default value. Then the -Pre and -Call methods are invoked
# (null/default arguments; instance methods on an uninitialized object) and the log is saved as
# JSON rows [token, text] or [token, text, language].
#
# Usage (one fresh powershell process per DLL; mods that touch BepInEx config need the 32-bit
# one, because BepInEx.dll is x86-only):
#   & "$env:WINDIR\SysWOW64\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -File tools\rec.ps1 `
#     -Dll <mod.dll> -Record <regex> [-Stub <regex>] -Call <Type::Method,...> [-Pre <Type::Method,...>] `
#     [-Config] [-ConfigField <Type::field,...>] [-StubObjects] [-Out <json>] [-ProfileName <r2modman profile>]
#   -Out defaults to work\rec\<dll name>.json. -ProfileName (or $env:ROR2_PROFILE) is the profile
#   whose BepInEx core and plugins are used to resolve the mod's references.
#   PS 5.1 drops empty-string arguments to native exes, so leave -Stub out instead of passing "".
#   A Type::Method that the type only inherits (BaseWeapon::CreateLang called as
#   HunkMod.Modules.Weapons.SMG::CreateLang) runs on an uninitialized object of the named type,
#   so the base method's virtual calls reach that type's overrides.
#   -StubObjects: a stubbed call that returns a class pushes an uninitialized object of that class
#   instead of null, so code like "item = Instantiate(x); item.nameToken = ...; LanguageAPI.Add(...)"
#   keeps running. Unity calls made on such objects (set_name, AddComponent...) need stubs too.
#
# Mods that read BepInEx settings (template survivor mods, HUNK): -Config points BepInEx.Paths at
# work\cfg\<out name>\ and makes a fresh, empty ConfigFile there, so every Bind returns its default
# value. Calls to BaseUnityPlugin.get_Config in the mod are redirected to that ConfigFile, and
# -ConfigField (implies -Config) also stores it in static fields such as
# HunkMod.Modules.Config::myConfig, for mods that copy Config into a field during Awake.
# Then put the mod's config method (e.g. HunkMod.Modules.Config::ReadConfig) in -Pre.
# "Is Risk of Options installed" checks read BepInEx's Chainloader.PluginInfos, which is empty here.
param([string]$Dll, [string]$Record, [string]$Stub = 'NEVER_MATCH_ANYTHING', [string]$Call, [string]$Out, [string]$Pre = '', [string]$ProfileName,
  [switch]$Config, [string]$ConfigField = '', [switch]$StubObjects)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_common.ps1')

if (-not $Dll -or -not $Record -or -not $Call) { throw 'Need -Dll, -Record and -Call' }
$Dll = Get-FullPath $Dll
if (-not $Out) { $Out = Join-Path (Get-ToolsWork 'rec') ([IO.Path]::GetFileNameWithoutExtension($Dll) + '.json') }
$Out = Get-FullPath $Out
$bep = Join-Path (Resolve-Ror2Profile $ProfileName) 'BepInEx'
$managed = Join-Path (Find-Ror2Game) 'Risk of Rain 2_Data\Managed'
$cecil = Join-Path $bep 'core\Mono.Cecil.dll'
$source = Join-Path $PSScriptRoot 'Rec.cs'
$useCfg = [bool]$Config -or [bool]$ConfigField

# Rec_4.dll / Rec_8.dll: the recorder compiled for the current bitness, rebuilt when Rec.cs changes.
$recDll = Join-Path (Get-ToolsWork 'bin') ('Rec_' + [IntPtr]::Size + '.dll')
if (-not (Test-Path -LiteralPath $recDll) -or (Get-Item -LiteralPath $recDll).LastWriteTime -lt (Get-Item -LiteralPath $source).LastWriteTime) {
  Add-Type -Path $cecil
  Add-Type -Path $source -ReferencedAssemblies $cecil, 'System.Core', 'System.Runtime.Serialization' -OutputAssembly $recDll -OutputType Library
}
[void][Reflection.Assembly]::LoadFrom($cecil)
$recAsm = [Reflection.Assembly]::LoadFrom($recDll)
$dirs = [string[]]@($managed, (Join-Path $bep 'core'), (Join-Path $bep 'plugins'))
[Rec.Resolver]::Install($dirs)

$sub = Get-ToolsWork ('rewritten\' + [IO.Path]::GetFileNameWithoutExtension($Out))
$rewritten = Join-Path $sub ([IO.Path]::GetFileName($Dll))
$n = [Rec.Rewriter]::Rewrite($Dll, $rewritten, $Record, $Stub, $recDll, $dirs, $useCfg, [bool]$StubObjects)
"rewrote $n calls"

$cfgFile = $null
if ($useCfg) {
  "redirected " + [Rec.Rewriter]::ConfigCalls + " BaseUnityPlugin.Config calls"
  # Paths.SetExecutablePath is internal; ConfigFile's static constructor writes BepInEx.cfg under it.
  $bepAsm = [Reflection.Assembly]::LoadFrom((Join-Path $bep 'core\BepInEx.dll'))
  $cfgDir = Get-ToolsWork ('cfg\' + [IO.Path]::GetFileNameWithoutExtension($Out))
  $setExe = $bepAsm.GetType('BepInEx.Paths', $true).GetMethod('SetExecutablePath', [Reflection.BindingFlags]'Static,Public,NonPublic')
  [void]$setExe.Invoke($null, [object[]]@([string](Join-Path $cfgDir 'Risk of Rain 2.exe'), $null, $null, $null))
  $cfgPath = Join-Path $cfgDir 'recorder.cfg'
  if (Test-Path -LiteralPath $cfgPath) { Remove-Item -LiteralPath $cfgPath }
  $cfgFile = (New-Object BepInEx.Configuration.ConfigFile -ArgumentList $cfgPath, $true).psobject.BaseObject
  [Rec.R]::Cfg = $cfgFile
}

$asm = [Reflection.Assembly]::LoadFrom($rewritten)
foreach ($spec in @($ConfigField -split ',' | Where-Object { $_ })) {
  $sep = $spec.LastIndexOf('::')
  $fieldOwner = $asm.GetType($spec.Substring(0, $sep), $true)
  $field = $fieldOwner.GetField($spec.Substring($sep + 2), [Reflection.BindingFlags]'Static,Public,NonPublic')
  if (-not $field) { throw "static field not found: $spec" }
  $field.SetValue($null, $cfgFile)
  $spec + ' <- ConfigFile'
}
foreach ($spec in @($Pre -split ',' | Where-Object { $_ }) + @($Call -split ',' | Where-Object { $_ })) {
  $spec + ' -> ' + [Rec.Runner]::Invoke($asm, $spec)
}
[Rec.R]::Save($Out)
'saved ' + [Rec.R]::Log.Count + ' entries to ' + $Out
