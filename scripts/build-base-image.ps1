<#
.SYNOPSIS
    Builds the shared AgenticWork base Docker image once on Windows.
.EXAMPLE
    .\scripts\build-base-image.ps1
    .\scripts\build-base-image.ps1 -NoCache
#>
param(
    [string]$Tag = "agentic-work-base:latest",
    [switch]$NoCache
)

$ErrorActionPreference = "Stop"
$RepoRoot = Resolve-Path (Join-Path $PSScriptRoot "..")
$BaseDir = Join-Path $RepoRoot "base-image"

$DockerArgs = @("build", "-t", $Tag)
if ($NoCache) {
    $DockerArgs += "--no-cache"
}
$DockerArgs += $BaseDir

Write-Host "==> Building $Tag from $BaseDir ..." -ForegroundColor Cyan
& docker @DockerArgs
if ($LASTEXITCODE -ne 0) {
    throw "docker build failed with exit code $LASTEXITCODE"
}

Write-Host "==> Built $Tag successfully." -ForegroundColor Green
Write-Host "    You can now reopen any project based on this template in a DevContainer."
