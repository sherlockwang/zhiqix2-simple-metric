param([string]$Output = (Join-Path $PSScriptRoot 'TrainerPower.exe'))
$ErrorActionPreference = 'Stop'
$framework = Join-Path $env:windir 'Microsoft.NET\Framework64\v4.0.30319'
$metadata = Join-Path $env:windir 'System32\WinMetadata'
$references = foreach ($name in @('System.Runtime','System.Runtime.WindowsRuntime','System.Threading.Tasks',
    'System.Runtime.InteropServices.WindowsRuntime','System.Windows.Forms','System.Drawing','System.Xaml',
    'WPF\PresentationFramework','WPF\PresentationCore','WPF\WindowsBase')) {
    '/reference:' + (Join-Path $framework ($name + '.dll'))
}
$references += Get-ChildItem -LiteralPath $metadata -Filter '*.winmd' | ForEach-Object { '/reference:' + $_.FullName }
$files = @(Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.cs' | ForEach-Object { $_.FullName })
& (Join-Path $framework 'csc.exe') /nologo /target:winexe /platform:x64 /optimize+ /codepage:65001 `
    "/out:$Output" "/resource:$(Join-Path $PSScriptRoot 'Window.xaml'),Window.xaml" `
    "/win32manifest:$(Join-Path $PSScriptRoot 'app.manifest')" "/win32icon:$(Join-Path $PSScriptRoot 'app.ico')" $references $files
if ($LASTEXITCODE -ne 0) { throw "Compiler exited with $LASTEXITCODE" }
