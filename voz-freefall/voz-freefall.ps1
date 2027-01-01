<#
  Voz para Freefall (Windows).
  Di "hola, carata", espera el pitido y da la orden. También puedes pulsar Intro en vez de decir la palabra.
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
    # Con la clave gratuita, los Flash-Lite permiten muchas más peticiones al día que los demás, y el límite va por modelo.
    # Este confirma la palabra clave:
    [string[]]$Modelos = @('gemini-3.1-flash-lite', 'gemini-3.5-flash-lite'),
    # Estos entienden la orden:
    [string[]]$ModelosPlan = @('gemini-3.5-flash-lite', 'gemini-3.1-flash-lite'),
    # Más listos, pero con muy pocas peticiones gratis: solo si los anteriores no contestan o un paso ha fallado.
    [string[]]$ModelosListos = @('gemini-3-flash-preview', 'gemini-3.8-flash', 'gemini-3.6-flash'),
    # Modelos de Ollama que entienden audio, el preferido primero. Se usa el que esté descargado.
    [string[]]$ModelosOllama = @('gemma4:e4b', 'gemma4:e2b'),
    [string]$DireccionOllama = 'http://127.0.0.1:11434',
    [int]$EsperaOllama = 180,        # la primera vez tiene que cargar el modelo
    [int]$SegundosAtento = 300,      # tras una orden, cuánto sigue escuchando sin la palabra clave (0 = nada)
    [int]$MaxPasos = 5,
    [int]$MaxPasosLargo = 25,        # en los trabajos largos
    [int]$EsperaLarga = 60,          # segundos que espera un trabajo largo si Gemini no contesta
    [string]$Freefall = '',
    [string]$ModeloFreefall = 'gemini:gemini-3.1-flash-lite',   # si no hay otro elegido en FREEFALL_PROVIDER
    [int]$MaxSegundos = 20,
    [int]$EsperaSegundos = 12,
    [string[]]$Palabras = @('carata', 'karata', 'karate'),
    [double]$ParecidoMinimo = 0.25,  # a partir de aquí se le pregunta a Gemini si era la palabra
    # Solo si Gemini no contesta, decide el PC con estos dos:
    [double]$Confianza = 0.5,        # para "hola carata"
    [double]$ConfianzaCorta = 0.8,   # para "carata" a secas, que se confunde más
    [int]$MaxPreguntasMinuto = 10    # tope de preguntas a Gemini sobre la palabra, para no gastar de más
)

$PalabrasFijas = $PSBoundParameters.ContainsKey('Palabras')
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # la barra de progreso ralentiza las peticiones en Windows PowerShell
# Desde estos programas se puede hacer cualquier cosa en el PC: por voz no se abren.
$Prohibidos = @('cmd', 'powershell', 'powershell_ise', 'pwsh', 'windowsterminal', 'wt', 'regedit', 'mmc', 'wscript', 'cscript', 'mshta', 'taskmgr')
$Navegadores = @('chrome', 'msedge', 'firefox', 'brave', 'opera', 'vivaldi')
$script:Preguntas = @()   # cuándo se le ha preguntado a Gemini por la palabra
$script:Descanso = @{}   # hasta cuándo no se usa cada modelo que ha llegado a su límite
$script:Historial = @()   # lo último que se ha pedido y hecho, para entender "ciérralo" o "el otro"
$script:VozOida = $false  # si en la última grabación se distinguía una voz
$script:Cerebro = 'auto'
$script:Atento = $false   # escuchando sin palabra clave, después de una orden
$script:Escucha = 'voz'   # cómo acabó la última grabación: voz, silencio o tecla
$script:Tarea = ''        # el trabajo largo que se está haciendo, si hay uno
$script:Paso = 1
$script:Programa = ''     # programa que se maneja ahora
$script:UsaGrabador = $true   # pasa a $false si este PC no deja grabar por trozos; entonces se graba con MCI
$script:Mide = $true   # pasa a $false si este PC no deja medir el volumen al grabar

# Palabras corrientes que suenan parecido: si Windows oye una de estas, no es la palabra clave.
$Parecidas = @('carta', 'cara', 'barata', 'catarata', 'corbata', 'patata', 'pirata', 'garrafa', 'caradura', 'cada', 'para', 'nada', 'hola', 'hola para', 'hola nada', 'oye', 'oye para', 'oye nada', 'calata', 'la rata', 'claro', 'vale')
$ArchivoModelo = Join-Path $PSScriptRoot 'modelo.txt'     # quién entiende las órdenes: auto, gemini u ollama
$ArchivoVoz = Join-Path $PSScriptRoot 'voz.json'           # voz y velocidad elegidas
$ArchivoPalabra = Join-Path $PSScriptRoot 'palabra.txt'   # la palabra clave elegida por voz; bórralo para volver a "carata"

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

# Lugar donde Windows guarda las variables del usuario (aparte, para poder probarlo).
function Get-ClaveGuardada([string]$Nombre) {
    foreach ($sitio in 'Process', 'User', 'Machine') {
        $valor = "$([Environment]::GetEnvironmentVariable($Nombre, $sitio))".Trim()
        if ($valor) { return $valor }
    }
}
function Save-Clave([string]$Clave) { [Environment]::SetEnvironmentVariable('GEMINI_API_KEY', $Clave, 'User') }

# Qué modelo usa Freefall. Vale lo que el usuario tenga guardado; si no ha elegido nada, Gemini, con la misma clave.
function Set-ProveedorFreefall {
    $elegido = "$([Environment]::GetEnvironmentVariable('FREEFALL_PROVIDER', 'User'))".Trim()
    if (-not $elegido) { $elegido = Get-ClaveGuardada 'FREEFALL_PROVIDER' }
    if (-not $elegido) {
        if ($env:USERPROFILE -and (Test-Path -LiteralPath (Join-Path $env:USERPROFILE '.config\freefall\config.toml'))) { Write-Host 'Freefall usa el modelo de su archivo config.toml.'; return }
        $elegido = $ModeloFreefall
    }
    $env:FREEFALL_PROVIDER = $elegido   # solo para este programa y los que abra
    Write-Host "Freefall usa: $elegido"
}

function Get-ClaveGemini {
    foreach ($nombre in @('GEMINI_API_KEY', 'GOOGLE_API_KEY')) {
        # Windows a veces no pasa la variable a los programas hasta reiniciar: se lee también de donde está guardada.
        $valor = Get-ClaveGuardada $nombre
        if ($valor) {
            [Environment]::SetEnvironmentVariable($nombre, $valor, 'Process')   # para que Freefall también la tenga
            return $valor
        }
    }
    Write-Host 'Pega tu clave de Gemini y pulsa Intro. No se ve al escribir.'
    $segura = Read-Host 'Clave' -AsSecureString
    $clave = (New-Object System.Net.NetworkCredential('', $segura)).Password.Trim()
    if (-not $clave) { throw 'Sin clave de Gemini no puedo entender lo que dices.' }
    $env:GEMINI_API_KEY = $clave
    if ((Read-Host '¿La guardo en este usuario de Windows para no pedirla más? (S/N)') -match '^\s*s') {
        try { Save-Clave $clave; Write-Host 'Guardada.' -ForegroundColor Green }
        catch { Write-Host "No he podido guardarla: $($_.Exception.Message)" -ForegroundColor Yellow }
    }
    return $clave
}

function Invoke-Mci([string]$Orden) {
    if (-not ('VozFreefall.Mci' -as [type])) {
        Add-Type -IgnoreWarnings -Namespace VozFreefall -Name Mci -MemberDefinition @'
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

# Voces en español instaladas: las clásicas de Windows y las más nuevas (OneCore), sin repetir.
function Get-Voces {
    $vistas = @{}
    foreach ($clave in 'Speech', 'Speech_OneCore') {
        try {
            $cat = New-Object -ComObject SAPI.SpObjectTokenCategory
            $cat.SetId("HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\$clave\Voices", $false)
            foreach ($t in $cat.EnumerateTokens()) {
                $idioma = [Convert]::ToInt32(($t.GetAttribute('Language') -split ';')[0], 16)
                $nombre = ($t.GetDescription() -split ' - ')[0] -replace ' Desktop$', ''
                if (($idioma -band 0x3FF) -ne 0x0A -or $vistas[$nombre]) { continue }   # 0x0A = español de cualquier país
                $vistas[$nombre] = $true
                [pscustomobject]@{ Nombre = $nombre; Hombre = $t.GetAttribute('Gender') -eq 'Male'; Token = $t }
            }
        }
        catch { continue }   # esa familia de voces no está en este PC
    }
}

function New-MotorVoz { New-Object -ComObject SAPI.SpVoice }

function Initialize-Voz {
    $script:Voz = New-MotorVoz
    $script:Voces = @(Get-Voces)
    $script:VozNombre = ''
    $elegida = $null
    if (Test-Path -LiteralPath $ArchivoVoz) {
        try {
            $a = Get-Content -LiteralPath $ArchivoVoz -Raw -Encoding UTF8 | ConvertFrom-Json
            $script:Voz.Rate = [Math]::Max(-6, [Math]::Min(6, [int]$a.velocidad))
            $elegida = $script:Voces | Where-Object { $_.Nombre -eq $a.nombre } | Select-Object -First 1
        }
        catch { Write-Host 'No he podido leer los ajustes de voz; uso los normales.' -ForegroundColor Yellow }
    }
    if (-not $elegida) { $elegida = $script:Voces | Select-Object -First 1 }
    if ($elegida) { Set-Voz $elegida }
}

function Set-Voz($Elegida) {
    $script:Voz.Voice = $Elegida.Token
    $script:VozNombre = $Elegida.Nombre
}

# Dice el texto con la voz de Windows. Si no puede, sigue en silencio.
function Invoke-Voz([string]$Texto) {
    if ($Mudo -or -not $Texto) { return }
    try {
        if (-not $script:Voz) { Initialize-Voz }
        [void]$script:Voz.Speak($Texto, 16)   # 16 = texto normal, no XML
    }
    catch { $script:Mudo = $true; Write-Host "La voz de Windows no está disponible: $($_.Exception.Message)" -ForegroundColor Yellow }
}

# Cambia la voz o su velocidad y lo guarda.
function Edit-Voz([string]$Cambio) {
    if (-not $script:Voz) { Initialize-Voz }
    if ($Cambio -in 'rapida', 'lenta', 'normal') {
        $v = switch ($Cambio) { 'rapida' { $script:Voz.Rate + 2 } 'lenta' { $script:Voz.Rate - 2 } 'normal' { 0 } }
        $script:Voz.Rate = [Math]::Max(-6, [Math]::Min(6, $v))
    }
    else {
        $posibles = @($script:Voces)
        if ($Cambio -eq 'hombre') { $posibles = @($posibles | Where-Object { $_.Hombre }) }
        if ($Cambio -eq 'mujer') { $posibles = @($posibles | Where-Object { -not $_.Hombre }) }
        $otras = @($posibles | Where-Object { $_.Nombre -ne $script:VozNombre })
        if (-not $otras) {
            Write-Host '  Para añadir voces: Configuración > Hora e idioma > Voz > Administrar voces > Agregar voces.' -ForegroundColor Yellow
            throw 'No tengo otra voz así instalada en este ordenador. Te he escrito cómo añadir más.'
        }
        # La siguiente de la lista, para poder ir probándolas todas.
        $nombres = @($script:Voces | ForEach-Object { $_.Nombre })
        $aqui = [Array]::IndexOf($nombres, $script:VozNombre)
        $sig = $otras | Where-Object { [Array]::IndexOf($nombres, $_.Nombre) -gt $aqui } | Select-Object -First 1
        if (-not $sig) { $sig = $otras[0] }
        Set-Voz $sig
    }
    @{ nombre = $script:VozNombre; velocidad = [int]$script:Voz.Rate } | ConvertTo-Json | Set-Content -LiteralPath $ArchivoVoz -Encoding UTF8
    Add-Historial "Hecho: voz del asistente cambiada ($Cambio). Ahora es $($script:VozNombre)."
    Write-Aviso 'Ahora hablo así. ¿Te gusta?' 'Green'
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

# Graba del micrófono en trozos de una décima de segundo, para poder saber cuándo se deja de hablar.
function Initialize-Grabador {
    if ('VozFreefall.Grabador' -as [type]) { return }
    Add-Type -IgnoreWarnings -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace VozFreefall {
    public class Grabador {
        [StructLayout(LayoutKind.Sequential, Pack = 2)] struct Formato { public ushort Tipo; public ushort Canales; public uint Muestras; public uint Bytes; public ushort Bloque; public ushort Bits; public ushort Extra; }
        [StructLayout(LayoutKind.Sequential)] struct Cabecera { public IntPtr Datos; public uint Largo; public uint Grabado; public IntPtr Usuario; public uint Estado; public uint Vueltas; public IntPtr Siguiente; public IntPtr Reservado; }
        [DllImport("winmm.dll")] static extern int waveInOpen(out IntPtr h, uint id, ref Formato f, IntPtr aviso, IntPtr dato, uint opciones);
        [DllImport("winmm.dll")] static extern int waveInPrepareHeader(IntPtr h, IntPtr c, int tam);
        [DllImport("winmm.dll")] static extern int waveInUnprepareHeader(IntPtr h, IntPtr c, int tam);
        [DllImport("winmm.dll")] static extern int waveInAddBuffer(IntPtr h, IntPtr c, int tam);
        [DllImport("winmm.dll")] static extern int waveInStart(IntPtr h);
        [DllImport("winmm.dll")] static extern int waveInReset(IntPtr h);
        [DllImport("winmm.dll")] static extern int waveInClose(IntPtr h);
        const int Trozo = 3200, Cuantos = 30;   // 0,1 s cada uno; 3 s de margen
        static readonly int Tam = Marshal.SizeOf(typeof(Cabecera));
        IntPtr h = IntPtr.Zero;
        IntPtr[] cabeceras = new IntPtr[Cuantos], datos = new IntPtr[Cuantos];
        int turno = 0;
        static void Ver(int codigo) { if (codigo != 0) throw new Exception("El micrófono no responde (código " + codigo + ")."); }
        public void Abrir() {
            Formato f = new Formato();
            f.Tipo = 1; f.Canales = 1; f.Muestras = 16000; f.Bytes = 32000; f.Bloque = 2; f.Bits = 16;
            Ver(waveInOpen(out h, 0xFFFFFFFF, ref f, IntPtr.Zero, IntPtr.Zero, 0));
            for (int i = 0; i < Cuantos; i++) {
                datos[i] = Marshal.AllocHGlobal(Trozo);
                cabeceras[i] = Marshal.AllocHGlobal(Tam);
                Cabecera c = new Cabecera();
                c.Datos = datos[i]; c.Largo = Trozo;
                Marshal.StructureToPtr(c, cabeceras[i], false);
                Ver(waveInPrepareHeader(h, cabeceras[i], Tam));
                Ver(waveInAddBuffer(h, cabeceras[i], Tam));
            }
            Ver(waveInStart(h));
        }
        // El siguiente trozo grabado, o null si todavía no está.
        public byte[] Leer() {
            Cabecera c = (Cabecera)Marshal.PtrToStructure(cabeceras[turno], typeof(Cabecera));
            if ((c.Estado & 1) == 0) return null;
            byte[] b = new byte[c.Grabado];
            Marshal.Copy(c.Datos, b, 0, b.Length);
            c.Estado &= ~1u; c.Grabado = 0;
            Marshal.StructureToPtr(c, cabeceras[turno], false);
            Ver(waveInAddBuffer(h, cabeceras[turno], Tam));
            turno = (turno + 1) % Cuantos;
            return b;
        }
        public static double Volumen(byte[] b) {
            double s = 0; int n = b.Length / 2;
            for (int i = 0; i < n; i++) { double x = BitConverter.ToInt16(b, i * 2); s += x * x; }
            return n == 0 ? 0 : Math.Sqrt(s / n);
        }
        public void Cerrar() {
            if (h == IntPtr.Zero) return;
            waveInReset(h);
            for (int i = 0; i < Cuantos; i++) if (cabeceras[i] != IntPtr.Zero) waveInUnprepareHeader(h, cabeceras[i], Tam);
            waveInClose(h);
            h = IntPtr.Zero;
            for (int i = 0; i < Cuantos; i++) { Marshal.FreeHGlobal(cabeceras[i]); Marshal.FreeHGlobal(datos[i]); cabeceras[i] = datos[i] = IntPtr.Zero; }
        }
    }
}
'@
}

# A partir de qué volumen se considera voz: tres veces el ruido de fondo (la décima parte más silenciosa).
function Get-LimiteVoz($Volumenes) {
    $orden = @($Volumenes | Sort-Object)
    return [Math]::Max(120, 3 * $orden[[int][Math]::Floor($orden.Count / 10)])
}

# ¿Ha terminado de hablar? Hace falta haber oído voz y después $Pausa segundos de silencio.
function Test-Callado($Volumenes, [double]$Pausa) {
    $n = $Volumenes.Count
    if ($n -lt 5) { return $false }
    $limite = Get-LimiteVoz $Volumenes
    $voz = 0; $ultimo = -1
    for ($i = 0; $i -lt $n; $i++) { if ($Volumenes[$i] -gt $limite) { $voz++; $ultimo = $i } }
    # Ocho segundos sin que nadie diga nada. Si suena fuerte puede ser alguien que habla sin pausas: no se corta.
    if ($voz -lt 3) { return $n -ge 80 -and ($Volumenes | Measure-Object -Maximum).Maximum -lt 500 }
    return ($n - 1 - $ultimo) -ge 10 * $Pausa
}

function Open-Grabador {
    Initialize-Grabador
    for ($vez = 1; ; $vez++) {
        $g = New-Object VozFreefall.Grabador
        try { $g.Abrir(); return $g }
        catch {
            $g.Cerrar()
            if ($vez -ge 4) { throw }
            Start-Sleep -Milliseconds 250   # el micrófono puede tardar un poco en quedar libre
        }
    }
}

function Write-Wav([string]$Archivo, [byte[]]$Datos, [int]$Desde, [int]$Largo) {
    $f = New-Object IO.BinaryWriter ([IO.File]::Create($Archivo))
    try {
        $f.Write([Text.Encoding]::ASCII.GetBytes('RIFF')); $f.Write([int](36 + $Largo)); $f.Write([Text.Encoding]::ASCII.GetBytes('WAVEfmt '))
        $f.Write([int]16); $f.Write([int16]1); $f.Write([int16]1); $f.Write([int]16000); $f.Write([int]32000); $f.Write([int16]2); $f.Write([int16]16)
        $f.Write([Text.Encoding]::ASCII.GetBytes('data')); $f.Write([int]$Largo); $f.Write($Datos, $Desde, $Largo)
    }
    finally { $f.Close() }
}

# Graba hasta que se deja de hablar, se pulsa Intro o se acaba el tiempo.
# Con $Espera, aguarda en silencio hasta esos segundos a que alguien hable, guardando solo los últimos cinco.
function Save-VozViva($Grabador, [string]$Archivo, [int]$Segundos, [double]$Espera = 0, [switch]$SinPitido) {
    $pausa = if ($Segundos -ge 30) { 3.5 } elseif ($Segundos -le 6) { 1.5 } else { 2 }   # un trabajo largo se piensa más
    $trozos = New-Object 'Collections.Generic.List[byte[]]'
    $volumenes = New-Object 'Collections.Generic.List[double]'
    $hablando = $Espera -le 0
    try {
        if (-not $SinPitido) {
            Invoke-Pitido
            Start-Sleep -Milliseconds 100
            while ($null -ne $Grabador.Leer()) { }   # tirar el pitido
            if ($hablando) { Write-Host "ESCUCHANDO... di la orden. Al callarte se envía sola (máximo $Segundos segundos)." -ForegroundColor Red }
        }
        $reloj = [Diagnostics.Stopwatch]::StartNew()
        $total = [Diagnostics.Stopwatch]::StartNew()
        while ($true) {
            $tecla = Read-Tecla
            if ($tecla -eq 'Enter') { break }
            if ($Espera -gt 0 -and $tecla -in 'N', 'S', 'Escape') { $script:Escucha = 'tecla'; break }
            $trozo = $Grabador.Leer()
            if ($null -eq $trozo) {
                if ($reloj.Elapsed.TotalSeconds -gt 3) { $script:UsaGrabador = $false; throw 'El micrófono ha dejado de responder. Prueba otra vez.' }
                Start-Sleep -Milliseconds 25
                continue
            }
            $reloj.Restart()
            $trozos.Add($trozo)
            $volumenes.Add([VozFreefall.Grabador]::Volumen($trozo))
            if (-not $hablando) {
                if ($volumenes.Count -ge 5) {
                    $limite = Get-LimiteVoz $volumenes
                    $hablando = @($volumenes | Where-Object { $_ -gt $limite }).Count -ge 3
                }
                if (-not $hablando) {
                    if ($volumenes.Count -gt 50) { $volumenes.RemoveAt(0); $trozos.RemoveAt(0) }
                    if ($total.Elapsed.TotalSeconds -ge $Espera) { $script:Escucha = 'silencio'; break }
                    continue
                }
            }
            if ($volumenes.Count -ge 10 * $Segundos -or (Test-Callado $volumenes $pausa)) { break }
        }
    }
    finally { $Grabador.Cerrar() }
    $todo = New-Object IO.MemoryStream
    foreach ($t in $trozos) { $todo.Write($t, 0, $t.Length) }
    Write-Wav $Archivo $todo.ToArray() 0 ([int]$todo.Length)
}

# Deja en la grabación solo el trozo con voz: con mucho silencio, Gemini a veces cree que no se ha dicho nada.
# $Desde = segundos del principio que sobran (el pitido). Si no distingue la voz, deja el audio entero.
function Compress-Voz([string]$Archivo, [double]$Desde) {
    $script:VozOida = $false
    $b = [IO.File]::ReadAllBytes($Archivo)
    if ($b.Length -lt 44 -or [Text.Encoding]::ASCII.GetString($b, 0, 4) -ne 'RIFF') { return }
    $datos = 0; $largo = 0; $formato = $false
    for ($i = 12; $i + 8 -le $b.Length; ) {
        $id = [Text.Encoding]::ASCII.GetString($b, $i, 4)
        $tam = [BitConverter]::ToInt32($b, $i + 4)
        if ($tam -lt 0) { return }
        if ($id -eq 'fmt ') { $formato = [BitConverter]::ToInt16($b, $i + 10) -eq 1 -and [BitConverter]::ToInt32($b, $i + 12) -eq 16000 -and [BitConverter]::ToInt16($b, $i + 22) -eq 16 }
        if ($id -eq 'data') { $datos = $i + 8; $largo = [Math]::Min($tam, $b.Length - $datos); break }
        $i += 8 + $tam + ($tam % 2)
    }
    if (-not $formato -or -not $datos) { return }

    # Volumen de cada décima de segundo (1600 muestras; se mira una de cada cuatro, que es más rápido).
    $m = New-Object 'int16[]' ([int][Math]::Floor($largo / 2))
    [Buffer]::BlockCopy($b, $datos, $m, 0, $m.Length * 2)
    $trozos = [int][Math]::Floor($m.Length / 1600)
    $inicio = [int][Math]::Floor($Desde * 10)
    if ($trozos - $inicio -lt 5) { return }
    $vol = New-Object 'double[]' $trozos
    for ($t = $inicio; $t -lt $trozos; $t++) {
        $suma = 0.0; $fin = ($t + 1) * 1600
        for ($k = $t * 1600; $k -lt $fin; $k += 4) { $x = [double]$m[$k]; $suma += $x * $x }
        $vol[$t] = [Math]::Sqrt($suma / 400)
    }
    $orden = @($vol[$inicio..($trozos - 1)] | Sort-Object)
    if ($orden[-1] -lt 60 -and $script:Atento) { return }
    if ($orden[-1] -lt 60) { throw 'El micrófono casi no ha captado sonido. Comprueba que no esté silenciado y que Windows use el micrófono correcto.' }
    $limite = Get-LimiteVoz $orden
    $con = @($inicio..($trozos - 1) | Where-Object { $vol[$_] -gt $limite })
    if ($con.Count -lt 3) { Write-Host '  No distingo bien tu voz del ruido; envío todo el audio.'; return }

    $script:VozOida = $true
    $a = [Math]::Max($inicio, $con[0] - 5) * 3200
    $z = [Math]::Min($trozos, $con[-1] + 6) * 3200
    Write-Host ('  Voz: {0:N1} segundos.' -f (($z - $a) / 32000))
    Write-Wav $Archivo $b ($datos + $a) ($z - $a)
}

function Save-Voz([string]$Archivo, [int]$Segundos = 15, [double]$Espera = 0, [switch]$SinPitido) {
    $script:Escucha = 'voz'
    if ($Segundos -gt $MaxSegundos) { $MaxSegundos = $Segundos }   # solo mientras dura esta grabación
    if ($script:UsaGrabador) {
        $grabador = $null
        try { $grabador = Open-Grabador }
        catch { $script:UsaGrabador = $false; Write-Host "  Aquí no puedo saber cuándo te callas: $($_.Exception.Message)" -ForegroundColor Yellow }
        if ($grabador) {
            Save-VozViva $grabador $Archivo $Segundos $Espera -SinPitido:$SinPitido
            if ($script:Escucha -eq 'voz') {
                Compress-Voz $Archivo 0
                if ($Espera -gt 0 -and -not $script:VozOida) { $script:Escucha = 'silencio' }
            }
            return
        }
    }
    [void](Invoke-Mci 'open new type waveaudio alias vozff')
    try {
        [void](Invoke-Mci 'set vozff bitspersample 16 channels 1 samplespersec 16000 bytespersec 32000 alignment 2')
        $mide = Start-Grabacion
        $desde = [Diagnostics.Stopwatch]::StartNew()
        if (-not $SinPitido) { Invoke-Pitido }
        $pitido = $desde.Elapsed.TotalSeconds
        if ($mide) { Write-Host 'ESCUCHANDO... di la orden. Al callarte se envía sola (o pulsa Intro).' -ForegroundColor Red }
        else { Write-Host "ESCUCHANDO $Segundos segundos... di la orden (o pulsa Intro al terminar)." -ForegroundColor Red }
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
                if ($reloj.Elapsed.TotalSeconds -ge $Segundos) { break }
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
    Compress-Voz $Archivo $pitido
    if ($Espera -gt 0 -and -not $script:VozOida) { $script:Escucha = 'silencio' }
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
        $opciones = New-Object System.Speech.Recognition.Choices (, [string[]](@($Palabras | ForEach-Object { "hola $_"; "oye $_" }) + $Palabras + $Parecidas))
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
    $minimo = if ($Resultado.Text -match '^(hola|oye) ') { $Confianza } else { $ConfianzaCorta }
    return $Resultado.Confidence -ge $minimo
}

# Gemini escucha el trozo de sonido y dice si era la palabra clave. Si no puede contestar, decide el PC.
function Confirm-Palabra($Resultado) {
    if ($script:Cerebro -eq 'ollama') { return (Test-Confianza $Resultado) }   # que el audio no salga del PC
    $ahora = Get-Date
    $script:Preguntas = @($script:Preguntas | Where-Object { ($ahora - $_).TotalSeconds -lt 60 })
    if ($script:Preguntas.Count -ge $MaxPreguntasMinuto) { return (Test-Confianza $Resultado) }
    $script:Preguntas += $ahora
    $sonido = New-Object System.IO.MemoryStream
    try {
        $Resultado.Audio.WriteToWaveStream($sonido)
        $instruccion = @"
Este audio puede ser alguien activando un asistente de voz con la frase "hola, $($Palabras[0])", "oye, $($Palabras[0])" o solo "$($Palabras[0])" (puede ser una palabra inventada).
Responde solo con JSON: {"oido": "lo que se oye", "activar": true o false}.
"activar" es true si una persona dice esa frase o algo que suena casi igual, aunque la pronuncie mal o con acento. Es false si es otra conversación, un vídeo, música, ruido o silencio.
"@
        $peticion = New-Peticion $instruccion $sonido.ToArray()
        $r = $null
        foreach ($modelo in @(Get-Libres $Modelos | Select-Object -First 3)) {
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
# Esc pulsado ahora mismo, aunque la ventana activa sea otra.
function Test-Escape {
    try {
        if (-not ('VozFreefall.Teclas' -as [type])) {
            Add-Type -IgnoreWarnings -Namespace VozFreefall -Name Teclas -MemberDefinition '[DllImport("user32.dll")] public static extern short GetAsyncKeyState(int tecla);'
        }
        return ([VozFreefall.Teclas]::GetAsyncKeyState(0x1B) -band 0x8000) -ne 0
    }
    catch { return $false }
}

function Confirm-Envio {
    Write-Host 'Lo hago en 3 segundos. N o Esc = cancelar, Intro = ya.'
    $reloj = [Diagnostics.Stopwatch]::StartNew()
    while ($reloj.Elapsed.TotalSeconds -lt 3) {
        $tecla = Read-Tecla
        if ($tecla -in 'N', 'Escape' -or (Test-Escape)) { Write-Host 'Cancelado.'; return $false }
        if ($tecla -eq 'Enter') { return $true }
        Start-Sleep -Milliseconds 50
    }
    return $true
}

function New-Peticion([string]$Instruccion, [byte[]]$Wav) {
    $partes = @(@{ text = $Instruccion })
    if ($Wav) { $partes += @{ inline_data = @{ mime_type = 'audio/wav'; data = [Convert]::ToBase64String($Wav) } } }
    $cuerpo = @{
        contents         = @(@{ parts = $partes })
        generationConfig = @{ responseMimeType = 'application/json' }
    } | ConvertTo-Json -Depth 8
    return , [Text.Encoding]::UTF8.GetBytes($cuerpo)
}

function Invoke-Gemini([string]$Modelo, [byte[]]$Cuerpo, [string]$Clave, [int]$Segundos) {
    Invoke-RestMethod -Method Post -TimeoutSec $Segundos -ContentType 'application/json; charset=utf-8' -Headers @{ 'x-goog-api-key' = $Clave } -Body $Cuerpo `
        -Uri "https://generativelanguage.googleapis.com/v1beta/models/${Modelo}:generateContent"
}

# Modelos que se pueden usar ya. Los que han llegado a su límite descansan un rato.
function Get-Libres([string[]]$Lista) {
    $libres = @($Lista | Where-Object { -not $script:Descanso[$_] -or (Get-Date) -gt $script:Descanso[$_] })
    if ($libres) { $libres } else { $Lista }
}

function ConvertFrom-Gemini($Respuesta) {
    $partes = @($Respuesta.candidates)[0].content.parts | Where-Object { $_.text -and -not $_.thought }
    $json = (@($partes | ForEach-Object { $_.text }) -join '') -replace '^\s*```(?:json)?|```\s*$', ''
    return ($json | ConvertFrom-Json)
}

function Add-Historial([string]$Linea) { $script:Historial = @(@($script:Historial) + $Linea | Select-Object -Last $(if ($script:Tarea) { 40 } else { 15 })) }

# Nombres de los programas con ventana. No se envían los títulos, que pueden tener datos privados.
function Get-Abiertos {
    $n = @(Get-Process | Where-Object { $_.MainWindowHandle -ne 0 -and $_.MainWindowTitle } | Select-Object -ExpandProperty ProcessName -Unique)
    if ($n) { $n -join ', ' } else { 'ninguno' }
}

# Gemini decide el siguiente paso. Con audio es una orden nueva; sin audio sigue con la que estaba en marcha.
$TareaSeguir = 'No hay audio: sigue con la última orden del historial. Mira qué se ha hecho y qué ha fallado, y decide el siguiente paso. Si algo ha fallado, prueba de otra forma, no repitas lo mismo. Si ya está cumplida o no se puede, usa "fin".'

# Lo que no cambia va primero: así Ollama no tiene que volver a leerlo en cada orden.
function Get-Instruccion([string]$tarea, [string]$Actual) {
    if (-not $Actual) { $Actual = 'ninguno' }
    $pasado = '(vacío)'
    if ($script:Historial) { $pasado = $script:Historial -join "`n" }
    $atento = ''
    if ($script:Atento) { $atento = 'El micrófono sigue abierto después de la última orden, así que puede oírse un vídeo, música u otra conversación. Actúa solo si es claramente una orden para ti; si dudas, usa "nada". Frases cortas como "ese", "el segundo", "más abajo" o "busca..." continúan la última orden en el programa que se maneja ahora.' + "`n" }
    $largo = ''
    if ($script:Tarea) {
        $largo = @"

Trabajo largo en curso (paso $($script:Paso) de $MaxPasosLargo): $($script:Tarea)
- Avanza una parte concreta en cada paso, sin repetir lo que ya consta como hecho en el historial.
- No ves la pantalla. Antes de "fin", si no es seguro que haya quedado bien, usa "orden" para que el agente lo compruebe en la ventana y complete lo que falte.
- Usa "fin" solo si está todo hecho o es imposible seguir, y en "mensaje" di qué se ha hecho y qué ha faltado.

"@
    }
    $instruccion = @"
Eres un asistente que maneja un PC con Windows para un usuario que habla español. Piensa qué quiere conseguir, aunque lo diga de forma vaga, incompleta o incorrecta, y elige el paso más directo y seguro. Usa el historial para entender referencias como "ciérralo", "el otro" o "hazlo otra vez".

Acciones posibles ("accion"):
- "abrir": abre un programa o una web, o pasa a manejar un programa ya abierto. Puede llevar una "orden" para hacer dentro.
- "orden": un agente que ve la ventana y usa ratón y teclado hace algo dentro del programa que se maneja ahora. No puede salir de ese programa ni usar atajos del sistema.
- "cerrar": cierra un programa entero, con todas sus ventanas y pestañas. Una sola pestaña o documento se cierra con "orden".
- "consulta": muestra un dato de este PC: "sesiones", "programas", "disco", "memoria" (cuánta se usa y qué gasta más), "bateria", "encendido" (cuánto lleva), "windows" (versión de Windows), "equipo" (nombre, procesador, memoria y gráfica) o "red" (conexión y dirección IP). Es lo más rápido y fiable: úsala siempre que sirva, en vez de abrir un programa.
- Para cualquier página de Configuración de Windows usa "abrir" con "proceso" "SystemSettings", "nombres" ["Configuración"] y en "web" su dirección, por ejemplo "ms-settings:display", "ms-settings:sound", "ms-settings:bluetooth", "ms-settings:about" o "ms-settings:" para el inicio.
- "sistema": hace algo de Windows que el agente no puede: "bloquear" (la pantalla), "escritorio" (minimiza todo), "subir" o "bajar" (volumen), "silencio" (lo quita o lo pone), "pausa" (pausa o reproduce la música o el vídeo), "siguiente" o "anterior" (canción).
- "raton": mueve la flecha del ratón, hace clic donde esté o gira la rueda, a ciegas y en cualquier parte de la pantalla. Úsala siempre que el usuario hable de la flecha, el ratón, el cursor o un clic sin decir en qué; sí puedes hacerlo, no respondas que no. Para pulsar algo concreto de un programa usa "orden".
- "responder": contesta hablando a una pregunta, sin tocar el PC. Úsala también para pedir una aclaración si la orden es ambigua y equivocarse sería grave.
- "prueba": activa el modo de prueba, si lo pide.
- "palabra": cambia la palabra clave que activa al asistente (el usuario puede llamarla palabra secreta), si lo pide.
- "voz": cambia la voz con la que habla el asistente o su velocidad.
- "largo": el usuario quiere encargar un trabajo largo pero todavía no ha dicho cuál. Se le pedirá que lo explique. Si ya lo ha explicado, empieza con la acción que toque y pon "largo" en true.
- "modelo": cambia la inteligencia artificial que entiende las órdenes, si lo pide.
- "parar": el usuario dice que pares, que ya está, que no quiere nada más o que dejes de escuchar. Parar o pausar un vídeo o música no es esto, es "sistema" con "pausa".
- "fin": la orden ya está cumplida o no se puede cumplir.
- "nada": no hay voz, o no es una orden para el ordenador (conversación, vídeo, música).

Responde solo con un objeto JSON con estos campos (solo los que hagan falta; los demás no los pongas):
- "frase": lo que ha dicho el usuario, bien escrito.
- "accion": una de las anteriores.
- "nombres": en "abrir" y "cerrar", nombres del programa en el menú Inicio, en español y en inglés, el más probable primero. Ejemplo: ["Bloc de notas", "Notepad"].
- "proceso": en "abrir" y "cerrar", su ejecutable sin .exe. Si ya está abierto, el nombre exacto de la lista.
- "web": en "abrir", dirección https completa. Prefiere ir directo a la página o a la búsqueda (por ejemplo https://www.youtube.com/results?search_query=...) antes que hacerlo a mano. Usa Chrome si el usuario no nombra otro navegador.
- "orden": instrucción clara y completa para el agente, con todo lo que necesita saber. Obligatoria en "orden".
- "consulta": cuál, en "consulta".
- "sistema": cuál, en "sistema".
- "raton": en "raton", lista de gestos en orden, solo los pedidos. Gestos: "arriba", "abajo", "izquierda", "derecha", "centro", "esquina-arriba-izquierda", "esquina-arriba-derecha", "esquina-abajo-izquierda", "esquina-abajo-derecha", "clic", "doble-clic", "clic-derecho", "rueda-abajo", "rueda-arriba". A los de mover y a la rueda se les puede añadir " poco" o " mucho". Ejemplo: ["derecha mucho", "clic"]. Si no dice hacia dónde moverlo, usa ["centro"].
- "palabra": en "palabra", la palabra nueva tal como suena en español, solo si el usuario la ha dicho; si no, "".
- "voz": en "voz", una de estas: "otra" (la siguiente voz), "mujer", "hombre", "rapida" (más rápido), "lenta" (más despacio) o "normal" (velocidad normal).
- "modelo": en "modelo": "gemini", "ollama" (la local, la de este PC) o "auto" (automático).
- "mensaje": en "responder" y "fin", lo que se le dice al usuario, en una o dos frases.
- "sigue": true si después de este paso harán falta más para cumplir lo que ha pedido; si no, false.
- "largo": true si lo pedido necesita más de cinco pasos o el usuario dice que es un trabajo largo; si no, false.
No hagas nada que el usuario no haya pedido. No envíes mensajes, compres, borres ni cambies contraseñas o ajustes de seguridad salvo que lo pida claramente.

$tarea
$atento$largo
Situación:
- Fecha y hora: $(Get-Date -Format 'yyyy-MM-dd HH:mm')
- Programa que se maneja ahora: $Actual
- Programas con ventana abierta: $(Get-Abiertos)
- Historial:
$pasado
"@
    return $instruccion
}

# --- Ollama: un modelo que funciona en este PC, sin internet ni límite de uso ---

function Invoke-Ollama([string]$Ruta, [byte[]]$Cuerpo, [string]$Tipo, [int]$Segundos) {
    $p = @{ UseBasicParsing = $true; TimeoutSec = $Segundos; Uri = "$DireccionOllama$Ruta" }
    if ($Cuerpo) { $p += @{ Method = 'Post'; Body = $Cuerpo; ContentType = $Tipo } }
    $r = Invoke-WebRequest @p
    # Windows PowerShell lee mal las tildes si no se le dice que es UTF-8.
    return ([Text.Encoding]::UTF8.GetString($r.RawContentStream.ToArray()) | ConvertFrom-Json)
}

# El primero de $ModelosOllama que esté descargado, o '' si Ollama no está abierto o no tiene ninguno.
function Get-ModeloOllama {
    try { $hay = @((Invoke-Ollama '/api/tags' $null '' 4).models | ForEach-Object { $_.name }) } catch { return '' }
    foreach ($m in $ModelosOllama) { if ($hay -contains $m) { return $m } }
    return ''
}

function Get-ModeloObligado {
    $m = Get-ModeloOllama
    if (-not $m) {
        Write-Host "  Abre Ollama y descarga un modelo con:  ollama pull $($ModelosOllama[-1])" -ForegroundColor Yellow
        throw 'Ollama no está abierto o le falta el modelo. Te he escrito cómo descargarlo.'
    }
    return $m
}

# Pasa la grabación a texto dentro del PC.
function ConvertTo-TextoLocal([string]$Archivo, [string]$Modelo) {
    $borde = 'vozff' + [guid]::NewGuid().ToString('N')
    $cabeza = ''
    foreach ($campo in @(@('model', $Modelo), @('language', 'es'), @('response_format', 'json'))) {
        $cabeza += "--$borde`r`nContent-Disposition: form-data; name=`"$($campo[0])`"`r`n`r`n$($campo[1])`r`n"
    }
    $cabeza += "--$borde`r`nContent-Disposition: form-data; name=`"file`"; filename=`"orden.wav`"`r`nContent-Type: audio/wav`r`n`r`n"
    $m = New-Object IO.MemoryStream
    foreach ($parte in @([Text.Encoding]::UTF8.GetBytes($cabeza)), @([IO.File]::ReadAllBytes($Archivo)), @([Text.Encoding]::UTF8.GetBytes("`r`n--$borde--`r`n"))) {
        $m.Write([byte[]]$parte, 0, $parte.Length)
    }
    return ([string](Invoke-Ollama '/v1/audio/transcriptions' $m.ToArray() "multipart/form-data; boundary=$borde" $EsperaOllama).text).Trim()
}

function Get-PlanOllama([string]$Archivo, [string]$Actual) {
    $modelo = Get-ModeloObligado
    Write-Host "  Pensando en tu PC con $modelo (la primera vez tarda más)..."
    try {
        $dicho = ''
        $tarea = $TareaSeguir
        if ($Archivo) {
            $dicho = ConvertTo-TextoLocal $Archivo $modelo
            if ($dicho -notmatch '\p{L}') { return [pscustomobject]@{ accion = 'nada' } }
            $tarea = "Orden nueva del usuario, transcrita automáticamente (puede tener palabras equivocadas; deduce lo que quiere decir): `"$($dicho -replace '\s+', ' ')`""
        }
        $cuerpo = @{
            model      = $modelo
            messages   = @(@{ role = 'user'; content = (Get-Instruccion $tarea $Actual) })
            format     = 'json'
            stream     = $false
            think      = $false
            keep_alive = '30m'
            options    = @{ num_ctx = 8192; temperature = 0.1 }
        } | ConvertTo-Json -Depth 8
        $r = Invoke-Ollama '/api/chat' ([Text.Encoding]::UTF8.GetBytes($cuerpo)) 'application/json; charset=utf-8' $EsperaOllama
    }
    catch { throw "Ollama ha fallado: $($_.Exception.Message)" }
    try { $plan = $r.message.content | ConvertFrom-Json } catch { $plan = $null }
    if (-not $plan.accion) { throw 'Ollama ha contestado algo que no entiendo. Prueba otra vez o di "usa Gemini".' }
    if ($dicho) { $plan | Add-Member -NotePropertyName frase -NotePropertyValue $dicho -Force }
    return $plan
}

$NombresCerebro = @{ auto = 'automático: Gemini, y Ollama si Gemini no puede'; gemini = 'solo Gemini'; ollama = 'solo Ollama, en este PC' }

function Edit-Cerebro([string]$Cual) {
    if (-not $NombresCerebro.ContainsKey($Cual)) { throw 'No he entendido qué modelo quieres: Gemini, Ollama o automático.' }
    if ($Cual -eq 'ollama') { [void](Get-ModeloObligado) }
    $script:Cerebro = $Cual
    Set-Content -LiteralPath $ArchivoModelo -Value $Cual -Encoding UTF8
    Add-Historial "Hecho: modelo cambiado a $($NombresCerebro[$Cual])."
    Write-Aviso "Modelo cambiado: $($NombresCerebro[$Cual])." 'Green'
}

function Get-Plan([string]$Archivo, [string]$Clave, [string]$Actual, [switch]$Listo) {
    if ($script:Cerebro -eq 'ollama') { return (Get-PlanOllama $Archivo $Actual) }
    $wav = $null
    if ($Archivo) { $wav = [IO.File]::ReadAllBytes($Archivo) }
    if ($wav) { $tarea = 'El audio es una orden nueva del usuario. Puede haber ruido o palabras mal pronunciadas: deduce lo que quiere decir (por ejemplo, "abre el trono" es "abre Chrome").' }
    else { $tarea = $TareaSeguir }
    $bytes = New-Peticion (Get-Instruccion $tarea $Actual) $wav

    $ultimo = ''
    $lista = if ($Listo) { $ModelosListos + $ModelosPlan } else { $ModelosPlan + $ModelosListos }
    $pendientes = @(Get-Libres $lista)
    foreach ($pausa in 0, 3, 8) {
        if ($pausa) {
            Write-Host "  Espero $pausa segundos y lo intento otra vez..."
            Start-Sleep -Seconds $pausa
        }
        $ocupados = @()   # solo se reintentan los modelos con un fallo pasajero
        foreach ($modelo in $pendientes) {
            Write-Host "  Preguntando a $modelo..."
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
                    429 { 'has llegado al límite de uso de este modelo (429)' }
                    0 { "sin respuesta: $motivo" }
                    default { "error de Gemini ($estado)" }
                }
                Write-Host "  $ultimo" -ForegroundColor Yellow
                # Que descanse antes de volver a probarlo, para no perder tiempo en cada orden.
                $minutos = switch ($estado) { 404 { 1440 } 429 { 2 } default { 1 } }
                $script:Descanso[$modelo] = (Get-Date).AddMinutes($minutos)
                if ($estado -in 429, 500, 503) { $ocupados += $modelo }
                continue
            }
            try { return (ConvertFrom-Gemini $r) }
            catch { throw 'Gemini ha contestado algo que no entiendo. Prueba otra vez.' }
        }
        # Si hay un modelo en el PC, no hace falta esperar a que Gemini quede libre.
        if ($script:Cerebro -eq 'auto' -and (Get-ModeloOllama)) {
            Write-Host '  Gemini no puede ahora; uso Ollama.' -ForegroundColor Yellow
            return (Get-PlanOllama $Archivo $Actual)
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
    if ([string]$Plan.web -like 'ms-settings:*') {
        if ($Plan.web -notmatch '^ms-settings:[a-z0-9-]*$') { throw 'Esa página de Configuración no es válida.' }
        Start-Process $Plan.web
        Start-Sleep -Seconds 2
        return 'SystemSettings'
    }
    # Si ya está abierto y solo hay que hacer algo dentro, no se abre otra ventana.
    if ($Plan.orden -and -not $Plan.web -and (Get-ConVentana $proceso)) { return $proceso }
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
        Add-Type -IgnoreWarnings -Namespace VozFreefall -Name Ventana -MemberDefinition @'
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
        'windows' {
            $so = Get-CimInstance Win32_OperatingSystem
            $v = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue).DisplayVersion
            "Tienes $($so.Caption -replace '^Microsoft ', ''), versión $v, compilación $($so.BuildNumber)."
        }
        'equipo' {
            $e = Get-CimInstance Win32_ComputerSystem
            "Este ordenador se llama $($e.Name)."
            "Procesador: $("$((Get-CimInstance Win32_Processor | Select-Object -First 1).Name)".Trim())."
            'Memoria: {0:N0} GB.' -f ($e.TotalPhysicalMemory / 1GB)
            "Gráfica: $(@(Get-CimInstance Win32_VideoController | ForEach-Object { $_.Name }) -join ' y ')."
        }
        'red' {
            $c = @(Get-NetIPConfiguration -ErrorAction SilentlyContinue | Where-Object { $_.IPv4DefaultGateway })
            if (-not $c) { 'No veo ninguna conexión a la red.' }
            $c | ForEach-Object { "Conectado por $($_.InterfaceAlias). Dirección I P local: $(@($_.IPv4Address)[0].IPAddress)." }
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

# Deja el código de salida en $script:Codigo. No se captura su salida: Freefall necesita la consola
# para pedir permisos y para que funcione Esc dos veces.
function Send-Frase([string]$Exe, [string]$Frase, [string]$Programa) {
    $lista = Get-ArgumentosFreefall $Frase $Programa
    $reloj = [Diagnostics.Stopwatch]::StartNew()
    & $Exe @lista
    $script:Codigo = $LASTEXITCODE
    # Si falla dos veces nada más empezar, no es la orden: suele faltarle la clave o el modelo.
    if ($script:Codigo -ne 0 -and $reloj.Elapsed.TotalSeconds -lt 15) { $script:NoArranca++ } else { $script:NoArranca = 0 }
    if ($script:Codigo -ne 0) { Write-Host "Freefall ha terminado con un aviso (código $($script:Codigo)). Mira el texto de arriba." -ForegroundColor Yellow }
}

# La palabra elegida se guarda junto al script; las actualizaciones no la tocan.
function Set-Palabra([string]$Palabra) {
    if ($Palabra -eq 'carata') { $script:Palabras = @('carata', 'karata', 'karate') } else { $script:Palabras = @($Palabra) }
    $script:Parecidas = @($Parecidas | Where-Object { $_ -ne $Palabra })
}

# Deja la palabra lista para usar, o lanza un error que explica por qué no sirve.
function Format-Palabra([string]$Texto) {
    $t = ($Texto.ToLowerInvariant() -replace '[^\p{L} ]', ' ' -replace '\s+', ' ').Trim() -replace '^(hola|oye) ', ''
    if ($t.Length -lt 4) { throw 'Esa palabra es muy corta y se activaría sola. Elige una más larga.' }
    if ($t.Length -gt 30 -or @($t -split ' ').Count -gt 3) { throw 'Es demasiado larga. Elige una, dos o tres palabras.' }
    if ($t -in 'hola', 'oye', 'para', 'claro', 'vale', 'nada', 'cada', 'bueno', 'gracias', 'entonces', 'porque', 'cuando') { throw "'$t' se dice mucho al hablar y se activaría sola. Elige otra más rara." }
    return $t
}

# Pregunta la palabra nueva en voz alta y la escucha.
function Read-Palabra {
    Write-Aviso '¿Qué palabra quieres? Dila después del pitido.' 'Cyan'
    $wav = Join-Path ([IO.Path]::GetTempPath()) ("vozff-" + [guid]::NewGuid().ToString('N') + '.wav')
    try {
        Save-Voz $wav 6
        if ($script:Cerebro -eq 'ollama') { return (ConvertTo-TextoLocal $wav (Get-ModeloObligado)) }
        $peticion = New-Peticion 'El usuario dice qué palabra o frase corta quiere usar para activar su asistente de voz. Puede ser inventada: escríbela tal como suena en español. Responde solo con JSON: {"palabra": "..."}, sin "hola" ni otras palabras de relleno. Si no se oye ninguna, {"palabra": ""}.' ([IO.File]::ReadAllBytes($wav))
        foreach ($modelo in @(Get-Libres ($ModelosPlan + $ModelosListos))) {
            try { return [string](ConvertFrom-Gemini (Invoke-Gemini $modelo $peticion $script:Clave $EsperaSegundos)).palabra } catch { continue }
        }
        throw 'Gemini no ha contestado. Prueba más tarde.'
    }
    finally { if (Test-Path -LiteralPath $wav) { Remove-Item -LiteralPath $wav -Force } }
}

function Edit-Palabra([string]$Propuesta) {
    if (-not $Propuesta.Trim()) { $Propuesta = Read-Palabra }
    if (-not $Propuesta.Trim()) { throw 'No he oído ninguna palabra. La dejo como estaba.' }
    $nueva = Format-Palabra $Propuesta
    Write-Aviso "La nueva palabra será: $nueva." 'Cyan'
    if (-not (Confirm-Envio)) { Invoke-Voz 'La dejo como estaba.'; return }
    Set-Palabra $nueva
    Set-Content -LiteralPath $ArchivoPalabra -Value $nueva -Encoding UTF8
    Add-Historial "Hecho: la palabra clave ahora es '$nueva'."
    Write-Aviso "Cambiada. A partir de ahora di hola y la palabra nueva." 'Green'
}

function Initialize-Sistema {
    if (-not ('VozFreefall.Sistema' -as [type])) {
        Add-Type -IgnoreWarnings -Namespace VozFreefall -Name Sistema -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool LockWorkStation();
[DllImport("user32.dll")] public static extern void keybd_event(byte tecla, byte codigo, uint opciones, UIntPtr extra);
'@
    }
}

function Send-TeclaSistema([byte]$Tecla, [int]$Veces = 1) {
    foreach ($i in 1..$Veces) {
        [VozFreefall.Sistema]::keybd_event($Tecla, 0, 1, [UIntPtr]::Zero)   # 1 = tecla multimedia
        [VozFreefall.Sistema]::keybd_event($Tecla, 0, 3, [UIntPtr]::Zero)   # 3 = además, soltarla
    }
}

function Lock-Pantalla {
    if (-not [VozFreefall.Sistema]::LockWorkStation()) { throw 'Windows no me ha dejado bloquear la pantalla.' }
    Start-Sleep -Seconds 2
}

# Acciones de Windows que Freefall no puede hacer. La lista es fija a propósito.
$AccionesSistema = @{
    bloquear  = @{ Que = 'Bloqueo la pantalla'; Hacer = { Lock-Pantalla } }
    escritorio = @{ Que = 'Enseño el escritorio'; Hacer = { (New-Object -ComObject Shell.Application).MinimizeAll() } }
    subir     = @{ Que = 'Subo el volumen'; Hacer = { Send-TeclaSistema 0xAF 5 } }
    bajar     = @{ Que = 'Bajo el volumen'; Hacer = { Send-TeclaSistema 0xAE 5 } }
    silencio  = @{ Que = 'Cambio el silencio'; Hacer = { Send-TeclaSistema 0xAD } }
    pausa     = @{ Que = 'Pausa o reproducir'; Hacer = { Send-TeclaSistema 0xB3 } }
    siguiente = @{ Que = 'Siguiente canción'; Hacer = { Send-TeclaSistema 0xB0 } }
    anterior  = @{ Que = 'Canción anterior'; Hacer = { Send-TeclaSistema 0xB1 } }
}

function Initialize-Raton {
    if (-not ('VozFreefall.Raton' -as [type])) {
        Add-Type -IgnoreWarnings -Namespace VozFreefall -Name Raton -MemberDefinition @'
[StructLayout(LayoutKind.Sequential)] public struct Punto { public int X; public int Y; }
[DllImport("user32.dll")] static extern bool GetCursorPos(out Punto p);
[DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
[DllImport("user32.dll")] public static extern int GetSystemMetrics(int cual);
[DllImport("user32.dll")] public static extern void mouse_event(uint opciones, int x, int y, int datos, UIntPtr extra);
[DllImport("user32.dll")] static extern IntPtr WindowFromPoint(Punto p);
[DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr ventana, out uint proceso);
public static int[] Donde() { Punto p; GetCursorPos(out p); return new int[] { p.X, p.Y }; }
public static int Proceso() { Punto p; uint id; GetCursorPos(out p); GetWindowThreadProcessId(WindowFromPoint(p), out id); return (int)id; }
'@
    }
}

# Mueve la flecha poco a poco, para que se vea, sin salirse de las pantallas.
function Move-Raton([int]$X, [int]$Y) {
    $izq = [VozFreefall.Raton]::GetSystemMetrics(76); $arr = [VozFreefall.Raton]::GetSystemMetrics(77)
    $X = [Math]::Max($izq, [Math]::Min($izq + [VozFreefall.Raton]::GetSystemMetrics(78) - 1, $X))
    $Y = [Math]::Max($arr, [Math]::Min($arr + [VozFreefall.Raton]::GetSystemMetrics(79) - 1, $Y))
    $d = [VozFreefall.Raton]::Donde()
    foreach ($i in 1..20) {
        [void][VozFreefall.Raton]::SetCursorPos([int]($d[0] + ($X - $d[0]) * $i / 20), [int]($d[1] + ($Y - $d[1]) * $i / 20))
        Start-Sleep -Milliseconds 15
    }
    $fin = [VozFreefall.Raton]::Donde()
    if ([Math]::Abs($fin[0] - $X) -gt 30 -or [Math]::Abs($fin[1] - $Y) -gt 30) { throw 'Windows no me deja mover la flecha ahora. Puede que otro programa controle el ratón.' }
}

# No se hace clic en consolas ni en las demás ventanas prohibidas: pararía el script o daría acceso a todo el PC.
function Send-Clic([uint32]$Bajar, [uint32]$Soltar, [int]$Veces = 1) {
    $debajo = (Get-Process -Id ([VozFreefall.Raton]::Proceso()) -ErrorAction SilentlyContinue).ProcessName
    if ($debajo -in $Prohibidos -or $debajo -in 'conhost', 'openconsole') { throw "No hago clic en la ventana de '$debajo'. Mueve la flecha a otro sitio." }
    foreach ($i in 1..$Veces) {
        [VozFreefall.Raton]::mouse_event($Bajar, 0, 0, 0, [UIntPtr]::Zero)
        [VozFreefall.Raton]::mouse_event($Soltar, 0, 0, 0, [UIntPtr]::Zero)
        Start-Sleep -Milliseconds 60
    }
}

$GestosRaton = 'arriba', 'abajo', 'izquierda', 'derecha', 'centro', 'esquina-arriba-izquierda', 'esquina-arriba-derecha', 'esquina-abajo-izquierda', 'esquina-abajo-derecha', 'clic', 'doble-clic', 'clic-derecho', 'rueda-abajo', 'rueda-arriba'

# Devuelve los gestos que se entienden, como máximo diez. Cada uno puede llevar "poco" o "mucho".
function Get-Gestos($Lista) {
    @(@($Lista) | ForEach-Object {
        $p = "$_".Trim().ToLowerInvariant() -split '\s+'
        if ($p[0] -in $GestosRaton) { [pscustomobject]@{ Gesto = $p[0]; Cuanto = "$($p[1])"; Texto = ($p -join ' ') -replace '-', ' ' } }
    } | Select-Object -First 10)
}

function Invoke-Gesto($G) {
    $ancho = [VozFreefall.Raton]::GetSystemMetrics(0); $alto = [VozFreefall.Raton]::GetSystemMetrics(1)
    $parte = switch ($G.Cuanto) { 'poco' { 0.05 } 'mucho' { 0.4 } default { 0.15 } }
    $rueda = 120 * $(switch ($G.Cuanto) { 'poco' { 2 } 'mucho' { 15 } default { 5 } })
    $d = [VozFreefall.Raton]::Donde()
    switch ($G.Gesto) {
        'arriba' { Move-Raton $d[0] ($d[1] - $alto * $parte) }
        'abajo' { Move-Raton $d[0] ($d[1] + $alto * $parte) }
        'izquierda' { Move-Raton ($d[0] - $ancho * $parte) $d[1] }
        'derecha' { Move-Raton ($d[0] + $ancho * $parte) $d[1] }
        'centro' { Move-Raton ($ancho / 2) ($alto / 2) }
        'esquina-arriba-izquierda' { Move-Raton 5 5 }
        'esquina-arriba-derecha' { Move-Raton ($ancho - 5) 5 }
        'esquina-abajo-izquierda' { Move-Raton 5 ($alto - 5) }
        'esquina-abajo-derecha' { Move-Raton ($ancho - 5) ($alto - 5) }
        'clic' { Send-Clic 0x02 0x04 }
        'doble-clic' { Send-Clic 0x02 0x04 2 }
        'clic-derecho' { Send-Clic 0x08 0x10 }
        'rueda-abajo' { [VozFreefall.Raton]::mouse_event(0x800, 0, 0, -$rueda, [UIntPtr]::Zero) }
        'rueda-arriba' { [VozFreefall.Raton]::mouse_event(0x800, 0, 0, $rueda, [UIntPtr]::Zero) }
    }
}

# Con la pantalla bloqueada no se escucha: si no, cualquiera podría manejar el PC sin la contraseña.
function Test-Bloqueado {
    try {
        $sesion = (Get-Process -Id $PID).SessionId
        return [bool]@(Get-Process -Name LogonUI -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $sesion })
    }
    catch { return $false }
}

# Hace un paso del plan, lo apunta en el historial y deja en $script:Resultado 'seguir', 'fallo' o 'parar'.
function Invoke-Paso($Plan, [string]$Exe) {
    $script:Resultado = 'parar'
    $accion = [string]$Plan.accion
    $nombre = [string]@($Plan.nombres)[0]
    $orden = Format-Frase ([string]$Plan.orden)

    if ($accion -in 'responder', 'fin') {
        Add-Historial "Asistente: $($Plan.mensaje)"
        Write-Aviso ([string]$Plan.mensaje) 'Green'
        return
    }
    if ($accion -eq 'consulta') {
        $lineas = @(Get-Consulta $Plan.consulta)
        $lineas | ForEach-Object { Write-Host "  $_" -ForegroundColor Green }
        Invoke-Voz (@($lineas | Where-Object { $_ -notlike '  -*' }) -join ' ')   # las listas largas, solo escritas
        Add-Historial "Hecho: consulta '$($Plan.consulta)' enseñada al usuario."
        $script:Resultado = 'seguir'
        return
    }
    if ($accion -eq 'prueba') { $script:Prueba = $true; Show-Modo; Invoke-Voz 'Modo de prueba.'; return }
    if ($accion -eq 'parar') { Write-Aviso 'Vale, descanso. Llámame cuando quieras.' 'Green'; $script:Resultado = 'descansar'; return }
    if ($accion -eq 'modelo') { Edit-Cerebro ([string]$Plan.modelo).ToLowerInvariant(); return }
    if ($accion -eq 'voz') { Edit-Voz ([string]$Plan.voz); return }
    if ($accion -eq 'palabra') { Edit-Palabra ([string]$Plan.palabra); return }
    $sistema = $null
    if ($accion -eq 'sistema') {
        $sistema = $AccionesSistema[[string]$Plan.sistema]
        if (-not $sistema) { Write-Aviso 'Eso de Windows todavía no sé hacerlo.' 'Yellow'; return }
    }
    $gestos = @()
    if ($accion -eq 'raton') {
        $gestos = @(Get-Gestos $Plan.raton)
        if (-not $gestos) { Write-Aviso 'No he entendido qué hacer con el ratón.' 'Yellow'; return }
    }
    if ($accion -notin 'abrir', 'cerrar', 'orden', 'sistema', 'raton') { Write-Aviso 'No he oído ninguna orden.'; $script:Resultado = 'nada'; return }

    $que = switch ($accion) {
        'abrir' { if ($orden) { "Abro ${nombre}: $orden" } else { "Abro $nombre" } }
        'cerrar' { "Cierro $nombre" }
        'sistema' { $sistema.Que }
        'raton' { "Ratón: $(@($gestos | ForEach-Object { $_.Texto }) -join ', ')" }
        'orden' { "En $($script:Programa): $orden" }
    }
    Write-Host "  $que $($Plan.web)" -ForegroundColor Cyan
    try {
        if ($accion -eq 'orden' -and -not $orden) { throw 'Falta la instrucción para el agente.' }
        if ($accion -eq 'orden' -and -not $script:Programa -and -not $script:Prueba) { throw 'No se está manejando ningún programa; hay que abrirlo primero.' }
        Invoke-Voz $que
        # Mover la flecha o la rueda no cambia nada, así que solo se espera antes de un clic.
        $sinRiesgo = $gestos -and -not @($gestos | Where-Object { $_.Gesto -like '*clic*' })
        if (-not $sinRiesgo -and -not (Confirm-Envio)) { Add-Historial "El usuario ha cancelado: $que"; return }
        if ($script:Prueba) {
            if ($orden) { Send-Frase $Exe $orden '' }
            Write-Aviso 'Prueba terminada. No he tocado nada.'
            return
        }
        if ($gestos) { Initialize-Raton; foreach ($g in $gestos) { Invoke-Gesto $g } }
        elseif ($sistema) { Initialize-Sistema; & $sistema.Hacer }
        elseif ($accion -eq 'cerrar') {
            if ((Close-Programa $Plan) -eq $script:Programa) { $script:Programa = '' }
        }
        else {
            if ($accion -eq 'abrir') { $script:Programa = Open-Programa $Plan }
            if ($orden) {
                Show-Programa $script:Programa
                Send-Frase $Exe $orden $script:Programa
                if ($script:NoArranca -ge 2) {
                    Add-Historial 'Fallo: Freefall no arranca bien; el usuario tiene que revisar su configuración.'
                    Write-Aviso 'Freefall se para nada más empezar. Mira el texto de arriba: puede que le falte la clave o el modelo.' 'Yellow'
                    return
                }
                if ($script:Codigo -ne 0) { throw 'El agente no ha podido terminar dentro del programa.' }
            }
        }
        Add-Historial "Hecho: $que"
        $script:Resultado = 'seguir'
    }
    catch {
        Add-Historial "Fallo: $que. Motivo: $($_.Exception.Message)"
        if ($gestos) { Write-Aviso $_.Exception.Message 'Yellow'; return }   # con el ratón a ciegas no se prueba otra cosa
        Write-Host "  $($_.Exception.Message)" -ForegroundColor Yellow
        $script:Resultado = 'fallo'
    }
}

# Mira las teclas pulsadas mientras se trabajaba y las gasta, para que un Intro viejo no confirme el paso siguiente.
function Test-Parada {
    $parar = $false
    while ($tecla = Read-Tecla) { if ($tecla -in 'N', 'Escape') { $parar = $true } }
    return ($parar -or (Test-Escape))
}

function Stop-Orden {
    Add-Historial 'El usuario ha parado el trabajo.'
    Write-Aviso 'Parado.' 'Yellow'
}

# Pide el paso siguiente. En un trabajo largo, si Gemini no contesta, espera un minuto antes de rendirse.
function Get-Siguiente([string]$Clave, [bool]$Fallo) {
    for ($vez = 1; ; $vez++) {
        try { return (Get-Plan '' $Clave $script:Programa -Listo:$Fallo) }
        catch {
            if (-not $script:Tarea -or $vez -ge 3) { throw }
            Write-Host "  $($_.Exception.Message)" -ForegroundColor Yellow
            Write-Aviso 'Gemini no contesta. Espero un minuto y sigo.' 'Yellow'
            $reloj = [Diagnostics.Stopwatch]::StartNew()
            while ($reloj.Elapsed.TotalSeconds -lt $EsperaLarga) {
                if (Test-Parada) { return $null }
                Start-Sleep -Milliseconds 50
            }
        }
    }
}

# Cumple una orden: hace el primer paso y, si hace falta o algo falla, pide a Gemini el siguiente.
function Invoke-Orden([string]$Wav, [string]$Clave, [string]$Exe) {
    $script:Tarea = ''
    $script:Paso = 1
    $script:NoArranca = 0
    $explicado = $false
    try {
        $plan = Get-Plan $Wav $Clave $script:Programa
        if ($plan.accion -eq 'nada' -and $script:VozOida -and $script:Cerebro -ne 'ollama' -and -not $script:Atento) {
            Write-Host '  Se oye una voz, pero no la ha entendido. Pregunto a un modelo más listo.'
            $plan = Get-Plan $Wav $Clave $script:Programa -Listo
        }
        if ($plan.accion -eq 'nada' -and $script:Atento) { Write-Host '  No era para mí.' -ForegroundColor DarkGray; $script:Resultado = 'nada'; return }
        if ($plan.accion -eq 'largo') {
            Write-Aviso 'Cuéntame el trabajo después del pitido. Tienes 30 segundos.' 'Cyan'
            Save-Voz $Wav 30
            Write-Host 'Entendiendo...'
            $EsperaSegundos = 25   # el audio es más largo; solo cuenta dentro de esta función
            $plan = Get-Plan $Wav $Clave $script:Programa
            $explicado = $true
        }
        if ($plan.accion -ne 'nada') {
            $frase = Format-Frase ([string]$plan.frase)
            Write-Host "He entendido: $frase" -ForegroundColor Cyan
            Add-Historial "Usuario: $frase"
            if (($explicado -or $plan.largo -eq $true) -and $plan.accion -in 'abrir', 'cerrar', 'orden', 'consulta', 'sistema', 'raton') {
                $script:Tarea = $frase
                Write-Aviso "Es un trabajo largo. Haré hasta $MaxPasosLargo pasos." 'Cyan'
                Write-Host '  Para pararlo: Esc mientras cuento los 3 segundos, o Esc dos veces mientras trabaja Freefall.'
            }
        }
        $tope = if ($script:Tarea) { $MaxPasosLargo } else { $MaxPasos }
        $fallos = 0
        while ($true) {
            if ($script:Tarea) { Write-Host "--- Paso $($script:Paso) de $tope ---" -ForegroundColor Cyan }
            Invoke-Paso $plan $Exe
            if ($script:Resultado -in 'parar', 'nada', 'descansar') { return }
            if (Test-Parada) { Stop-Orden; return }
            $fallo = $script:Resultado -eq 'fallo'
            # Un trabajo largo solo acaba cuando Gemini, tras repasar lo hecho, dice "fin".
            if (-not $fallo -and $plan.sigue -ne $true -and -not $script:Tarea) {
                if ($plan.accion -ne 'consulta') { Invoke-Voz 'Hecho.' }
                return
            }
            if ($fallo) { $fallos++ } else { $fallos = 0 }
            if ($script:Paso -ge $tope) {
                if ($script:Tarea) { Write-Aviso "He llegado a $tope pasos y paro aquí. Puede que falte algo; si quieres, dime que siga." 'Yellow' }
                else { Write-Aviso 'Lo he intentado varias veces y no he podido terminar.' 'Yellow' }
                return
            }
            if ($script:Tarea -and $fallos -ge 4) { Write-Aviso 'Han fallado cuatro pasos seguidos, así que paro aquí.' 'Yellow'; return }
            if ($fallo) { Write-Aviso 'No ha salido. Busco otra forma.' 'Yellow' }
            $script:Paso++
            $plan = Get-Siguiente $Clave $fallo
            if (-not $plan -or (Test-Parada)) { Stop-Orden; return }
        }
    }
    finally { $script:Tarea = '' }
}

# Escucha y cumple una orden, y sigue atento a las siguientes sin la palabra clave
# hasta que se dice "para", se pulsa Esc, pasan $SegundosAtento segundos o solo se oye ruido.
function Invoke-Conversacion([string]$Clave, [string]$Exe) {
    $script:Atento = $false
    $nadas = 0
    $pitido = $true
    $reloj = [Diagnostics.Stopwatch]::StartNew()
    do {
        $wav = Join-Path ([IO.Path]::GetTempPath()) ("vozff-" + [guid]::NewGuid().ToString('N') + '.wav')
        try {
            if (-not $script:Atento) { Save-Voz $wav }
            else {
                if ($pitido) { Write-Host "`nTe sigo escuchando. Di otra orden, o 'para' para que descanse (o pulsa Esc)." -ForegroundColor Red }
                $resto = $SegundosAtento - $reloj.Elapsed.TotalSeconds
                Save-Voz $wav -Espera ([Math]::Max(1, $resto)) -SinPitido:(-not $pitido)
                $pitido = $false
                if (Test-Bloqueado) { break }
                if ($script:Escucha -eq 'tecla') { Write-Aviso 'Vale, descanso.'; break }
                if ($script:Escucha -eq 'silencio') {
                    if ($reloj.Elapsed.TotalSeconds -ge $SegundosAtento) { Write-Host 'Nadie ha dicho nada: descanso.'; break }
                    continue
                }
            }
            Write-Host 'Entendiendo...'
            $seguia = $script:Atento
            $script:Resultado = ''
            Invoke-Orden $wav $Clave $Exe
            if ($script:Resultado -eq 'descansar') { break }
            if ($script:Resultado -eq 'nada') {
                # Puede ser un vídeo o una conversación: no gastar peticiones sin parar.
                if (-not $seguia -or ++$nadas -ge 3) {
                    if ($seguia) { Write-Aviso 'Solo oigo ruido, así que descanso.' }
                    break
                }
                continue
            }
            $nadas = 0
            $pitido = $true
            $reloj.Restart()
            $script:Atento = $SegundosAtento -gt 0
        }
        catch { Write-Aviso $_.Exception.Message 'Red'; break }
        finally { if (Test-Path -LiteralPath $wav) { Remove-Item -LiteralPath $wav -Force } }
    } while ($script:Atento)
    $script:Atento = $false
}

function Start-VozFreefall {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $exe = Find-Freefall $Freefall
    $script:Programa = $App.Trim() -replace '\.exe$', ''
    Write-Host '=== Voz para Freefall ===' -ForegroundColor Cyan
    $clave = Get-ClaveGemini
    $script:Clave = $clave
    Set-ProveedorFreefall
    Show-Modo
    Write-Host 'Pide lo que quieras. Ejemplo: "abre YouTube", "abre el Bloc de notas y escribe hola", "quiero cambiar la palabra secreta", "quiero un trabajo largo".'

    if (Test-Path -LiteralPath $ArchivoModelo) {
        $guardado = "$(Get-Content -LiteralPath $ArchivoModelo -Encoding UTF8 | Select-Object -First 1)".Trim().ToLowerInvariant()
        if ($NombresCerebro.ContainsKey($guardado)) { $script:Cerebro = $guardado }
    }
    Write-Host "Modelo: $($NombresCerebro[$script:Cerebro]). Para cambiarlo di 'usa Gemini', 'usa Ollama' o 'automático'."
    if ((Test-Path -LiteralPath $ArchivoPalabra) -and -not $PalabrasFijas) {
        $guardada = "$(Get-Content -LiteralPath $ArchivoPalabra -Encoding UTF8 | Select-Object -First 1)"
        try { Set-Palabra (Format-Palabra $guardada) } catch { Write-Host 'La palabra guardada no vale; uso "carata".' -ForegroundColor Yellow }
    }
    $script:Pitido = New-Tono 660, 990   # se prepara ya, para que no tarde al ir a usarlo
    Invoke-Voz 'Listo, te escucho.'   # sin decir la palabra clave: el micrófono la oiría
    $conPalabra = $true
    while ($true) {
        Write-Host ''
        if (Test-Bloqueado) {
            Write-Host 'Pantalla bloqueada: dejo de escuchar hasta que la desbloquees.' -ForegroundColor Yellow
            while (Test-Bloqueado) { Start-Sleep -Seconds 1 }
            Invoke-Voz 'Te escucho otra vez.'
        }
        $oido = $null
        if ($conPalabra) { $oido = New-Oido; $conPalabra = [bool]$oido }
        if ($oido) { Write-Host "Di 'hola, $($Palabras[0])' y espera el pitido, o pulsa Intro (S = salir)." }
        else { Write-Host 'Pulsa Intro para hablar (S = salir).' }
        if ((Wait-Activacion $oido) -eq 'salir') { return }
        if (Test-Bloqueado) { continue }
        Invoke-Conversacion $clave $exe
    }
}

try { Start-VozFreefall }
catch { Write-Host $_.Exception.Message -ForegroundColor Red; exit 1 }
