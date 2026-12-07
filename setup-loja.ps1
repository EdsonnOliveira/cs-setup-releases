param(
  [string]$Dir = 'C:\Cupom System',
  [string]$Apps = 'gerencial,pdv,pedido,cup',
  [int]$Loja = 0,
  [string]$Version = '',
  [ValidateSet('x64', 'ia32')]
  [string]$Arch = 'x64',
  [string]$Cnpj = '',
  [string]$Whatsapp = '',
  [string]$Codigo = '',
  [string]$Usuario = '',
  [string]$Senha = '',
  [int]$Terminal = 0,
  [string]$Log = '',
  [switch]$SkipActivate,
  [switch]$SkipUpdate,
  [switch]$OnlyDownload
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$Owner = 'EdsonnOliveira'
$Repo = 'cs-setup-releases'
$ApiBase = "https://api.github.com/repos/$Owner/$Repo"

function Test-IsAdmin {
  $id = [Security.Principal.WindowsIdentity]::GetCurrent()
  $principal = New-Object Security.Principal.WindowsPrincipal($id)
  return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Write-CsSetupCliIni {
  param([string]$Root, [int]$IdLoja)
  if ($IdLoja -le 0) { return }
  $atualizacao = Join-Path $Root 'Atualizacao'
  New-Item -ItemType Directory -Force -Path $atualizacao | Out-Null
  $path = Join-Path $atualizacao 'cs-setup-cli.ini'
  @(
    '[Setup]'
    "IdLoja=$IdLoja"
  ) | Set-Content -LiteralPath $path -Encoding ASCII
}

function Get-LatestSetupRelease {
  param([string]$PreferredVersion, [string]$ArchName)
  $headers = @{
    Accept = 'application/vnd.github+json'
    'User-Agent' = 'CupomSystem-setup-loja'
  }
  if ($PreferredVersion) {
    $tag = "v$($PreferredVersion.TrimStart('v'))"
    $release = Invoke-RestMethod -Uri "$ApiBase/releases/tags/$tag" -Headers $headers
  } else {
    $release = Invoke-RestMethod -Uri "$ApiBase/releases/latest" -Headers $headers
  }
  if (-not $release -or $release.draft -or $release.prerelease) {
    throw 'Release oficial do setup nao encontrada (draft/pre-release nao serve).'
  }
  $ver = ([string]$release.tag_name).TrimStart('v')
  if ($ver -notmatch '^\d+\.\d+\.\d+$') {
    throw "Tag invalida: $($release.tag_name)"
  }
  $artifact = if ($ArchName -eq 'ia32') {
    "CupomSystem-Setup-$ver-ia32.exe"
  } else {
    "CupomSystem-Setup-$ver.exe"
  }
  $asset = @($release.assets) | Where-Object { $_.name -eq $artifact -and $_.state -eq 'uploaded' } | Select-Object -First 1
  if (-not $asset) {
    throw "Asset $artifact nao encontrado na release v$ver."
  }
  $shaName = "$artifact.sha256"
  $shaAsset = @($release.assets) | Where-Object { $_.name -eq $shaName -and $_.state -eq 'uploaded' } | Select-Object -First 1
  return [pscustomobject]@{
    Version = $ver
    Artifact = $artifact
    Url = [string]$asset.browser_download_url
    Size = [int64]$asset.size
    ShaUrl = if ($shaAsset) { [string]$shaAsset.browser_download_url } else { '' }
  }
}

function Get-Sha256File {
  param([string]$Path)
  return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}

function Read-ExpectedSha {
  param([string]$ShaUrl, [string]$Artifact)
  if ([string]::IsNullOrWhiteSpace($ShaUrl)) { return '' }
  $raw = (Invoke-WebRequest -Uri $ShaUrl -UseBasicParsing).Content.ToString().Trim()
  if ($raw -match '([A-Fa-f0-9]{64})') {
    return $Matches[1].ToLowerInvariant()
  }
  return ''
}

function Invoke-CupomCli {
  param(
    [string]$Exe,
    [string[]]$CliArgs
  )
  $all = @('--cupom-cli') + $CliArgs
  Write-Host (">> {0} {1}" -f $Exe, ($all -join ' '))
  & $Exe @all
  if ($LASTEXITCODE -ne 0) {
    throw "CLI falhou (exit $LASTEXITCODE): $($all -join ' ')"
  }
}

if (-not (Test-IsAdmin)) {
  throw 'Abra o PowerShell como Administrador. Sem elevacao o setup silencioso sai com codigo 5.'
}

$work = Join-Path $env:TEMP 'cs-setup-loja'
New-Item -ItemType Directory -Force -Path $work | Out-Null
if ([string]::IsNullOrWhiteSpace($Log)) {
  $Log = Join-Path $work 'cs-setup-loja.log'
}

$release = Get-LatestSetupRelease -PreferredVersion $Version -ArchName $Arch
$setupPath = Join-Path $work $release.Artifact
Write-Host "Baixando $($release.Artifact) ($([math]::Round($release.Size / 1MB, 1)) MB)..."
Invoke-WebRequest -Uri $release.Url -OutFile $setupPath -UseBasicParsing

$expected = Read-ExpectedSha -ShaUrl $release.ShaUrl -Artifact $release.Artifact
if ($expected) {
  $actual = Get-Sha256File -Path $setupPath
  if ($actual -ne $expected) {
    throw "SHA256 divergente. esperado=$expected atual=$actual"
  }
  Write-Host "SHA256 ok: $actual"
}

if ($OnlyDownload) {
  Write-Host "Download ok: $setupPath"
  exit 0
}

$argList = @(
  '/S'
  "/DIR=$Dir"
  "/APPS=$Apps"
  "/LOG=$Log"
)
if ($Loja -gt 0) {
  $argList += "/LOJA=$Loja"
}

Write-Host "Instalando em $Dir ..."
$proc = Start-Process -FilePath $setupPath -ArgumentList $argList -Wait -PassThru
Write-Host "Setup saiu com $($proc.ExitCode)"
if ($proc.ExitCode -ne 0 -and $proc.ExitCode -ne 8) {
  throw "Setup falhou (exit $($proc.ExitCode)). Log: $Log"
}

Write-CsSetupCliIni -Root $Dir -IdLoja $Loja

$gerencial = Join-Path $Dir 'APP\Gerencial\CupomSystem.exe'
if (-not (Test-Path -LiteralPath $gerencial)) {
  throw "Gerencial nao encontrado em $gerencial"
}

if (-not $SkipActivate -and $Usuario -and $Senha) {
  Invoke-CupomCli -Exe $gerencial -CliArgs @(
    'auth', 'login',
    '--usuario', $Usuario,
    '--senha', $Senha,
    '--output', 'json'
  )

  if ($Cnpj -and $Whatsapp) {
    $ativar = @(
      'setup', 'ativar',
      '--cnpj', $Cnpj,
      '--whatsapp', $Whatsapp,
      '--output', 'json'
    )
    if ($Loja -gt 0) { $ativar += @('--loja', "$Loja") }
    if ($Codigo) { $ativar += @('--codigo', $Codigo) }
    Invoke-CupomCli -Exe $gerencial -CliArgs $ativar
  }

  if ($Terminal -gt 0) {
    Invoke-CupomCli -Exe $gerencial -CliArgs @(
      'pdv', 'terminal', 'cadastrar',
      '--codigo', "$Terminal",
      '--tipo', 'normal',
      '--output', 'json'
    )
  }
}

if (-not $SkipUpdate) {
  Invoke-CupomCli -Exe $gerencial -CliArgs @('atualizar', '--app', 'todos', '--verificar', '--output', 'json')
  Invoke-CupomCli -Exe $gerencial -CliArgs @('atualizar', '--app', 'todos', '--sim', '--output', 'json')
}

Write-Host "Concluido. Setup $($release.Version) em $Dir"
Write-Host "Log: $Log"
exit 0
