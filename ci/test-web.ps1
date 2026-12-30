# Flutter 3.50.1 uses Windows paths for CanvasKit HTTP routes and JS test selectors.
# Run the JS test harness with URL paths without modifying the installed SDK.
[CmdletBinding()]
param(
    [string[]] $Tests = @(
        'test/messaging_keys_browser_test.dart',
        'test/unit/messaging_keys_test.dart',
        'test/unit/message_cipher_test.dart',
        'test/unit/secure_messages_test.dart'
    ),
    [string] $FlutterRoot = $env:FLUTTER_ROOT,
    [string] $Chrome = $env:CHROME_EXECUTABLE,
    [switch] $SyntheticMedia
)
$ErrorActionPreference = 'Stop'
if (!$FlutterRoot) {
    $FlutterRoot = Split-Path (Split-Path (Get-Command flutter.bat).Source)
}
$root = (Resolve-Path -LiteralPath $FlutterRoot).Path
$tools = Join-Path $root 'packages/flutter_tools'
$dart = Join-Path $root 'bin/cache/dart-sdk/bin/dart.exe'
$configFile = Join-Path $tools '.dart_tool/package_config.json'
$config = Get-Content -LiteralPath $configFile -Raw | ConvertFrom-Json
if (!$Chrome) {
    $shell = Get-ChildItem -Path "$env:LOCALAPPDATA\ms-playwright\chromium_headless_shell-*\chrome-win\headless_shell.exe" -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($shell) { $Chrome = $shell.FullName }
}
$originalRoot = $env:FLUTTER_ROOT
$originalChrome = $env:CHROME_EXECUTABLE
$originalTemp = $env:TEMP
$originalTmp = $env:TMP
$tempRoot = Join-Path (Split-Path $root) 'Temp'
$workspace = Join-Path $tempRoot ("kt-js-" + [guid]::NewGuid())
$null = New-Item -ItemType Directory -Path $workspace
Push-Location (Join-Path $PSScriptRoot '../client')
try {
    $env:TEMP = $env:TMP = $workspace
    $env:FLUTTER_ROOT = $root
    if ($Chrome) { $env:CHROME_EXECUTABLE = $Chrome }
    if ($SyntheticMedia -and $config.flutterVersion -ne '3.50.1') {
        throw 'Synthetic media requires the local Flutter 3.50.1 test harness.'
    }
    if ($config.flutterVersion -eq '3.50.1') {
        Copy-Item -LiteralPath (Join-Path $tools 'lib') -Destination $workspace -Recurse
        $loader = Join-Path $workspace 'lib/src/test/flutter_web_platform.dart'
        $source = Get-Content -LiteralPath $loader -Raw
        $source = $source.Replace('_fileSystem.path.fromUri(request.url)', 'request.url.path')
        [IO.File]::WriteAllText($loader, $source)
        if ($SyntheticMedia) {
            # Set both flags on the temporary test launcher only.
            $launcher = Join-Path $workspace 'lib/src/web/chrome.dart'
            $chromeSource = Get-Content -LiteralPath $launcher -Raw
            $marker = "'--disable-extensions',"
            if (!$chromeSource.Contains($marker)) { throw 'Cannot configure virtual media devices.' }
            $chromeSource = $chromeSource.Replace($marker, "$marker '--use-fake-device-for-media-stream=device-count=2', '--use-fake-ui-for-media-stream',")
            [IO.File]::WriteAllText($launcher, $chromeSource)
            $Tests = @('--dart-define=KT_SYNTHETIC_MEDIA=true', 'test/group_video_browser_test.dart')
        }
        foreach ($entry in $config.packages) {
            $entry.rootUri = if ($entry.name -eq 'flutter_tools') {
                ([uri]($workspace + '\')).AbsoluteUri
            } else {
                [uri]::new([uri]$configFile, $entry.rootUri).AbsoluteUri
            }
        }
        $configFile = Join-Path $workspace 'package_config.json'
        [IO.File]::WriteAllText($configFile, ($config | ConvertTo-Json -Depth 8))
    }
    & $dart "--packages=$configFile" (Join-Path $tools 'bin/flutter_tools.dart') test --platform chrome --no-pub --reporter expanded @Tests
    $result = $LASTEXITCODE
} finally {
    Pop-Location
    $env:FLUTTER_ROOT = $originalRoot
    $env:CHROME_EXECUTABLE = $originalChrome
    $env:TEMP = $originalTemp
    $env:TMP = $originalTmp
    $actual = (Resolve-Path -LiteralPath $workspace).Path
    if ((Split-Path $actual) -eq $tempRoot -and (Split-Path $actual -Leaf) -match '^kt-js-[a-f0-9-]{36}$') {
        Remove-Item -LiteralPath $actual -Recurse -Force
    }
}
exit $result
