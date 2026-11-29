<#
.SYNOPSIS
    Builds the shared AgenticWork base Docker image on Windows with both a versioned tag and :latest.
.EXAMPLE
    .\scripts\build-base-image.ps1
    .\scripts\build-base-image.ps1 -Version "2026.11.29" -NoCache
#>
param(
    [string]$ImageName = "agentic-work-base",
    [string]$Version = (Get-Date -Format "yyyy.MM.dd"),
    [switch]$NoCache
)

$ErrorActionPreference = "Stop"
$RepoRoot = Resolve-Path (Join-Path $PSScriptRoot "..")
$BaseDir = Join-Path $RepoRoot "base-image"

$VersionTag = "${ImageName}:${Version}"
$LatestTag = "${ImageName}:latest"

$DockerArgs = @("build", "-t", $VersionTag, "-t", $LatestTag)
if ($NoCache) {
    $DockerArgs += "--no-cache"
}
$DockerArgs += $BaseDir

Write-Host "==> Building $VersionTag (and $LatestTag) from $BaseDir ..." -ForegroundColor Cyan
& docker @DockerArgs
if ($LASTEXITCODE -ne 0) {
    throw "docker build failed with exit code $LASTEXITCODE"
}

Write-Host "==> Built $VersionTag and $LatestTag successfully." -ForegroundColor Green
Write-Host "    Pin a project to this build via: ARG BASE_IMAGE_TAG=$Version"
