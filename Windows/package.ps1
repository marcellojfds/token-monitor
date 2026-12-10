param(
    [Parameter(Mandatory)]
    [ValidateSet('win-x64', 'win-arm64')]
    [string]$Runtime,
    [string]$OutputDirectory,
    [switch]$SmokeTest
)

$ErrorActionPreference = 'Stop'
$repo = Split-Path $PSScriptRoot -Parent
if (-not $OutputDirectory) { $OutputDirectory = Join-Path $repo 'dist' }
New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
$output = (Resolve-Path $OutputDirectory).Path
$properties = [xml](Get-Content (Join-Path $PSScriptRoot 'Directory.Build.props') -Raw)
$version = $properties.Project.PropertyGroup.Version
$architecture = $Runtime.Substring(4)
$name = "Token-Monitor-$version-windows-$architecture.zip"
$stage = Join-Path ([System.IO.Path]::GetTempPath()) ("token-monitor-" + [guid]::NewGuid().ToString('N'))
$publish = Join-Path $stage 'Token Monitor'
$project = Join-Path $PSScriptRoot 'Monitor.Windows/Monitor.Windows.csproj'

try {
    dotnet publish $project -c Release -r $Runtime --self-contained true -o $publish
    if ($LASTEXITCODE -ne 0) { throw "dotnet publish failed with exit code $LASTEXITCODE" }
    Copy-Item (Join-Path $repo 'LICENSE') $publish
    Copy-Item (Join-Path $repo 'docs/install-windows.md') $publish
    Copy-Item (Join-Path $PSScriptRoot 'third-party') $publish -Recurse

    $app = Join-Path $publish 'TokenMonitor.exe'
    if (-not (Test-Path -LiteralPath $app -PathType Leaf)) { throw 'Missing Windows executable' }
    if ($SmokeTest) {
        $image = Join-Path $stage 'smoke.png'
        $process = Start-Process -FilePath $app -ArgumentList @('--smoke-test', ('"{0}"' -f $image)) -PassThru
        try {
            if (-not $process.WaitForExit(45000)) {
                $process.Kill()
                throw 'Windows smoke test timed out'
            }
            if ($process.ExitCode -ne 0 -or -not (Test-Path $image) -or -not (Test-Path (Join-Path $stage 'smoke.limits.png'))) {
                throw 'Windows smoke test failed'
            }
        } finally {
            $process.Dispose()
        }
        Copy-Item $image (Join-Path $output "smoke-$architecture.png") -Force
        Copy-Item (Join-Path $stage 'smoke.limits.png') (Join-Path $output "smoke-$architecture-limits.png") -Force

        # Start the production tray entry point with the packaged runtime.
        $tray = Start-Process -FilePath $app -PassThru
        try {
            if ($tray.WaitForExit(2500)) { throw "Tray process exited early ($($tray.ExitCode))" }
        } finally {
            if (-not $tray.HasExited) { $tray.Kill(); $tray.WaitForExit() }
            $tray.Dispose()
        }
    }

    $archive = Join-Path $output $name
    Compress-Archive -LiteralPath $publish -DestinationPath $archive -CompressionLevel Optimal -Force
    $hash = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant()
    "$hash  $name" | Set-Content (Join-Path $output "$name.sha256") -Encoding ascii
    Write-Output $archive
} finally {
    if (Test-Path $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
}
