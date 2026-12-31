<#
  Voz para Freefall (Windows).
  Di "oye, carata", espera el pitido y da la orden. También puedes pulsar Intro en vez de decir la palabra.
  Windows escucha en tu PC. Cuando un sonido se parece a la palabra, ese trozo va a Gemini, que
  confirma si lo era. Lo que dices tras el pitido también va a Gemini, que decide
  qué programa hace falta y qué hay que hacer en él. El script abre ese programa y le pasa la orden
  a freefall-windows, que solo puede actuar en un programa cada vez.
  Con -Prueba no se abre ni se toca nada: Freefall solo enseña lo que haría.
#>
param(
    [string]$App = '',
    [switch]$Prueba,
    [switch]$Mudo,                   # sin respuestas habladas
    [string[]]$Modelos = @('gemini-3.1-flash-lite', 'gemini-3.8-flash', 'gemini-3.6-flash', 'gemini-3-flash-preview', 'gemini-flash-latest'),
    [string]$Freefall = '',
    [int]$MaxSegundos = 20,
    [int]$EsperaSegundos = 12,
    [string[]]$Palabras = @('carata', 'karata', 'karate'),
    [double]$ParecidoMinimo = 0.25,  # a partir de aquí se le pregunta a Gemini si era la palabra
    # Solo si Gemini no contesta, decide el PC con estos dos:
    [double]$Confianza = 0.5,        # para "oye carata"
    [double]$ConfianzaCorta = 0.8,   # para "carata" a secas, que se confunde más
    [int]$MaxPreguntasMinuto = 10    # tope de preguntas a Gemini sobre la palabra, para no gastar de más
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # la barra de progreso ralentiza las peticiones en Windows PowerShell
# Desde estos programas se puede hacer cualquier cosa en el PC: por voz no se abren.
$Prohibidos = @('cmd', 'powershell', 'powershell_ise', 'pwsh', 'windowsterminal', 'wt', 'regedit', 'mmc', 'wscript', 'cscript', 'mshta', 'taskmgr')
$Navegadores = @('chrome', 'msedge', 'firefox', 'brave', 'opera', 'vivaldi')
$script:Preguntas = @()   # cuándo se le ha preguntado a Gemini por la palabra
$script:Mide = $true   # pasa a $false si este PC no deja medir el volumen al grabar

# Palabras corrientes que suenan parecido: si Windows oye una de estas, no es la palabra clave.
$Parecidas = @('carta', 'cara', 'barata', 'catarata', 'corbata', 'patata', 'pirata', 'garrafa', 'caradura', 'cada', 'para', 'nada', 'oye', 'oye para', 'oye nada', 'calata', 'la rata', 'claro', 'vale')

function Find-Freefall([string]$Ruta) {
    if ($Ruta) {
        if (Test-Path -LiteralPath $Ruta) { return $Ruta }
        throw "No existe el archivo: $Ruta"
    }
    $cmd = Get-Command 'freefall-windows' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { return $cmd.Source }
    foreach ($base in @($env:ProgramFiles, $env:LOCALAPPDATA)) {
        if (-not $base) { continue }
        $carpetas = Get-ChildItem -Path $base -Directory -Filter '*freefall*' -ErrorAction SilentlyContinue
        foreach ($c in $carpetas) {
            $exe = Get-ChildItem -LiteralPath $c.FullName -Recurse -Filter 'freefall-windows.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($exe) { return $exe.FullName }
        }
    }
    throw 'No encuentro freefall-windows.exe. Cierra esta ventana, abre otra y prueba de nuevo, o usa -Freefall "ruta\freefall-windows.exe".'
}

function Get-ClaveGemini {
    foreach ($nombre in @('GEMINI_API_KEY', 'GOOGLE_API_KEY')) {
        $valor = [Environment]::GetEnvironmentVariable($nombre)
        if ($valor) { return $valor.Trim() }
    }
    Write-Host 'Pega tu clave de Gemini y pulsa Intro. No se ve al escribir y no se guarda.'
    $segura = Read-Host 'Clave' -AsSecureString
    $clave = (New-Object System.Net.NetworkCredential('', $segura)).Password.Trim()
    if (-not $clave) { throw 'No has puesto ninguna clave.' }
    return $clave
}

function Invoke-Mci([string]$Orden) {
    if (-not ('VozFreefall.Mci' -as [type])) {
        Add-Type -Namespace VozFreefall -Name Mci -MemberDefinition @'
[DllImport("winmm.dll", CharSet = CharSet.Unicode)]
public static extern int mciSendString(string command, System.Text.StringBuilder buffer, int size, IntPtr callback);
[DllImport("winmm.dll", CharSet = CharSet.Unicode)]
public static extern bool mciGetErrorString(int code, System.Text.StringBuilder buffer, int size);
'@
    }
    $texto = New-Object System.Text.StringBuilder 256
    $codigo = [VozFreefall.Mci]::mciSendString($Orden, $texto, 256, [IntPtr]::Zero)
    if ($codigo -ne 0) {
        [void][VozFreefall.Mci]::mciGetErrorString($codigo, $texto, 256)
        throw "Fallo del micrófono: $texto"
    }
    return $texto.ToString()
}

# Crea en memoria un WAV con las notas indicadas, de 0,15 s cada una.
function New-Tono([int[]]$Notas) {
    $hz = 22050
    $n = [int]($hz * 0.15)
    $mem = New-Object System.IO.MemoryStream
    $w = New-Object System.IO.BinaryWriter $mem
    $datos = 2 * $n * $Notas.Count
    $w.Write([Text.Encoding]::ASCII.GetBytes('RIFF')); $w.Write([int](36 + $datos)); $w.Write([Text.Encoding]::ASCII.GetBytes('WAVEfmt '))
    $w.Write([int]16); $w.Write([int16]1); $w.Write([int16]1); $w.Write([int]$hz); $w.Write([int](2 * $hz)); $w.Write([int16]2); $w.Write([int16]16)
    $w.Write([Text.Encoding]::ASCII.GetBytes('data')); $w.Write([int]$datos)
    foreach ($nota in $Notas) {
        for ($i = 0; $i -lt $n; $i++) {
            $borde = [Math]::Min(1, [Math]::Min($i, $n - $i) / 300)   # entrada y salida suaves, sin chasquidos
            $w.Write([int16](18000 * $borde * [Math]::Sin(2 * [Math]::PI * $nota * $i / $hz)))
        }
    }
    $w.Flush()
    return , $mem.ToArray()
}

# Suena por la salida de audio predeterminada. [Console]::Beep no se oye en muchos equipos.
function Invoke-Pitido {
    try {
        $altavoz = New-Object System.Media.SoundPlayer (New-Object System.IO.MemoryStream (, $script:Pitido))
        $altavoz.PlaySync()
        $altavoz.Dispose()
    }
    catch { [Console]::Beep(880, 150) }
}

# Dice el texto con la voz de Windows, en español si la hay. Si no puede, sigue en silencio.
function Invoke-Voz([string]$Texto) {
    if ($Mudo -or -not $Texto) { return }
    try {
        if (-not $script:Voz) {
            Add-Type -AssemblyName System.Speech
            $script:Voz = New-Object System.Speech.Synthesis.SpeechSynthesizer
            $es = $script:Voz.GetInstalledVoices() | Where-Object { $_.Enabled -and $_.VoiceInfo.Culture.Name -like 'es*' } | Select-Object -First 1
            if ($es) { $script:Voz.SelectVoice($es.VoiceInfo.Name) }
        }
        $script:Voz.Speak($Texto)
    }
    catch { $script:Mudo = $true; Write-Host "La voz de Windows no está disponible: $($_.Exception.Message)" -ForegroundColor Yellow }
}

# Escribe un aviso y lo dice en voz alta.
function Write-Aviso([string]$Texto, [string]$Color = 'Gray') {
    Write-Host $Texto -ForegroundColor $Color
    Invoke-Voz $Texto
}

# Devuelve la tecla pulsada, o nada si no hay ninguna.
function Read-Tecla {
    if ([Console]::KeyAvailable) { return [string][Console]::ReadKey($true).Key }
}

# Volumen máximo del micrófono durante una décima de segundo (0 a 32768).
function Get-Volumen {
    $max = 0
    $reloj = [Diagnostics.Stopwatch]::StartNew()
    while ($reloj.ElapsedMilliseconds -lt 100) {
        $v = [Math]::Abs([int](Invoke-Mci 'status vozff level'))
        if ($v -gt 32768) { $v = 65536 - $v }
        if ($v -gt $max) { $max = $v }
        Start-Sleep -Milliseconds 5
    }
    return $max
}

function New-Escucha { return @{ Suelo = 32768; Hablado = $false; Silencio = 0; Total = 0 } }

# Recibe el volumen de cada décima de segundo. Devuelve $true cuando toca dejar de grabar.
function Update-Escucha($Estado, [int]$Volumen) {
    $Estado.Total++
    if ($Volumen -lt $Estado.Suelo) { $Estado.Suelo = $Volumen }   # ruido de fondo
    if ($Volumen -gt [Math]::Max(500, 3 * $Estado.Suelo)) { $Estado.Hablado = $true; $Estado.Silencio = 0 }
    else { $Estado.Silencio++ }
    if ($Estado.Total -ge 10 * $MaxSegundos) { return $true }
    if ($Estado.Hablado) { return $Estado.Silencio -ge 15 }   # 1,5 s callado
    return $Estado.Total -ge 60                               # 6 s sin oír nada
}

# Empieza a grabar. Devuelve $true si además se puede medir el volumen para saber cuándo te callas.
# 'record' puede dar el fallo de "dispositivo en uso" más tarde, al medir: por eso se prueban las dos cosas.
function Start-Grabacion {
    if ($script:Mide) { foreach ($intento in 1..4) {
        try {
            [void](Invoke-Mci 'record vozff')
            Start-Sleep -Milliseconds 150
            [void](Invoke-Mci 'status vozff level')
            return $true
        }
        catch {
            try { [void](Invoke-Mci 'stop vozff') } catch { }
            Start-Sleep -Milliseconds 250   # el micrófono puede tardar un poco en quedar libre
        }
    } }
    $script:Mide = $false
    [void](Invoke-Mci 'record vozff')
    return $false
}

function Save-Voz([string]$Archivo) {
    [void](Invoke-Mci 'open new type waveaudio alias vozff')
    try {
        [void](Invoke-Mci 'set vozff bitspersample 16 channels 1 samplespersec 16000 bytespersec 32000 alignment 2')
        $mide = Start-Grabacion
        Invoke-Pitido
        if ($mide) { Write-Host 'ESCUCHANDO... di la orden. Al callarte se envía sola (o pulsa Intro).' -ForegroundColor Red }
        else { Write-Host 'ESCUCHANDO 6 segundos... di la orden (o pulsa Intro al terminar).' -ForegroundColor Red }
        Start-Sleep -Milliseconds 300   # que el eco del pitido no cuente como voz
        $estado = New-Escucha
        $reloj = [Diagnostics.Stopwatch]::StartNew()
        while ((Read-Tecla) -ne 'Enter') {
            if ($mide) {
                try { $volumen = Get-Volumen }
                catch { $mide = $false; continue }
                if (Update-Escucha $estado $volumen) { break }
            }
            else {
                if ($reloj.Elapsed.TotalSeconds -ge 6) { break }
                Start-Sleep -Milliseconds 50
            }
        }
        [void](Invoke-Mci 'stop vozff')
        [void](Invoke-Mci "save vozff `"$Archivo`"")
    }
    finally {
        [void](Invoke-Mci 'close vozff')
    }
    if ((Get-Item -LiteralPath $Archivo).Length -lt 8000) {
        throw 'El micrófono no ha grabado nada. Cierra otros programas que lo usen (llamadas, grabadoras) y prueba otra vez.'
    }
}

# Reconocedor de voz de Windows, en este PC y solo para la palabra clave. Nada si no está instalado.
function New-Oido {
    try {
        Add-Type -AssemblyName System.Speech
        $info = [System.Speech.Recognition.SpeechRecognitionEngine]::InstalledRecognizers() |
            Sort-Object { if ($_.Culture.Name -like 'es*') { 0 } elseif ($_.Culture.Name -like 'en*') { 1 } else { 2 } } |
            Select-Object -First 1
        if (-not $info) { throw 'Windows no tiene instalado el reconocimiento de voz.' }
        $oido = New-Object System.Speech.Recognition.SpeechRecognitionEngine $info
        $opciones = New-Object System.Speech.Recognition.Choices (, [string[]](@($Palabras | ForEach-Object { "oye $_" }) + $Palabras + $Parecidas))
        $frase = New-Object System.Speech.Recognition.GrammarBuilder
        $frase.Culture = $info.Culture
        $frase.Append($opciones)
        $oido.LoadGrammar((New-Object System.Speech.Recognition.Grammar $frase))
        $oido.SetInputToDefaultAudioDevice()
        Register-ObjectEvent $oido SpeechRecognized -SourceIdentifier vozff.oido
        Register-ObjectEvent $oido SpeechRecognitionRejected -SourceIdentifier vozff.rechazo
        $oido.RecognizeAsync([System.Speech.Recognition.RecognizeMode]::Multiple)
        return $oido
    }
    catch {
        if ($oido) { Stop-Oido $oido }
        Write-Host "La palabra clave no está disponible: $($_.Exception.Message)" -ForegroundColor Yellow
        Write-Host 'Puedes seguir pulsando Intro para hablar.' -ForegroundColor Yellow
    }
}

# Cierra el reconocedor del todo: mientras exista, Windows no deja grabar la orden.
function Stop-Oido($Oido) {
    foreach ($id in 'vozff.oido', 'vozff.rechazo') { Unregister-Event -SourceIdentifier $id -ErrorAction SilentlyContinue }
    Get-Event | Where-Object { $_.SourceIdentifier -like 'vozff.*' } | Remove-Event
    $Oido.RecognizeAsyncCancel()
    $Oido.Dispose()
}

# Decide el PC solo, con el parecido que da Windows.
function Test-Confianza($Resultado) {
    $minimo = if ($Resultado.Text -like 'oye *') { $Confianza } else { $ConfianzaCorta }
    return $Resultado.Confidence -ge $minimo
}

# Gemini escucha el trozo de sonido y dice si era la palabra clave. Si no puede contestar, decide el PC.
function Confirm-Palabra($Resultado) {
    $ahora = Get-Date
    $script:Preguntas = @($script:Preguntas | Where-Object { ($ahora - $_).TotalSeconds -lt 60 })
    if ($script:Preguntas.Count -ge $MaxPreguntasMinuto) { return (Test-Confianza $Resultado) }
    $script:Preguntas += $ahora
    $sonido = New-Object System.IO.MemoryStream
    try {
        $Resultado.Audio.WriteToWaveStream($sonido)
        $instruccion = @"
Este audio puede ser alguien activando un asistente de voz con la frase "oye, $($Palabras[0])" o solo "$($Palabras[0])" (palabra inventada, parecida a "karate" o "barata").
Responde solo con JSON: {"oido": "lo que se oye", "activar": true o false}.
"activar" es true si una persona dice esa frase o algo que suena casi igual, aunque la pronuncie mal o con acento. Es false si es otra conversación, un vídeo, música, ruido o silencio.
"@
        $peticion = New-Peticion $instruccion $sonido.ToArray()
        $r = $null
        foreach ($modelo in @($Modelos | Select-Object -First 3)) {
            try { $r = ConvertFrom-Gemini (Invoke-Gemini $modelo $peticion $script:Clave 5) } catch { continue }
            if ($r.activar -is [bool]) { break }
        }
        if ($r.activar -isnot [bool]) { throw 'sin respuesta' }
        if (-not $r.activar) { Write-Host "  Falsa alarma: Gemini ha oído '$($r.oido)'." -ForegroundColor DarkGray }
        return $r.activar
    }
    catch {
        Write-Host '  Gemini no ha podido confirmar la palabra; decide tu PC.' -ForegroundColor DarkGray
        return (Test-Confianza $Resultado)
    }
    finally { $sonido.Dispose() }
}

# Mira lo que Windows ha oído desde la última vez. $true si era la palabra clave.
function Test-Palabra {
    foreach ($e in @(Get-Event | Where-Object { $_.SourceIdentifier -like 'vozff.*' })) {
        Remove-Event -EventIdentifier $e.EventIdentifier
        $r = $e.SourceEventArgs.Result
        $parecido = [int](100 * $r.Confidence)
        if ($e.SourceIdentifier -eq 'vozff.oido' -and $r.Text -notin $Parecidas) {
            if ($r.Confidence -ge $ParecidoMinimo -and (Confirm-Palabra $r)) {
                Write-Host "  Palabra clave oída: $($r.Text) (parecido $parecido%)." -ForegroundColor Green
                return $true
            }
        }
    }
    return $false
}

# Espera a la palabra clave o a una tecla. Devuelve 'hablar' o 'salir'.
function Wait-Activacion($Oido) {
    $reloj = [Diagnostics.Stopwatch]::StartNew()
    $nivel = 0
    $avisado = $false
    try {
        while ($true) {
            $tecla = Read-Tecla
            if ($tecla -eq 'Enter') { return 'hablar' }
            if ($tecla -eq 'S') { return 'salir' }
            if ($Oido) {
                if (Test-Palabra) { return 'hablar' }
                $nivel = [Math]::Max($nivel, $Oido.AudioLevel)
                if (-not $avisado -and $nivel -eq 0 -and $reloj.Elapsed.TotalSeconds -gt 8) {
                    Write-Host '  No me llega sonido del micrófono. Mira cuál es el predeterminado en Configuración > Sistema > Sonido.' -ForegroundColor Yellow
                    $avisado = $true
                }
            }
            Start-Sleep -Milliseconds 50
        }
    }
    finally { if ($Oido) { Stop-Oido $Oido } }
}

# Deja unos segundos para cancelar antes de enviar.
function Confirm-Envio {
    Write-Host 'Lo hago en 3 segundos. N = cancelar, Intro = ya.'
    $reloj = [Diagnostics.Stopwatch]::StartNew()
    while ($reloj.Elapsed.TotalSeconds -lt 3) {
        $tecla = Read-Tecla
        if ($tecla -in 'N', 'Escape') { Write-Host 'Cancelado.'; return $false }
        if ($tecla -eq 'Enter') { return $true }
        Start-Sleep -Milliseconds 50
    }
    return $true
}

function New-Peticion([string]$Instruccion, [byte[]]$Wav) {
    $cuerpo = @{
        contents = @(@{
            parts = @(
                @{ text = $Instruccion },
                @{ inline_data = @{ mime_type = 'audio/wav'; data = [Convert]::ToBase64String($Wav) } }
            )
        })
        generationConfig = @{ responseMimeType = 'application/json' }
    } | ConvertTo-Json -Depth 8
    return , [Text.Encoding]::UTF8.GetBytes($cuerpo)
}

function Invoke-Gemini([string]$Modelo, [byte[]]$Cuerpo, [string]$Clave, [int]$Segundos) {
    Invoke-RestMethod -Method Post -TimeoutSec $Segundos -ContentType 'application/json; charset=utf-8' -Headers @{ 'x-goog-api-key' = $Clave } -Body $Cuerpo `
        -Uri "https://generativelanguage.googleapis.com/v1beta/models/${Modelo}:generateContent"
}

function ConvertFrom-Gemini($Respuesta) {
    $partes = @($Respuesta.candidates)[0].content.parts | Where-Object { $_.text -and -not $_.thought }
    $json = (@($partes | ForEach-Object { $_.text }) -join '') -replace '^\s*```(?:json)?|```\s*$', ''
    return ($json | ConvertFrom-Json)
}

# Gemini escucha la orden y devuelve un plan: qué ha entendido, qué programa hace falta y qué hacer en él.
function Get-Plan([string]$Archivo, [string]$Clave, [string]$Actual) {
    $abierto = if ($Actual) { "'$Actual'" } else { 'ninguno' }
    $instruccion = @"
Eres el intérprete de un asistente de voz para Windows en español. El audio es una orden del usuario. Puede haber ruido o palabras mal pronunciadas: deduce lo que quiere decir (por ejemplo, "trono" o "crome" después de "abre" es Chrome).
Programa que se maneja ahora: $abierto.
Responde solo con un objeto JSON con estos campos:
- "frase": lo que ha dicho el usuario.
- "accion": "abrir" si hay que abrir o cambiar a otro programa; "orden" si se hace en el programa actual; "cerrar" si pide cerrar un programa entero o todas sus pestañas o ventanas (cerrar solo una pestaña o un documento es "orden"); "consulta" si pregunta por el estado de este PC y encaja con una de las consultas de abajo; "prueba" si pide el modo de prueba; "nada" si no hay voz, no se entiende o no es una orden para el ordenador (conversación, vídeo, música).
- "nombres": con "abrir" o "cerrar", nombres del programa en el menú Inicio de Windows, en español y en inglés, el más probable primero. Ejemplo: ["Bloc de notas", "Notepad"].
- "proceso": con "abrir" o "cerrar", nombre de su ejecutable sin .exe. Ejemplos: "notepad", "chrome", "mspaint".
- "web": dirección https completa si basta con abrir una página conocida o una búsqueda; si no, "". Para páginas usa Chrome si el usuario no nombra otro navegador.
- "orden": lo que queda por hacer dentro del programa una vez abierto, como instrucción clara y completa; "" si no queda nada. Con la acción "orden" nunca va vacío.
- "consulta": con "consulta", una de estas: "sesiones" (sesiones de usuario activas), "programas" (programas abiertos), "disco" (espacio libre), "memoria" (uso de memoria y qué gasta más), "bateria", "encendido" (cuánto lleva encendido).
No añadas acciones que el usuario no haya pedido.
"@
    $bytes = New-Peticion $instruccion ([IO.File]::ReadAllBytes($Archivo))

    $ultimo = ''
    $pendientes = $Modelos
    foreach ($pausa in 0, 3, 8) {
        if ($pausa) {
            Write-Host "  Espero $pausa segundos y lo intento otra vez..."
            Start-Sleep -Seconds $pausa
        }
        $ocupados = @()   # solo se reintentan los modelos con un fallo pasajero
        foreach ($modelo in $pendientes) {
            Write-Host "  Preguntando a $modelo (máximo $EsperaSegundos segundos)..."
            try {
                $r = Invoke-Gemini $modelo $bytes $Clave $EsperaSegundos
            }
            catch {
                $estado = 0
                $motivo = $_.Exception.Message   # dentro de switch, $_ es otra cosa
                if ($_.Exception.PSObject.Properties['Response'] -and $_.Exception.Response) { $estado = [int]$_.Exception.Response.StatusCode }
                if ($estado -in 401, 403 -or ($estado -eq 400 -and "$($_.ErrorDetails.Message)" -match 'API.?key')) { throw "Gemini ha rechazado la petición ($estado). Revisa que la clave sea correcta." }
                # Cualquier otro fallo puede ser solo de este modelo: probar el siguiente.
                $ultimo = switch ($estado) {
                    404 { 'modelo no disponible para tu clave (404)' }
                    503 { 'Gemini está saturado ahora mismo (503)' }
                    429 { 'límite de uso alcanzado (429)' }
                    0 { "sin respuesta: $motivo" }
                    default { "error de Gemini ($estado)" }
                }
                Write-Host "  $ultimo" -ForegroundColor Yellow
                if ($estado -in 429, 500, 503) { $ocupados += $modelo }
                continue
            }
            $script:Modelos = @($modelo) + @($Modelos | Where-Object { $_ -ne $modelo })   # la próxima vez, primero el que contesta
            try { return (ConvertFrom-Gemini $r) }
            catch { throw 'Gemini ha contestado algo que no entiendo. Prueba otra vez.' }
        }
        if (-not $ocupados) { break }
        $pendientes = $ocupados
    }
    throw "Gemini no ha contestado. Último aviso: $ultimo"
}

# Deja la frase en una sola línea y sin caracteres que Windows PowerShell pasa mal a un .exe.
function Format-Frase([string]$Texto) {
    $t = ($Texto -replace '"', "'" -replace '\s+', ' ').Trim()
    return $t.TrimStart('-', ' ').TrimEnd('\', ' ')
}

# Busca el programa entre los instalados: menú Inicio y, si no, los registrados en Windows.
# Devuelve lo que hay que pasar a Start-Process, o nada si no está.
function Find-Programa([string[]]$Nombres, [string]$Proceso) {
    $apps = @(Get-StartApps -ErrorAction SilentlyContinue)
    foreach ($n in $Nombres) {
        if (-not $n) { continue }
        $app = $apps | Where-Object { $_.Name -eq $n } | Select-Object -First 1
        if ($app) { return "shell:AppsFolder\$($app.AppID)" }
    }
    foreach ($raiz in 'HKCU:', 'HKLM:') {
        if (Test-Path -LiteralPath "$raiz\Software\Microsoft\Windows\CurrentVersion\App Paths\$Proceso.exe") { return $Proceso }
    }
    foreach ($n in $Nombres) {
        if (-not $n -or $n.Length -lt 4) { continue }
        $app = $apps | Where-Object { $_.Name -like "$([WildcardPattern]::Escape($n)) *" } | Sort-Object { $_.Name.Length } | Select-Object -First 1
        if ($app) { return "shell:AppsFolder\$($app.AppID)" }
    }
}

# Abre el programa y espera a que tenga ventana. Lanza un error si no se puede.
function Open-Programa($Plan) {
    $proceso = [string]$Plan.proceso -replace '\.exe$', ''
    if ($proceso -notmatch '^[\w.+-]{1,60}$') { throw 'No he entendido qué programa abrir.' }
    if ($proceso -in $Prohibidos) { throw "Por seguridad, '$proceso' no se abre por voz." }
    $destino = Find-Programa @($Plan.nombres) $proceso
    if (-not $destino) { throw "No encuentro '$(@($Plan.nombres)[0])' en tu PC." }
    $web = [string]$Plan.web
    if ($web -and $proceso -in $Navegadores) {
        $uri = $null
        if (-not [Uri]::TryCreate($web, [UriKind]::Absolute, [ref]$uri) -or $uri.Scheme -ne 'https') { throw 'La dirección web no es válida.' }
        Start-Process $proceso $uri.AbsoluteUri
    }
    else { Start-Process $destino }
    $reloj = [Diagnostics.Stopwatch]::StartNew()
    while ($reloj.Elapsed.TotalSeconds -lt 10) {
        if (Get-ConVentana $proceso) { break }
        Start-Sleep -Milliseconds 300
    }
    return $proceso
}

function Get-ConVentana([string]$Proceso) {
    Get-Process -Name $Proceso -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 }
}

# Freefall solo puede manejar ventanas visibles: si el programa está minimizado, lo saca.
function Show-Programa([string]$Proceso) {
    if (-not ('VozFreefall.Ventana' -as [type])) {
        Add-Type -Namespace VozFreefall -Name Ventana -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool IsIconic(IntPtr ventana);
[DllImport("user32.dll")] public static extern bool ShowWindowAsync(IntPtr ventana, int orden);
'@
    }
    foreach ($p in @(Get-ConVentana $Proceso)) {
        if ([VozFreefall.Ventana]::IsIconic($p.MainWindowHandle)) {
            [void][VozFreefall.Ventana]::ShowWindowAsync($p.MainWindowHandle, 9)   # 9 = restaurar
            Start-Sleep -Milliseconds 700
        }
    }
}

# Cierra el programa como si se pulsara la X: si hay algo sin guardar, el programa pregunta.
function Close-Programa($Plan) {
    $proceso = [string]$Plan.proceso -replace '\.exe$', ''
    $nombre = [string]@($Plan.nombres)[0]
    if ($proceso -notmatch '^[\w.+-]{1,60}$') { throw 'No he entendido qué programa cerrar.' }
    if ($proceso -in $Prohibidos -or $proceso -in 'explorer', 'conhost') { throw "'$proceso' no se cierra por voz." }
    if (-not (Get-ConVentana $proceso)) { throw "$nombre no está abierto." }
    foreach ($vez in 1..10) {   # un navegador puede tener varias ventanas
        $abiertos = @(Get-ConVentana $proceso)
        if (-not $abiertos) { return $proceso }
        foreach ($p in $abiertos) { [void]$p.CloseMainWindow() }
        Start-Sleep -Milliseconds 700
    }
    Show-Programa $proceso
    throw "$nombre sigue abierto. Puede que te esté preguntando algo, míralo."
}

# Consultas de solo lectura sobre este PC. Gemini solo elige el nombre; lo que se ejecuta está fijado aquí.
function Get-Consulta([string]$Nombre) {
    switch ($Nombre) {
        'sesiones' {
            # Cada sesión de usuario con escritorio tiene su propio explorer.exe.
            $n = @(Get-Process -Name explorer -ErrorAction SilentlyContinue | Select-Object -ExpandProperty SessionId -Unique).Count
            if ($n -eq 1) { 'Hay 1 sesión de usuario activa: la tuya.' } else { "Hay $n sesiones de usuario activas." }
            Get-Consulta 'programas'
        }
        'programas' {
            $v = @(Get-Process | Where-Object { $_.MainWindowTitle } | Sort-Object ProcessName)
            "Hay $($v.Count) programas con ventana abierta:"
            $v | ForEach-Object { "  - $($_.ProcessName): $($_.MainWindowTitle)" }
        }
        'disco' {
            Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' | ForEach-Object { 'Disco {0} {1:N0} GB libres de {2:N0} GB.' -f $_.DeviceID, ($_.FreeSpace / 1GB), ($_.Size / 1GB) }
        }
        'memoria' {
            $so = Get-CimInstance Win32_OperatingSystem
            'Memoria en uso: {0:N1} GB de {1:N1} GB. Lo que más gasta:' -f (($so.TotalVisibleMemorySize - $so.FreePhysicalMemory) / 1MB), ($so.TotalVisibleMemorySize / 1MB)
            Get-Process | Group-Object ProcessName | ForEach-Object { [pscustomobject]@{ Nombre = $_.Name; Uso = ($_.Group | Measure-Object WorkingSet64 -Sum).Sum } } |
                Sort-Object Uso -Descending | Select-Object -First 5 | ForEach-Object { '  - {0}: {1:N1} GB' -f $_.Nombre, ($_.Uso / 1GB) }
        }
        'bateria' {
            $b = Get-CimInstance Win32_Battery | Select-Object -First 1
            if ($b) { "Batería al $($b.EstimatedChargeRemaining)%." } else { 'Este PC no tiene batería.' }
        }
        'encendido' {
            $t = (Get-Date) - (Get-CimInstance Win32_OperatingSystem).LastBootUpTime
            "El PC lleva encendido $($t.Days) días, $($t.Hours) horas y $($t.Minutes) minutos."
        }
        default { 'Esa consulta todavía no sé hacerla.' }
    }
}

function Show-Modo {
    if ($script:Prueba) { Write-Host 'MODO DE PRUEBA: Freefall solo enseñará lo que haría.' -ForegroundColor Green }
    else { Write-Host 'MODO REAL: Freefall actuará de verdad. Esc dos veces lo para.' -ForegroundColor Yellow }
}

function Get-ArgumentosFreefall([string]$Frase, [string]$Programa) {
    if (-not $script:Prueba) { return @('--text', $Frase, '--mode', 'background', '--private', $Programa) }
    return @('--text', $Frase, '--mode', 'dry-run')
}

function Send-Frase([string]$Exe, [string]$Frase, [string]$Programa) {
    $lista = Get-ArgumentosFreefall $Frase $Programa
    & $Exe @lista
    if ($LASTEXITCODE -ne 0) { Write-Host "Freefall ha terminado con un aviso (código $LASTEXITCODE). Mira el texto de arriba." -ForegroundColor Yellow; Invoke-Voz 'Freefall no ha podido terminar.' }
    elseif ($script:Prueba) { Invoke-Voz 'Prueba terminada. No he tocado nada.' }
    else { Invoke-Voz 'Hecho.' }
}

function Start-VozFreefall {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $exe = Find-Freefall $Freefall
    $programa = $App.Trim() -replace '\.exe$', ''
    Write-Host '=== Voz para Freefall ===' -ForegroundColor Cyan
    $clave = Get-ClaveGemini
    $script:Clave = $clave
    Show-Modo
    Write-Host 'Pide lo que quieras. Ejemplo: "abre YouTube", "abre el Bloc de notas y escribe hola", "modo de prueba".'

    $script:Pitido = New-Tono 660, 990   # se prepara ya, para que no tarde al ir a usarlo
    Invoke-Voz 'Listo, te escucho.'   # sin decir la palabra clave: el micrófono la oiría
    $conPalabra = $true
    while ($true) {
        Write-Host ''
        $oido = $null
        if ($conPalabra) { $oido = New-Oido; $conPalabra = [bool]$oido }
        if ($oido) { Write-Host "Di 'oye, $($Palabras[0])' y espera el pitido, o pulsa Intro (S = salir)." }
        else { Write-Host 'Pulsa Intro para hablar (S = salir).' }
        if ((Wait-Activacion $oido) -eq 'salir') { return }
        $wav = Join-Path ([IO.Path]::GetTempPath()) ("vozff-" + [guid]::NewGuid().ToString('N') + '.wav')
        try {
            Save-Voz $wav
            Write-Host 'Entendiendo...'
            $plan = Get-Plan $wav $clave $programa
            $frase = Format-Frase ([string]$plan.frase)
            $orden = Format-Frase ([string]$plan.orden)
            if ($plan.accion -notin 'abrir', 'cerrar', 'orden', 'consulta', 'prueba') { Write-Aviso 'No he oído ninguna orden.'; continue }
            Write-Host "He entendido: $frase" -ForegroundColor Cyan
            if ($plan.accion -eq 'prueba') { $script:Prueba = $true; Show-Modo; Invoke-Voz 'Modo de prueba.'; continue }

            if ($plan.accion -eq 'consulta') {
                $lineas = @(Get-Consulta $plan.consulta)
                $lineas | ForEach-Object { Write-Host "  $_" -ForegroundColor Green }
                Invoke-Voz (@($lineas | Where-Object { $_ -notlike '  -*' }) -join ' ')   # las listas largas, solo escritas
                continue
            }

            if ($plan.accion -eq 'cerrar') {
                $nombre = [string]@($plan.nombres)[0]
                Write-Host "  Cerrar: $nombre" -ForegroundColor Cyan
                Invoke-Voz "Cierro $nombre."
                if (-not (Confirm-Envio)) { continue }
                if ($script:Prueba) { Write-Aviso 'Modo de prueba: no lo he cerrado.'; continue }
                if ((Close-Programa $plan) -eq $programa) { $programa = '' }
                Invoke-Voz 'Hecho.'
                continue
            }

            $abrir = $plan.accion -eq 'abrir'
            if ($abrir) { Write-Host "  Abrir: $(@($plan.nombres)[0]) $($plan.web)" -ForegroundColor Cyan }
            if ($orden) { Write-Host "  Hacer: $orden" -ForegroundColor Cyan }
            if (-not $abrir -and -not $orden) { Write-Aviso 'No sé qué tengo que hacer. Dilo de otra forma.'; continue }
            if (-not $abrir -and -not $programa -and -not $script:Prueba) { Write-Aviso 'Dime también en qué programa. Ejemplo: "abre el Bloc de notas y escribe hola".'; continue }
            $dicho = @()
            if ($abrir) { $dicho += "Abro $(@($plan.nombres)[0])." }
            if ($orden) { $dicho += "Voy a hacer esto: $orden." }
            Invoke-Voz ($dicho -join ' ')
            if (-not (Confirm-Envio)) { continue }

            if ($script:Prueba) { Send-Frase $exe $frase ''; continue }
            if ($abrir) { $programa = Open-Programa $plan }
            if ($orden) { Show-Programa $programa; Send-Frase $exe $orden $programa }
        }
        catch { Write-Aviso $_.Exception.Message 'Red' }
        finally { if (Test-Path -LiteralPath $wav) { Remove-Item -LiteralPath $wav -Force } }
    }
}

try { Start-VozFreefall }
catch { Write-Host $_.Exception.Message -ForegroundColor Red; exit 1 }
