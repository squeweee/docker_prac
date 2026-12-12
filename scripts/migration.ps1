param([Parameter(Mandatory=$true)][ValidateSet('Check','Backup','StartPostgres','Transfer','Deploy','Verify','Mark')][string]$Action)
$ErrorActionPreference='Stop'
Set-Location (Split-Path $PSScriptRoot -Parent)
$state=if($env:MIGRATION_STATE_DIR){$env:MIGRATION_STATE_DIR}else{'C:\Projects\docker-practice\verification-artifacts\mattermost-state'}
$utf8=[Text.UTF8Encoding]::new($false)
$marker=Join-Path $state '.migration_completed'
$artifacts=Join-Path (Get-Location) 'migration-artifacts'
New-Item -ItemType Directory -Force -Path $state,$artifacts | Out-Null
foreach($name in @('DB_MYSQL_ROOT_PASSWORD','DB_MYSQL_PASSWORD','DB_POSTGRES_PASSWORD','MM_ADMIN_PASSWORD')) {
 if([string]::IsNullOrWhiteSpace([Environment]::GetEnvironmentVariable($name))){throw ('Missing GitHub secret: '+$name)}
}
$envPath=Join-Path $state '.env'
$envLines=foreach($name in @('DB_MYSQL_ROOT_PASSWORD','DB_MYSQL_PASSWORD','DB_POSTGRES_PASSWORD','MM_ADMIN_PASSWORD')){$name+'='+[Environment]::GetEnvironmentVariable($name)}
[IO.File]::WriteAllLines($envPath,$envLines,$utf8)
function Protect([string]$text){foreach($key in @('DB_MYSQL_ROOT_PASSWORD','DB_MYSQL_PASSWORD','DB_POSTGRES_PASSWORD','MM_ADMIN_PASSWORD')){$value=[Environment]::GetEnvironmentVariable($key);if($value){$text=$text.Replace($value,'***')}};return $text}
function Docker([string[]]$Arguments){
 $previous=$ErrorActionPreference
 try{$ErrorActionPreference='Continue';$output=& docker.exe @Arguments 2>&1;$code=$LASTEXITCODE}finally{$ErrorActionPreference=$previous}
 $text=Protect (($output|ForEach-Object{$_.ToString()}) -join "`n")
 if($code -ne 0){[IO.File]::WriteAllText((Join-Path $artifacts ('failure-'+$Action+'.log')),$text,$utf8);throw ('Docker failed in '+$Action+'; sanitized details saved to artifact')}
 return $text
}
function Compose([string[]]$Arguments){Docker (@('compose','--env-file',$envPath,'-p','mattermost-migration','-f','docker-compose.prod.yml')+$Arguments)}
function Api([string]$Path,[string]$Method='Get',$Body=$null,$Headers=@{}) {
 $parameters=@{Uri='http://127.0.0.1:8065/api/v4'+$Path;Method=$Method;Headers=$Headers;UseBasicParsing=$true;TimeoutSec=30}
 if($null -ne $Body){$parameters.ContentType='application/json';$parameters.Body=[Text.Encoding]::UTF8.GetBytes(($Body|ConvertTo-Json -Depth 12 -Compress))}
 Invoke-WebRequest @parameters
}
switch($Action){
 'Check'{
  $done=Test-Path -LiteralPath $marker
  $value=if($done){'true'}else{'false'}
  if($env:GITHUB_OUTPUT){[IO.File]::AppendAllText($env:GITHUB_OUTPUT,"already_migrated=$value`n",$utf8)}
  Write-Output ('already_migrated='+$value)
 }
 'Backup'{
  Docker @('stop','mattermost')|Out-Null
  $backupDir=Join-Path $state 'backups';New-Item -ItemType Directory -Force -Path $backupDir|Out-Null
  $run=if($env:GITHUB_RUN_ID){$env:GITHUB_RUN_ID}else{[DateTime]::UtcNow.ToString('yyyyMMddHHmmss')}
  Docker @('exec','mattermost-mysql','sh','-c','MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysqldump -uroot --single-transaction --routines --triggers --set-gtid-purged=OFF mattermost > /tmp/mattermost-backup.sql')|Out-Null
  $backup=Join-Path $backupDir ('mattermost_mysql_backup_'+$run+'.sql')
  Docker @('cp','mattermost-mysql:/tmp/mattermost-backup.sql',$backup)|Out-Null
  if((Get-Item -LiteralPath $backup).Length -lt 1000){throw 'Backup is empty'}
  Write-Output ('Backup created: '+[IO.Path]::GetFileName($backup))
 }
 'StartPostgres'{Compose @('up','-d','--wait','--wait-timeout','180','db-postgres')|Out-Null;Write-Output 'PostgreSQL 15 is healthy'}
 'Transfer'{
  $mysql=[Environment]::GetEnvironmentVariable('DB_MYSQL_ROOT_PASSWORD')
  $postgres=[Environment]::GetEnvironmentVariable('DB_POSTGRES_PASSWORD')
  # A failed application upgrade may have created additional tables: reset only this migration's target.
  Docker @('exec','mattermost-postgres','psql','-U','mmuser','-d','mattermost','-v','ON_ERROR_STOP=1','-c','DROP SCHEMA IF EXISTS mattermost CASCADE; DROP SCHEMA public CASCADE; CREATE SCHEMA public AUTHORIZATION mmuser;')|Out-Null
  # PostgreSQL has different enum types and migration history: create its native schema with the old app.
  $postgresDsn='postgres://mmuser:'+ $postgres +'@mattermost-postgres:5432/mattermost?sslmode=disable'
  Docker @('run','--rm','--name','mattermost-prz4-native-schema','--network','mattermost_network','--env','MM_SQLSETTINGS_DRIVERNAME=postgres','--env',('MM_SQLSETTINGS_DATASOURCE='+$postgresDsn),'mattermost/mattermost-team-edition:9.5.0','mattermost','db','migrate')|Out-Null
  $result=Docker @('run','--rm','--name','mattermost-prz4-pgloader','--network','mattermost_network','mattermost/mattermost-pgloader:latest','pgloader','--with','include drop',('mysql://root:'+ $mysql +'@mattermost-mysql/mattermost'),('postgresql://mmuser:'+ $postgres +'@mattermost-postgres/mattermost'))
  [IO.File]::WriteAllText((Join-Path $artifacts 'pgloader.log'),$result,$utf8)
  # pgloader stages the MySQL tables in mattermost; copy data into the native PostgreSQL types.
  $copyScript=Join-Path (Split-Path $PSScriptRoot -Parent) 'legacy\copy-to-postgres.sql'
  Docker @('cp',$copyScript,'mattermost-postgres:/tmp/copy-to-postgres.sql')|Out-Null
  Docker @('exec','mattermost-postgres','psql','-U','mmuser','-d','mattermost','-v','ON_ERROR_STOP=1','-f','/tmp/copy-to-postgres.sql')|Out-Null
  $baseline=Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $state 'baseline.json')|ConvertFrom-Json
  $ids=($baseline.messages|ForEach-Object{if($_.id -notmatch '^[a-z0-9]{26}$'){throw 'Invalid baseline ID'};"'"+$_.id+"'"}) -join ','
  $count=Docker @('exec','mattermost-postgres','psql','-U','mmuser','-d','mattermost','-At','-c',('SELECT count(*) FROM public.posts WHERE id IN ('+$ids+');'))
  if([int]$count -ne $baseline.messages.Count){throw 'pgloader did not copy every original message'}
  Write-Output 'MySQL data transferred to PostgreSQL using include drop'
 }
 'Deploy'{Compose @('up','-d','--build','--remove-orphans')|Out-Null;Write-Output 'Mattermost 12.0.1 deployed; orphan legacy containers removed'}
 'Verify'{
  $ping=$null
  for($attempt=0;$attempt -lt 120;$attempt++){try{$ping=Api '/system/ping';if($ping.StatusCode -eq 200){break}}catch{};Start-Sleep -Seconds 3}
  if($null -eq $ping -or $ping.StatusCode -ne 200){throw 'Mattermost API health check failed'}
  $page=Invoke-WebRequest -UseBasicParsing -Uri 'http://127.0.0.1:8065/' -TimeoutSec 30
  if($page.StatusCode -ne 200){throw 'Web interface check failed'}
  $baseline=Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $state 'baseline.json')|ConvertFrom-Json
  $login=Api '/users/login' 'Post' @{login_id=$baseline.username;password=$env:MM_ADMIN_PASSWORD}
  $auth=@{Authorization='Bearer '+$login.Headers['Token']}
  $posts=(Api ('/channels/'+$baseline.channel_id+'/posts?per_page=100') 'Get' $null $auth).Content|ConvertFrom-Json
  foreach($expected in $baseline.messages){$actual=$posts.posts.PSObject.Properties[$expected.id].Value;if($null -eq $actual -or $actual.message -cne $expected.message){throw 'Original private-channel messages were not preserved'}}
  $info=(Api ('/channels/'+$baseline.channel_id) 'Get' $null $auth).Content|ConvertFrom-Json
  if($info.type -ne 'P'){throw 'Private channel was not preserved'}
  Add-Type -AssemblyName System.Net.Http
  $http=[Net.Http.HttpClient]::new()
  $http.DefaultRequestHeaders.Authorization=[Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer',$login.Headers['Token'])
  try{
   foreach($fileCheck in @(@{Path='/users/'+$baseline.user_id+'/image';Hash=$baseline.avatar_sha256},@{Path='/files/'+$baseline.attachment.id;Hash=$baseline.attachment.sha256})){
    $bytes=$http.GetByteArrayAsync('http://127.0.0.1:8065/api/v4'+$fileCheck.Path).GetAwaiter().GetResult()
    $hasher=[Security.Cryptography.SHA256]::Create();try{$digest=([BitConverter]::ToString($hasher.ComputeHash($bytes))).Replace('-','').ToLowerInvariant()}finally{$hasher.Dispose()}
    if($digest -ne $fileCheck.Hash){throw 'Avatar or attachment content changed'}
   }
  }finally{$http.Dispose()}
  $version=$ping.Headers['X-Version-ID']
  $appImage=Docker @('inspect','--format','{{.Config.Image}}','mattermost')
  if($appImage -ne 'mattermost/mattermost-team-edition:12.0.1'){throw 'Unexpected application version'}
  $mysqlRemaining=Docker @('ps','-a','--filter','name=^/mattermost-mysql$','--format','{{.Names}}')
  if($mysqlRemaining.Trim()){throw 'Legacy MySQL container still exists'}
  $dataMounts=(Docker @('inspect','--format','{{json .Mounts}}','mattermost')|ConvertFrom-Json)
  if(-not @($dataMounts|Where-Object{$_.Name -eq 'mattermost_prz4_data' -and $_.Destination -eq '/mattermost/data'}).Count){throw 'Shared data volume not retained'}
  $report=@('HTTP interface: 200','API ping: 200','Application: '+$appImage,'Database: PostgreSQL 15','Private channel preserved: '+$info.name,'Original messages preserved: '+$baseline.messages.Count,'Avatar and attachment SHA256: preserved','Shared file volume: mattermost_prz4_data','Legacy MySQL container: absent')
  [IO.File]::WriteAllLines((Join-Path $state 'verified.txt'),$report,$utf8)
  [IO.File]::WriteAllLines((Join-Path $artifacts 'verification.txt'),$report,$utf8)
  $logs=Compose @('logs','--no-color','--tail','100');[IO.File]::WriteAllText((Join-Path $artifacts 'containers.log'),$logs,$utf8)
  $report|Write-Output
 }
 'Mark'{
  if(-not(Test-Path -LiteralPath (Join-Path $state 'verified.txt'))){throw 'Verification has not completed'}
  [IO.File]::WriteAllText($marker,[DateTime]::UtcNow.ToString('o'),$utf8)
  Write-Output '.migration_completed written after successful verification'
 }
}
