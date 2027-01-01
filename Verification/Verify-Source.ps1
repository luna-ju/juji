param([string]$SourceRoot = (Split-Path $PSScriptRoot -Parent))
$ErrorActionPreference = 'Stop'
$script:checks = 0
function Check([bool]$condition, [string]$message) {
    if (-not $condition) { throw $message }
    $script:checks++
    Write-Output "PASS $message"
}
$project = [IO.File]::ReadAllText((Join-Path $SourceRoot 'Juji.xcodeproj/project.pbxproj'))
Check ($project.Contains('PRODUCT_BUNDLE_IDENTIFIER = com.killerorange.juji;')) 'Main Bundle ID retained'
Check (-not $project.Contains('Probes.swift')) 'Probe excluded from build target'
Check ($project.Contains('MARKETING_VERSION = 0.5.0;')) 'Version 0.5.0'
$phases = [regex]::Matches($project, '(?s)isa = PBXSourcesBuildPhase;.*?files = \((.*?)\);')
Check ($phases.Count -eq 3) 'Three distinct source build phases'
Check (-not ($phases[0].Groups[1].Value -match 'JujiTests|JujiUITests')) 'Test sources excluded from App source phase'
Check ($phases[1].Groups[1].Value.Contains('JujiTests.swift')) 'Unit tests included in test phase'
Check ($phases[2].Groups[1].Value.Contains('JujiUITests.swift')) 'UI tests included in test phase'
foreach ($file in Get-ChildItem -LiteralPath $SourceRoot -Recurse -Filter '*.swift') {
    $text = [IO.File]::ReadAllText($file.FullName)
    # Structural check only; this does not replace the Swift compiler/type checker.
    $code = [regex]::Replace($text, '(?s)/\*.*?\*/|//[^\r\n]*|"(?:\\.|[^"\\])*"', '')
    $stack = New-Object 'Collections.Generic.Stack[char]'
    foreach ($c in $code.ToCharArray()) {
        if ('({['.Contains([string]$c)) { $stack.Push($c) }
        elseif (')}]'.Contains([string]$c)) {
            if ($stack.Count -eq 0) { throw "Unexpected closing token: $($file.Name)" }
            $open = $stack.Pop()
            if (('({['.IndexOf($open)) -ne (')}]'.IndexOf($c))) { throw "Unbalanced tokens: $($file.Name)" }
        }
    }
    Check ($stack.Count -eq 0) "Balanced structural tokens: $($file.Name)"
}
foreach ($file in Get-ChildItem -LiteralPath $SourceRoot -Recurse -File | Where-Object { $_.Extension -eq '.plist' -or $_.Extension -eq '.xcscheme' }) {
    $xml = New-Object Xml.XmlDocument
    $xml.XmlResolver = $null
    $xml.Load($file.FullName)
    Check ($null -ne $xml.DocumentElement) "XML parse: $($file.Name)"
}
foreach ($file in Get-ChildItem -LiteralPath (Join-Path $SourceRoot 'Juji/Assets.xcassets') -Recurse -Filter '*.json') {
    $null = [IO.File]::ReadAllText($file.FullName) | ConvertFrom-Json
    Check $true "Asset JSON parse: $($file.Directory.Name)"
}
$export = [IO.File]::ReadAllText((Join-Path $SourceRoot 'Juji/ExportBackup.swift'))
$picker = $export.Substring($export.IndexOf('struct BackupPickerPresenter'), $export.IndexOf('enum BackupImport') - $export.IndexOf('struct BackupPickerPresenter'))
Check (-not ($picker -match 'connectedScenes|asyncAfter|asCopy: false')) 'Restore picker uses attached controller, copy mode, dismissal completion'
Check ($picker.Contains('documentPickerWasCancelled')) 'Picker cancellation callback present'
Check ($picker.Contains('didPickDocumentsAt')) 'Picker selection callback present'
Check ($export.Contains('manifest.formatVersion = 2')) 'Encrypted-image backup version declared'
$workflow = [IO.File]::ReadAllText((Join-Path $SourceRoot '.github/workflows/build-unsigned.yml'))
Check ($workflow.IndexOf('build-for-testing') -lt $workflow.IndexOf('recordVideo')) 'Simulator compilation precedes recording'
Check ($workflow.Contains('test-without-building')) 'Recording does not include recompilation'
Check (-not $workflow.Contains('sleep 2')) 'Fixed recording sleep removed'
$tests = [IO.File]::ReadAllText((Join-Path $SourceRoot 'JujiTests/JujiTests.swift'))
$uiTests = [IO.File]::ReadAllText((Join-Path $SourceRoot 'JujiUITests/JujiUITests.swift'))
Write-Output "Unit test functions: $([regex]::Matches($tests, 'func test\w+').Count) (not executed here)"
Write-Output "UI test functions: $([regex]::Matches($uiTests, 'func test\w+').Count) (not executed here)"
Write-Output "Completed $script:checks source checks. Xcode build and XCTest still required."
