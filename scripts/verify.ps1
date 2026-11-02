$ErrorActionPreference = 'Stop'
Set-Location (Split-Path $PSScriptRoot -Parent)
$artifactDir = Join-Path (Get-Location) 'verification-artifacts'
New-Item -ItemType Directory -Force -Path $artifactDir | Out-Null
$report = [Collections.Generic.List[string]]::new()
function Record([string]$Message) {
    Write-Output $Message
    $report.Add($Message)
    [IO.File]::WriteAllLines((Join-Path $artifactDir 'checks.txt'), $report, [Text.UTF8Encoding]::new($false))
}
function Check([bool]$Condition, [string]$Message) {
    if (-not $Condition) { Record "FAIL: $Message"; throw $Message }
    Record "PASS: $Message"
}
function Invoke-Docker([string[]]$DockerArgs) {
    $result = & docker @DockerArgs
    if ($LASTEXITCODE -ne 0) { throw "Docker failed: $($DockerArgs[0]) $($DockerArgs[1]) (exit $LASTEXITCODE)" }
    return ($result -join "`n")
}
function Get-Items {
    $response = Invoke-WebRequest -UseBasicParsing -Uri 'http://127.0.0.1:8080/api/items' -TimeoutSec 10
    if ($response.StatusCode -ne 200) { throw 'API is not HTTP 200' }
    $parsedItems = $response.Content | ConvertFrom-Json
    foreach ($item in $parsedItems) { Write-Output $item }
}
function Wait-Items {
    for ($attempt = 0; $attempt -lt 30; $attempt++) {
        try { return Get-Items } catch { Start-Sleep -Seconds 1 }
    }
    throw 'API did not become available'
}

Record ('Date (Europe/Moscow): ' + [TimeZoneInfo]::ConvertTimeBySystemTimeZoneId([DateTime]::UtcNow, 'Russian Standard Time').ToString('yyyy-MM-dd HH:mm:ss'))
Invoke-Docker -DockerArgs @('compose', 'config', '-q') | Out-Null
Record 'PASS: docker compose config -q (exit 0)'
foreach ($path in @('/', '/style.css', '/app.js')) {
    $response = Invoke-WebRequest -UseBasicParsing -Uri ('http://127.0.0.1:8080' + $path) -MaximumRedirection 0 -TimeoutSec 10
    Check ($response.StatusCode -eq 200) "HTTP 200 $path; Content-Type: $($response.Headers['Content-Type'])"
}
$initialItems = @(Get-Items)
Check (($initialItems.name -contains 'first item') -and ($initialItems.name -contains 'second item')) 'API contains both seeded database records'
Record ('API JSON: ' + (ConvertTo-Json -InputObject $initialItems -Compress))
$appID = Invoke-Docker -DockerArgs @('compose', 'ps', '-q', 'app')
$dbID = Invoke-Docker -DockerArgs @('compose', 'ps', '-q', 'db')
$health = Invoke-Docker -DockerArgs @('inspect', '--format', '{{.State.Health.Status}}', $dbID)
Check ($health -eq 'healthy') 'PostgreSQL is healthy'
$ports = Invoke-Docker -DockerArgs @('inspect', '--format', '{{json .HostConfig.PortBindings}}', $dbID)
Check ($ports -in @('{}', 'null')) "PostgreSQL has no published ports: $ports"
$appPorts = Invoke-Docker -DockerArgs @('inspect', '--format', '{{json .HostConfig.PortBindings}}', $appID)
Check ($appPorts -match '127.0.0.1' -and $appPorts -match '8080') "App is published on loopback: $appPorts"
$user = Invoke-Docker -DockerArgs @('inspect', '--format', '{{.Config.User}}', $appID)
Check ($user -eq '65532:65532') "Container user: $user"
$processes = Invoke-Docker -DockerArgs @('top', $appID, '-eo', 'pid,uid,gid,args')
Check ($processes -match '65532\s+65532\s+/app/app') 'Actual app process UID/GID are 65532/65532'
Record $processes
$size = [long](Invoke-Docker -DockerArgs @('image', 'inspect', '--format', '{{.Size}}', 'docker-practice-lesson-app:1.0.0'))
Check ($size -lt 30000000) "Image size $size bytes < 30,000,000 bytes ($([Math]::Round($size / 1000000, 3)) MB)"
$mounts = Invoke-Docker -DockerArgs @('inspect', '--format', '{{json .Mounts}}', $appID)
Check ($mounts -eq '[]') 'App has no host mounts; frontend is included in the image'

$archive = Join-Path $artifactDir 'app-rootfs.tar'
Invoke-Docker -DockerArgs @('export', '--output', $archive, $appID) | Out-Null
$files = @(& tar -tf $archive)
if ($LASTEXITCODE -ne 0) { throw 'Cannot list root filesystem archive' }
$forbidden = @($files | Where-Object { $_ -match '(^|/)(sh|bash|dash|ash|busybox|go|gcc|apk|apt|apt-get)$' })
Check ($forbidden.Count -eq 0) 'Filesystem has no shell, busybox, Go compiler or package manager'
foreach ($file in @('app/app', 'app/static/index.html', 'app/static/app.js', 'app/static/style.css')) {
    Check ($files -contains $file) "Image contains $file"
}
Check (@($files | Where-Object { $_ -match '(^|/)\.env($|\.)' }).Count -eq 0) 'No .env files in runtime filesystem'
& tar -xf $archive -C $artifactDir app/app
if ($LASTEXITCODE -ne 0) { throw 'Cannot extract app binary' }
$elf = [IO.File]::ReadAllBytes((Join-Path $artifactDir 'app/app'))
Check (($elf[0] -eq 127) -and ($elf[1] -eq 69) -and ($elf[2] -eq 76) -and ($elf[3] -eq 70) -and ($elf[4] -eq 2) -and ($elf[5] -eq 1)) 'App binary is ELF64 little-endian'
$programOffset = [BitConverter]::ToUInt64($elf, 32)
$programEntrySize = [BitConverter]::ToUInt16($elf, 54)
$programCount = [BitConverter]::ToUInt16($elf, 56)
$dynamicHeaders = 0
for ($i = 0; $i -lt $programCount; $i++) {
    $programType = [BitConverter]::ToUInt32($elf, [int]($programOffset + $i * $programEntrySize))
    if ($programType -in @(2, 3)) { $dynamicHeaders++ }
}
Check ($dynamicHeaders -eq 0) 'Static ELF: no PT_INTERP and no PT_DYNAMIC program headers'

$dbUser = ((Get-Content -Encoding UTF8 .env | Where-Object { $_ -match '^DB_USER=' }) -split '=', 2)[1]
$dbName = ((Get-Content -Encoding UTF8 .env | Where-Object { $_ -match '^DB_NAME=' }) -split '=', 2)[1]
$marker = 'persistence-check-20261102'
$sql = "INSERT INTO items (name) SELECT '$marker' WHERE NOT EXISTS (SELECT 1 FROM items WHERE name = '$marker'); SELECT id, name FROM items ORDER BY id;"
$sqlOutput = Invoke-Docker -DockerArgs @('compose', 'exec', '-T', 'db', 'psql', '-U', $dbUser, '-d', $dbName, '-At', '-c', $sql)
Record ('SQL before recreation: ' + $sqlOutput)
$before = @(Get-Items)
Check ($before.name -contains $marker) 'Inserted persistence marker is visible through the API'
$volumeBefore = ((Invoke-Docker -DockerArgs @('inspect', '--format', '{{json .Mounts}}', $dbID) | ConvertFrom-Json) | Where-Object { $_.Type -eq 'volume' }).Name
Invoke-Docker -DockerArgs @('compose', 'up', '-d', '--force-recreate') | Out-Null
$after = @(Wait-Items)
$newAppID = Invoke-Docker -DockerArgs @('compose', 'ps', '-q', 'app')
$newDbID = Invoke-Docker -DockerArgs @('compose', 'ps', '-q', 'db')
Check (($newAppID -ne $appID) -and ($newDbID -ne $dbID)) 'Both app and db containers were recreated'
$volumeAfter = ((Invoke-Docker -DockerArgs @('inspect', '--format', '{{json .Mounts}}', $newDbID) | ConvertFrom-Json) | Where-Object { $_.Type -eq 'volume' }).Name
Check ($volumeBefore -eq $volumeAfter -and $volumeBefore -ne '') "Same database volume retained: $volumeAfter"
Check ((ConvertTo-Json -InputObject $before -Compress) -eq (ConvertTo-Json -InputObject $after -Compress)) 'All rows and IDs persisted after recreation'
Record ('API after recreation: ' + (ConvertTo-Json -InputObject $after -Compress))
Record ('App IDs before/after: ' + $appID + ' / ' + $newAppID)
Record ('DB IDs before/after: ' + $dbID + ' / ' + $newDbID)
Record (Invoke-Docker -DockerArgs @('compose', 'ps'))
$logs = Invoke-Docker -DockerArgs @('compose', 'logs', '--no-color', '--tail', '30', 'app', 'db')
Record $logs
Check ($logs -notmatch '(?im)\b(FATAL|PANIC)\b') 'No FATAL or PANIC in current container logs'
Record 'Verification completed; project services remain running.'
