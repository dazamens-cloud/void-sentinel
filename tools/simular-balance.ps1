# ═══════════════════════════════════════════════════
# Lanza el simulador de balance de Void Sentinel con el guardado del jugador
# respaldado.
#
#   powershell -File tools\simular-balance.ps1 --partidas=5 --politica=todas --velocidad=8
#
# Los argumentos son los mismos que SimuladorBalance.gd (ver su cabecera).
#
# Respalda user:// ANTES y lo restaura DESPUÉS, desde fuera de Godot, igual que
# tools\tests\ejecutar-pruebas.ps1: los autoloads guardan al cerrarse, así que
# una restauración hecha dentro del propio simulador llega tarde y deja el
# guardado pisado.
#
# El respaldo NO va a %TEMP%. El 2026-10-13 el PC se reinició en mitad de una
# tanda de varios días: el `finally` no llegó a ejecutarse, Windows vació %TEMP%
# y el guardado real se perdió. Por eso ahora:
#   - el respaldo vive en el proyecto (tools\balance\.guardado-respaldo), en D:
#   - un fichero PENDIENTE marca que hay una tanda a medias, y el siguiente
#     arranque restaura ANTES de respaldar, en vez de respaldar el guardado sucio.
# ═══════════════════════════════════════════════════

param([Parameter(ValueFromRemainingArguments = $true)] [string[]] $SimArgs)

$ErrorActionPreference = 'Stop'

$godot = if ($env:GODOT) { $env:GODOT } else { "$env:USERPROFILE\bin\godot.exe" }
if (-not (Test-Path $godot)) {
    Write-Host "No encuentro Godot en $godot. Define la variable GODOT con la ruta." -ForegroundColor Red
    exit 1
}

$proyecto  = Split-Path $PSScriptRoot -Parent
$userDir   = "$env:APPDATA\Godot\app_userdata\Void Sentinel"
$backup    = Join-Path $PSScriptRoot "balance\.guardado-respaldo"
$pendiente = Join-Path $backup "PENDIENTE"
$log       = Join-Path $PSScriptRoot "balance\ultima-tanda.log"

function Restaurar-Guardado {
    if (-not (Test-Path $userDir)) { New-Item -ItemType Directory -Path $userDir -Force | Out-Null }
    Get-ChildItem "$backup\*.save" -ErrorAction SilentlyContinue |
        Copy-Item -Destination $userDir -Force
    # Los ficheros que el simulador creó y no existían antes se retiran.
    foreach ($f in Get-ChildItem "$userDir\*.save" -ErrorAction SilentlyContinue) {
        if (-not (Test-Path (Join-Path $backup $f.Name))) { Remove-Item $f.FullName -Force }
    }
    Remove-Item $pendiente -Force -ErrorAction SilentlyContinue
}

# ── Tanda anterior interrumpida ─────────────────────
if (Test-Path $pendiente) {
    Write-Host "La tanda anterior no llego a restaurar el guardado. Restaurando ahora." -ForegroundColor Yellow
    Restaurar-Guardado
}

# ── Respaldo ────────────────────────────────────────
if (Test-Path $backup) { Remove-Item $backup -Recurse -Force }
New-Item -ItemType Directory -Path $backup -Force | Out-Null
if (Test-Path $userDir) {
    Get-ChildItem "$userDir\*.save" -ErrorAction SilentlyContinue | Copy-Item -Destination $backup
}
Set-Content -Path $pendiente -Value (Get-Date -Format s) -Encoding utf8
$n = (Get-ChildItem "$backup\*.save" -ErrorAction SilentlyContinue).Count
Write-Host "Guardado respaldado ($n ficheros) en $backup"

$salida = 1
try {
    # Igual que en ejecutar-pruebas.ps1: la ruta lleva espacios y Start-Process
    # no entrecomilla los argumentos, así que va entre comillas a mano.
    $godotArgs = @('--path', "`"$proyecto`"", '--headless', 'tools/SimuladorBalance.tscn', '--') + $SimArgs
    $p = Start-Process -FilePath $godot -Wait -NoNewWindow -PassThru `
        -RedirectStandardOutput $log -ArgumentList $godotArgs
    $salida = $p.ExitCode
    Write-Host "Simulador terminado (codigo $salida). Log: $log"
}
finally {
    Restaurar-Guardado
    Write-Host "Guardado del jugador restaurado." -ForegroundColor Green
}

exit $salida
