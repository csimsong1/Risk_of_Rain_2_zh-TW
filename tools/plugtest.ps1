# Offline test of the hard-coded text plugin (plugin\RoR2_zh-TW.HardcodedText.dll): load a mod DLL and
# the plugin in 32-bit Windows PowerShell (BepInEx.dll is x86-only), parse a .literals table, call
# Patcher.Apply and turn the translation on. Only data replacement and methods that do not touch Unity
# can be checked here; the expected noise (ECall methods, default interface methods, "Value does not
# fall within the expected range") is listed in CLAUDE.md.
#
# Usage (in the PowerShell tool, not from Git Bash):
#   & "$env:WINDIR\SysWOW64\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -File tools\plugtest.ps1 `
#     -Dll <mod.dll> -Table <mod.literals> [-ProfileName Purist_v5] [-Eval '<PowerShell>'] [-Log <path>]
#   simulate.py writes the tables to <sim folder>\profile\BepInEx\plugins\RoR2_zh-TW\<mod>.literals.
#   -Eval runs after Translation.SetActive($true) with $asm set to the mod assembly; call
#   Write-Log '<text>' there. The plugin's messages and Write-Log lines go to -Log (UTF-8,
#   default work\plugtest.log), because the console code page mangles Chinese text.
param([string]$Dll, [string]$Table, [string]$ProfileName, [string]$Eval, [string]$Log)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '_common.ps1')

if (-not $Dll -or -not $Table) { throw 'Need -Dll and -Table' }
if ([IntPtr]::Size -ne 4) { throw 'Run this in 32-bit PowerShell (SysWOW64): BepInEx.dll is x86-only' }
$Dll = Get-FullPath $Dll
$Table = Get-FullPath $Table
if (-not $Log) { $Log = Join-Path (Get-ToolsWork '') 'plugtest.log' }
$Log = Get-FullPath $Log
$bep = Join-Path (Resolve-Ror2Profile $ProfileName) 'BepInEx'
$managed = Join-Path (Find-Ror2Game) 'Risk of Rain 2_Data\Managed'
$pluginDll = Join-Path (Split-Path $PSScriptRoot) 'plugin\RoR2_zh-TW.HardcodedText.dll'

if (-not ('PlugTest.Resolver' -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Reflection;

namespace PlugTest {
    public static class Resolver {
        static string[] dirs;
        static Dictionary<string, string> found = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        public static void Install(string[] d) {
            dirs = d;
            AppDomain.CurrentDomain.AssemblyResolve += (s, e) => {
                string name = new AssemblyName(e.Name).Name;
                foreach (var a in AppDomain.CurrentDomain.GetAssemblies())
                    if (a.GetName().Name == name) return a;
                string path;
                if (!found.TryGetValue(name, out path)) {
                    path = null;
                    foreach (var dir in dirs) {
                        var hits = Directory.GetFiles(dir, name + ".dll", SearchOption.AllDirectories);
                        if (hits.Length > 0) { path = hits[0]; break; }
                    }
                    found[name] = path;
                }
                return path == null ? null : Assembly.LoadFrom(path);
            };
        }
    }

    public static class Sink {
        public static readonly List<string> Lines = new List<string>();
        public static Action<string> Make(string prefix) {
            return m => { lock (Lines) Lines.Add(prefix + m); };
        }
    }
}
'@
}

function Write-Log([string]$Text) { [PlugTest.Sink]::Lines.Add($Text) }

[PlugTest.Resolver]::Install([string[]]@($managed, (Join-Path $bep 'core'), (Join-Path $bep 'plugins')))
# Load the mod first so the resolver hands out this copy, not another one found under plugins.
$asm = [Reflection.Assembly]::LoadFrom($Dll)
foreach ($core in 'BepInEx.dll', '0Harmony.dll') { [void][Reflection.Assembly]::LoadFrom((Join-Path $bep "core\$core")) }
[void][Reflection.Assembly]::LoadFrom($pluginDll)

$lines = [IO.File]::ReadAllLines($Table, [Text.Encoding]::UTF8)
$parsed = [RoR2zhTW.Table]::Parse([string[]]$lines, $Table)
$harmony = New-Object HarmonyLib.Harmony 'ror2zhtw.plugtest'
[RoR2zhTW.Patcher]::Apply($harmony, $asm, $parsed, [PlugTest.Sink]::Make('INFO '), [PlugTest.Sink]::Make('WARN '))
[RoR2zhTW.Translation]::SetActive($true)
'slots: ' + [RoR2zhTW.Translation]::SlotCount

if ($Eval) { Invoke-Expression $Eval }

[IO.File]::WriteAllLines($Log, [string[]][PlugTest.Sink]::Lines, (New-Object Text.UTF8Encoding($false)))
'warnings: ' + @([PlugTest.Sink]::Lines | Where-Object { $_.StartsWith('WARN ') }).Count + ', log: ' + $Log
