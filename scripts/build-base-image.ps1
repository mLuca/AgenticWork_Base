<#
.SYNOPSIS
    Builds the shared AgenticWork base Docker image on Windows as <ImageName>:<Version> and :latest.
.DESCRIPTION
    -Version defaults to the contents of base-image/VERSION (bump it whenever the Dockerfile changes).
    An existing version tag is never overwritten unless -Force is given, so a tag pinned in a
    project's .devcontainer/Dockerfile cannot silently change underneath it.
    The image is stamped with OCI labels org.opencontainers.image.{revision,version} (ADR-0007) so
    a local tag can be traced back to the exact template commit it was built from.
.EXAMPLE
    .\scripts\build-base-image.ps1
    .\scripts\build-base-image.ps1 -NoCache -Force
#>
param(
    [string]$ImageName = "agentic-work-base",
    [string]$Version,
    [switch]$NoCache,
    [switch]$Force
)

$ErrorActionPreference = "Stop"
$RepoRoot = Resolve-Path (Join-Path $PSScriptRoot "..")
$BaseDir = Join-Path $RepoRoot "base-image"

if (-not $Version) {
    $Version = (Get-Content -Raw (Join-Path $BaseDir "VERSION")).Trim()
}

$Revision = (& git -C $RepoRoot rev-parse HEAD)
if ($LASTEXITCODE -ne 0 -or -not $Revision) {
    throw "Cannot read the git revision of $RepoRoot (build from a git checkout of the template)."
}
$Revision = $Revision.Trim()
if (& git -C $RepoRoot status --porcelain -- base-image) {
    Write-Warning "base-image/ has uncommitted changes; the revision label ($Revision) will not match the build context."
}

$VersionTag = "${ImageName}:${Version}"
$LatestTag = "${ImageName}:latest"

if (-not $Force -and (& docker images -q $VersionTag)) {
    throw "$VersionTag already exists. Bump base-image/VERSION (preferred), or pass -Force to rebuild it in place."
}

$DockerArgs = @(
    "build",
    "--label", "org.opencontainers.image.revision=$Revision",
    "--label", "org.opencontainers.image.version=$Version",
    "-t", $VersionTag, "-t", $LatestTag
)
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
