param([Parameter(Mandatory=$true)][ValidateSet('Build','Package','Publish','Verify')][string]$Action)
$ErrorActionPreference='Stop'
Set-Location (Split-Path $PSScriptRoot -Parent)
$workspace=(Get-Location).Path
$artifactDirectory=Join-Path $workspace 'deb-artifacts'
New-Item -ItemType Directory -Force -Path $artifactDirectory|Out-Null
$goVersion=if($env:GO_VERSION){$env:GO_VERSION}else{'1.21'}
function Protect([string]$text){foreach($name in @('NEXUS_HOST','NEXUS_USER','NEXUS_PASSWORD')){$value=[Environment]::GetEnvironmentVariable($name);if($value){$text=$text.Replace($value,'***')}};return $text}
function Run-Docker([string[]]$DockerArguments){
 $previous=$ErrorActionPreference
 try{$ErrorActionPreference='Continue';$output=& docker.exe @DockerArguments 2>&1;$code=$LASTEXITCODE}finally{$ErrorActionPreference=$previous}
 $text=Protect (($output|ForEach-Object{$_.ToString()}) -join "`n")
 [IO.File]::WriteAllText((Join-Path $artifactDirectory ($Action.ToLower()+'.txt')),$text,[Text.UTF8Encoding]::new($false))
 Write-Output $text
 if($code -ne 0){throw ('Step '+$Action+' failed with exit '+$code)}
}
$bind='type=bind,source='+$workspace+',target=/workspace'
switch($Action){
 'Build'{Run-Docker @('run','--rm','--name','syspulse-ci-build','--mount',$bind,'--workdir','/workspace',('golang:'+ $goVersion +'-bookworm'),'bash','scripts/build-deb.sh','build')}
 'Package'{Run-Docker @('run','--rm','--name','syspulse-ci-package','--mount',$bind,'--workdir','/workspace',('golang:'+ $goVersion +'-bookworm'),'bash','scripts/build-deb.sh','package')}
 'Publish'{
  foreach($name in @('NEXUS_HOST','NEXUS_USER','NEXUS_PASSWORD')){if(-not [Environment]::GetEnvironmentVariable($name)){throw ('Missing GitHub secret: '+$name)}}
  Run-Docker @('run','--rm','--name','syspulse-ci-publish','--network','syspulse_network','--mount',$bind,'--workdir','/workspace','--env','NEXUS_HOST','--env','NEXUS_USER','--env','NEXUS_PASSWORD','--env','APT_DIST','--env','APT_COMPONENT',('golang:'+ $goVersion +'-bookworm'),'bash','scripts/publish-deb.sh')
 }
 'Verify'{Run-Docker @('run','--rm','--name','syspulse-ci-verify','--network','syspulse_network','--mount',($bind+',readonly'),'--env','NEXUS_HOST','--env','APT_DIST','--env','APT_COMPONENT','ubuntu:22.04','bash','/workspace/scripts/verify-deb.sh')}
}
