<#
.SYNOPSIS
  One-time local setup of the IoT Pole & Fan Monitoring backend on Windows.

.DESCRIPTION
  Uses a PostgreSQL server you already run (default: localhost:5432, user "postgres").
    1. Asks for that PostgreSQL user's password. You type it; it is written only to backend\.env.
    2. Creates the databases iot_monitoring and iot_monitoring_test if they do not exist.
    3. Creates backend\.env from backend\.env.example with a freshly generated JWT_SECRET, or,
       if backend\.env already exists, updates its DATABASE_URL and TEST_DATABASE_URL lines.
    4. Installs backend dependencies if they are missing and creates the tables (migrations).
    5. Adds DEMO data (demo sites, poles, accounts and device keys) unless -NoDemo is given.
       Every run of the demo seed issues NEW demo passwords and device keys.

  This is for a local development machine. For servers, see docs/deployment.md
  (least-privilege database roles, secrets handling, HTTPS).

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\setup-local.ps1

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\setup-local.ps1 -DbPort 5433 -DbUser myuser -NoDemo
#>
param(
  [string]$DbHost = 'localhost',
  [int]$DbPort = 5432,
  [string]$DbUser = 'postgres',
  [string]$Database = 'iot_monitoring',
  [string]$PsqlPath = '',
  [switch]$NoDemo
)

$root = $PSScriptRoot
$backend = Join-Path $root 'backend'
$envFile = Join-Path $backend '.env'
$template = Join-Path $backend '.env.example'
$accountsFile = Join-Path $root 'simulator\configuration\demo-accounts.local.json'
$prevPgPassword = $env:PGPASSWORD
$pushed = $false
$failed = $false

function Write-Step([string]$msg) { Write-Host "`n==> $msg" -ForegroundColor Cyan }

function Invoke-Psql([string]$db, [string]$sql) {
  $out = & $PsqlPath -h $DbHost -p $DbPort -U $DbUser -d $db -v ON_ERROR_STOP=1 -X -q -t -A -c $sql
  if ($LASTEXITCODE -ne 0) { throw "psql exited with code $LASTEXITCODE" }
  return "$out".Trim()
}

function New-Secret {
  $bytes = New-Object byte[] 48
  $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
  try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
  return [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
}

function Set-EnvLine([string[]]$lines, [string]$key, [string]$value) {
  $found = $false
  $result = New-Object System.Collections.Generic.List[string]
  foreach ($l in $lines) {
    if ($l -match "^\s*$key\s*=") { $result.Add("$key=$value"); $found = $true } else { $result.Add($l) }
  }
  if (-not $found) { $result.Add("$key=$value") }
  return ,$result.ToArray()
}

try {
  if ($Database -notmatch '^[a-z_][a-z0-9_]*$') {
    throw "Database name '$Database' may contain only lowercase letters, digits and underscores."
  }
  $testDatabase = "${Database}_test"
  if (-not (Test-Path $template)) { throw "backend\.env.example not found. Run this script from the project folder." }

  # --- Tools ---------------------------------------------------------------
  Write-Step 'Checking tools'
  if (-not (Get-Command node -ErrorAction SilentlyContinue)) {
    throw 'Node.js is not installed. Install version 22 or newer from https://nodejs.org and run this again.'
  }
  if (-not $PsqlPath) {
    $cmd = Get-Command psql -ErrorAction SilentlyContinue
    if ($cmd) {
      $PsqlPath = $cmd.Source
    } else {
      $found = Get-ChildItem 'C:\Program Files\PostgreSQL\*\bin\psql.exe' -ErrorAction SilentlyContinue |
        Sort-Object { [int]($_.Directory.Parent.Name -replace '[^\d]', '') } -Descending |
        Select-Object -First 1
      if ($found) { $PsqlPath = $found.FullName }
    }
  }
  if (-not $PsqlPath -or -not (Test-Path $PsqlPath)) {
    throw 'psql.exe was not found. Install PostgreSQL, or pass -PsqlPath "C:\path\to\psql.exe".'
  }
  Write-Host "Node $(node --version); psql: $PsqlPath"

  # --- Password --------------------------------------------------------------
  if ($env:PGPASSWORD) {
    $password = $env:PGPASSWORD
    Write-Host 'Using the password from the PGPASSWORD environment variable.'
  } else {
    $secure = Read-Host "Password for PostgreSQL user '$DbUser' (the one chosen when PostgreSQL was installed)" -AsSecureString
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try { $password = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
    $env:PGPASSWORD = $password
  }

  # --- Databases -------------------------------------------------------------
  Write-Step "Connecting to PostgreSQL at ${DbHost}:$DbPort as $DbUser"
  try {
    $version = Invoke-Psql 'postgres' 'SHOW server_version'
  } catch {
    throw ("Could not connect to PostgreSQL. Check the password, and that the PostgreSQL service is running " +
      "(Windows: open services.msc and start 'postgresql-x64-NN'). Different port or user? Use -DbPort / -DbUser.")
  }
  Write-Host "Connected (PostgreSQL $version)"
  foreach ($db in @($Database, $testDatabase)) {
    if ((Invoke-Psql 'postgres' "SELECT 1 FROM pg_database WHERE datname = '$db'") -eq '1') {
      Write-Host "Database $db already exists"
    } else {
      Invoke-Psql 'postgres' "CREATE DATABASE $db" | Out-Null
      Write-Host "Created database $db"
    }
  }

  # --- backend\.env ------------------------------------------------------------
  Write-Step 'Writing backend\.env'
  if (Test-Path $envFile) {
    $lines = [IO.File]::ReadAllLines($envFile)
    $action = 'Updated the database lines in'
  } else {
    $lines = [IO.File]::ReadAllLines($template)
    $action = 'Created'
  }
  $userPart = [uri]::EscapeDataString($DbUser)
  $passPart = [uri]::EscapeDataString($password)
  $lines = Set-EnvLine $lines 'DATABASE_URL' "postgres://${userPart}:${passPart}@${DbHost}:$DbPort/$Database"
  $lines = Set-EnvLine $lines 'TEST_DATABASE_URL' "postgres://${userPart}:${passPart}@${DbHost}:$DbPort/$testDatabase"
  $jwtLine = $lines | Where-Object { $_ -match '^\s*JWT_SECRET\s*=' } | Select-Object -First 1
  $jwt = ''
  if ($jwtLine) { $jwt = ($jwtLine -split '=', 2)[1].Trim() }
  if ($jwt.Length -lt 32 -or $jwt -match '^YOUR_') {
    $lines = Set-EnvLine $lines 'JWT_SECRET' (New-Secret)
    Write-Host 'Generated a new random JWT_SECRET'
  }
  [IO.File]::WriteAllLines($envFile, $lines, (New-Object Text.UTF8Encoding $false))
  Write-Host "$action backend\.env"

  # --- Dependencies, tables, demo data ----------------------------------------
  Push-Location $backend
  $pushed = $true
  if (-not (Test-Path (Join-Path $backend 'node_modules\.bin'))) {
    Write-Step 'Installing backend dependencies (npm install)'
    & npm.cmd install
    if ($LASTEXITCODE -ne 0) { throw 'npm install failed (see the messages above).' }
  }
  Write-Step 'Creating tables (npm run migrate)'
  & npm.cmd run migrate
  if ($LASTEXITCODE -ne 0) { throw 'Migrations failed (see the messages above).' }

  if (-not $NoDemo) {
    Write-Step 'Adding DEMO data (npm run seed:demo)'
    & npm.cmd run seed:demo
    if ($LASTEXITCODE -ne 0) { throw 'Demo seed failed (see the messages above).' }
  }

  Write-Host "`nSetup finished." -ForegroundColor Green
  if (-not $NoDemo -and (Test-Path $accountsFile)) {
    Write-Host "`nDemo logins for THIS computer (also saved in simulator\configuration\demo-accounts.local.json):"
    $accounts = (Get-Content $accountsFile -Raw | ConvertFrom-Json).accounts
    foreach ($a in $accounts) { Write-Host ("  {0,-12} {1}  /  {2}" -f $a.role, $a.email, $a.password) }
  }
  Write-Host "`nNext:"
  Write-Host '  1. Start the API (keep this window open):   cd backend; npm run dev'
  if (-not $NoDemo) {
    Write-Host '  2. In a second window, send DEMO readings:  cd simulator; node index.mjs --scenario demo --api http://127.0.0.1:8080'
  }
  Write-Host '  Then open the app (see docs\setup.md, section 4).'
} catch {
  Write-Host "`nSETUP STOPPED: $($_.Exception.Message)" -ForegroundColor Red
  $failed = $true
} finally {
  $env:PGPASSWORD = $prevPgPassword
  if ($pushed) { Pop-Location }
}
if ($failed) { exit 1 }
