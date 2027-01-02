param([string]$SourceRoot = (Split-Path $PSScriptRoot -Parent))
# 静态文件检查，不执行 App、XCTest、模拟器或网络请求。
$ErrorActionPreference = 'Stop'
$script:checks = 0
function Check([bool]$condition, [string]$message) {
    if (-not $condition) { throw $message }
    $script:checks++
    Write-Output "PASS $message"
}
$project = [IO.File]::ReadAllText((Join-Path $SourceRoot 'Juji.xcodeproj/project.pbxproj'))
Check ($project.Contains('PRODUCT_BUNDLE_IDENTIFIER = com.killerorange.juji;')) 'Bundle ID unchanged'
Check ($project.Contains('MARKETING_VERSION = 0.5.1;') -and $project.Contains('CURRENT_PROJECT_VERSION = 14;')) 'Version 0.5.1 build 14'
Check (-not ($project -match 'Probes.swift|JujiTests|JujiUITests|product-type.bundle.unit-test|product-type.bundle.ui-testing')) 'No test or probe targets in project'
$definitions = [regex]::Matches($project, '(?m)^\t\t([A-F0-9]{24})(?: /\*[^\r\n]*\*/)? = \{')
$ids = @($definitions | ForEach-Object { $_.Groups[1].Value })
Check (($ids | Select-Object -Unique).Count -eq $ids.Count) 'Project object IDs unique'
foreach ($id in @([regex]::Matches($project, '\b[A-F0-9]{24}\b') | ForEach-Object { $_.Value } | Select-Object -Unique)) {
    Check ($id -in $ids) "Project reference resolves: $id"
}
$phases = [regex]::Matches($project, '(?s)isa = PBXSourcesBuildPhase;.*?files = \((.*?)\);')
Check ($phases.Count -eq 1) 'Only App source phase remains'
$sourceNames = @([regex]::Matches($phases[0].Groups[1].Value, '/\* (\w+\.swift) in Sources \*/') | ForEach-Object { $_.Groups[1].Value })
$appFiles = @(Get-ChildItem -LiteralPath (Join-Path $SourceRoot 'Juji') -File -Filter '*.swift')
Check ($sourceNames.Count -eq $appFiles.Count) 'All App Swift files mapped once'
foreach ($file in $appFiles) { Check ($file.Name -in $sourceNames) "App source mapped: $($file.Name)" }
foreach ($file in Get-ChildItem -LiteralPath $SourceRoot -Recurse -File | Where-Object { $_.Extension -in @('.plist','.xcscheme') }) {
    $xml = New-Object Xml.XmlDocument; $xml.XmlResolver = $null; $xml.Load($file.FullName)
    Check ($null -ne $xml.DocumentElement) "XML readable: $($file.Name)"
}
foreach ($file in Get-ChildItem -LiteralPath (Join-Path $SourceRoot 'Juji/Assets.xcassets') -Recurse -Filter '*.json') {
    $null = [IO.File]::ReadAllText($file.FullName) | ConvertFrom-Json
    Check $true "Asset JSON readable: $($file.Directory.Name)"
}
$scheme = [IO.File]::ReadAllText((Join-Path $SourceRoot 'Juji.xcodeproj/xcshareddata/xcschemes/Juji.xcscheme'))
Check (-not $scheme.Contains('<TestableReference')) 'Scheme has no tests'
$ci = [IO.File]::ReadAllText((Join-Path $SourceRoot 'codemagic.yaml'))
Check ($ci.Contains('xcodebuild build') -and -not ($ci -match 'xcodebuild\s+(test|build-for-testing)|test-without-building')) 'Codemagic only packages App'
Check (@(Get-ChildItem -LiteralPath (Join-Path $SourceRoot '.github/workflows') -File | Where-Object { $_.Extension -in @('.yml','.yaml') }).Count -eq 0) 'GitHub workflows disabled'
$export = [IO.File]::ReadAllText((Join-Path $SourceRoot 'Juji/ExportBackup.swift'))
Check ($export.Contains('manifest.formatVersion = 3') -and $export.Contains('(1...3).contains(manifest.formatVersion)')) 'Backup writes v3 and accepts v1-v3'
$picker = $export.Substring($export.IndexOf('struct RestoreSelectionGate'), $export.IndexOf('enum BackupImport') - $export.IndexOf('struct RestoreSelectionGate'))
Check (-not ($picker -match 'asyncAfter|viewDidDisappear|class RestoreDocumentPicker')) 'Restore lifecycle no longer ends at disappearance or delay'
Check ($picker.Contains('phase == .waiting || phase == .dismissed') -and $picker.Contains('sessionID == id')) 'Late selection and request identity guards present'
$catalogViews = [IO.File]::ReadAllText((Join-Path $SourceRoot 'Juji/CatalogViews.swift'))
Check (-not $catalogViews.Contains('= "openLibrary,googleBooks')) 'Unverified providers not enabled by default'
$probes = [IO.File]::ReadAllText((Join-Path $SourceRoot 'Verification/catalog-probes.json')) | ConvertFrom-Json
Check (@($probes).Count -eq 9 -and @($probes | Where-Object { $_.status -ne $null -or -not $_.error }).Count -eq 0) 'All nine probe failures preserved with no fabricated HTTP result'
$stats = [IO.File]::ReadAllText((Join-Path $SourceRoot 'Juji/StatsView.swift'))
Check (-not $stats.Contains('橘记 · 随手记点什么')) 'Share image slogan removed'
Write-Output "Completed $script:checks static file checks. Swift compile, device behavior and network APIs remain unverified. Automatic tests disabled."