param([switch]$VerifyRecovery)
$ErrorActionPreference = 'Stop'
Push-Location -LiteralPath (Split-Path -Parent $PSScriptRoot)
$project = 'smartgn-acceptance-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
$directory = ".local/$project"
$images = @('admin', 'alerting', 'api-gateway', 'config', 'frontend', 'iam',
    'installation', 'message-broker', 'monitoring', 'payments', 'support', 'telemetry')
$javaServices = @('admin', 'alerting', 'config', 'iam', 'installation',
    'message-broker', 'payments', 'support')
$isolatedEnvironment = @{
    'alerting' = @('NOTIFICATIONS_MODE: simulated')
    'api-gateway' = @(
        'RATE_LIMIT_REDIS_URL: redis://redis:6379'
        'TRUST_PROXY_HOPS: "0"'
        'CORS_ORIGINS: http://localhost:4200,http://localhost:5173,http://localhost:5500'
    )
    'frontend' = @('SMARTGN_GATEWAY_UPSTREAM: api-gateway:8000', 'SMARTGN_GATEWAY_SCHEME: http')
    'iam' = @('IAM_EMAIL_MODE: fixture')
    'installation' = @('CHECKOUT_EMAIL_MODE: local')
    'payments' = @('NIUBIZ_SANDBOX_ENABLED: "false"', 'SUNAT_MODE: local')
}
$compose = @('compose', '-p', $project, '--env-file', '.local/integrated.env',
    '-f', 'compose.integration.yml', '-f', "$directory/compose.override.yml")
function Invoke-AcceptanceCompose([string]$Log, [string[]]$Operation) {
    docker @compose @Operation *> "$directory/$Log.log"
    $result = $LASTEXITCODE
    Get-Content "$directory/$Log.log" -Tail 12
    if ($result -ne 0) { throw "$Log failed. See $directory/$Log.log." }
}
try {
    New-Item -ItemType Directory -Path $directory | Out-Null
    $override = @('services:')
    foreach ($service in $images) {
        $image = if ($service -eq 'frontend') { 'smartgn-frontend:local' } else { "smartgn-dev-${service}:latest" }
        docker image inspect $image --format '{{.Id}}' | Add-Content "$directory/images.txt"
        if ($LASTEXITCODE -ne 0) { throw "Build $image before running clean acceptance." }
        $override += "  ${service}:", "    image: $image", '    ports: !reset []'
        if ($isolatedEnvironment.ContainsKey($service)) {
            $override += '    environment:'
            $override += $isolatedEnvironment[$service] | ForEach-Object { "      $_" }
        }
        if ($javaServices -contains $service) {
            $override += '    healthcheck:', '      start_period: 210s'
        }
    }
    $override += '  verify:', '    volumes:', "      - './${directory}:/state'"
    $override | Set-Content "$directory/compose.override.yml"
    Write-Output "Clean acceptance project $project. Logs are in $directory."
    try {
        Invoke-AcceptanceCompose 'start' @('up', '-d', '--no-build', '--wait', '--wait-timeout', '420')
        Invoke-AcceptanceCompose 'seed' @('run', '--rm', '--no-deps', 'verify', 'python', 'tools/integrated/seed.py')
        Invoke-AcceptanceCompose 'smoke' @('run', '--rm', '--no-deps', 'verify', 'python', 'tools/integrated/smoke.py')
        if ($VerifyRecovery) {
            try {
                & "$PSScriptRoot/smoke-telemetry-recovery.ps1" -ComposeProject $project `
                    -ComposeOverride "$directory/compose.override.yml" *> "$directory/recovery.log"
            } finally {
                Get-Content "$directory/recovery.log" -Tail 15
            }
        }
    } finally {
        Invoke-AcceptanceCompose 'stop' @('stop')
    }
} finally {
    Pop-Location
}
