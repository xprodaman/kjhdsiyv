# Busca una versión nueva de voz-freefall.ps1 en el repositorio y la instala.
# Si algo falla, se queda la que había. Para no actualizar nunca, borra este archivo.
param(
    [string]$Origen = 'https://raw.githubusercontent.com/xprodaman/kjhdsiyv/refs/heads/claude/friendly-bell-23jjdv/voz-freefall/voz-freefall.ps1'
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$actual = Join-Path $PSScriptRoot 'voz-freefall.ps1'
$nuevo = Join-Path $PSScriptRoot 'voz-freefall.nuevo.ps1'
try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    Invoke-WebRequest -UseBasicParsing -TimeoutSec 10 -Uri $Origen -OutFile $nuevo

    # Comprobar que ha llegado entero antes de cambiar nada.
    $errores = $null
    [void][Management.Automation.Language.Parser]::ParseFile($nuevo, [ref]$null, [ref]$errores)
    if ($errores -or -not (Select-String -LiteralPath $nuevo -SimpleMatch 'try { Start-VozFreefall }' -Quiet)) { throw 'la descarga no está completa' }

    if ((Test-Path -LiteralPath $actual) -and (Get-FileHash -LiteralPath $actual).Hash -eq (Get-FileHash -LiteralPath $nuevo).Hash) {
        Write-Host 'Ya tienes la última versión.'
    }
    else {
        if (Test-Path -LiteralPath $actual) { Copy-Item -LiteralPath $actual -Destination (Join-Path $PSScriptRoot 'voz-freefall.anterior.ps1') -Force }
        Move-Item -LiteralPath $nuevo -Destination $actual -Force
        Write-Host 'Actualizado a la última versión.' -ForegroundColor Green
    }
}
catch { Write-Host "No he podido buscar actualizaciones ($($_.Exception.Message)). Sigo con la versión que tienes." -ForegroundColor Yellow }
finally { if (Test-Path -LiteralPath $nuevo) { Remove-Item -LiteralPath $nuevo -Force } }
