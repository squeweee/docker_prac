param(
    [ValidatePattern('^[a-z0-9][a-z0-9_-]*$')]
    [string]$ProjectName = 'docker-practice-ci'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
Set-Location (Split-Path $PSScriptRoot -Parent)
$utf8 = [Text.UTF8Encoding]::new($false)
$artifactDir = Join-Path (Get-Location) 'ci-artifacts'
New-Item -ItemType Directory -Force -Path $artifactDir | Out-Null
# Clear only the known outputs, so a previous self-hosted run cannot appear as this run's result.
$outputs = @('.env', 'test-report.md', 'deployment-logs.txt', 'docker-images.txt', 'docker-ps.txt')
foreach ($name in $outputs) {
    $path = Join-Path $artifactDir $name
    if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
}
$report = [Collections.Generic.List[string]]::new()
$report.Add('# Deployment Test Report')
$report.Add('- UTC: ' + [DateTime]::UtcNow.ToString('o'))
$composeArgs = @('compose', '--env-file', '.env.ci', '-p', $ProjectName, '-f', 'docker-compose.yml', '-f', 'docker-compose.ci.yml')
$configured = $false
$failure = $null

function Protect-Text([string]$Value) {
    foreach ($key in @('DB_PASSWORD', 'DB_USER', 'DB_NAME')) {
        $secret = [Environment]::GetEnvironmentVariable($key)
        if (-not [string]::IsNullOrEmpty($secret)) { $Value = $Value.Replace($secret, '***') }
    }
    return $Value
}
function Save-Text([string]$Name, [string]$Value) {
    [IO.File]::WriteAllText((Join-Path $artifactDir $Name), (Protect-Text $Value), $utf8)
}
function Invoke-Docker([string[]]$DockerArgs) {
    $previousPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $lines = & docker @DockerArgs 2>&1
        $code = $LASTEXITCODE
    } finally { $ErrorActionPreference = $previousPreference }
    if ($code -ne 0) {
        # Do not expose command output: a failed config/build can contain credentials.
        throw "Docker command failed (exit $code): $($DockerArgs[0])"
    }
    return (($lines | ForEach-Object { $_.ToString() }) -join "`n")
}
function Compose([string[]]$Arguments) {
    return Invoke-Docker -DockerArgs ($composeArgs + $Arguments)
}
function Check([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
    $report.Add('- PASS: ' + $Message)
    Write-Output ('PASS: ' + $Message)
}

try {
    $envLines = @()
    foreach ($key in @('DB_USER', 'DB_PASSWORD', 'DB_NAME', 'APP_PORT')) {
        $value = [Environment]::GetEnvironmentVariable($key)
        if ($key -eq 'APP_PORT' -and [string]::IsNullOrEmpty($value)) {
            $value = '18080'
            $env:APP_PORT = $value
        }
        if ([string]::IsNullOrWhiteSpace($value)) { throw "Required secret is missing: $key" }
        if ($value.Contains("`r") -or $value.Contains("`n")) { throw "Multiline value is unsupported: $key" }
        $envLines += $key + "='" + $value.Replace("'", "\'") + "'"
    }
    $port = 0
    if (-not [int]::TryParse($env:APP_PORT, [ref]$port) -or $port -lt 1024 -or $port -gt 65535) {
        throw 'APP_PORT must be an integer between 1024 and 65535'
    }
    [IO.File]::WriteAllLines((Join-Path (Get-Location) '.env.ci'), $envLines, $utf8)
    Save-Text '.env' "DB_USER=***`nDB_PASSWORD=***`nDB_NAME=***`nAPP_PORT=***`n"
    # Require Compose to read the generated file, rather than inheriting credentials.
    $savedEnv = @{}
    foreach ($key in @('DB_USER', 'DB_PASSWORD', 'DB_NAME', 'APP_PORT')) {
        $savedEnv[$key] = [Environment]::GetEnvironmentVariable($key)
        [Environment]::SetEnvironmentVariable($key, $null)
    }
    try {
        Compose @('config', '--quiet') | Out-Null
        $configured = $true
        Compose @('up', '-d', '--build', '--wait', '--wait-timeout', '120') | Out-Null
    } finally {
        foreach ($key in $savedEnv.Keys) { [Environment]::SetEnvironmentVariable($key, $savedEnv[$key]) }
    }
    Check $true 'Environment file created from secrets; Compose deployment completed'
    foreach ($service in @('app', 'db')) {
        $id = (Compose @('ps', '-q', $service)).Trim()
        Check (-not [string]::IsNullOrEmpty($id)) "$service container exists"
        $state = (Invoke-Docker -DockerArgs @('inspect', '--format', '{{.State.Status}}', $id)).Trim()
        Check ($state -eq 'running') "$service container is running"
        if ($service -eq 'db') {
            $health = (Invoke-Docker -DockerArgs @('inspect', '--format', '{{.State.Health.Status}}', $id)).Trim()
            Check ($health -eq 'healthy') 'PostgreSQL is healthy'
        }
    }
    $baseUrl = "http://127.0.0.1:$port"
    $api = $null
    for ($attempt = 0; $attempt -lt 30; $attempt++) {
        try {
            $api = Invoke-WebRequest -UseBasicParsing -Uri "$baseUrl/api/items" -TimeoutSec 5
            break
        } catch { Start-Sleep -Seconds 2 }
    }
    Check ($null -ne $api -and $api.StatusCode -eq 200) 'API responds with HTTP 200 and reaches the database'
    foreach ($path in @('/', '/app.js', '/style.css')) {
        $response = Invoke-WebRequest -UseBasicParsing -Uri ($baseUrl + $path) -TimeoutSec 10
        Check ($response.StatusCode -eq 200) "Frontend responds with HTTP 200: $path"
    }
    $webItems = ConvertFrom-Json -InputObject $api.Content
    $webItems = @($webItems)
    $sql = "SELECT COALESCE(json_agg(t ORDER BY t.id), '[]'::json) FROM (SELECT id, name FROM items) t;"
    $databaseJson = Compose @('exec', '-T', 'db', 'psql', '-X', '-v', 'ON_ERROR_STOP=1', '-U', $env:DB_USER, '-d', $env:DB_NAME, '-At', '-c', $sql)
    $databaseItems = ConvertFrom-Json -InputObject $databaseJson
    $databaseItems = @($databaseItems)
    Check ($databaseItems.Count -ge 2) 'Database contains seeded records'
    Check ($webItems.Count -eq $databaseItems.Count) 'Database and API record counts match'
    for ($i = 0; $i -lt $databaseItems.Count; $i++) {
        Check ($webItems[$i].id -eq $databaseItems[$i].id -and $webItems[$i].name -ceq $databaseItems[$i].name) "Database and API record $i match (ID and name)"
    }
    $report.Add('- Database records: ' + $databaseItems.Count)
    $report.Add('- API records: ' + $webItems.Count)
    $report.Add('- Result: PASSED')
} catch {
    $failure = Protect-Text $_.Exception.Message
    $report.Add('- Result: FAILED')
    $report.Add('- Error: ' + $failure)
} finally {
    if ($configured) {
        foreach ($capture in @(
            @{ Name = 'deployment-logs.txt'; Args = $composeArgs + @('logs', '--no-color', '--tail', '200') },
            @{ Name = 'docker-ps.txt'; Args = $composeArgs + @('ps', '--all') },
            @{ Name = 'docker-images.txt'; Args = $composeArgs + @('images') }
        )) {
            try { Save-Text $capture.Name (Invoke-Docker -DockerArgs $capture.Args) }
            catch { Save-Text $capture.Name 'Docker diagnostics unavailable' }
        }
    }
    Save-Text 'test-report.md' ($report -join "`n")
    if ($env:GITHUB_STEP_SUMMARY) {
        [IO.File]::AppendAllText($env:GITHUB_STEP_SUMMARY, (Protect-Text ($report -join "`n")) + "`n", $utf8)
    }
    Remove-Item -LiteralPath '.env.ci' -Force -ErrorAction SilentlyContinue
}
if ($failure) { throw $failure }
